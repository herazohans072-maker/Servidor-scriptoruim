#!/bin/bash
# Agrega a TU Caddy (el que ya atiende tu otra app) un nombre nuevo para Scriptorium. No toca lo que ya existe:
# hace copia de seguridad, comprueba la configuración y, si algo sale mal, deja todo como estaba.
# Uso:  bash agregar_caddy_scriptorium.sh
set -e
ARCH=${ARCH:-/etc/caddy/Caddyfile}; PUERTO=${PUERTO:-8790}
[ -f "$ARCH" ] || { echo "No encuentro $ARCH. Dime dónde está tu Caddyfile (systemctl cat caddy | grep ExecStart)."; exit 1; }
IP=${IP:-$(curl -fsS4 ifconfig.me)}
DOMINIO=${DOMINIO:-render.$(echo $IP | tr . -).sslip.io}
echo "===== Tu Caddyfile actual ====="; cat "$ARCH"; echo "==============================="
if grep -q "^$DOMINIO" "$ARCH"; then echo "$DOMINIO ya está en el Caddyfile; no agrego nada."; else
  cp "$ARCH" "$ARCH.respaldo-scriptorium"
  printf '\n%s {\n\treverse_proxy 127.0.0.1:%s\n}\n' "$DOMINIO" "$PUERTO" >> "$ARCH"
  if caddy validate --config "$ARCH" --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "Caddy actualizado."
  else cp "$ARCH.respaldo-scriptorium" "$ARCH"; echo "La configuración no pasó la comprobación; dejé tu Caddyfile como estaba."; exit 1; fi
fi
echo "Esperando el certificado (hasta 60 s)…"
for i in $(seq 1 20); do sleep 3; if curl -fsS -o /dev/null "https://$DOMINIO/estado?t=$(cat /opt/scriptorium/token)"; then
  echo; echo "=============================================="; echo " En la app, pestaña Video:"; echo "   Dirección: https://$DOMINIO"; echo "   Token:     $(cat /opt/scriptorium/token)"; echo "=============================================="; exit 0; fi; done
echo "Todavía no responde. Revisa que el render esté instalado (docker ps) y que el nombre $DOMINIO resuelva a $IP."; exit 1
