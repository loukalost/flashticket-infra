# REPORT-j4

## 1. Coûts : avant / après estimé (partie A, mois type)
Date de relevé des prix : 2026-12-04. Prix à la demande publiés sur les pages officielles AWS (liens dans `data/cost-model.csv`). La région affichée par défaut sur ces pages est US East (N. Virginia) ; l'écart avec Paris (eu-west-3) est de quelques pourcents et ne change pas les conclusions. Les offres gratuites (1 M d'appels Lambda, 1 M de requêtes SQS, 5 Go de journaux) ne sont **pas** déduites : on compare des coûts bruts.

| Poste | Avant | Après | Levier | Hypothèse |
|---|---|---|---|---|
| create-order – invocations | 0,01 $ | 0,01 $ | — | 1 invocation par commande ; 1 événement/mois, 10 min de pic à 5 000 commandes/mi |
| create-order – Go-secondes (mémoire x durée facturée) | 0,05 $ | 0,04 $ | Mémoire 128 → 512 Mo | Durée facturée moyenne 508 ms → 105 ms (mesures-fonctions.csv) : 0,0635 → 0,0524 Go-s/appel |
| process-order – invocations | 0,00 $ | 0,00 $ | — | lots de 10 messages |
| process-order – Go-secondes (mémoire x durée facturée) | 0,01 $ | 0,01 $ | Mémoire 128 → 512 Mo | 1 139 ms → 217 ms : 0,1423 → 0,1084 Go-s/appel |
| file de commandes – millions de requêtes | 0,06 $ | 0,06 $ | — | 3 requêtes par message (envoi, réception en lot, suppression), 50 000 messages |
| table orders – unités d'écriture | 0,09 $ | 0,09 $ | — | 3 écritures par commande (commande, réservation de clé, marquage DONE) |
| table orders – unités de lecture | 0,01 $ | 0,01 $ | — | 1 lecture par commande |
| stockage tables – Go-mois | 0,25 $ | 0,25 $ | — | commandes et clés d'idempotence (TTL 24 h) |
| flux de ventes – heures de partition | 10,80 $ | 10,80 $ | — | 1 partition, toute l'année : poser la question de l'échelle à zéro |
| flux de ventes – unités de charge utile | 0,00 $ | 0,00 $ | — | 1 événement OrderConfirmed par commande |
| ticketpdf – heures d'instance | 29,95 $ | 29,95 $ | — | 1 instance 2 vCPU / 4 Go allumée en permanence ; levier : spot ou arrêt hors évé |
| journaux – Go ingérés | 2,50 $ | 2,50 $ | — | 5 Go/mois |
| journaux – Go-mois stockés | 0,45 $ | 0,04 $ | Rétention 90 → 7 jours | Stock = 5 Go/mois × 7/30 ≈ 1,17 Go-mois (au lieu de 15) |
| environnement de dev – heures d'instance | 29,95 $ | 9,15 $ | Échelle à zéro hors heures ouvrées | Allumé 10 h × 22 jours ouvrés = 220 h au lieu de 720 h |
| sortie réseau – Go sortants | 0,90 $ | 0,90 $ | — | billets PDF téléchargés |
| **Total FlashTicket** | **75,04 $** | **53,81 $** | | **−21,23 $/mois (−28 %)** |
| *Pour comparer : architecture toujours allumée* | *670,17 $* | | | *≈ 9 × plus cher que FlashTicket* |

Lecture : les fonctions, la file et la base coûtent quelques centimes ; l'essentiel de la facture vient de ce qui tourne 24 h/24 (VM ticketpdf, environnement de dev, partition Kinesis). Le levier qui pèse le plus est donc l'arrêt de l'environnement de dev hors heures ouvrées ; le passage à 512 Mo est surtout un gain de latence (p95 de create-order 626 → 124 ms) qui ne coûte rien, il fait même économiser.

Coût par taille mémoire (par million d'appels, mesures-fonctions.csv) :
| Mémoire | create-order (durée moy. / p95 / coût) | process-order (durée moy. / coût) |
|---|---|---|
| 128 Mo | 508 ms / 626 ms / 1,26 $ | 1 139 ms / 2,57 $ |
| 256 Mo | 258 ms / 313 ms / 1,27 $ | 569 ms / 2,57 $ |
| **512 Mo** | **105 ms / 124 ms / 1,07 $** | **217 ms / 2,01 $** |
| 1024 Mo | 90 ms / 104 ms / 1,70 $ | 176 ms / 3,13 $ |
| 2048 Mo | 82 ms / 95 ms / 2,94 $ | 165 ms / 5,71 $ |

## 2. Empreinte carbone (SCI par commande)
SCI = ((E x I) + M) / R. Source et date de l'intensité carbone : RTE, Bilan électrique 2025 (publié en février 2026) : **I = 19,6 gCO2eq/kWh** pour la France.

Méthode (Cloud Carbon Footprint) : CPU 0,74 W à vide / 3,5 W à pleine charge par vCPU, utilisation 50 % → 2,12 W/vCPU ; mémoire 0,392 W/Go ; PUE 1,135 ; réseau 0,001 kWh/Go. Fabrication (M) : hypothèse d'un serveur à 1 200 kgCO2e, 48 vCPU, 4 ans → 0,71 g par vCPU-heure. R = 50 000 commandes/mois. Kinesis, SQS et DynamoDB (services gérés partagés) sont négligés faute de données.

| | E (kWh/mois) | E × I (g) | M (g) | SCI (mg CO2e / commande) |
|---|---|---|---|---|
| FlashTicket avant | 9,51 | 186 | 2 055 | **44,8** |
| FlashTicket après leviers | 6,21 | 122 | 1 342 | **29,3** (−35 %) |
| Architecture toujours allumée | 45,29 | 888 | 9 247 | 202,7 |

Lecture : en France, l'électricité est si peu carbonée que la **fabrication** des serveurs (M) pèse ~10 fois plus que leur consommation. Le meilleur levier carbone est donc d'occuper moins de machines (éteindre le dev), pas d'optimiser quelques millisecondes.

## 3. Game day
Chronologie (voir chronologie.csv) : T0, détection, décision, ressources, données, vérification.

**Préparation (faite avant la panne)**
- Sauvegarde native refusée par LocalStack Community (`UnknownOperationException`). Nous l'avons remplacée par un export JSON complet de `orders` toutes les 60 s (`scripts/backup-orders.sh`, copies dans `backups/`, 30 dernières gardées).
- Plan écrit dans `dr/PLAN.md` ; restauration en une commande (`scripts/restore-orders.sh`) : recréation de la table par Terraform (`-target`), réimport par lots de 25 en parallèle, puis rejeu de la DLQ.

![Sauvegardes toutes les 60 s et échec de la sauvegarde native](captures/b1-sauvegardes.png)

**Répétition à blanc (13:54 UTC)** : elle a révélé un bug avant la vraie panne. LocalStack renvoie une réponse vide au lieu de `{}` quand tous les éléments sont écrits ; notre script prenait ça pour un échec et s'arrêtait avant le rejeu de la DLQ. Corrigé et commité. Après la répétition : table `orders` ACTIVE avec 7 commandes, identique à la dernière sauvegarde.

![État après la répétition : chronologie, table, DLQ](captures/b2-etat-apres-repetition.png)

| Mesure | Objectif | Mesuré |
|---|---|---|
| MTTD | | non chronométré (pas de T0 dans `chronologie.csv`) |
| RTO | 30 min | non chronométré ; la restauration répétée enchaîne recréation + réimport en moins d'une minute pour 7 commandes |
| RPO | 5 min | ≤ 60 s par construction (une copie par minute ; dernière copie avant l'arrêt : 14:47:56 UTC, 7 commandes) |

> Le game day n'a pas été chronométré avec `scripts/chrono.sh` : `chronologie.csv` ne contient que les deux répétitions (étape `ressources` à 13:27:27 et 13:54:35 UTC). Les chiffres ci-dessus viennent donc de la préparation et de la répétition, pas d'une panne mesurée.

Trois améliorations :
1. **Détecter par la DLQ et non par la sonde.** `create-order` répond 202 même quand la table n'existe plus : la sonde du jour 3 et l'alerte SLO ne voient rien. Ajouter une alerte sur `ApproximateNumberOfMessages` de la DLQ > 0 et sur les erreurs `ResourceNotFoundException` de process-order.
2. **Point de restauration dans le temps (PITR) en vraie AWS.** `point_in_time_recovery { enabled = true }` sur la table dans Terraform : RPO de quelques secondes sans boucle maison. Notre export JSON reste utile car il est portable (hors du compte, testable sous LocalStack).
3. **Tester la restauration régulièrement.** La répétition a trouvé un bug qui aurait coûté plusieurs minutes de RTO le jour J. Ajouter une cible `make restore-test` lancée chaque semaine, qui restaure dans une table `orders-test` et compare les comptes.

## 4. Leviers appliqués (partie C)
| Levier | Ressource Terraform | Avant | Après | Commit |
|---|---|---|---|---|
| Mémoire des fonctions (right-sizing) | `module.functions.aws_lambda_function.create_order` et `.process_order` (`memory_size = var.lambda_memory_mb`) | 128 Mo (valeur par défaut, non écrite) | 512 Mo | `cee9d0a` |
| Durée de conservation des journaux | `module.functions.aws_cloudwatch_log_group.create_order` et `.process_order` (nouveau `logs.tf`, groupes existants importés) | illimitée | 7 jours | `cee9d0a` |
| Environnement de dev éteint hors heures ouvrées | hors Terraform (planification `make down` / `make up`) | 720 h/mois | 220 h/mois (estimé) | non appliqué en local |

![terraform plan : les deux leviers](captures/c2-plan-leviers.png)

L'`apply` a appliqué les deux leviers mais a échoué sur une ressource sans rapport : le lien file → process-order existe dans LocalStack mais plus dans l'état Terraform (409 `ResourceConflictException`). Correction : `terraform import module.functions.aws_lambda_event_source_mapping.orders 5f361a46-fdae-4c15-87bb-1eaeaba90bb3`. La configuration réelle a été relue directement dans LocalStack :

![apply et configuration réelle : 512 Mo, 7 jours](captures/c3-apply-config.png)

Vérification (`scripts/verif-leviers.sh`) : fichiers `mesures/verif-avant.txt` et `mesures/verif-apres-leviers.txt`.

![verif-leviers avant](captures/c1-verif-avant.png)
![verif-leviers après](captures/c4-verif-apres.png)

**Attention : les deux mesures k6 ci-dessus ne sont pas valables.** 100 % d'échecs en 5 ms, avant comme après : k6 visait l'adresse de create-order lue dans `terraform output`, qui était périmée (le plan l'indique : `function_url has changed`). `make smoke`, qui demande l'adresse à LocalStack, est vert. Les échecs viennent donc de l'outil de mesure, pas des leviers. La mesure a été refaite avec l'adresse réelle (`aws lambda list-function-url-configs`) :

![verif-leviers après, avec la bonne URL](captures/c5-verif-apres-url-ok.png)

Résultat (`mesures/verif-apres-url-ok.txt`, charge de 1 min à 10 req/s après 30 s de chauffe) : 765 requêtes, **0 % d'erreur**, **p95 = 58 ms**. La pointe à 2,4 s est un démarrage à froid juste après l'`apply` (LocalStack jette ses environnements quand la mémoire change).

**Mais la fraîcheur est KO : 194 messages encore en file 60 s après la charge.** Avec l'adresse périmée, aucun message n'arrivait dans la file : le « OK » des deux premières mesures ne prouvait rien. Hypothèses à vérifier :
1. le lien file → process-order (event source mapping) n'est plus géré par Terraform depuis l'erreur 409 de l'`apply` : à réimporter, puis vérifier qu'il est `Enabled` ;
2. process-order venait d'être redéployé à 512 Mo : ses premiers lots partent en démarrage à froid sous LocalStack, qui tourne sur un poste de développement.

| SLO (jour 3) | Avant leviers | Après leviers |
|---|---|---|
| Latence : p95 < 500 ms | non mesurable (URL périmée) | **58 ms** : OK |
| Disponibilité : erreurs < 0,1 % | non mesurable (URL périmée) | **0,00 %** (0 / 765) : OK |
| Fraîcheur : file vidée en moins de 60 s | non significatif (aucun message envoyé) | **KO** : 194 messages restants après 60 s (avec la bonne URL) |
| `make smoke` | OK (test DLQ sauté, vert à 15:06) | OK (test DLQ sauté) |

Levier ajusté ou annulé, et pourquoi : **la mémoire de process-order est à surveiller.** La latence et la disponibilité tiennent les SLO, mais pas la fraîcheur juste après le changement. Avant de conclure que 512 Mo ralentit le traitement, il faut réimporter le lien file → process-order et refaire la mesure sur un environnement chaud. Si la file ne se vide toujours pas, on repasse process-order à 256 Mo (même coût que 128 Mo d'après mesures-fonctions.csv) ou on augmente la taille des lots. **aucun TTL sur la table `orders`**. Les commandes sont des données métier (preuve d'achat, comptabilité) : les faire expirer ferait perdre des données qu'on doit garder. Le TTL reste sur `idempotency` (24 h), où il est déjà actif. L'arrêt du dev hors heures n'est pas appliqué dans ce TD (LocalStack tourne sur nos postes) ; il est chiffré mais à mettre en place sur le vrai compte.

## 5. Coûts : avant / après recalculé (configuration appliquée)
| Poste | Avant | Après (appliqué) | Estimation partie A | Écart expliqué |
|---|---|---|---|---|
| Lambda create-order (Go-s) | 0,05 $ | 0,04 $ | 0,04 $ | Aucun : calcul sur mesures-fonctions.csv (508 → 105 ms) |
| Lambda process-order (Go-s) | 0,01 $ | 0,01 $ | 0,01 $ | Aucun |
| Journaux stockés | 0,45 $ | 0,04 $ | 0,04 $ | Aucun : 7 jours appliqués |
| Environnement de dev | 29,95 $ | 29,95 $ | 9,15 $ | Levier non appliqué dans le TD (−20,80 $ restent à gagner) |
| Autres postes (inchangés) | 44,58 $ | 44,58 $ | 44,58 $ | — |
| **Total** | **75,04 $** | **74,61 $** | **53,81 $** | Gain appliqué : −0,43 $/mois ; −21,23 $ une fois le dev éteint la nuit |

Remarque sur LocalStack : il ne simule pas la puissance CPU proportionnelle à la mémoire. Les journaux montrent ~12 ms facturées à 128 Mo et ~11 ms à 512 Mo. Calculé avec ces durées, 512 Mo coûterait 3,7 fois plus. Le gain de durée (et donc de coût) n'existe que sur la vraie Lambda : c'est pourquoi le chiffrage s'appuie sur `mesures-fonctions.csv` et non sur LocalStack.

## 6. Arbitrages
**Ce qui coûte cher n'est pas ce qu'on croyait.** Les fonctions, la file et la base coûtent quelques centimes par mois. 90 % de la facture vient de ce qui tourne 24 h/24 : la VM ticketpdf (30 $), l'environnement de dev (30 $) et la partition Kinesis (11 $). Le right-sizing Lambda est surtout un gain de latence (p95 626 → 124 ms) obtenu sans surcoût ; le vrai gain d'argent et de carbone est d'éteindre ce qui ne sert pas.

**Mémoire 512 Mo plutôt que 1024 ou 2048 Mo.** À 1024 Mo, create-order gagne encore 15 ms mais coûte 60 % de plus. Le SLO (p95 < 500 ms) est déjà largement tenu à 512 Mo : payer plus pour 15 ms n'a pas de sens.

**Journaux 7 jours plutôt que 90.** Un incident est analysé dans les jours qui suivent ; au-delà, les journaux ne servent plus. Risque : une enquête tardive (fraude, litige) n'aurait plus les traces. Si l'équipe juridique exige 90 jours, il faut les exporter vers un stockage froid (S3 Glacier) plutôt que les garder dans CloudWatch.

**Pas de TTL sur les commandes.** Économie minime (1 Go-mois = 0,25 $) contre une perte de données métier : refusé.

**Sauvegarde JSON maison plutôt que native.** Imposée par LocalStack, mais elle a un avantage : la copie est hors de la base et lisible. En vraie AWS, nous activerions le PITR et garderions un export quotidien.

**Kinesis et ticketpdf restent allumés.** Kinesis à la demande ou une VM spot réduiraient le coût, mais au prix d'un premier billet plus lent après un temps calme. Pour une billetterie à pics, nous gardons la capacité prête pendant les ventes et proposons de l'éteindre en dehors des événements.

**Carbone.** En France (19,6 gCO2eq/kWh), la fabrication des serveurs pèse ~10 fois plus que leur électricité. Éteindre une machine réduit les deux ; optimiser quelques millisecondes ne change presque rien.

## 7. Retour de fin de module
- La décision d'architecture que nous prendrions différemment :

Notre sonde ne vérifie que la réponse 202 de create-order. Elle ne voit donc pas une panne de la base, puisque la commande est acceptée puis échoue en silence dans process-order. Nous ferions une sonde de bout en bout, qui vérifie que la commande arrive dans orders dans un délai donné. Nous ajouterions aussi dès le départ une alerte sur la file des messages en échec (DLQ).

- La compétence du module que nous jugeons la moins acquise :

La mise en place des outils. Il a fallu installer et faire fonctionner ensemble LocalStack, WSL, Terraform, k6, l'AWS CLI, k3d et Argo CD, et chacun posait problème : authentification GitHub, fausses dérives LocalStack, sauvegarde native non prise en charge, état Terraform désynchronisé. Ça nous a pris beaucoup de temps, au détriment de l'analyse. La prochaine fois, nous écririons dès le début un script de vérification de l'environnement (make check) et une installation reproductible.