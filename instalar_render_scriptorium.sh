#!/bin/bash
# Instalador del render de Scriptorium Arcano (ejecutar como root). Se puede repetir para actualizar.
set -e
D=/opt/scriptorium; PUERTO=${PUERTO:-8790}
# Para convivir con otras apps del servidor: núcleos y memoria que puede usar el render (cámbialos así: CPUS=8 HILOS=3 bash instalar_render_scriptorium.sh)
CPUS=${CPUS:-10}; HILOS=${HILOS:-4}; MEMORIA=${MEMORIA:-14g}
if ss -ltn 2>/dev/null | grep -q ":$PUERTO " && ! docker ps --format '{{.Names}}' 2>/dev/null | grep -q '^scriptorium-render$'; then echo "El puerto $PUERTO ya lo usa otra app. Ejecuta: PUERTO=8791 bash $0"; exit 1; fi
mkdir -p $D/app $D/datos; cd $D
command -v docker >/dev/null || curl -fsSL https://get.docker.com | sh
[ -f token ] || { head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' > token; chmod 600 token; }
cat > app/Dockerfile <<'FIN_DOCKER'
FROM mcr.microsoft.com/playwright:v1.63.0-noble
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg fonts-noto-core && rm -rf /var/lib/apt/lists/*
WORKDIR /app
RUN npm install playwright@1.63.0
COPY servidor.js .
CMD ["node","servidor.js"]
FIN_DOCKER
cat > app/servidor.js <<'FIN_SERVIDOR'
// Servidor de render de Scriptorium Arcano: 1080p a 60 cuadros
const http = require('http'), fs = require('fs'), path = require('path'), crypto = require('crypto');
const { spawn } = require('child_process'), { once } = require('events'), { chromium } = require('playwright');
const PUERTO = +process.env.PUERTO || 8790, TOKEN = process.env.TOKEN, DATOS = process.env.DATOS || '/datos';
const HILOS = +process.env.HILOS || Math.max(1, Math.floor(require('os').cpus().length / 2.5));
const FPS = +process.env.FPS || 60, TRAMO = 10; // segundos por tramo
if (!TOKEN) { console.error('Falta TOKEN'); process.exit(1); }
fs.mkdirSync(DATOS, { recursive: true });
const dir = id => path.join(DATOS, id);
const limpio = s => String(s).replace(/[^\w.-]/g, '_').slice(0, 90);
const leer = id => { try { return JSON.parse(fs.readFileSync(path.join(dir(id), 'trabajo.json'))); } catch { return null; } };
const escribir = t => fs.writeFileSync(path.join(dir(t.id), 'trabajo.json'), JSON.stringify(t));
const lista = () => fs.readdirSync(DATOS).map(leer).filter(Boolean).sort((a, b) => b.creado - a.creado);
const cuerpo = req => new Promise((ok, mal) => { const p = []; let n = 0; req.on('data', d => { n += d.length; if (n > 600e6) { req.destroy(); mal(new Error('muy grande')); } p.push(d); }); req.on('end', () => ok(Buffer.concat(p))); req.on('error', mal); });
const tubos = new Map();

function responder(res, codigo, datos) { res.writeHead(codigo, { 'content-type': 'application/json' }); res.end(JSON.stringify(datos)); }
function enviar(req, res, archivo, tipo) {
  if (!fs.existsSync(archivo)) return responder(res, 404, { error: 'no existe' });
  const total = fs.statSync(archivo).size, r = /bytes=(\d*)-(\d*)/.exec(req.headers.range || '');
  const a = r && r[1] ? +r[1] : 0, b = r && r[2] ? Math.min(+r[2], total - 1) : total - 1;
  if (a > b) { res.writeHead(416); return res.end(); }
  res.writeHead(r ? 206 : 200, { 'content-type': tipo, 'content-length': b - a + 1, 'accept-ranges': 'bytes', ...(r && { 'content-range': `bytes ${a}-${b}/${total}` }) });
  fs.createReadStream(archivo, { start: a, end: b }).pipe(res);
}

const ffmpeg = args => { const p = spawn('ffmpeg', ['-y', '-v', 'error', ...args]); let err = ''; p.stderr.on('data', d => err = (err + d).slice(-600)); p.stdin.on('error', () => {});
  p.fin = new Promise((ok, mal) => p.on('close', c => c ? mal(new Error('ffmpeg: ' + err)) : ok())); p.fin.catch(() => {}); return p; };

async function renderizar(t) {
  const d = dir(t.id), base = `http://127.0.0.1:${PUERTO}/i/${t.id}/`;
  const navegador = await chromium.launch({ args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--disable-dev-shm-usage'] });
  const abrir = async () => {
    const ctx = await navegador.newContext();
    await ctx.route('**/*', r => r.request().url().startsWith(`http://127.0.0.1:${PUERTO}/`) ? r.continue() : r.abort()); // sin salida a internet
    const p = await ctx.newPage();
    await p.goto(base + 'motor.html?render');
    await p.waitForFunction(() => window.cargarProyecto, null, { timeout: 120000 });
    const info = await p.evaluate(fps => window.cargarProyecto(fps), FPS);
    return { p, info };
  };
  try {
    const primero = await abrir(), { total } = primero.info, porTramo = TRAMO * FPS, n = Math.ceil(total / porTramo);
    t.total = total; t.hechos = 0; t.estado = 'renderizando'; escribir(t);
    const pendientes = [];
    for (let i = 0; i < n; i++) if (fs.existsSync(path.join(d, `seg${i}.mp4`))) t.hechos += Math.min(porTramo, total - i * porTramo); else pendientes.push(i);
    const trabajador = async pag => {
      while (pendientes.length) {
        const i = pendientes.shift(), tmp = path.join(d, `tmp${i}.mp4`);
        const f = ffmpeg(['-f', 'image2pipe', '-framerate', String(FPS), '-c:v', 'mjpeg', '-i', '-', '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '21', '-maxrate', '12M', '-bufsize', '24M', '-pix_fmt', 'yuv420p', '-threads', '3', tmp]);
        tubos.set(`${t.id}/${i}`, async b => { if (!f.stdin.write(b)) await once(f.stdin, 'drain'); t.hechos++; });
        await pag.evaluate(([a, b, url]) => window.renderTramo(a, b, url), [i * porTramo, Math.min(total, (i + 1) * porTramo), `${base}cuadro/${i}`]);
        f.stdin.end(); await f.fin; fs.renameSync(tmp, path.join(d, `seg${i}.mp4`)); tubos.delete(`${t.id}/${i}`); escribir(t);
      }
    };
    const reloj = setInterval(() => escribir(t), 3000);
    try {
      const paginas = [primero.p];
      for (let i = 1; i < Math.min(HILOS, pendientes.length); i++) paginas.push((await abrir()).p);
      await Promise.all(paginas.map(trabajador));
      t.estado = 'mezclando audio'; escribir(t);
      fs.rmSync(path.join(d, 'audio.wav'), { force: true });
      await primero.p.evaluate(url => window.renderAudio(url), base + 'audio');
    } finally { clearInterval(reloj); }
    t.estado = 'uniendo'; escribir(t);
    fs.writeFileSync(path.join(d, 'lista.txt'), Array.from({ length: n }, (_, i) => `file 'seg${i}.mp4'`).join('\n'));
    await ffmpeg(['-f', 'concat', '-i', path.join(d, 'lista.txt'), '-i', path.join(d, 'audio.wav'), '-c:v', 'copy', '-c:a', 'aac', '-b:a', '192k', '-shortest', '-movflags', '+faststart', path.join(d, 'video.mp4')]).fin;
    for (const f of fs.readdirSync(d)) if (/^(seg|tmp)\d+\.mp4$|^audio\.wav$|^lista\.txt$/.test(f)) fs.rmSync(path.join(d, f));
    t.estado = 'listo'; t.peso = fs.statSync(path.join(d, 'video.mp4')).size; t.minutos = Math.round((Date.now() - t.inicio) / 6000) / 10; escribir(t);
  } finally { await navegador.close(); }
}

let ocupado = false;
async function cola() {
  if (ocupado) return;
  const t = lista().reverse().find(x => x.estado === 'en cola'); if (!t) return;
  ocupado = true; t.inicio = Date.now();
  try { await renderizar(t); } catch (e) { t.estado = 'error'; t.error = e.message.slice(0, 300); escribir(t); console.error(e); }
  ocupado = false; cola();
}
// lo que quedó a medias se retoma al reiniciar (los tramos hechos se conservan)
for (const t of lista()) if (['renderizando', 'mezclando audio', 'uniendo'].includes(t.estado)) { t.estado = 'en cola'; escribir(t); }

http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://x'), p = url.pathname.split('/').filter(Boolean);
    res.setHeader('access-control-allow-origin', '*');
    res.setHeader('access-control-allow-headers', 'x-token,content-type');
    res.setHeader('access-control-allow-methods', 'GET,POST,PUT,DELETE,OPTIONS');
    res.setHeader('access-control-allow-private-network', 'true');
    if (req.method === 'OPTIONS') { res.writeHead(204); return res.end(); }
    if (p[0] === 'i') { // solo el navegador del propio servidor
      if (!['127.0.0.1', '::1', '::ffff:127.0.0.1'].includes(req.socket.remoteAddress)) return responder(res, 403, {});
      const id = limpio(p[1]), d = dir(id);
      if (p[2] === 'motor.html') return enviar(req, res, path.join(d, 'motor.html'), 'text/html; charset=utf-8');
      if (p[2] === 'proyecto') return enviar(req, res, path.join(d, 'proyecto.json'), 'application/json');
      if (p[2] === 'a') { const k = limpio(decodeURIComponent(p[3])); const tipo = (() => { try { return fs.readFileSync(path.join(d, 'a_' + k + '.tipo'), 'utf8'); } catch { return 'application/octet-stream'; } })(); return enviar(req, res, path.join(d, 'a_' + k), tipo); }
      if (p[2] === 'cuadro') { const b = await cuerpo(req); await tubos.get(`${id}/${p[3]}`)(b); return responder(res, 200, {}); }
      if (p[2] === 'audio') { fs.appendFileSync(path.join(d, 'audio.wav'), await cuerpo(req)); return responder(res, 200, {}); }
      return responder(res, 404, {});
    }
    const dado = Buffer.from(String(req.headers['x-token'] || url.searchParams.get('t') || '')), bueno = Buffer.from(TOKEN);
    if (dado.length !== bueno.length || !crypto.timingSafeEqual(dado, bueno)) return responder(res, 401, { error: 'token incorrecto' });
    if (p[0] === 'estado') return responder(res, 200, { ok: true, hilos: HILOS, fps: FPS, ocupado });
    if (p[0] !== 'trabajos') return responder(res, 404, {});
    if (!p[1] && req.method === 'GET') return responder(res, 200, lista().slice(0, 30));
    if (!p[1] && req.method === 'POST') { const id = Date.now().toString(36) + crypto.randomBytes(4).toString('hex'); fs.mkdirSync(dir(id)); escribir({ id, creado: Date.now(), estado: 'subiendo' }); return responder(res, 200, { id }); }
    const t = leer(limpio(p[1])); if (!t) return responder(res, 404, { error: 'no existe' });
    const d = dir(t.id);
    if (p[2] === 'a' && req.method === 'PUT') { const k = limpio(decodeURIComponent(p[3])); const f = k === 'motor' ? 'motor.html' : 'a_' + k; fs.writeFileSync(path.join(d, f), await cuerpo(req)); if (k !== 'motor') fs.writeFileSync(path.join(d, f + '.tipo'), String(req.headers['content-type'] || '')); return responder(res, 200, {}); }
    if (p[2] === 'iniciar') { const j = await cuerpo(req); const pr = JSON.parse(j); fs.writeFileSync(path.join(d, 'proyecto.json'), j); t.titulo = String(pr.titulo || 'video').slice(0, 100); t.estado = 'en cola'; escribir(t); cola(); return responder(res, 200, t); }
    if (p[2] === 'video') return enviar(req, res, path.join(d, 'video.mp4'), 'video/mp4');
    if (req.method === 'DELETE') { if (['renderizando', 'mezclando audio', 'uniendo'].includes(t.estado)) return responder(res, 409, { error: 'está renderizando' }); fs.rmSync(d, { recursive: true, force: true }); return responder(res, 200, {}); }
    return responder(res, 200, t);
  } catch (e) { console.error(e); if (!res.headersSent) responder(res, 500, { error: e.message }); else res.end(); }
}).listen(PUERTO, () => { console.log(`Render listo en el puerto ${PUERTO} (${HILOS} hilos, ${FPS} fps)`); cola(); });
FIN_SERVIDOR
echo "Espacio libre: $(df -h $D | tail -1 | awk '{print $4}') (cada video de 30 min ocupa unos 3 GB mientras se renderiza)"
docker build -t scriptorium-render app
docker rm -f scriptorium-render >/dev/null 2>&1 || true
docker run -d --name scriptorium-render --restart unless-stopped --shm-size=2g --cpus=$CPUS --memory=$MEMORIA -p ${BIND:-0.0.0.0}:$PUERTO:$PUERTO -e PUERTO=$PUERTO -e HILOS=$HILOS -e TOKEN="$(cat token)" -v $D/datos:/datos scriptorium-render
command -v ufw >/dev/null && ufw allow $PUERTO/tcp >/dev/null 2>&1 || true
sleep 3; docker logs scriptorium-render
IP=$(curl -fsS4 ifconfig.me || hostname -I | awk '{print $1}')
echo; echo "=============================================="
echo " En la app, pestaña Video:"
if [ "${BIND:-}" = "127.0.0.1" ]; then echo "   (Solo local: ahora ejecuta instalar_https_scriptorium.sh para tener la dirección https)"; else echo "   Dirección: http://$IP:$PUERTO"; fi
echo "   Token:     $(cat token)"
echo "=============================================="
echo "Si la app no conecta, abre el puerto $PUERTO en el Firewall del panel de Clouding."
