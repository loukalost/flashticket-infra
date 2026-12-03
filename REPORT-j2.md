# TD 2 · La prise de commande asynchrone · Rapport

**Projet :** FlashTicket · Infrastructure : Cloud, Linux et serverless, jour 2
**Dépôt :** [`loukalost/flashticket-infra`](https://github.com/loukalost/flashticket-infra/tree/td2/commande-async), branche `td2/commande-async`
**Date :** 18/11/2026
**Périmètre de ce rapport :** partie A (LocalStack, ressources, `create-order`) et partie B (consommateur `process-order` et trois tests). La partie C est listée à la fin dans « Reste à faire ».

---

## 1. Objectif du TD

Il s'agit de construire un flux de commande capable d'absorber un pic de charge sans perdre de commande et sans en traiter une deux fois :

```mermaid
flowchart LR
    C[Client<br/>curl / k6] -->|POST + Idempotency-Key| U[Function URL]
    U --> CO[Lambda<br/>create-order<br/>Node.js 20]
    CO -->|SendMessage| Q[(SQS<br/>flashticket-orders)]
    CO -->|202 + correlationId| C
    Q -->|lot de 10| PO[Lambda<br/>process-order<br/>Python 3.12]
    Q -. 3 échecs .-> DLQ[(SQS<br/>flashticket-orders-dlq)]
    PO -->|réservation conditionnelle| I[(DynamoDB<br/>idempotency, TTL)]
    PO -->|PutItem| O[(DynamoDB<br/>orders)]
    PO -->|OrderConfirmed| K[[Kinesis<br/>flashticket-sales]]
```

Le principe est le suivant : `create-order` ne fait que valider puis mettre en file, et répond tout de suite **202 Accepted**. Le traitement réel, lent et sujet aux erreurs, est déporté dans `process-order`, qui consomme la file à son rythme. C'est la file qui encaisse le pic.

Tout tourne en local dans **LocalStack 3.8.1** (Docker). Le poste utilisé est Windows avec Git Bash (MINGW64).

---

## 2. Partie A

### A.1 Démarrer LocalStack et vérifier l'accès

```bash
make reset          # docker compose down -v, puis make up
source .env
aws sts get-caller-identity
```

![Démarrage de LocalStack](captures/A1-localstack.png)

**Résultat :**
- `make reset` supprime le conteneur, le volume `localstack-data` et le réseau, puis les recrée. On repart donc d'un LocalStack vide.
- La cible `up` attend que `sts get-caller-identity` réponde avant d'afficher « LocalStack prêt ». Sous Git Bash, l'accent s'affiche mal (`prÃªt`), ce qui est purement cosmétique.
- `aws sts get-caller-identity` renvoie le compte factice de LocalStack `000000000000` (ARN `arn:aws:iam::000000000000:root`). L'AWS CLI parle donc bien à LocalStack et non à un vrai compte AWS. La fonction `aws()` définie dans `.env` ajoute `--endpoint-url` à chaque appel.

### A.2 Créer les ressources : `scripts/bootstrap.sh`

Toutes les ressources sont créées par **`scripts/bootstrap.sh`** (appelé par `make bootstrap`). Le script est **relançable** : une table ou un stream déjà présent est ignoré, et `create-queue` est idempotent côté SQS.

| Ressource | Nom | Réglages |
|---|---|---|
| File de lettres mortes | `flashticket-orders-dlq` | (aucun) |
| File principale | `flashticket-orders` | `VisibilityTimeout=60`, `RedrivePolicy` vers la DLQ avec `maxReceiveCount=3` |
| Table DynamoDB | `orders` | clé `orderId` (S), `PAY_PER_REQUEST` |
| Table DynamoDB | `idempotency` | clé `idempotencyKey` (S), `PAY_PER_REQUEST`, **TTL activé sur `ttl`** |
| Stream Kinesis | `flashticket-sales` | 1 shard |

Quelques choix de mise en œuvre :
- Le script commence par `: "${AWS_ENDPOINT_URL:?...}"`, qui arrête tout si l'environnement n'est pas chargé. On évite ainsi de créer des ressources sur un vrai compte AWS par erreur.
- `AWS_PAGER=""` empêche l'AWS CLI v2 d'ouvrir un pager.
- La `RedrivePolicy` est une chaîne JSON imbriquée dans le JSON des attributs. Les guillemets sont échappés avec `${REDRIVE//\"/\\\"}`.
- `dynamodb wait table-exists` et `kinesis wait stream-exists` attendent que les ressources soient actives avant de continuer.
- Le script se termine par une vérification (`list-queues`, `list-tables`, `describe-time-to-live`, `list-streams`).

**Vérification :**

![Vérification des ressources](captures/A2-ressources.png)

| Contrôle | Attendu | Obtenu |
|---|---|---|
| `VisibilityTimeout` de la file | 60 | `"60"` ✅ |
| `RedrivePolicy` | DLQ, 3 réceptions | `deadLetterTargetArn = …:flashticket-orders-dlq`, `maxReceiveCount = "3"` ✅ |
| Facturation `orders` | PAY_PER_REQUEST | `PAY_PER_REQUEST` ✅ |
| Facturation `idempotency` | PAY_PER_REQUEST | `PAY_PER_REQUEST` ✅ |
| TTL `idempotency` | activé sur `ttl` | `ENABLED`, `AttributeName: ttl` ✅ |
| Shards `flashticket-sales` | 1 | `1` ✅ |

**Pourquoi ces réglages :**
- **Visibilité de 60 s.** Un message reçu par `process-order` devient invisible pendant 60 s. Si la fonction ne le supprime pas dans ce délai (plantage ou dépassement du temps), il réapparaît et sera retenté. La fonction a un timeout de 10 s, donc 60 s représente 6 fois la durée maximale, comme le recommande le sujet. Avec une valeur plus courte, un message pourrait réapparaître pendant qu'il est encore en cours de traitement.
- **`maxReceiveCount = 3`.** Au bout de 3 réceptions sans suppression, SQS déplace le message dans la DLQ. Un message empoisonné ne bloque donc pas la file indéfiniment et reste disponible pour analyse.
- **TTL sur `idempotency`.** Les clés expirent (24 h prévues dans `process-order`), ce qui évite que la table grossisse sans limite. C'est l'un des pièges listés dans le sujet.
- **PAY_PER_REQUEST.** Aucune capacité à prévoir : DynamoDB suit le pic sans throttling lié à une capacité provisionnée trop basse.

### A.3 Compléter la fonction `create-order`

Fichier : [`functions/create-order/src/index.ts`](https://github.com/loukalost/flashticket-infra/blob/td2/commande-async/functions/create-order/src/index.ts), en TypeScript, bundlé avec esbuild pour Node.js 20.

Les cinq `TODO` du squelette ont été traités dans cet ordre :

1. **Identifiant de corrélation.** On reprend l'en-tête `x-correlation-id` s'il est fourni, sinon on génère un `randomUUID()`. Il est renvoyé dans **toutes** les réponses, y compris les erreurs, via l'en-tête `x-correlation-id`.
2. **En-tête `Idempotency-Key` obligatoire.** Il est lu en minuscules (`idempotency-key`, car la Function URL normalise les en-têtes) puis nettoyé avec `trim()`. S'il est absent ou vide, la fonction répond **400** `missing Idempotency-Key header`.
3. **Décodage et validation du corps :**
   - le corps est décodé depuis base64 quand `event.isBase64Encoded` vaut vrai ;
   - un JSON illisible donne **400** `invalid JSON` ;
   - un JSON valide qui n'est pas un objet (`null`, `42`, `[]`) donne **400** `body must be a JSON object`. Ce garde-fou évite un plantage plus loin ;
   - les erreurs de champ sont **toutes collectées** puis renvoyées ensemble (`{ error: "validation failed", details: [...] }`), pour que le client voie tous les problèmes en une seule réponse :
     - `eventId` : chaîne non vide ;
     - `seats` : entier de 1 à 6 (`Number.isInteger` rejette `2.5` et `"2"`) ;
     - `email` : conforme à `EMAIL_RE`.
4. **Publication dans SQS.** Le message `{ orderId, correlationId, idempotencyKey, eventId, seats, email, createdAt }` est envoyé avec `SendMessageCommand`. `orderId` est un UUID et `createdAt` une date ISO 8601.
   - Si l'envoi échoue, la fonction écrit une ligne de log `level: error` et répond **500** `could not enqueue order`. Elle ne renvoie jamais 202 pour une commande qui n'est pas réellement en file : c'est la garantie « aucune perte » côté API.
5. **Journal et réponse.** Une seule ligne JSON `{ level, msg: "order accepted", correlationId, orderId }`, puis une réponse **202** `{ orderId, correlationId }`.

Bonnes pratiques appliquées :
- Le client `SQSClient` est instancié **hors du handler**, ce qui permet de le réutiliser entre invocations « chaudes » (moins de latence, connexions conservées).
- Les logs sont en **JSON sur une ligne**, exploitables avec `aws logs filter-log-events` (partie C).
- L'e-mail n'est **pas** écrit dans les logs. Seuls des identifiants techniques y figurent, ce qui limite l'exposition de données personnelles.

**Incident rencontré.** Une première version plantait avec `ReferenceError: err is not defined` (trace conservée dans `out.json`) : la variable d'erreur était utilisée dans un `catch` qui ne la déclarait pas. Le correctif est `catch (err) { … }`, avec `err instanceof Error ? err.message : String(err)`.

### A.4 Déployer et exposer la fonction

```bash
bash scripts/deploy.sh create-order
```

![Déploiement de create-order](captures/A4-deploiement.png)

Le script fourni enchaîne `npm ci`, le build esbuild (`dist/index.js`) et le zip (`create-order.zip`). Ensuite :
- si la fonction n'existe pas : `aws lambda create-function` (runtime `nodejs20.x`, handler `index.handler`, timeout 10 s, variable `QUEUE_URL`) ;
- si elle existe déjà : `update-function-code`, ce qui est le cas sur la capture (« mise à jour du code ») ;
- puis, si besoin, `aws lambda create-function-url-config --auth-type NONE`.

**Adresse obtenue :**
`http://0cidlfzpxsubi884se8r0y1z042z1adm.lambda-url.eu-west-3.localhost.localstack.cloud:4566/`

esbuild signale un paquet de **1,1 Mo** (⚠). C'est sans conséquence en local, mais améliorable. Le runtime Node.js 20 de Lambda embarque déjà le SDK AWS v3, donc on pourrait l'exclure du bundle (`--external:@aws-sdk/*`) et ajouter `--minify`. Le zip serait plus petit et le démarrage à froid un peu plus rapide.

#### Ce qu'il faudrait en production

`--auth-type NONE` n'est acceptable qu'en local : n'importe qui pourrait appeler l'API. En production, il faudrait :

| Sujet | Mesure |
|---|---|
| **Autorisation** | Function URL en `AWS_IAM` (requêtes signées SigV4), ou mieux, placer **API Gateway** devant avec un *authorizer* JWT (Cognito ou fournisseur OIDC) pour authentifier les clients de la billetterie. |
| **Limitation de débit** | Throttling d'API Gateway (débit et rafale) avec *usage plans* et clés d'API par client, plus une règle **AWS WAF** *rate-based* par IP contre les abus et bots pendant une mise en vente. |
| **Protection de l'aval** | *Reserved concurrency* sur `create-order` (plafond de coût et de charge) et *maximum concurrency* sur le mapping SQS → `process-order` pour ne pas saturer DynamoDB. |
| **Transport et CORS** | HTTPS uniquement (natif sur AWS), CORS limité au domaine du front-end. |
| **Robustesse des entrées** | Taille maximale du corps, format contraint pour l'`Idempotency-Key` (UUID par exemple), validation par schéma. |
| **Moindre privilège** | Rôle IAM de `create-order` limité à `sqs:SendMessage` sur la seule file `flashticket-orders`. LocalStack ne contrôle pas le contenu du rôle, AWS si. |
| **Données** | Chiffrement SSE de la file SQS et des tables (KMS), rétention des logs CloudWatch bornée. |

### A.5 Tester avec curl et lire la file

```bash
curl -i -X POST "$URL" -H 'content-type: application/json' \
  -d '{"eventId":"concert-1","seats":2,"email":"audrey@example.com"}'

aws sqs receive-message --queue-url "$QUEUE_URL" --max-number-of-messages 10
```

![Test curl et lecture de la file](captures/A5-test-curl-sqs.png)

**Cas 400 (rejet attendu).** La requête de la capture n'a **pas** d'en-tête `Idempotency-Key`. La fonction répond donc `HTTP/1.1 400 BAD REQUEST`, comme prévu : la règle « en-tête obligatoire » fonctionne.

**Cas 202 (acceptation).** `receive-message` montre les commandes acceptées lors des essais précédents, faits avec l'en-tête (`Idempotency-Key: test-1` puis `t1`). Chaque message contient bien le format attendu :

```json
{
  "orderId": "7b25078c-3daa-465d-8535-31e17a2a4d19",
  "correlationId": "fc64b6ef-3d03-4cd0-afc5-11b42f4c58bf",
  "idempotencyKey": "test-1",
  "eventId": "concert-1",
  "seats": 2,
  "email": "audrey@example.com",
  "createdAt": "2026-11-18T13:55:01.957Z"
}
```

| orderId (début) | Idempotency-Key | eventId | createdAt (UTC) |
|---|---|---|---|
| `7b25078c…` | `test-1` | concert-1 | 13:55:01 |
| `60d7cd23…` | `test-1` | concert-1 | 13:55:35 |
| `3eef4bd9…` | `t1` | c1 | 13:58:18 |
| `46909b17…` | `t1` | c1 | 14:01:26 |
| `de8546a2…` | `test-1` | concert-1 | … |

**Observations :**
- Chaque message a son propre `orderId` et `correlationId`. Le `correlationId` permettra de suivre la commande dans les journaux des deux fonctions (partie C).
- **Une même `Idempotency-Key` a produit plusieurs messages** (3 fois `test-1`, 2 fois `t1`). C'est le comportement attendu à ce stade : `create-order` ne dédoublonne pas, elle se contente de mettre en file. Le dédoublonnage est la responsabilité de `process-order` (partie B), qui réservera la clé par écriture conditionnelle et n'enregistrera qu'**une** commande par clé.
- Les messages restent dans la file parce qu'aucun consommateur n'est encore branché. Attention : chaque `receive-message` manuel incrémente le compteur de réceptions. Après 3 lectures sans suppression, un message part dans la DLQ (`maxReceiveCount = 3`). Il vaut mieux purger la file (`aws sqs purge-queue`) ou faire un `make reset` avant les tests de la partie B pour ne pas fausser les compteurs.

---

## 3. Partie B · le consommateur `process-order`

### B.1 Écrire et déployer `process-order`

Fonction Python 3.12 (`functions/process-order/handler.py`). Pour chaque message du lot, la logique demandée est la suivante :

1. **Réserver la clé d'idempotence** par écriture conditionnelle dans `idempotency` : `PutItem { pk, status: IN_PROGRESS, orderId, ttl: now + 86400 }` avec `ConditionExpression = attribute_not_exists(pk)`. Un `ConditionalCheckFailedException` signifie que la clé est déjà connue : c'est un doublon, et le message n'est pas retraité.
2. **Enregistrer la commande** dans `orders`.
3. **Publier `OrderConfirmed`** dans le stream Kinesis `flashticket-sales`.
4. **Marquer la clé `DONE`**, et seulement à la fin. La marquer plus tôt ferait perdre la commande en cas de plantage, ce qui est l'un des pièges listés dans le sujet.

Le handler parcourt le lot, attrape l'exception de chaque message séparément, journalise `{"level":"error","msg":"message en échec","messageId":…,"error":…}` et renvoie `{"batchItemFailures": [{"itemIdentifier": messageId}, …]}`. Seuls les messages en échec sont rejoués. Les clients DynamoDB et Kinesis sont créés hors du handler.

> Le code de `process-order` n'est pas encore poussé sur la branche `td2/commande-async`. Il faudra le committer avec ses tests, car c'est un livrable relu au point de contrôle.

```bash
bash scripts/deploy.sh process-order
```

![Déploiement de process-order](captures/B1-deploiement-process-order.png)

Au premier déploiement, le script crée la fonction (`python3.12`, handler `handler.handler`, timeout 10 s) et la relie à la file.

### B.2 Relier la file à la fonction

```bash
aws lambda create-event-source-mapping \
  --function-name process-order --event-source-arn "$QUEUE_ARN" \
  --batch-size 10 --function-response-types ReportBatchItemFailures
```

![Event source mapping](captures/B2-event-source-mapping.png)

| Contrôle | Attendu | Obtenu |
|---|---|---|
| Source | `flashticket-orders` | `arn:aws:sqs:eu-west-3:000000000000:flashticket-orders` ✅ |
| Cible | `process-order` | `…:function:process-order` ✅ |
| Taille de lot | 10 | `BatchSize: 10` ✅ |
| Échecs partiels | `ReportBatchItemFailures` | présent dans `FunctionResponseTypes` ✅ |
| État | actif | `Enabled` ✅ |

Sans `ReportBatchItemFailures`, Lambda ignorerait la liste `batchItemFailures` : un seul message en échec ferait rejouer les dix.

---

## 4. Partie B · les trois tests

Pour ces tests, le terminal Git Bash a été préparé ainsi : `export MSYS_NO_PATHCONV=1`, qui empêche MSYS de réécrire les chemins comme `/aws/lambda/...`, et une fonction `awsl` qui ajoute `--endpoint-url`.

### Test 3 · Doublon : 5 envois, 1 commande attendue ❌

```bash
for i in 1 2 3 4 5; do
  curl -s -o /dev/null -w "%{http_code}\n" -X POST "$URL" \
    -H "Content-Type: application/json" -H "Idempotency-Key: test-doublon-1" \
    -d '{"eventId":"evt-1","seats":2,"email":"doublon@test.fr"}'
done
```

![Cinq envois avec la même clé](captures/B3-doublon-envois.png)

Les **5 requêtes répondent 202**. C'est normal : `create-order` accepte et met en file, et le dédoublonnage revient au consommateur.

![Résultat du test doublon](captures/B3-doublon-resultat.png)

**Résultat obtenu :** `0` ligne dans `orders` pour `doublon@test.fr`, alors qu'on en attend `1`. Les journaux de `process-order`, filtrés sur `test-doublon-1`, montrent que **les 5 messages échouent** à chaque tentative avec la même erreur :

```text
"message en échec" … An error occurred (ValidationException) when calling the PutItem
operation: One of the required keys was not given a value
```

**Diagnostic.** C'est le problème signalé en fin de partie A. La table `idempotency` a été créée par `bootstrap.sh` avec la clé **`idempotencyKey`**, alors que `process-order` écrit un item dont la clé s'appelle **`pk`**. DynamoDB refuse tout `PutItem` qui ne fournit pas la clé de partition de la table. La réservation échoue donc systématiquement, aucune commande n'est enregistrée, et les messages finissent en DLQ après 3 tentatives (voir test 4).

Le test ne prouve donc pas encore l'idempotence. On voit tout de même que les doublons ne créent **pas** plusieurs commandes, mais c'est seulement parce qu'aucune n'est créée.

**Correction** : aligner la table sur le sujet, puis rejouer le test.

```bash
# scripts/bootstrap.sh
create_table_if_missing "idempotency" "pk"     # au lieu de "idempotencyKey"

make reset && make bootstrap && make deploy
# relancer les 5 curl, puis :
aws dynamodb scan --table-name orders --select COUNT \
  --filter-expression "email = :e" \
  --expression-attribute-values '{":e":{"S":"doublon@test.fr"}}' --query Count   # attendu : 1
aws logs filter-log-events --log-group-name /aws/lambda/process-order \
  --filter-pattern '"message en double"' --query 'length(events)'                # attendu : 4
```

### Test 4 · Message empoisonné : 3 tentatives puis DLQ ✅

Mesure faite sur une DLQ purgée au préalable (`DLQ avant : 0`) :

```bash
avant=$(aws sqs get-queue-attributes --queue-url "$DLQ_URL" \
  --attribute-names ApproximateNumberOfMessages \
  --query Attributes.ApproximateNumberOfMessages --output text)
aws sqs send-message --queue-url "$QUEUE_URL" --message-body '{pas du json'; debut=$(date +%s)
while [ "$(aws sqs get-queue-attributes … --output text)" = "$avant" ]; do sleep 5; done
echo "Arrivé en DLQ après $(( $(date +%s) - debut )) s"
```

![Mesure du temps avant DLQ](captures/B4-poison-mesure.png)

![Message lu dans la DLQ](captures/B4-poison-dlq.png)

**Résultat :** le message `{pas du json` arrive en DLQ **au bout de 185 s**. Lu dans la DLQ, il affiche `ApproximateReceiveCount = 4`, soit les 3 réceptions par `process-order` plus la lecture manuelle dans la DLQ.

Le message invalide a été reçu 3 fois puis déplacé en DLQ au bout de 185 s. La durée de visibilité (60 s) rend le message invisible pendant son traitement ; en cas d'échec, il n'est pas supprimé et réapparaît à l'expiration de ce délai. Elle fixe donc l'intervalle entre deux tentatives (3 × 60 s ≈ 180 s). Elle doit rester d'au moins 6 fois le timeout de la fonction (60 s ≥ 6 × 10 s) : sinon un message pourrait réapparaître pendant son traitement et être traité en double.

Chronologie attendue : réception 1 à t ≈ 0 s, réception 2 à t ≈ 60 s, réception 3 à t ≈ 120 s. Vers t ≈ 180 s, la 4ᵉ réception dépasserait `maxReceiveCount = 3`, donc SQS déplace le message dans la DLQ. Les 5 s d'écart restants s'expliquent par l'intervalle de sondage de la boucle (`sleep 5`).

**Remarques :**
- Un premier essai, où la commande était coupée sur plusieurs lignes, s'est terminé sur une erreur bash (`unexpected EOF while looking for matching ')'`) et a affiché « 149 s ». Cette valeur n'est pas une mesure : la boucle d'attente ne s'est pas exécutée. Seule la mesure propre de **185 s** est retenue.
- Avant la purge, la DLQ contenait déjà tous les messages des essais de la partie A (`test-1`, `t1`) et du test doublon, chacun avec `ApproximateReceiveCount = 4` (capture ci-dessous). C'est cohérent avec le diagnostic du test 3 : à cause de l'erreur de clé, **chaque** message, valide ou non, finit en DLQ.

![Anciens messages arrivés en DLQ](captures/B4-dlq-anciens-messages.png)

### Test 5 · Échec partiel : 1 message sur 2 en échec ❌

**Méthode.** On construit un lot de 10 entrées dans `lot.json` :
- 5 commandes valides `ok1…ok5` (`orderId` de `o-partiel-1` à `o-partiel-5`, `idempotencyKey` de `k-partiel-1` à `k-partiel-5`, `email` `partiel@test.fr`) ;
- 5 corps invalides `ko1…ko5` (`pas du json N`).

Pour que les 10 messages arrivent dans **le même lot**, le mapping est désactivé pendant l'envoi puis réactivé :

```bash
UUID=$(aws lambda list-event-source-mappings --function-name process-order \
  --query 'EventSourceMappings[0].UUID' --output text)
aws sqs purge-queue --queue-url "$DLQ_URL"
aws lambda update-event-source-mapping --uuid "$UUID" --no-enabled     # "Disabling"
aws sqs send-message-batch --queue-url "$QUEUE_URL" --entries file://lot.json \
  --query 'length(Successful)'                                         # 10
aws lambda update-event-source-mapping --uuid "$UUID" --enabled        # "Enabling"
```

![Test d'échec partiel](captures/B5-echec-partiel.png)

| Compteur | Attendu | Obtenu |
|---|---|---|
| Lignes `orders` avec `partiel@test.fr` | 5 | **0** |
| Logs « message en double » pour `k-partiel` | 0 | 0 |
| Messages en DLQ | 5 (les `ko`) | **10** |

**Analyse.** Les 5 messages invalides se comportent comme prévu : ils échouent puis vont en DLQ. Mais les 5 messages valides échouent aussi, pour la même cause que le test 3 (`ValidationException` sur la table `idempotency`). Le test ne permet donc pas encore de vérifier que les messages réussis ne sont pas retraités.

Après correction de la clé, on attend :
- 5 lignes dans `orders` et 5 messages en DLQ ;
- chaque `ok` traité **une seule fois**, sans aucun log « message en double », ce qui prouve que `batchItemFailures` ne fait rejouer que les `ko` ;
- chaque `ko` reçu 3 fois.

---

## 5. Bilan

| Étape | Livrable | État |
|---|---|---|
| A.1 | LocalStack démarré, identité vérifiée | ✅ |
| A.2 | `scripts/bootstrap.sh` relançable, 5 ressources conformes | ✅ (clé `idempotency` à renommer en `pk`) |
| A.3 | `create-order` : validation, `Idempotency-Key`, SQS, 202 + correlationId | ✅ |
| A.4 | Déploiement et Function URL, recommandations de production | ✅ |
| A.5 | 400 sans clé, messages bien formés dans SQS | ✅ |
| B.1 | `process-order` déployé | ✅ (code à pousser sur la branche) |
| B.2 | Mapping SQS → Lambda, lot de 10, `ReportBatchItemFailures` | ✅ |
| Test 3 | Doublon : 5 envois, 1 commande | ❌ 0 commande, `ValidationException` |
| Test 4 | Message empoisonné : 3 tentatives puis DLQ | ✅ 185 s, 3 réceptions |
| Test 5 | Échec partiel : seuls les messages en échec sont rejoués | ❌ 10/10 en DLQ, même cause |

### Correction prioritaire

Le seul défaut bloquant est le **nom de la clé de la table `idempotency`** : `idempotencyKey` dans `bootstrap.sh`, `pk` dans `process-order`. Il fait échouer toute réservation de clé, donc tout le traitement. Il faut passer la table en `pk` (ou aligner le code), relancer `make reset && make bootstrap && make deploy`, puis rejouer les tests 3 et 5. `make smoke` couvre aussi 202/400, le doublon et la DLQ.

---

## 6. Reste à faire

- Corriger la clé `idempotency`, rejouer les tests 3 et 5, puis committer `process-order` et ses tests.
- **Partie C** :
  - charge k6 (50 req/s pendant 60 s, soit 3 000 commandes) ;
  - comptage : 202 = messages traités = lignes `orders`, avec DLQ vide ;
  - mesure du démarrage à froid ;
  - traçage d'une commande par son `correlationId` ;
  - analyse du cas « plantage après l'écriture de la commande mais avant DONE ».
