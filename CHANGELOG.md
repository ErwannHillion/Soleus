# Changelog

Toutes les modifications notables de ce projet sont documentées dans ce
fichier, au format [Keep a Changelog](https://keepachangelog.com/fr/1.0.0/).

## [Unreleased]

### Changed

- Refonte visuelle : fond graphite plus clair, cartes arrondies, accent volt
  et grands chiffres en condensé gras, dock et sélecteurs en pastilles
- Nouvelle mise en page de chaque vue : jauge de forme, semaine jour par jour
  et tendance de vitesse critique en tête de l'accueil, volume hebdomadaire et
  liste de séances illustrée, répartition de l'intensité en anneau, échelle
  des allures, comparaison en barres, plan en colonnes par phase, profil des
  tours d'une séance
- Animations d'entrée : cartes en cascade, graphes tracés de gauche à droite,
  barres et anneaux qui se remplissent ; désactivées si le système demande
  moins de mouvement

### Added

- Météo de chaque séance, lue chez Open-Meteo à mi-séance (`mix soleus.weather`,
  puis automatiquement après chaque synchronisation) : température, point de
  rosée, humidité, vent. La page d'une séance donne le coût de la chaleur
  sur l'allure (règle de Hadley, température + point de rosée) et l'allure
  équivalente par temps frais ; la lecture d'une course donne l'écart au
  prédit une fois la chaleur déduite. Seules une date et une position
  arrondie au kilomètre sortent de la machine
- Chaussures : import des paires suivies dans Garmin Connect
  (`mix soleus.gear <DI_CONNECT>`), kilométrage de chaque paire face à sa
  durée de vie annoncée sur la page Séances, alerte à 80 %. Une séance sans
  lien Garmin est attribuée par date à la seule paire en service ce jour-là,
  et le panneau le dit. La paire d'une séance se choisit sur sa page ; un
  choix manuel n'est jamais écrasé par un import
- Bilan annuel : la page Bilan passe à l'année, comparée à la précédente,
  avec la distance mois par mois, le mois le plus fort, le plus creux et le
  nombre de mois réguliers, en plus des records, du moteur et de la santé
- Seuil cardiaque suivi dans le temps sur la page Forme : recalculé chaque
  mois sur les six mois précédents, à partir des efforts de 15 à 45 minutes
  tenus près de la vitesse critique du moment, avec la dispersion des
  fréquences à cette allure. Les zones dérivées suivent ce seuil récent ;
  l'estimation sur tout l'historique reste affichée pour comparaison
- Résistance à la fatigue sur la page Courbe : meilleurs efforts de 5, 10
  et 20 minutes commencés après la première heure, rapportés aux meilleurs
  efforts frais de la fenêtre. Chaque palier dit si l'effort retenu était
  soutenu ou couru en endurance — dans ce cas la mesure n'est qu'un plancher
- Séance du jour en tête de l'accueil : la séance du plan suivi prévue
  aujourd'hui (ou restée due depuis un jour passé), ajustée à la
  disponibilité du matin — telle que prévue, raccourcie ou remplacée par un
  footing — avec la raison en clair. Une charge aiguë en zone à risque
  abaisse la disponibilité d'un cran. Les allures sont recalculées sur la
  vitesse critique du jour. Sans plan suivi, une indication tirée de la
  disponibilité seule
- Export du plan suivi au format calendrier (.ics) : une séance par jour,
  sa description et ses allures, plus le jour de course. Les identifiants
  sont stables, un nouvel export met l'agenda à jour sans doublon
- Risque de blessure sur la page Forme : rapport charge aiguë / chronique
  calculé par le moteur (moyennes exponentielles, fenêtre 0,8 – 1,3 de
  Gabbett), part des jours au-delà de 1,5 sur la période, monotonie et
  contrainte de Foster. Le signal « charge aiguë élevée » lit désormais ce
  rapport et non celui de Garmin, souvent absent et sur une autre échelle
- Courses : une séance se marque comme course depuis sa page, ou dans Garmin
  Connect avant l'import. Sa lecture donne le temps, la prédiction du modèle
  de la veille, le meilleur temps antérieur sur la distance, le split, le
  départ et la dérive cardiaque, avec un verdict sur la gestion de l'allure
  (régulière, negative split, départ trop rapide…). Liste des courses sur la
  page prédictions, avec la même convention d'écart que la calibration
- Page Séries : les séances de séries qui reviennent (8 × 45 s, 6 × 400 m…),
  reconnues seules à partir des tours de la montre, alignées pour suivre
  l'allure moyenne, la meilleure, la tenue des dernières séries face aux
  premières et la régularité. La page d'une séance situe la séance parmi ses
  semblables et y renvoie
- Forme le jour de course : le modèle de forme déroulé sur les charges du
  plan, jusqu'au jour J, avec le verdict (fatigué, juste, frais, trop frais)
  et l'allègement à appliquer aux sept derniers jours pour arriver frais.
  Sur le plan suivi en graphe, sur le plan en préparation en une ligne. La
  fraîcheur se juge en part de la charge chronique, pas en points absolus
- Type de chaque séance déduit des mesures et non du nom — footing, sortie
  longue, seuil/tempo, fractionné, récupération — jugé contre la vitesse
  critique du moment ; répartition par type sur la page séances
- Efficacité aérobie sur la page forme : distance parcourue par battement sur
  les sorties en endurance, allure à fréquence de référence en début et en fin
  de période, dérive cardiaque médiane
- Back-test du score de disponibilité sur la page corps : le score de chaque
  matin, recalculé, confronté à l'efficacité de la sortie qui a suivi —
  corrélation et écart moyen par palier
- Page Bilan : la semaine ou le mois civil, chaque total face à la période
  précédente, types de séance, records battus, évolution de la vitesse
  critique, efficacité aérobie et santé ; la période vit dans l'URL
- Page Segments : les kilomètres courus le plus souvent dans le même sens,
  détectés seuls sur les traces GPS, avec le meilleur temps, le dernier
  passage et l'historique des passages
- Plan suivi : un plan peut être adopté depuis la page Plan, figé à ce jour,
  puis confronté semaine par semaine aux séances courues — séances faites et
  respectées, charge réalisée, footings courus trop vite
- Page Carte : tous les parcours GPS superposés en tracés semi-transparents,
  les sorties habituelles ressortant par recouvrement, sans couche de chaleur
  ni dépendance supplémentaire
- Page Foulée : tendance des dynamiques de course (cadence, longueur de foulée,
  temps de contact au sol, oscillation et ratio verticaux) sur la période, pour
  repérer une dérive que l'allure ne montre pas encore
- Calibration du moteur sur la page prédictions : back-test confrontant, pour
  chaque record battu, la prédiction du modèle de la veille au temps réellement
  couru, avec l'écart médian et le détail par distance
- Disponibilité du jour sur l'accueil : score composite recoupant variabilité
  cardiaque, fréquence au repos, sommeil et forme (TSB), chaque composante
  située sur les lignes de base personnelles et détaillée à côté du score
- Licence CC BY-NC-SA 4.0 : code ouvert, usage commercial interdit, versions
  derivees sous la meme licence
- Ingestion idempotente des fichiers FIT Garmin, via le NIF Rust `fit_file`
- Métriques par séance : charge d'entraînement, TRIMP, facteur d'intensité,
  découplage aérobie
- Courbe vitesse-durée : meilleur effort par palier de durée et par distance de
  course, sur grille rééchantillonnée à 1 Hz
- Modèle de vitesse critique à deux paramètres, exposant d'endurance
  personnalisé, VDOT et allures d'entraînement dérivées
- Charge et forme : modèle de Banister matérialisé, taux de montée en charge
- Prédictions de temps de course et projection de la date à laquelle un
  objectif rond devient atteignable
- Tableau de bord LiveView, graphes en SVG généré côté serveur
- Générateur d'historique de démonstration, qui sert aussi de test du moteur
- Tâche `mix soleus.rebuild`
- Dix checks Credo maison branchés par `.credo.exs`

- Import de masse `mix soleus.import` d'un export RGPD Garmin, et
  `mix soleus.enrich` pour poser les noms de séance depuis le résumé JSON

- Client de l'API personnelle Garmin : échange de clé contre jeton avec
  renouvellement avant échéance, recherche d'activités, téléchargement du
  fichier d'origine, synchronisation Oban quotidienne et `mix soleus.garmin`

- Import des données de santé quotidiennes (`mix soleus.wellness`) : sommeil,
  HRV, FC au repos, respiration, stress, réserve d'énergie, pas, VO2max,
  charge Garmin — 512 jours, avec les lignes de base personnelles
- Page `Corps` : schéma corporel dont chaque région porte l'état d'un système,
  cartes par mesure, comparaison à la période précédente
- Sélection de période (30 j à tout) et **sélection d'une zone au curseur** sur
  le graphique de charge
- Filtre par sport sur la liste des séances

- Page d'accueil : vue d'ensemble reprenant forme, charge, état du jour,
  modèle, prédictions et dernières séances
- Vue détail d'une séance : tracé GPS, allure, fréquence cardiaque, altitude et
  portions kilométriques
- **Lecture au survol** sur tous les graphiques : date et valeurs de chaque
  série, résolues côté client
- Phases de sommeil en graphe empilé
- Comparaison de deux périodes arbitraires côte à côte
- Confrontation de la charge chronique de Soleus à celle de Garmin, avec leur
  corrélation

- Fond de carte OpenStreetMap sur le tracé GPS d'une séance, via Leaflet servi
  localement

- Bouton « Garmin » dans l'interface pour récupérer les séances à la demande,
  avec l'avancement en direct, et rattrapage automatique au démarrage de
  l'application

- Page `Plan` : plan d'entraînement vers une course datée, à partir d'une
  distance, d'un dénivelé et d'un temps cible facultatif. Verdict de
  faisabilité, objectif déduit de la forme quand aucun n'est saisi, et séances
  datées avec leur structure et leurs allures

- Panneau « À regarder » : signaux dérivés des mesures — polarisation de
  l'intensité, montée en charge, rapport aigu/chronique, variabilité
  cardiaque sous la normale, sommeil en baisse, monotonie de Foster
- Répartition du temps par zone de fréquence cardiaque, importée depuis
  l'export Garmin (131 séances) et confrontée au modèle polarisé
- Calendrier de charge : une colonne par semaine, qui révèle les rythmes
  qu'une courbe temporelle masque

- Zones de fréquence cardiaque dérivées des efforts maximaux de l'athlète
  (FC max observée, FC au seuil), comparées à celles de la montre
- Répartition de l'intensité **par allure**, qui ignore l'inertie cardiaque
- Mesure de l'inertie cardiaque : délai avant que la FC rejoigne le régime
  de la séance

- La synchronisation Garmin récupère aussi les données de santé : sommeil,
  HRV, stress, réserve d'énergie, pas, sur une fenêtre de 30 jours
- Les séances synchronisées par l'API reçoivent leur nom et leurs zones de
  fréquence depuis le résumé renvoyé par la recherche
- `mix soleus.garmin sante` et `mix soleus.garmin probe`

- Le tracé et les graphiques d'une séance sont liés : survoler un graphique
  déplace un curseur sur la carte
- Les tours enregistrés par la montre, avec leur intensité (échauffement,
  série, récupération) et le résumé des séries façon « 6 × 400 m à 4:07/km »
- Détails de séance : puissance, cadence, longueur de foulée, temps de contact
  au sol, oscillation verticale, effet d'entraînement
- `mix soleus.laps` relit les tours des séances déjà importées sans tout
  réimporter

- Dynamiques de course **seconde par seconde** : longueur de foulée, temps de
  contact au sol, oscillation verticale, ratio vertical, puissance — tracées
  comme l'allure et la fréquence
- Allure corrigée de la pente, minutes d'intensité, pas, FC minimale, charge
  Garmin, VO2max de la séance, variation de réserve d'énergie, perte hydrique,
  amplitude d'altitude, zones de puissance

### Fixed

- Les compteurs s'accordent : « 1 sortie tracée » et non « 1 sorties », plus
  de « séance(s) » ni de « footing(s) »
- Les tests lisaient la clé Garmin exportée dans le shell : avec une clé
  posée, trois tests échouaient et le démarrage en test programmait de vraies
  synchronisations
- La page Forme plantait sur une base vide : la part de temps facile par
  allure vaut `nil` sans modele ajuste, et `round/1` la refusait
- Faisabilite d'un objectif et projections calees sur la tendance des douze
  dernieres semaines, amortie, au lieu d'une droite sur un an : un volume
  irregulier aplatissait la tendance annuelle et renvoyait au rythme generique
  (62 semaines annoncees pour un 10 km sous 50 minutes, 11 avec la tendance
  recente)
- Le sélecteur de période met de nouveau en évidence la période affichée
- FC moyenne des efforts records sur les fichiers à enregistrement intelligent :
  les secondes sans mesure étaient comptées comme des zéros, divisant la moyenne
  par le pas d'échantillonnage
- Prédictions longues extrapolées par Riegel plutôt que par la loi de puissance
  ajustée, qui mesurait la lenteur des sorties longues
- Projection et tableau des prédictions utilisent la même cascade de modèles et
  ne peuvent plus se contredire
- Clés de série déclarées dans `Training.Stream`, pour que le décodage `:safe`
  ne dépende plus de l'ordre de chargement des modules
- Un sport FIT non reconnu retombe sur `unknown` au lieu de faire échouer
  l'import sur la validation du changeset
- Les fichiers d'accumulation multi-jours de Garmin (marqués `generic`, jusqu'à
  893 km sur 5 jours) sont écartés : ils portent un message `session` valide
  mais produisaient une charge de plusieurs milliers de points qui écrasait la
  courbe de forme
- `sample_count` d'un ajustement compte les points du modèle, pas la longueur
  de la courbe
- `startTimeGmt` de l'export Garmin est un flottant, ce qui faisait échouer
  silencieusement tous les appariements de noms
- `calendarDate` est un entier en millisecondes dans trois familles de
  l'export Garmin et une chaîne ISO dans les autres : les charges aiguës,
  scores d'endurance et scores en côte n'étaient silencieusement jamais
  importés
- L'état de santé se reconstitue sur une fenêtre de quatorze jours plutôt que
  sur la seule dernière ligne : toutes les mesures n'arrivent pas le même jour,
  et la charge d'entraînement du jour affichait un tiret
- Le schéma corporel était une silhouette en capsules qui ne ressemblait pas à
  un corps ; refait en tracé anatomique, chaque partie posée sur un fond opaque
  pour que les recouvrements ne laissent plus voir ce qui passe dessous
- Les distances de la comparaison s'affichaient en mètres
- L'échelle des barres de portions va de la plus lente à la plus rapide : sur
  une sortie régulière, rapportées à zéro, elles étaient toutes identiques
- Une date de course passée faisait planter la page Plan : `max(-1.0, 0)` rend
  l'entier `0`, que `Float.floor/2` refuse
- La tendance de vitesse critique est désormais calculée à un seul endroit :
  la projection d'objectif et le plan en donnaient deux valeurs différentes
- Le bouton Garmin annonçait « il y a 4 minutes » alors qu'aucune clé n'est
  configurée : l'état se lisait dans l'historique d'Oban, qui enregistrait
  comme terminés des jobs arrêtés faute de clé
- `{:discard, reason}` remplacé par `{:cancel, reason}`, déprécié depuis
  Oban 2.14
- Le signal de polarisation était faux. Il comparait « sous la zone 3 de
  Garmin » (70 % de la FC max) à la frontière du modèle polarisé (premier
  seuil ventilatoire), qui se situe bien plus haut. Sur le même historique il
  annonçait 34 % de temps facile là où la mesure par allure en donne 72 %
- L'estimation de la FC au seuil retenait tous les efforts à l'allure de
  vitesse critique, dont ceux de début de sortie où la FC n'a pas fini de
  monter : elle donnait 166 au lieu de 187. Elle n'utilise plus que les
  efforts maximaux
- La légende de la zone 0 affichait le dernier plancher au lieu d'aucun
- L'allure corrigée de la pente de Garmin est inexploitable quand aucune
  altitude n'est enregistrée : elle annonçait des corrections de 30 % sur du
  plat. Elle n'est retenue que si un dénivelé existe
- Le résumé d'activité n'emploie pas la même échelle de vitesse que le fichier
  FIT (0,283 contre 2,83 m/s) : la correction passe désormais par un rapport
  sans unité plutôt que par un facteur codé en dur
