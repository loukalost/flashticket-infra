#!/usr/bin/env bash
# Partie C, étape 2 : autorité locale + certificat pour ticketpdf (testé avec OpenSSL 3.0).
# À lancer en root dans la VM, après la création de l'utilisateur ticketpdf.
set -euo pipefail
install -d -m 0700 /etc/ticketpdf/ca
install -d -m 0750 -g ticketpdf /etc/ticketpdf/tls
cd /etc/ticketpdf
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -nodes -days 365 -subj "/CN=FlashTicket TD CA" \
  -keyout ca/ca.key -out ca/ca.crt
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
  -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
  -keyout tls/tls.key -out tls/tls.csr
openssl x509 -req -in tls/tls.csr -CA ca/ca.crt -CAkey ca/ca.key \
  -CAcreateserial -days 90 -copy_extensions copy -out tls/tls.crt
chgrp ticketpdf tls/tls.key tls/tls.crt; chmod 0640 tls/tls.key
rm tls/tls.csr
systemctl restart ticketpdf
echo | openssl s_client -connect localhost:8443 -CAfile ca/ca.crt 2>&1 | grep -E 'Protocol|Verify return code'
