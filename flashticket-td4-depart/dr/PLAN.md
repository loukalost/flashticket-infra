# Plan de reprise après sinistre : FlashTicket

> Toutes les commandes se lancent depuis la racine du dépôt (`~/flashticket-infra`), après `source .env.example`.

## 1. Objectifs
- RPO : 5 minutes (perte de données maximale acceptée)
- RTO : 30 minutes (durée d'indisponibilité maximale acceptée)

## 2. Composants et protection
| Composant | Donnée critique ? | Protection (sauvegarde, réplication, code) | Fréquence | Où est la copie |
|---|---|---|---|---|
| Table orders | **Oui** : les commandes payées des clients | 1) Export JSON complet (`scripts/backup-orders.sh`) ; 2) sauvegarde native `aws dynamodb create-backup` (si LocalStack l'accepte) ; 3) structure de la table dans Terraform (`module.messaging.aws_dynamodb_table.orders`) | Export toutes les **60 s** (RPO ≈ 1 min) ; sauvegarde native au début de la session | `backups/orders-*.json` + lien `backups/latest.json` (30 dernières copies), hors de LocalStack |
| Table idempotency | Non : données temporaires (TTL), reconstructibles | Structure dans Terraform ; pas de sauvegarde des données | À chaque `terraform apply` | Dépôt Git (`infra/modules/messaging`) |
| File et DLQ | Partiellement : messages en transit | Structure dans Terraform ; les messages en échec sont conservés 3 essais puis en DLQ et **rejoués** après restauration | Continu (mécanisme SQS) | DLQ `flashticket-orders-dlq` |
| Fonctions | Non : code versionné | Code dans Git + `terraform apply` | À chaque commit | GitHub `loukalost/flashticket-infra` |
| VM ticketpdf | Non : sans état | Recréée par le code (Vagrant / Terraform) | À la demande | Dépôt Git (`vm/`) |

## 3. Procédure de reprise (pas à pas, avec les commandes exactes)
1. **Détecter** — L'opérateur surveille, toutes les 30 s pendant le game day :
   ```bash
   aws dynamodb describe-table --table-name orders --query Table.TableStatus --output text   # erreur ResourceNotFound = panne
   aws sqs get-queue-attributes --queue-url "$(aws sqs list-queues --query 'QueueUrls[?contains(@, `dlq`)]|[0]' --output text)" --attribute-names ApproximateNumberOfMessages
   aws logs tail /aws/lambda/process-order --since 2m | grep -i -E 'error|ResourceNotFound'
   ```
   Attention : `create-order` répond toujours 202 (il écrit dans la file), la sonde et l'alerte SLO ne voient donc **pas** la panne. Le signal fiable est : table absente, erreurs `ResourceNotFoundException` dans process-order, DLQ qui grossit.
   Le scribe : `bash flashticket-td4-depart/scripts/chrono.sh detection "ResourceNotFound sur orders"`.
2. **Décider** — Critère : la table `orders` n'existe plus **ou** la DLQ contient plus de 0 message avec des erreurs DynamoDB dans les journaux. Le responsable d'incident annonce « on restaure » (pas d'enquête plus longue : chaque minute compte pour le RTO).
   Scribe : `bash flashticket-td4-depart/scripts/chrono.sh decision "restauration depuis backups/latest.json"`.
   L'opérateur **arrête la boucle de sauvegarde** (Ctrl+C) pour ne pas écraser `latest.json` par un export vide.
3. **Recréer les ressources** (inclus dans le script de l'étape 4) :
   ```bash
   cd infra/envs/dev && terraform apply -target=module.messaging.aws_dynamodb_table.orders -auto-approve && cd -
   ```
4. **Restaurer les données** :
   ```bash
   bash flashticket-td4-depart/scripts/restore-orders.sh backups/latest.json
   ```
   Le script recrée la table, réimporte la sauvegarde par lots de 25 (8 en parallèle), puis rejoue les messages de la DLQ vers la file principale (les commandes arrivées pendant la panne ne sont pas perdues). Il note `ressources` et `donnees` dans la chronologie.
   Si la sauvegarde native existe : `aws dynamodb restore-table-from-backup --target-table-name orders --backup-arn <ARN>` (après suppression de la table vide recréée).
5. **Vérifier** :
   ```bash
   make smoke
   aws dynamodb scan --table-name orders --select COUNT
   bash flashticket-td4-depart/scripts/chrono.sh verification "make smoke vert"
   bash flashticket-td4-depart/scripts/rpo.sh
   ```
   Puis relancer la boucle de sauvegarde.

## 4. Rôles
- Responsable d'incident : Audrey — décide, annonce les étapes, garde l'œil sur le chrono (30 min).
- Opérateur : Louka — lance les commandes de détection et de restauration.
- Scribe : Audrey (cumul en binôme) — tape `chrono.sh` à chaque étape et note les surprises.

## 5. Critère de fin
La reprise est terminée quand `make smoke` est au vert, que la DLQ est vide et que `scripts/rpo.sh` donne un RPO ≤ 300 s.
