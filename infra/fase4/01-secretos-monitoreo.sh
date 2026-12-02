#!/usr/bin/env bash
# Secrets de observabilidad (nunca en Git). Ejecutar en el master como gaelzamora:
#   ssh -t gaelzamora@192.168.14.128 '~/equipoY-app/infra/fase4/01-secretos-monitoreo.sh'
#
#   monitoring/grafana-admin  -> usuario y contraseña de Grafana (los eliges tú)
#   monitoring/telegram-bot   -> token del bot de @BotFather (lo usa Alertmanager)
# Si un Secret ya existe no se modifica.
set -euo pipefail
NS=monitoring
kubectl get namespace "$NS" >/dev/null

if kubectl -n "$NS" get secret grafana-admin >/dev/null 2>&1; then
  echo "grafana-admin ya existe; no se modifica."
else
  read -rp  "Usuario administrador de Grafana [admin]: " GU; GU="${GU:-admin}"
  read -rsp "Contraseña para Grafana (no se mostrará, mínimo 8 caracteres): " GP; echo
  [[ ${#GP} -ge 8 ]] || { echo "Muy corta."; exit 1; }
  kubectl -n "$NS" create secret generic grafana-admin \
    --from-literal=admin-user="$GU" --from-literal=admin-password="$GP"
  unset GP
fi

if kubectl -n "$NS" get secret telegram-bot >/dev/null 2>&1; then
  echo "telegram-bot ya existe; no se modifica."
else
  read -rsp "Token del bot de Telegram (no se mostrará): " TT; echo
  [[ "$TT" =~ ^[0-9]+:[A-Za-z0-9_-]{30,}$ ]] || { echo "Eso no parece un token de BotFather (123456:ABC...)."; exit 1; }
  kubectl -n "$NS" create secret generic telegram-bot --from-literal=token="$TT"
  unset TT
fi

kubectl -n "$NS" get secrets grafana-admin telegram-bot
