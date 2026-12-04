# Revue d'architecture croisée – FlashTicket

TD réalisé par Louka et Audrey – 04/12/2026

---

## Synthèse

| Pilier                   | Question                                     | Verdict        |
| ------------------------ | -------------------------------------------- | -------------- |
| Excellence opérationnelle | Q1 Reconstruire avec le seul dépôt, runbook  | À améliorer    |
| Excellence opérationnelle | Q2 Détecter un échec, revenir en arrière     | À améliorer    |
| Sécurité                 | Q3 Qui peut supprimer des données, secrets   | À améliorer    |
| Sécurité                 | Q4 Flux ou IAM `*` non justifié              | Non conforme   |
| Fiabilité                | Q5 Dépendance lente, reprise testée          | Non conforme   |
| Fiabilité                | Q6 Message en échec, alerte DLQ              | Non conforme   |
| Performance              | Q7 Goulot à 10x la charge                    | Non conforme   |
| Performance              | Q8 Cold start, concurrence limitée           | Non conforme   |
| Coûts                    | Q9 Coût hors événement                       | OK             |
| Coûts                    | Q10 Ce qui tourne entre deux ventes          | À améliorer    |
| Durabilité               | Q11 Ressources allouées sans servir          | Non conforme   |
| Durabilité               | Q12 Rétention des journaux et données        | À améliorer    |

---

## 1. Excellence opérationnelle

### Q1 – Peut-on reconstruire l'environnement avec le seul dépôt ? Où est le runbook ?

Oui. Nous avons reconstruit tout l'environnement à partir d'un LocalStack vide en 247 secondes : Terraform recrée les 26 ressources, et le smoke test passe. Il faut quand même deux étapes à la main avant `terraform apply` : `terraform init`, et la construction du zip de `create-order`. Notre premier essai a d'ailleurs échoué à cause de l'`init` oublié. Le Makefile n'enchaîne pas ces étapes.

L'état Terraform reste sur le poste qui a lancé l'`apply` : quelqu'un d'autre ne peut pas reprendre la main. Il n'y a pas non plus de runbook à proprement parler. Le Makefile et le rapport du TD3 en tiennent lieu.

### Q2 – Comment voit-on qu'un déploiement a échoué, et comment revient-on en arrière ?

Côté Kubernetes, c'est correct. Argo CD montre l'état de chaque application (toutes étaient `Synced / Healthy`), et on revient en arrière avec un `git revert`, comme on l'a fait au TD3. Seule `orders-probe` n'a pas `selfHeal`, sans doute un reste de nos tests : une modification faite à la main sur le cluster ne serait pas corrigée.

Côté Lambda, c'est plus faible. Seule la version `$LATEST` existe, sans version publiée ni alias. Pour revenir en arrière, il faut donc réappliquer un ancien commit Terraform.

---

## 2. Sécurité

### Q3 – Quelles identités peuvent supprimer des données ? Où sont les secrets ?

Les rôles des Lambdas sont bien découpés. Chacun n'a accès qu'à sa file, ses tables ou son flux. Aucun ne peut supprimer une table. Le seul droit de suppression est `sqs:DeleteMessage` pour `process-order`, et il en a besoin pour acquitter les messages.

En revanche, l'identité qui lance Terraform peut tout détruire. Rien n'empêche un `destroy` accidentel : pas de `prevent_destroy`, et la sauvegarde DynamoDB (PITR) est désactivée.

Les seuls secrets sont les identifiants factices de LocalStack (`test/test`), écrits en dur dans le provider. L'état Terraform n'est pas versionné, ce qui est bien.

### Q4 – Quel flux entre segments, ou quelle politique IAM avec un `*`, n'est pas justifié ?

Deux points ne sont pas justifiés :
- Les deux rôles ont les droits d'écriture de logs sur `Resource = "*"`. Ils devraient être limités au log group de la fonction.
- L'URL de `create-order` est publique, sans authentification ni limitation de débit. N'importe qui peut créer des commandes.

Les règles réseau sont logiques (Internet → public en 443 → app en 8443 → données en 5432). Mais les Lambdas ne sont pas dans le VPC, donc ces règles ne filtrent aucun flux réel aujourd'hui.

---

## 3. Fiabilité

### Q5 – Que se passe-t-il quand une dépendance est lente ? Le plan de reprise est-il testé ?

Les clients AWS (SQS, DynamoDB, Kinesis) n'ont aucun timeout configuré. Si une dépendance ralentit, la fonction attend jusqu'à son timeout de 10 secondes, et l'appelant attend avec elle. Le réglage de la file est correct : sa visibilité de 60 s vaut six fois le timeout de la fonction, donc un message n'est pas redistribué pendant qu'il est traité.

Nous avons essayé de simuler une lenteur en mettant LocalStack en pause. La requête est restée sans réponse pendant 15 s, puis a répondu normalement à la reprise. Ce test a une limite : la pause coupe aussi l'URL de la fonction, qui passe par LocalStack. Il ne reproduit donc pas une lenteur de SQS seul.

Pour la reprise, nous avons testé la reconstruction de l'infrastructure (TD3 et aujourd'hui). Les données, elles, ne sont pas restaurables, puisqu'il n'y a aucune sauvegarde.

### Q6 – Que devient un message qui échoue toujours ? Qui est prévenu quand la DLQ se remplit ?

Après trois tentatives, le message part en DLQ. Au TD3, il y était arrivé en 188 secondes. Il y reste 4 jours, la valeur par défaut, puis il disparaît, et la commande avec.

Personne n'est prévenu. Rien ne surveille la DLQ. La seule règle d'alerte (`orders-slo`) suit le taux d'erreur de la sonde, et même elle n'arrive nulle part : Alertmanager n'a pour destinataire que `null`.

Nous avons relancé le test DLQ aujourd'hui, mais en même temps que le test de charge, qui a bloqué LocalStack. Le résultat n'est pas exploitable, donc nous gardons la mesure du TD3.

---

## 4. Performance

### Q7 – Quel est le premier goulot d'étranglement à 10 fois la charge ?

Le script de charge `loadtest/k6.js`, que le Makefile appelle, n'est pas dans le dépôt : nous en avons réécrit un. À 50 requêtes/s, quasiment rien n'est passé. À 500 requêtes/s, plus rien. Comme la concurrence des Lambdas n'est pas limitée, LocalStack a démarré un conteneur par requête simultanée, jusqu'à 148 conteneurs. La mémoire de la machine a saturé et l'API n'a plus répondu pendant plusieurs minutes.

Dans notre environnement, le premier goulot est donc la concurrence non limitée. Sur un vrai compte AWS, ce serait probablement Kinesis : un seul shard, et la clé de partition `eventId` envoie toutes les ventes d'un même concert sur ce shard.

### Q8 – Le cold start est-il mesuré, la concurrence du consommateur limitée ?

Non dans les deux cas. Aucune limite de concurrence n'est posée, ni sur le consommateur SQS ni sur `create-order`. Le cold start n'est suivi par aucune métrique. Dans les logs, la première invocation prend environ 88 ms, contre 12 à 28 ms pour les suivantes.

Les logs montrent aussi que les deux fonctions utilisent toute leur mémoire : 128 Mo sur 128 Mo. Il faudrait au moins doubler cette valeur.

---

## 5. Coûts

### Q9 – Quel est le coût hors événement et quel poste domine ?

Le coût est très faible. Lambda, SQS et DynamoDB sont facturés à l'usage, donc ils ne coûtent presque rien sans trafic. Il n'y a ni NAT Gateway ni instance EC2. Le poste principal est le shard Kinesis provisionné, environ 11 $ par mois, facturé même sans vente.

### Q10 – Qu'est-ce qui tourne et se paie entre deux événements de vente ?

En continu tournent le flux Kinesis et une vingtaine de pods sur le cluster : Prometheus, Grafana, Loki, Argo CD, Gitea et la sonde. La stack d'observabilité est la plus gourmande. La sonde `orders-probe` appelle aussi l'API en permanence, ce qui crée de vraies commandes et du trafic payant même quand aucune vente n'a lieu.

---

## 6. Durabilité

### Q11 – Quelles ressources restent allouées sans servir, et dans quelle région ?

Tout est en `eu-west-3` (Paris), sur les zones a et b. Toute la partie réseau est inutilisée : le VPC, ses 6 subnets et ses 3 security groups ne servent à rien, puisqu'aucune Lambda n'y est rattachée. Le flux Kinesis n'a pas non plus de consommateur : les événements de vente y sont écrits puis expirent au bout de 24 h sans avoir été lus.

### Q12 – La rétention des journaux et des données est-elle justifiée ?

C'est inégal :
- La table d'idempotence expire au bout de 24 h. C'est justifié, cela couvre la fenêtre de rejeu.
- Les logs des Lambdas n'ont aucune durée de conservation : ils s'accumulent sans limite.
- La DLQ garde ses messages 4 jours, comme la file principale. Elle devrait les garder plus longtemps (14 jours) pour laisser le temps de les traiter.
- La table `orders` n'a pas de durée de conservation, alors qu'elle stocke l'email des clients. Il faudrait au minimum documenter ce choix (RGPD).
- Prometheus garde 2 jours de métriques, sans volume persistant. C'est trop court pour suivre un SLO sur 30 jours, et tout est perdu au redémarrage du pod.

---

## Ce que nous corrigerions en priorité

1. Limiter la concurrence des Lambdas et passer leur mémoire à 256 Mo.
2. Ajouter une alerte sur la DLQ, un vrai destinataire dans Alertmanager, et passer la rétention de la DLQ à 14 jours.
3. Protéger l'URL de `create-order` et retirer le `*` des droits sur les logs.
4. Activer la sauvegarde de la table `orders` et fixer une durée de conservation des logs.
5. Écrire un runbook et une commande unique de reconstruction.
6. Utiliser ou supprimer le réseau et le flux Kinesis.
