#!/bin/bash
# Apaga el servidor (la instancia queda "Detenida" y deja de cobrar computo) cuando lleva MINUTOS sin trabajo.
# Lo ejecuta cron cada 5 minutos. Variables: MINUTOS (por defecto 60), PUERTO (8790), SECO=1 para probar sin apagar.
D=/opt/scriptorium; MINUTOS=${MINUTOS:-60}; PUERTO=${PUERTO:-8790}; MARCA=$D/ultima_actividad
[ -f "$D/token" ] || exit 0
[ -f "$MARCA" ] || date +%s > "$MARCA"
JSON=$(curl -fsS -m 10 -H "x-token: $(cat $D/token)" "http://127.0.0.1:$PUERTO/trabajos" 2>/dev/null)
ACTIVO=0
# ¿hay trabajos en marcha o en cola?
echo "$JSON" | grep -Eq '"estado":"(en cola|renderizando|mezclando audio|uniendo)"' && ACTIVO=1
# ¿se tocó algún archivo de los datos hace poco (subidas, descargas, render)?
[ -n "$(find $D/datos -mmin -$MINUTOS -type f 2>/dev/null | head -1)" ] && ACTIVO=1
# ¿hay alguien conectado por SSH?
who | grep -q . && ACTIVO=1
# si no se pudo preguntar al render, no apagar
[ -z "$JSON" ] && ACTIVO=1
if [ $ACTIVO = 1 ]; then date +%s > "$MARCA"; exit 0; fi
PASADO=$(( ($(date +%s) - $(cat $MARCA)) / 60 ))
if [ $PASADO -ge $MINUTOS ]; then
  logger "autoapagado_scriptorium: $PASADO min sin trabajo, apagando"
  if [ "${SECO:-0}" = 1 ]; then echo "APAGARIA ($PASADO min)"; else shutdown -h now "Scriptorium: sin trabajo"; fi
else echo "inactivo hace $PASADO min de $MINUTOS"; fi
