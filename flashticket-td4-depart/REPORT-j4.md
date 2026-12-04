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
| Mesure | Objectif | Mesuré |
|---|---|---|
| MTTD | | |
| RTO | 30 min | |
| RPO | 5 min | |

Trois améliorations :
1.
2.
3.

## 4. Leviers appliqués (partie C)
| Levier | Ressource Terraform | Avant | Après | Commit |
|---|---|---|---|---|
| | | | | |
| | | | | |

Vérification (`scripts/verif-leviers.sh`) : fichiers `mesures/verif-avant.txt` et `mesures/verif-apres-leviers.txt`.
| SLO (jour 3) | Avant leviers | Après leviers |
|---|---|---|
| Latence : p95 < 500 ms | | |
| Disponibilité : erreurs < 0,1 % | | |
| Fraîcheur : file vidée en moins de 60 s | | |
| `make smoke` | | |

Levier ajusté ou annulé, et pourquoi : ...

## 5. Coûts : avant / après recalculé (configuration appliquée)
| Poste | Avant | Après (appliqué) | Estimation partie A | Écart expliqué |
|---|---|---|---|---|

## 6. Arbitrages (une page, ou soutenance courte de 5 min si le formateur la retient)

## 7. Retour de fin de module
- La décision d'architecture que nous prendrions différemment :
- La compétence du module que nous jugeons la moins acquise :
