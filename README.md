# Soleus

Tableau de bord d'entrainement en course a pied : suivi des seances, modeles
physiologiques, et projection de progression. Les donnees viennent d'une
montre Garmin.

![Accueil de Soleus](docs/screenshots/accueil.png)

## Apercu

| | |
| --- | --- |
| ![Forme](docs/screenshots/forme.png) **Forme** — charge et forme, calendrier, intensite | ![Seances](docs/screenshots/seances.png) **Seances** — volume hebdomadaire et liste |
| ![Seance](docs/screenshots/seance.png) **Seance** — trace, series, tours | ![Courbe](docs/screenshots/courbe.png) **Courbe** — vitesse-duree et records |
| ![Corps](docs/screenshots/corps.png) **Corps** — sante et lignes de base | ![Comparer](docs/screenshots/compare.png) **Comparer** — deux periodes cote a cote |
| ![Predictions](docs/screenshots/predictions.png) **Predictions** — modele, temps de course, courses et calibration | ![Plan](docs/screenshots/plan.png) **Plan** — trame vers une course datee, forme prevue le jour J |
| ![Foulee](docs/screenshots/foulee.png) **Foulee** — tendance des dynamiques de course | ![Carte](docs/screenshots/carte.png) **Carte** — tous les parcours superposes |
| ![Segments](docs/screenshots/segments.png) **Segments** — les kilometres habituels et leurs temps | ![Series](docs/screenshots/series.png) **Series** — les seances de series qui reviennent |
| ![Bilan](docs/screenshots/bilan.png) **Bilan** — la semaine ou le mois face a la periode precedente | |

## Ce que fait Soleus

- **Ingestion** des fichiers `.fit` Garmin, idempotente (l'empreinte du
  fichier est la cle : reimporter un export ne cree pas de doublon).
- **Metriques par seance** : charge d'entrainement, TRIMP, facteur
  d'intensite, decouplage aerobie.
- **Courbe vitesse-duree** : meilleur effort sur chaque palier de duree et sur
  chaque distance de course.
- **Modeles** : vitesse critique et reserve anaerobie, exposant d'endurance,
  VDOT, allures d'entrainement derivees.
- **Charge et forme** : modele de Banister (charge chronique, charge aigue,
  forme du jour), taux de montee en charge.
- **Projection** : date a laquelle un objectif devient atteignable, par
  extrapolation de la vitesse critique.
- **Type de chaque seance** — footing, sortie longue, seuil, fractionne,
  recuperation — deduit des tours et de l'allure rapportee a la vitesse
  critique du moment, pas du nom.
- **Efficacite aerobie** : distance parcourue par battement sur les sorties
  en endurance, et sa tendance.
- **Disponibilite du jour**, score recoupant HRV, FC au repos, sommeil et
  forme, et son **back-test** contre les sorties qui ont suivi.
- **Calibration** : chaque record battu confronte a la prediction du modele
  de la veille.
- **Courses** : marquees a la main ou par Garmin, lues contre la prediction
  de la veille, avec la gestion de l'allure (split, depart, derive cardiaque).
- **Segments** detectes seuls sur les traces GPS, et **series repetees**
  reconnues sur les tours de la montre, pour suivre la meme seance dans le
  temps.
- **Plan suivi** : un plan adopte est confronte semaine par semaine aux
  seances courues, et la forme du jour de course est prevue en deroulant le
  modele de Banister sur les charges restantes.
- **Seance du jour** : la seance du plan suivi ajustee a la disponibilite du
  matin et au risque de blessure, et le plan exportable en calendrier `.ics`.
- **Risque de blessure** : rapport charge aigue / chronique du moteur,
  monotonie et contrainte de Foster, suivis dans le temps.
- **Seuil cardiaque** recalcule chaque mois sur les efforts tenus pres de la
  vitesse critique ; les zones derivees le suivent.
- **Resistance a la fatigue** : les meilleurs efforts commences apres une
  heure, rapportes aux meilleurs efforts frais.
- **Meteo** de chaque seance (Open-Meteo) et cout de la chaleur sur l'allure.
- **Chaussures** : kilometrage de chaque paire face a sa duree de vie.

## Mise en route

```sh
docker compose up -d db     # Postgres 17 sur le port 5436
mix deps.get
mix ecto.setup
mix phx.server              # http://localhost:4006
```

Les ports sont volontairement non standards (`5436` pour Postgres, `4006` pour
le serveur) : plusieurs projets coexistent sur la machine de developpement.

### Historique de demonstration

Pour avoir un tableau de bord vivant sans attendre un export Garmin :

```sh
mix run priv/repo/seeds_demo.exs
mix soleus.rebuild
```

Le generateur construit six mois de seances a partir d'une vitesse critique
qui progresse lentement. C'est aussi un test du moteur : si la vitesse
critique ajustee a la fin ne retrouve pas celle injectee au depart, le moteur
a tort.

## Recuperer ses donnees Garmin

Trois chemins, complementaires :

| Source | Contenu | Limites |
| --- | --- | --- |
| **Export RGPD** Garmin Connect | tout l'historique en `.fit` | manuel, a faire une fois |
| **Personal API** Garmin | activites, `.fit`, sommeil, HRV, Body Battery | cle expirable, token 24 h sans rafraichissement, backfill ~30 jours, pas de webhook |
| **API Strava** | flux 1 Hz, webhook, historique complet | donnees retravaillees, ni HRV ni Body Battery ni Running Dynamics |

La combinaison retenue est l'export RGPD pour amorcer l'historique, puis la
Personal API pour l'incremental quotidien.

### Charger son historique dans le tableau de bord

C'est l'etape a faire une fois, a l'installation. Sans elle le tableau de bord
est vide (ou montre l'historique de demonstration).

**1. Demander l'export a Garmin.** Sur Garmin Connect : *Compte* → *Gestion
des donnees* → *Exporter vos donnees*
(<https://www.garmin.com/account/datamanagement/exportdata/>). Garmin prepare
l'archive puis envoie un lien de telechargement par email ; compter de
quelques heures a quelques jours.

**2. Decompresser l'archive**, par exemple dans `~/Documents/data_garmin`. La
seule partie utile est le dossier `DI_CONNECT` :

```text
data_garmin/DI_CONNECT/
├── DI-Connect-Uploaded-Files/UploadedFiles_*.zip   les fichiers .fit des seances
├── DI-Connect-Fitness/*_summarizedActivities.json  noms, zones et details des seances
└── DI-Connect-Wellness/                           sommeil, HRV, stress, lignes de base
```

**3. Lancer les imports, dans cet ordre** (base demarree, application
arretee : chaque tache demarre l'application et prend le port 4006) :

```sh
EXPORT=~/Documents/data_garmin/DI_CONNECT

# les fichiers .fit des seances, decompresses ou l'import les attend
unzip -o -d priv/import/fit "$EXPORT"/DI-Connect-Uploaded-Files/UploadedFiles_*.zip

mix soleus.import                                                      # seances
mix soleus.enrich "$EXPORT"/DI-Connect-Fitness/*_summarizedActivities.json   # noms, zones, details
mix soleus.wellness "$EXPORT"                                          # sante quotidienne
mix soleus.gear "$EXPORT"                                              # chaussures
mix soleus.rebuild                                                     # metriques, charge, modeles
mix soleus.weather                                                     # meteo, via Open-Meteo
```

| Tache | Ce qu'elle fait |
| --- | --- |
| `soleus.import` | lit chaque `.fit` de `priv/import/fit` (sous-dossiers compris) et cree les seances, leurs series, tours et efforts records |
| `soleus.enrich` | complete les seances avec le resume de Garmin : nom, zones de frequence, champs absents du `.fit` |
| `soleus.wellness` | importe le sommeil, la HRV, la frequence au repos, le stress, la reserve d'energie et les lignes de base personnelles |
| `soleus.gear` | importe les paires suivies dans Connect et les seances qui leur sont liees |
| `soleus.rebuild` | recalcule tout ce qui se deduit des seances : charge, forme, vitesse critique, predictions |
| `soleus.weather` | lit chez Open-Meteo la temperature, le point de rosee et le vent a mi-seance (facultatif) |

`soleus.rebuild` n'est pas facultatif : les imports ne calculent aucune
metrique, et sans lui les pages Forme, Courbe et Predictions restent vides.

**4. Verifier**, puis lancer le serveur :

```sh
mix run -e 'IO.inspect(Soleus.Repo.aggregate(Soleus.Training.Activity, :count), label: "seances")'
mix phx.server   # http://localhost:4006
```

Tout est **reexecutable sans risque** : l'empreinte de chaque fichier sert de
cle, et la sante s'ecrit par date. Pour ajouter un export plus recent,
recommencer les etapes 2 et 3 ; seules les nouveautes sont ajoutees.

Un export contient surtout des fichiers qui ne sont pas des seances : sur
8 675 fichiers, 134 sont des activites, le reste etant du suivi quotidien et
de la HRV nocturne. L'import les ecarte tout seul. Le dossier `priv/import/`
est ignore par git : les donnees ne quittent pas la machine.

Une seule exception, et elle est facultative : `soleus.weather` envoie a
[Open-Meteo](https://open-meteo.com) (gratuit, sans cle) la date et la
position de depart de chaque seance, **arrondie au centieme de degre**,
environ un kilometre. Assez pour la meteo, pas assez pour retrouver une
adresse. Apres chaque synchronisation Garmin qui importe une seance, la meme
lecture se fait d'elle-meme.

`mix soleus.laps` ne sert qu'a une base importee avec une ancienne version de
Soleus : il relit les tours et les dynamiques de course sans tout reimporter.

Ensuite, pour ne plus avoir a refaire d'export, brancher la Personal API
ci-dessous : elle prend le relais pour les nouvelles seances.

### Brancher la Personal API

```sh
# 1. creer une cle sur https://connect.garmin.com/app/settings/personalApiToken
#    (elle n'est affichee qu'une seule fois)
# 2. la poser dans .env
echo 'GARMIN_API_KEY=...' >> .env

mix soleus.garmin check     # verifie la cle et interroge un endpoint reel
mix soleus.garmin sync      # seances des 7 derniers jours
mix soleus.garmin sante     # sommeil, HRV, stress, pas des 30 derniers jours
mix soleus.garmin probe     # forme brute des reponses, pour confirmer la traduction
```

La synchronisation automatique fait les deux : les seances d'abord, puis les
donnees de sante dans un job distinct. La fenetre des seances est de sept
jours, celle de la sante de trente — ces mesures se consolident apres coup et
ne coutent qu'une requete par famille.

**Ce qui ne peut pas venir de l'API** : les lignes de base personnelles
(fourchettes normales de HRV, de FC au repos, de temperature cutanee) n'ont
pas d'endpoint publie. Elles viennent de l'export RGPD et ne se rafraichissent
pas. La page Corps les utilise pour situer chaque mesure, donc elles
vieilliront lentement sans que rien ne casse.

Une fois la cle en place, la synchronisation part de trois facons :

| Declencheur | Quand |
| --- | --- |
| **Au demarrage** | 20 secondes apres le lancement de l'application |
| **Bouton Garmin** | a la demande, en haut a droite de l'interface |
| **Cron** | chaque nuit a 00h10, avant le reajustement des modeles |

Le rattrapage au demarrage est le plus utile en pratique : le cron de minuit
ne se declenche que si l'application tourne a cet instant, ce qui n'arrive
presque jamais sur un poste qu'on eteint.

Les trois chemins passent par le meme job, `unique` sur cinq minutes : ouvrir
l'application juste avant minuit et cliquer sur le bouton ne declenche qu'une
seule execution.

Chaque passage coute deux requetes — un echange de jeton, une recherche — plus
une par seance nouvelle.

La cle expire au bout d'un an au plus et Garmin n'emet **pas** de jeton de
rafraichissement : le jour ou elle expire, la synchronisation s'arrete avec un
message explicite et il faut en regenerer une a la main.

### Donnees de sante

L'export contient bien plus que les seances. Un import separe les reprend :

```sh
mix soleus.wellness ~/Documents/data_garmin/DI_CONNECT
```

Sommeil et ses phases, variabilite cardiaque, frequence au repos,
respiration, SpO2, temperature cutanee, stress, reserve d'energie, pas,
VO2max, etat de forme, charge aigue et chronique de Garmin — avec, pour
plusieurs d'entre elles, les **lignes de base personnelles** que Garmin
etablit sur l'historique de l'athlete. Ce sont elles qui rendent la page
`Corps` lisible : une valeur situee dans *sa* normale, pas dans une norme
generale.

## Reconstruire les donnees derivees

```sh
mix soleus.rebuild
```

Recalcule dans l'ordre de dependance : metriques par seance, serie de charge
quotidienne, ajustements historiques des modeles, ajustement du jour.
L'etape des ajustements historiques est celle qu'on oublie : sans elle la
projection n'a aucune pente a extrapoler.

## Les pages

| Page | Contenu |
| --- | --- |
| Accueil | disponibilite et seance du jour, jauge de forme, semaine jour par jour, tendance de vitesse critique, signaux, temps de course predits, dernieres seances |
| Forme | charge et forme sur la periode avec tendances, calendrier de charge, intensite par allure et par frequence, risque de blessure, seuil cardiaque dans le temps, efficacite aerobie, confrontation a Garmin |
| Seances | totaux de la periode, volume par semaine, repartition par type de seance, kilometrage des chaussures, liste filtrable par sport ; une ligne ouvre le detail |
| Seance | trace OpenStreetMap lie aux graphiques, profil et tableau des tours, dynamiques de course ; place parmi les seances de meme structure ; lecture de la course quand elle est marquee comme telle ; conditions meteo et cout de la chaleur ; paire portee |
| Courbe | courbe vitesse-duree, progression de la vitesse critique, resistance a la fatigue apres une heure, records |
| Corps | schema corporel, mesures de sante situees dans leur normale, sommeil, comparaison, back-test du score de disponibilite |
| Comparer | deux periodes arbitraires, en barres cote a cote |
| Foulee | tendance de la cadence, de la longueur de foulee, du temps de contact, des oscillation et ratio verticaux |
| Carte | tous les parcours GPS superposes, les sorties habituelles ressortant par recouvrement |
| Segments | les kilometres courus le plus souvent dans le meme sens, detectes sur les traces, avec meilleur temps et dernier passage |
| Series | les seances de series rejouees (8 x 45 s, 6 x 400 m...), l'allure de chaque fois, la tenue des dernieres series |
| Predictions | modele, echelle des allures d'entrainement, temps predits, objectifs dates, courses, calibration du moteur |
| Plan | plan d'entrainement vers une course datee, charge par semaine et par phase ; un plan suivi est confronte au realise, la forme du jour J est prevue, et le plan s'exporte en `.ics` |
| Bilan | la semaine, le mois civil ou l'annee face a la periode precedente : volume, types de seance, records, moteur, sante |

L'accueil ouvre sur un panneau **A regarder** : les signaux derives des
mesures, et rien d'autre. Un signal dit ce qu'il a vu, pas ce qu'il faut
faire, et chaque seuil a une origine citable dans `Soleus.Signals`. Aucun
signal est un resultat valable, pas un panneau vide.

Tous les graphiques se lisent au survol. La periode se choisit en haut a
droite, et une zone se definit directement au curseur sur le graphique de
charge.

## L'interface

Sombre mais pas noire : un fond graphite, des cartes arrondies, un accent
volt pour la donnee principale et l'element actif. Les grandes valeurs sont
en condense gras, lisibles de loin comme sur l'ecran d'une montre.

Chaque page se compose a l'ouverture : les cartes montent en cascade, les
courbes se tracent de gauche a droite, barres et anneaux se remplissent. Tout
est en CSS, joue une seule fois, et coupe quand le systeme demande moins de
mouvement. Les graphiques sont du SVG genere cote serveur ; le JavaScript se
limite au survol, a la selection d'une zone et aux cartes.

La navigation passe par le dock en bas de l'ecran.

## Le plan d'entrainement

La page `Plan` prend une date, une distance, un denivele et un temps cible
facultatif, et rend une trame de seances.

Tout ce qu'elle propose decoule de quatre chiffres mesures : la charge
actuelle, le rythme de seances reel des huit dernieres semaines, les allures
derivees de la vitesse critique, et un taux de montee en charge borne par la
regle des dix pour cent **et** par un plafond de doublement sur le cycle.

Ce n'est pas un entraineur. Le plan ne sait rien du sommeil a venir, des
contraintes professionnelles ni des antecedents de blessure. L'interface le
dit, et le code aussi (`Soleus.Coaching.Plan`).

Quand le temps cible est hors de portee, la page l'annonce, chiffre le nombre
de semaines qu'il faudrait, et construit le plan vers le temps **reellement**
atteignable : s'entrainer a une allure qu'on ne tiendra pas le jour J est le
meilleur moyen de rater la course.

Un plan peut etre **suivi** : il est alors fige, puis confronte chaque semaine
aux seances courues — seances faites, seances du type prescrit, charge
realisee, footings courus trop vite.

La **forme du jour J** est prevue en deroulant le modele de Banister de l'etat
du jour jusqu'a la course, sur les charges du plan. Elle se juge en part de la
charge chronique et non en points absolus : les seuils usuels (+5 a +20)
supposent des charges chroniques de cinquante a cent, et a dix meme une
derniere semaine sans courir ne les atteindrait pas. Quand l'affutage ne
suffit pas, la page chiffre l'allegement des sept derniers jours qui ferait
arriver frais.

## Le detail d'une seance

Le trace et les graphiques sont **lies** : survoler un graphique deplace un
curseur sur la carte, a l'endroit ou l'athlete se trouvait a cet instant. La
liaison passe par un evenement du document et non par LiveView — un
aller-retour serveur par pixel parcouru serait inutilisable.

Les **tours** affiches sont ceux que la montre a enregistres, pas une decoupe
recalculee. Le fichier FIT porte un message `lap` par tour avec son
**intensite** : echauffement, serie, recuperation, retour au calme. C'est ce
qui permet de resumer un fractionne en « 6 x 400 m a 4:07/km » sans aucune
heuristique.

Les **dynamiques de course** sont lues seconde par seconde et non seulement
en moyenne : longueur de foulee, temps de contact au sol, oscillation
verticale, puissance. Garmin n'en publie que la moyenne dans son resume, alors
que la serie dit bien plus — une foulee qui s'effondre en fin de sortie
signale la fatigue avant que l'allure ne bouge.

Attention a une subtilite : Garmin emploie l'intensite `interval` comme valeur
**par defaut** des tours automatiques. Sur l'historique present, 761 tours la
portent avec un declencheur `distance` — ce sont les kilometres d'un footing
ordinaire. Seul `active` designe une vraie serie.

## Zones et intensite

Les zones de la montre sont decoupees en pourcentage de frequence maximale,
aux paliers 50/60/70/80/90 %. Ce decoupage pose deux problemes : la frequence
maximale retenue peut etre fausse, et surtout le palier a 70 % tombe nettement
**sous** le premier seuil d'un coureur entraine.

`Soleus.Analytics.Zones` derive donc les zones des efforts de l'athlete :
frequence maximale observee, et frequence au seuil estimee sur les efforts
maximaux de quinze a quarante-cinq minutes.

Mais la lecture qui fait foi est celle **par allure**, pas par frequence. Sur
cet historique, la frequence met en mediane 5 min 20 — et plus de 11 minutes
sur un quart des sorties — a rejoindre le regime de la seance. Une fenetre de
quinze minutes a 5:23/km y a ete relevee avec 125 battements. L'allure, elle,
est immediate.

L'ecart entre les deux lectures est lui-meme une information, et l'interface
affiche les deux.

## Notes de conception

Les choix qui ne se devinent pas a la lecture sont commentes a l'endroit ou ils
s'appliquent. Les trois principaux :

- **Les series point par point sont un blob compresse**, pas une ligne par
  echantillon. Une ligne par point donnerait une table a dizaines de millions
  de lignes pour une donnee toujours lue en entier.
  (`Soleus.Training.Stream`)
- **Les predictions longues passent par Riegel, pas par la loi de puissance
  ajustee.** Une courbe de meilleurs efforts tiree de l'entrainement n'est
  maximale que la ou l'athlete a couru fort ; ajuster l'endurance sur des
  sorties longues en footing mesure la lenteur des footings.
  (`Soleus.Analytics.predictions/3`)
- **La serie de charge est reconstruite en entier, jamais mise a jour en
  place.** Les moyennes exponentielles se propagent, donc importer une seance
  ancienne invalide tout ce qui suit. (`Soleus.Analytics.rebuild_daily_loads/0`)

## Licence

Copyright (c) 2026 Erwann Hillion (SHDXW).

Le code est ouvert, mais pas libre de droits commerciaux. Il est distribue
sous licence [Creative Commons BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/) :

- **Attribution** : toute reutilisation cite l'auteur et la licence ;
- **Pas d'usage commercial** : interdit de tirer profit de ce travail, de le
  vendre ou de l'integrer a une offre payante ;
- **Partage dans les memes conditions** : une version modifiee ou derivee
  doit etre publiee sous cette meme licence, donc rester gratuite et sans
  profit.

Le texte qui fait foi est dans [`LICENSE`](LICENSE).
