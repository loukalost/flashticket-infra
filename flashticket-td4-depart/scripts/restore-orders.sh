#!/usr/bin/env bash
# Restaure la table orders : 1) recrée la table avec Terraform, 2) réimporte la dernière sauvegarde JSON,
# 3) rejoue les messages tombés en DLQ pendant la panne.
# Usage (depuis la racine du dépôt) : bash flashticket-td4-depart/scripts/restore-orders.sh [fichier.json]
set -euo pipefail
: "${AWS_ENDPOINT_URL:?lance d abord : source .env.example}"
AWS="aws --endpoint-url $AWS_ENDPOINT_URL"
ROOT="$(pwd)"; SRC="${1:-backups/latest.json}"; SRC="$(readlink -f "$SRC")"
CHRONO="flashticket-td4-depart/scripts/chrono.sh"
[ -s "$SRC" ] || { echo "Sauvegarde introuvable : $SRC" >&2; exit 2; }

echo "== 1/3 Recréation de la table orders (Terraform)"
(cd infra/envs/dev && terraform apply -target=module.messaging.aws_dynamodb_table.orders -auto-approve -input=false)
$AWS dynamodb wait table-exists --table-name orders
bash flashticket-td4-depart/scripts/chrono.sh ressources "table orders recréée par terraform" || true

echo "== 2/3 Réimport de $SRC"
TMP="$(mktemp -d)"
python3 - "$SRC" "$TMP" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))["Items"]
for n in range(0, len(items), 25):
    lot = [{"PutRequest": {"Item": it}} for it in items[n:n+25]]
    json.dump({"orders": lot}, open(f"{sys.argv[2]}/lot-{n//25:05d}.json", "w"))
print(f"{len(items)} commandes en {(len(items)+24)//25} lots")
PY
export AWS
ls "$TMP"/lot-*.json | xargs -P 8 -I{} bash -c '
  req="$(cat {})"
  for essai in 1 2 3 4 5; do
    rest=$($AWS dynamodb batch-write-item --request-items "$req" --query UnprocessedItems --output json)
    [ "$rest" = "{}" ] && exit 0
    req="$rest"; sleep $essai
  done
  echo "lot {} incomplet" >&2; exit 1'
echo "Commandes dans la table : $($AWS dynamodb scan --table-name orders --select COUNT --query Count --output text)"
bash flashticket-td4-depart/scripts/chrono.sh donnees "sauvegarde $(basename "$SRC") réimportée" || true

echo "== 3/3 Rejeu de la DLQ vers la file principale"
URLS=$($AWS sqs list-queues --query 'QueueUrls[]' --output text | tr '\t' '\n')
DLQ=$(echo "$URLS" | grep -- '-orders-dlq$' | head -1 || true)
Q=$(echo "$URLS" | grep -- '-orders$' | head -1 || true)
if [ -n "$DLQ" ] && [ -n "$Q" ]; then
  n=0
  while :; do
    msgs=$($AWS sqs receive-message --queue-url "$DLQ" --max-number-of-messages 10 --wait-time-seconds 1 --output json)
    [ -z "$msgs" ] && break
    echo "$msgs" | python3 -c 'import json,sys;[print(m["ReceiptHandle"]+"\t"+m["Body"]) for m in json.load(sys.stdin).get("Messages",[])]' > "$TMP/batch.tsv"
    [ -s "$TMP/batch.tsv" ] || break
    while IFS=$'\t' read -r rh body; do
      $AWS sqs send-message --queue-url "$Q" --message-body "$body" >/dev/null
      $AWS sqs delete-message --queue-url "$DLQ" --receipt-handle "$rh"; n=$((n+1))
    done < "$TMP/batch.tsv"
  done
  echo "$n message(s) rejoué(s) depuis la DLQ"
else
  echo "Noms de files à adapter : aws sqs list-queues" >&2
fi
rm -rf "$TMP"
echo "Terminé. Lance maintenant : make smoke   puis   bash flashticket-td4-depart/scripts/chrono.sh verification \"smoke vert\" && bash flashticket-td4-depart/scripts/rpo.sh"
