#!/bin/bash
# Instalador de Scriptorium Arcano para un servidor propio en Amazon AWS (Ubuntu 22.04 o 24.04, ejecutar como root).
# Instala el render (Docker), HTTPS con Caddy y el apagado automático. Se puede repetir para actualizar.
# Necesita en la MISMA carpeta: instalar_render_scriptorium.sh y autoapagado_scriptorium.sh
#   MINUTOS=60   minutos sin trabajo antes de apagar solos (0 = no apagar)
#   DOMINIO=...  nombre propio; si no, se usa render.IP-con-guiones.sslip.io
set -e
[ "$(id -u)" = 0 ] || { echo "Ejecútalo como root:  sudo -i   y luego  bash instalar_aws_scriptorium.sh"; exit 1; }
cd "$(dirname "$0")"
for f in instalar_render_scriptorium.sh autoapagado_scriptorium.sh; do [ -f $f ] || { echo "Falta $f en esta carpeta."; exit 1; }; done
NUC=$(nproc); GB=$(free -g | awk '/Mem:/{print $2}')
HILOS=${HILOS:-$(( NUC/3 < GB/3 ? NUC/3 : GB/3 ))}; [ $HILOS -lt 1 ] && HILOS=1
MEM=$(( GB - 12 )); [ $MEM -lt 4 ] && MEM=$GB
echo "Servidor: $NUC núcleos, $GB GB de RAM -> $HILOS trabajos de render en paralelo."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y && apt-get install -y curl ca-certificates debian-keyring debian-archive-keyring apt-transport-https gnupg
# 1) render en Docker, solo accesible desde el propio servidor
BIND=127.0.0.1 CPUS=$NUC HILOS=$HILOS MEMORIA=${MEM}g bash instalar_render_scriptorium.sh
# 2) HTTPS con Caddy
if ! command -v caddy >/dev/null; then
  curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -y && apt-get install -y caddy
fi
TOKEN_IMDS=$(curl -fsS -m 3 -X PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 60" 2>/dev/null || true)
IP=${IP:-$( [ -n "$TOKEN_IMDS" ] && curl -fsS -m 3 -H "X-aws-ec2-metadata-token: $TOKEN_IMDS" http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || true)}
[ -n "$IP" ] || IP=$(curl -fsS4 -m 5 ifconfig.me)
DOMINIO=${DOMINIO:-render.$(echo $IP | tr . -).sslip.io}
cat > /etc/caddy/Caddyfile <<FIN
$DOMINIO {
	reverse_proxy 127.0.0.1:8790
}
FIN
caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
systemctl enable caddy >/dev/null 2>&1; systemctl restart caddy
# 3) apagado automático
install -m 755 autoapagado_scriptorium.sh /opt/scriptorium/autoapagado.sh
MINUTOS=${MINUTOS:-60}
rm -f /etc/cron.d/scriptorium-autoapagado
if [ "$MINUTOS" != 0 ]; then echo "*/5 * * * * root MINUTOS=$MINUTOS /opt/scriptorium/autoapagado.sh >/dev/null 2>&1" > /etc/cron.d/scriptorium-autoapagado; echo "Apagado automático: tras $MINUTOS minutos sin trabajo."; else echo "Apagado automático: desactivado (acuérdate de detener la instancia)."; fi
echo "Esperando el certificado HTTPS (hasta 90 s)…"
for i in $(seq 1 30); do sleep 3; if curl -fsS -o /dev/null "https://$DOMINIO/estado?t=$(cat /opt/scriptorium/token)"; then
  echo; echo "=============================================="; echo " En la app, pestaña Video:"; echo "   Dirección: https://$DOMINIO"; echo "   Token:     $(cat /opt/scriptorium/token)"
  echo "   (Hilos de render: $HILOS)"; echo "=============================================="; exit 0; fi; done
echo "El render está instalado pero https://$DOMINIO aún no responde."
echo "Revisa en AWS que el grupo de seguridad permita los puertos 80 y 443 desde cualquier lugar, y espera un minuto."
echo "Registro de Caddy:  journalctl -u caddy --no-pager | tail -20"; exit 1
