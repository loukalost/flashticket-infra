#!/usr/bin/env bash
# Sauvegarde « portable » de la table orders : un export JSON complet toutes les INTERVALLE secondes.
# Usage (depuis la racine du dépôt) : bash flashticket-td4-depart/scripts/backup-orders.sh [INTERVALLE=60]
# RPO obtenu ≈ INTERVALLE (60 s << objectif de 5 min). Ctrl+C pour arrêter.
set -uo pipefail
: "${AWS_ENDPOINT_URL:?lance d abord : source .env.example}"
AWS="aws --endpoint-url $AWS_ENDPOINT_URL"
INTERVALLE="${1:-60}"; DIR="${BACKUP_DIR:-backups}"; mkdir -p "$DIR"
while true; do
  f="$DIR/orders-$(date -u +%Y%m%dT%H%M%SZ).json"
  if $AWS dynamodb scan --table-name orders --output json > "$f.tmp" 2>/dev/null; then
    mv "$f.tmp" "$f"; ln -sf "$(basename "$f")" "$DIR/latest.json"
    echo "$(date -u +%H:%M:%S) sauvegarde OK : $(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["Items"]))' "$f") commandes -> $f"
  else
    rm -f "$f.tmp"; echo "$(date -u +%H:%M:%S) ÉCHEC du scan (table absente ?) : latest.json conservé" >&2
  fi
  # garde les 30 dernières copies
  ls -1t "$DIR"/orders-*.json 2>/dev/null | tail -n +31 | xargs -r rm -f
  sleep "$INTERVALLE"
done
