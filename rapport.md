# Rapport TD3 – FlashTicket : Infrastructure as Code, GitOps et SLO

---

TD réalisé par Louka et Audrey

---

## Partie A – Infrastructure as Code (Terraform + LocalStack)

### A.1 Initialisation et validation

Dans `infra/envs/dev`, `terraform init` installe les trois modules (`functions`, `messaging`, `network`) et les providers `hashicorp/aws v5.100.0` et `hashicorp/archive v2.8.1`![alt text](/screens/image.png). Il génère aussi le fichier `.terraform.lock.hcl`, qui est versionné. `terraform validate` confirme que la configuration est valide.

![terraform init et validate](screens/01-terraform-init-validate.jpg)

### A.2 Premier déploiement

`terraform apply` crée **26 ressources** en **1 min 33,7 s**. Il expose quatre outputs :

| Output             | Valeur                                                    |
| ------------------ | --------------------------------------------------------- |
| `create_order_url` | URL de la Lambda `create-order` (Function URL LocalStack) |
| `queue_url`        | `…/000000000000/flashticket-orders`                       |
| `dlq_url`          | `…/000000000000/flashticket-orders-dlq`                   |
| `vpc_id`           | `vpc-f1db2edf`                                            |

![terraform apply initial](screens/02-terraform-apply-1.jpg)

### A.3 Reconstruction complète (destroy + apply + smoke)

L'environnement a été détruit puis reconstruit à partir du code. Les 26 ressources sont recréées, avec de **nouveaux identifiants** (`vpc-4a03bc4e`, nouvelle URL Lambda). C'est la preuve que l'infrastructure ne dépend d'aucun état manuel.

![terraform apply après reconstruction](screens/03-terraform-apply-reconstruction.jpg)

Le smoke test (`make smoke`) est entièrement vert après la reconstruction :

- requête valide : **202** ;
- requête sans `Idempotency-Key` : **400** ;
- idempotence : **une seule commande pour 5 envois** ;
- message empoisonné : **envoyé en DLQ après 188 s** (3 tentatives × 60 s de visibilité).

**Durée totale de la reconstruction : 413 s (≈ 6 min 53 s)**, sous la cible de 15 minutes.

![make smoke et durée de reconstruction](screens/04-smoke-reconstruction.jpg)

### A.4 Détection et correction de la dérive

Dérive provoquée : la file SQS `flashticket-orders` est supprimée à la main, hors de Terraform. Lors du `terraform plan`, Terraform rafraîchit l'état et signale :

> Note: Objects have changed outside of Terraform
> `module.messaging.aws_sqs_queue.orders` has been deleted

![terraform plan : file supprimée détectée](screens/18-plan-derive-detectee.png)

Le plan propose de rétablir la configuration. Comme l'`event_source_mapping` Lambda dépend de l'ARN de la file, il est marqué `must be replaced` (`event_source_arn ... # forces replacement`).

![terraform plan : remplacement de l'event source mapping](screens/19-plan-remplacement-event-source-mapping.png)

Le résumé est `Plan: 2 to add, 3 to change, 1 to destroy`. La file `flashticket-orders` est recréée avec sa `redrive_policy` (DLQ, `maxReceiveCount = 3`) et `visibility_timeout_seconds = 60`. La variable `QUEUE_URL` de la Lambda `create-order` et l'output `queue_url` sont aussi mis à jour.

![terraform plan : résumé](screens/20-plan-resume-2-add-3-change-1-destroy.png)

La correction est appliquée avec `terraform apply -auto-approve && terraform plan`. L'`apply` repart du même constat (file supprimée hors de Terraform) et recrée les ressources manquantes.

![terraform apply de correction](screens/21-apply-auto-approve-correction.png)

L'`apply` se termine par **« Apply complete! Resources: 2 added, 0 changed, 1 destroyed. »** : la file `flashticket-orders` est recréée (25 s) et l'`event_source_mapping` est détruit puis recréé avec un nouvel identifiant. Les outputs restent cohérents (`create_order_url`, `dlq_url`, `queue_url`, `vpc_id`).

![terraform apply : résultat de la correction](screens/22-apply-correction-resultat.png)

Un nouveau `terraform plan` rafraîchit l'état de toutes les ressources (VPC, subnets, security groups, files SQS, tables DynamoDB, rôles IAM, Lambdas, event source mapping). Il renvoie **« No changes. Your infrastructure matches the configuration. »** La dérive est donc entièrement corrigée.

![terraform plan sans changement après correction](screens/23-plan-no-changes-apres-correction.png)

Une fausse dérive propre à LocalStack a été ignorée dans le code (commit « fausse dérive LocalStack ignorée »).

---

## Partie B – GitOps (k3d + Argo CD)

### B.1 Création du cluster et DNS

`make cluster` crée le cluster k3d `flashticket` (1 server, 1 agent, load balancer) en environ 41 s. `make dns` applique ensuite `k3d/coredns-localstack.yaml` et redémarre CoreDNS, pour que les pods puissent résoudre `*.localhost.localstack.cloud`.

![création du cluster k3d et configuration CoreDNS](screens/06-cluster-k3d-coredns.jpg)

### B.2 Installation d'Argo CD

Les manifestes d'Argo CD sont appliqués (server-side apply) : RBAC, ConfigMaps, Secrets, Services, Deployments, StatefulSet `argocd-application-controller` et NetworkPolicies. Le déploiement `argocd-server` est ensuite bien déployé (`successfully rolled out`).

![installation d'Argo CD](screens/07-argocd-install.jpg)

### B.3 Construction et import de l'image

`make image` construit l'image `orders-probe:td3` (build Go multi-étapes, binaire statique `CGO_ENABLED=0`). La commande `k3d image import` l'importe ensuite dans les deux nœuds du cluster, ce qui évite de passer par un registre.

![build et import de l'image orders-probe:td3](screens/08-image-import.jpg)

> Le mot de passe admin d'Argo CD a été retiré de la capture.

### B.4 Connectivité cluster → LocalStack

Un pod `curlimages/curl` éphémère envoie un POST sans en-tête vers `create_order_url`. Il reçoit **400**, la réponse attendue sans `Idempotency-Key`. Le cluster atteint donc bien la Lambda dans LocalStack.

![test curl depuis le cluster](screens/09-test-cluster-localstack.jpg)

### B.5 Préparation du dépôt GitOps

Le dépôt `flashticket-gitops` est initialisé à partir du modèle fourni ([depot gitops](https://github.com/loukalost/flashticket-gitops)). L'URL de la Lambda est lue dans la sortie Terraform (`create_order_url`), puis injectée dans la variable `TARGET_URL` du `deployment.yaml` d'`orders-probe` avec `sed`. L'URL est celle de l'environnement reconstruit, donc la source de vérité reste Terraform. Une annotation `SkipDryRunOnMissingResource=true` est ajoutée au `servicemonitor.yaml`. Elle évite l'échec de la synchronisation tant que les CRD de Prometheus ne sont pas installés.

![préparation du dépôt GitOps](screens/10-gitops-preparation.png)

### B.6 Structure des applications Argo CD

Le dépôt suit le motif « app of apps » :

- `argocd/` contient `app-observability.yaml` et `app-orders-probe.yaml` ;
- `apps/observability/` contient `kube-prometheus-stack.yaml`, `loki.yaml` et `otel-collector.yaml` ;
- `values/` contient les fichiers de valeurs Helm.

La vérification `grep` confirme que `loki.yaml` utilise bien des sources multiples : `valueFiles: [$values/values/loki-stack.yaml]` avec `ref: values`. Les valeurs Helm sont donc versionnées dans Git, séparément des charts.

![structure du dépôt et références de values](screens/11-structure-argocd-apps.png)

### B.7 Synchronisation de l'application

La surveillance des applications montre la convergence vers l'état voulu :

- `orders-probe` passe d'`OutOfSync` / `Healthy` à **Synced / Healthy** ;
- `otel-collector` passe à **Synced / Healthy** ;
- `loki` passe de `Progressing` à **Healthy** ;
- `kube-prometheus-stack`, le plus lourd, passe de `OutOfSync` / `Missing` à `Synced` / `Degraded`, puis `Progressing`, puis **Synced / Healthy**.

Toutes les applications convergent sans intervention manuelle. La phase `Degraded` est transitoire pendant le démarrage des pods.

![progression de la synchronisation Argo CD](screens/12-sync-progression.png)

Etat final en ligne de commande : les cinq applications (`kube-prometheus-stack`, `loki`, `observability`, `orders-probe`, `otel-collector`) sont **Synced / Healthy**.

![kubectl get applications](screens/13-argocd-get-applications.png)

L'interface Argo CD (v2.12.6) confirme l'état : 5 applications Synced, 5 Healthy, 0 OutOfSync, 0 Degraded. `orders-probe` et `observability` sont synchronisées depuis le dépôt GitHub (branche `main`, chemins `apps/orders-probe` et `apps/observability`). Les trois autres sont des charts Helm : `kube-prometheus-stack` 65.1.1, `loki-stack` 2.10.2 et `opentelemetry-collector` 0.108.0.

![interface Argo CD](screens/16-argocd-ui.png)

### B.8 Dérive côté cluster et self-heal

Test : on passe le déploiement `orders-probe` de 1 à 3 réplicas avec `kubectl scale`, hors de Git. Le dépôt, lui, déclare 1 réplica.

**Avec `selfHeal` actif.** Après le `scale`, le déploiement affiche de nouveau `1/1` : Argo CD a détecté l'écart et rétabli l'état décrit dans Git.

![scale avec selfHeal actif](screens/14-scale-avec-selfheal.png)

**Sans `selfHeal`.** On désactive l'option par un patch de l'application (`selfHeal: false`), puis on refait le `scale` à 3. Au bout de 20 s, le déploiement **reste à 3/3** et l'application passe en **OutOfSync** (Healthy). Argo CD détecte donc la dérive, mais ne la corrige pas.

**Réactivation.** On remet `selfHeal: true` avec un nouveau patch. Le déploiement **revient à 1/1** : la correction est automatique.

![selfHeal désactivé puis réactivé](screens/15-selfheal-false-puis-true.png)

| Configuration     | Après `scale` à 3 | État Argo CD | Résultat                          |
| ----------------- | ----------------- | ------------ | --------------------------------- |
| `selfHeal: false` | reste à 3/3       | OutOfSync    | la dérive persiste                |
| `selfHeal: true`  | revient à 1/1     | Synced       | Git redevient la source de vérité |

### B.9 Rollback par Git

Un commit de test, `test: image inexistante`, a été poussé dans le dépôt GitOps. Le rollback se fait par Git, sans toucher au cluster :

```
git revert HEAD --no-edit && git push
```

Le commit `f11ec67` annule `a606a05`. `git log` montre l'historique : `7c62b77 gitops: sonde + observabilité`, `a606a05 test: image inexistante`, puis `f11ec67 Revert "test: image inexistante"`. Le pod `orders-probe` est en `1/1 Running`, sans redémarrage. Le rollback est donc tracé dans l'historique Git, et Argo CD rétablit l'état sain.

![git revert et état du pod](screens/17-git-revert.png)

---

## Partie C – Budget d'erreur (SLO)

### C.1 Budget d'erreur

Pour un SLO de disponibilité de **99,9 %** sur 30 jours :

\[
\text{Budget} = (1 - 0{,}999) \times 30 \times 24 \times 60 = 43{,}2 \text{ min}
\]

Une panne de 10 minutes consomme \( 10 / 43{,}2 \approx 23{,}1\,\% \) du budget mensuel.
