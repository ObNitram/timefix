# TimeFix — application mobile (Flutter)

Clone de l'application mobile Google Calendar, pour Android et iOS.

## Fonctionnalités

| Domaine | Détail |
|---|---|
| **Vues** | **Planning** (liste infinie dans les deux sens, bannières de mois illustrées, ligne « maintenant »), **Jour**, **3 jours** et **Semaine** (grille horaire, zone « toute la journée », événements qui se chevauchent côte à côte, zoom à deux doigts), **Mois** (barres multi-jours continues, « +N », toucher un jour ouvre la vue Jour) |
| **Grille horaire** | Appui long pour déplacer un événement (par quarts d'heure, d'un jour à l'autre), poignées pour changer le début ou la fin, « Annuler » ; toucher une case libre place un nouvel événement, le toucher encore ouvre l'éditeur |
| **Navigation** | Tiroir latéral (vues + calendriers à cocher), titre du mois cliquable avec mini-calendrier, bouton « aujourd'hui », recherche ; sur grand écran, panneau latéral avec le mois et les calendriers |
| **Événements** | Création / modification / suppression, journée entière, multi-jours, fuseau horaire, lieu, description, 24 couleurs ; déplacement entre calendriers. Une fin avant le début est signalée, jamais corrigée en silence. Les invités et leurs réponses s'affichent en lecture seule |
| **Récurrence** | Choix rapides ou répétition personnalisée : tous les N jours / semaines / mois / ans, jours de la semaine, « le 21 » ou « le troisième mardi » ou « le dernier mardi », fin à une date ou après N fois. Les règles venues d'autres apps sont décrites et gardées telles quelles. Modification ou suppression de « cet événement », « cet événement et les suivants » ou « tous les événements » |
| **Recherche** | Titre, lieu et description ; aujourd'hui et les prochains événements d'abord (prochaine date des séries), les passés ensuite |
| **Comptes** | Serveur **TimeFix** ou autre serveur **CalDAV** compatible (testé avec TimeFix) en lecture + écriture · compte **Google** en lecture + écriture · liens **iCal** (`https://`, `webcal://`) en lecture seule · calendriers gardés **sur l'appareil** |
| **Premier lancement** | « Me connecter à mon serveur TimeFix » ou « Utiliser sans compte » |
| **Synchro** | Au démarrage, au retour au premier plan, via « Actualiser », et de temps en temps quand l'app est fermée. Sans connexion, les changements des calendriers CalDAV sont gardés sur l'appareil puis envoyés |
| **Rappels** | Trois types : **notification**, **plein écran**, **alarme** (sonne comme un réveil, Arrêter / Répéter). Délais intégrés + **presets perso**, rappels par défaut (événements / journée entière), réglages de l'alarme (sonnerie, répétition, arrêt automatique, vibration) |
| **Widget d'écran d'accueil** | La **semaine en grille** sur Android et iOS : jours en colonnes, heures en lignes, événements de plusieurs jours en haut, ligne « maintenant ». Toucher un événement, un jour, le titre ou « + » ouvre l'app au bon endroit |
| **Autres apps** (Android) | « Ajouter à l'agenda » et fichiers `.ics` ouverts dans l'éditeur prérempli (rien n'est enregistré sans validation), raccourci « Nouvel événement » sur l'icône, icône à thème |
| **Paramètres** | Calendrier et durée par défaut, premier jour de la semaine, événements refusés, thème clair / sombre, couleurs du fond d'écran (Android 12+), version et licences. Français ou anglais et format de l'heure suivent le téléphone. Grandes polices et TalkBack pris en charge |

## Démarrage

```bash
cd flutter
flutter pub get
flutter run
```

Sans configuration Google, tout fonctionne sauf l'ajout d'un compte Google.

## Architecture

```
lib/
├── core/            utilitaires de dates, palette de couleurs, fuseau horaire
├── domain/          modèles (source, calendrier, événement, occurrence), récurrences et fuseaux horaires
├── data/
│   ├── db/          stockage SQLite (sqflite)
│   ├── ical/        parseur .ics et téléchargement des abonnements
│   ├── google/      API Google Calendar (google_sign_in + googleapis)
│   ├── caldav/      client CalDAV et écriture des événements (ETags, RECURRENCE-ID)
│   ├── sync/        import / synchronisation des sources
│   ├── reminders/   programmation des rappels, actualisation en arrière-plan
│   ├── platform/    demandes venues d'autres apps ou du widget, envoi au widget
│   └── event_service.dart   création / modification / suppression (appareil, Google ou CalDAV)
├── state/           providers Riverpod (données, paramètres, navigation, synchro)
├── ui/
│   ├── views/       planning, grille horaire (jour, 3 jours, semaine), mois
│   ├── layout/      algorithmes de placement (chevauchements, couloirs multi-jours)
│   ├── event/       détail et éditeur d'événement, répétition personnalisée
│   ├── search/      recherche
│   ├── onboarding/  premier lancement
│   ├── home/        écran principal, tiroir, mini-calendrier
│   ├── home_widget/ ce que le widget d'écran d'accueil doit dessiner
│   ├── calendars/   ajout de calendriers et de comptes
│   ├── settings/    paramètres, gestion des comptes, modifications à vérifier
│   ├── widgets/     éléments communs, bandeau de synchronisation
│   └── errors.dart  messages d'erreur
└── l10n/            traductions (app_fr.arb, app_en.arb) + code généré
packages/
├── timefix_reminders/   alarmes Android (Kotlin) : service qui sonne sans l'app
└── timefix_widget/      widget d'écran d'accueil Android (Kotlin)
ios/WeekWidget/          widget d'écran d'accueil iOS (SwiftUI, WidgetKit)
```

Principes :

* **Une source** (l'appareil, un lien iCal, un compte Google ou CalDAV) contient
  **des calendriers**, qui contiennent **des événements**. Les événements
  récurrents sont stockés une seule fois (règle RRULE, dates ajoutées RDATE et
  supprimées EXDATE) et développés à l'affichage. Une occurrence modifiée est un
  événement à part, relié à sa série.
* **Lecture** : l'interface lit toujours la base SQLite, à travers
  `CalendarRepository`. L'app s'ouvre donc sans attendre le réseau.
* **Écriture** : l'interface appelle `EventService`, qui confie le changement au
  « writer » du calendrier concerné (appareil, Google ou CalDAV). Pour un compte,
  le serveur fait foi et SQLite n'est que sa copie locale.
* Les récurrences sont calculées **dans le fuseau horaire de l'événement** (une
  réunion hebdomadaire à 9 h reste à 9 h après le changement d'heure). L'éditeur
  travaille lui aussi à l'heure de ce fuseau et ne la convertit qu'à
  l'enregistrement.
* Les événements Google sont récupérés « dépliés » (`singleEvents=true`) sur
  une fenêtre de 6 mois dans le passé à 2 ans dans le futur. Ceux qui sont
  déjà sur l'appareil pour d'autres dates y restent. « Tous les événements » et
  « cet événement et les suivants » modifient la série elle-même, demandée à
  Google à ce moment-là.
* Quand une règle ne peut pas suivre une occurrence déplacée (du lundi au
  vendredi, une semaine sur deux…), l'app ne propose pas « tous les
  événements », ou « et les suivants » si des occurrences étaient perdues.
* Une erreur est toujours expliquée en langage courant (`ui/errors.dart`). Le
  texte technique reste accessible depuis l'écran du compte, bouton « Détails ».

## Serveur TimeFix et CalDAV

Au premier lancement, ou plus tard par **Ajouter un calendrier → Serveur TimeFix
ou CalDAV** : adresse du serveur, identifiant et mot de passe. L'application
trouve elle-même les calendriers (`/.well-known/caldav`, principal,
`calendar-home-set`).

* Les **nouveaux événements** vont dans le calendrier par défaut : celui choisi
  dans les paramètres, sinon le premier calendrier modifiable du serveur, puis de
  Google, puis de l'appareil.
* Le mot de passe est stocké dans le stockage sécurisé du téléphone (Keychain /
  Keystore), jamais dans la base de données.
* Seuls les calendriers qui ont changé (`getctag`) sont relus.
* **Hors ligne** : le changement est enregistré sur l'appareil, marqué « pas
  encore envoyé », puis envoyé à la synchronisation suivante. De même quand le
  serveur met plus de 3 secondes à répondre : l'app n'attend plus, l'envoi
  continue seul.
* **Modifié des deux côtés** : chaque envoi est conditionnel (`If-Match`), une
  version plus récente n'est donc pas écrasée sans le dire. Dans l'éditeur, la
  version du serveur s'affiche et « Reprendre mes modifications » y remet les
  vôtres. Si l'événement a été supprimé ailleurs, vos modifications restent dans
  l'éditeur et peuvent être enregistrées comme un nouvel événement. Pour un
  changement fait hors ligne, l'écran « Modifications à vérifier » propose de
  garder l'une ou l'autre version. C'est aussi le cas quand un
  autre appareil a déplacé ou supprimé le même événement, ou coupé la même
  série : tout accepter donnerait un doublon.
* **Supprimer un compte ou un calendrier** abandonne les déplacements vers lui
  qui n'ont pas encore été envoyés : l'événement revient dans son calendrier
  d'origine.
* Modifier une seule occurrence d'une série crée une exception `RECURRENCE-ID`
  dans la même ressource, comme le font les autres clients CalDAV.
* L'écran du compte (Paramètres → le compte) permet de créer, renommer, colorer
  ou supprimer un calendrier du serveur. Une suppression vaut pour tous les
  appareils et demande confirmation.
* Deux actions différentes sur le mot de passe : « Mettre à jour le mot de passe
  enregistré » quand il a été changé ailleurs, « Changer mon mot de passe » pour
  le changer sur le serveur (serveur TimeFix seulement).

Pour tester contre un serveur local en HTTP : les builds Android de debug
autorisent le HTTP en clair (depuis l'émulateur, le PC est `http://10.0.2.2:8080`),
iOS l'autorise vers les adresses locales. En production, utiliser HTTPS : sans
lui, le mot de passe circule en clair, et l'écran de connexion le signale.

## Limites connues

* Les invités sont affichés mais pas modifiables, et l'app ne permet pas de
  répondre à une invitation.
* Pas de tâches, de pièces jointes, de visioconférence ni de numéros de semaine.
* Sur une tablette, la recherche, l'éditeur, le détail d'un événement et les
  paramètres occupent toute la largeur de l'écran.
* Une règle de répétition que l'écran « Répétition personnalisée » ne sait pas
  représenter est affichée et conservée, mais ne peut qu'être remplacée.
* Les couleurs au-delà des onze premières ne sont pas proposées par l'API de
  Google pour un événement : sur un compte Google, c'est la plus proche des onze
  qui est enregistrée.
* Les changements d'un compte Google demandent une connexion ; seuls ceux des
  calendriers CalDAV attendent hors ligne.
* Seul le serveur TimeFix est testé. Les autres serveurs CalDAV devraient
  fonctionner mais ne sont pas vérifiés.

## Widget « Semaine »

**Ajouter le widget** : appui long sur l'écran d'accueil → Widgets → TimeFix. Sur
Android, aussi dans Paramètres → « Ajouter le widget à l'écran d'accueil ».

* Il affiche la semaine en cours, selon le premier jour choisi dans les
  paramètres, avec les calendriers cochés dans l'app. Il suit le mode clair ou
  sombre du téléphone et, à partir d'Android 12, les couleurs du fond d'écran.
* **Heures affichées** : de 8 h à 19 h, et plus si un événement commence plus tôt
  ou finit plus tard, ou si le widget est très haut. S'il est trop petit pour
  toutes ces heures, il montre celles autour de maintenant ; « ↑2 » ou « ↓1 »
  compte les événements qui sont avant ou après.
* **Flèches** : semaines précédentes et suivantes (de 4 semaines en arrière à 12 en
  avant). Le lendemain, le widget revient à la semaine en cours. Sur iPhone et
  iPad, les flèches demandent iOS 17.
* **Mise à jour** : à chaque changement dans l'app, à chaque synchronisation (donc
  aussi par l'actualisation en arrière-plan) et quand le jour change. La ligne
  « maintenant » avance par quarts d'heure. Après un voyage dans un autre fuseau,
  le widget de l'iPhone demande d'ouvrir l'app pour recalculer les heures ; celui
  d'Android le fait seul.

Fonctionnement : l'app calcule d'avance 17 semaines (récurrences, chevauchements,
couleurs) et les donne au widget dans un fichier JSON
(`lib/ui/home_widget/week_snapshot.dart`). Le widget ne fait que le dessiner, sans
lancer l'app : il reste juste pendant 12 semaines même si l'app n'est jamais
ouverte. `test/fixtures/week_widget.json` est un exemple commun aux tests Dart,
Kotlin et Swift.

**iOS, à faire une fois dans Xcode** : choisir votre équipe (Signing & Capabilities)
pour les deux cibles `Runner` et `WeekWidgetExtension`. Elles partagent le groupe
`group.com.obnitram.timefix` ; si Xcode dit qu'il est déjà pris, le remplacer
partout par le vôtre (`Runner.entitlements`, `WeekWidget.entitlements` et
`WeekStore.swift`). Sans ce groupe, le widget demande seulement d'ouvrir l'app.

## Rappels et alarmes

Chaque événement peut avoir plusieurs rappels. Un rappel = un délai + un type.

| Type | Android | iOS |
|---|---|---|
| Notification | Notification (canal « Rappels ») | Notification |
| Plein écran | Notification plein écran par-dessus l'écran verrouillé, écran TimeFix avec Fermer / Répéter | Notification **urgente** (Time Sensitive, passe les modes Concentration) : Apple n'autorise pas le plein écran |
| Alarme | Alarme exacte : sonnerie en boucle + vibration jusqu'à **Arrêter**, **Répéter** (snooze) ou l'arrêt automatique, jouées par un service au premier plan même si l'app est fermée ; écran de sonnerie plein écran | iOS 26+ : vraie alarme **AlarmKit** (comme l'app Horloge) ; avant iOS 26 : notification urgente avec une sonnerie de 28 s |

* **Presets** : délais intégrés (comme Google Agenda) + presets perso créés dans
  Paramètres → Rappels (nom facultatif, délai, type, journée entière ou non).
  Les **rappels par défaut** sont ajoutés aux nouveaux événements.
* **Synchronisation** : calendriers locaux et CalDAV → stockés avec l'événement
  (CalDAV : `VALARM` standard + `X-TIMEFIX-REMINDER-TYPE`, donc les autres
  appareils TimeFix sonnent aussi) ; Google → les notifications deviennent des
  rappels Google, plein écran et alarme restent sur l'appareil ; calendriers en
  lecture seule (iCal…) → rappels ajoutés depuis la fiche de l'événement,
  gardés sur l'appareil. Pour une occurrence d'une série Google ou une
  occurrence déplacée, TimeFix demande si les rappels gardés sur l'appareil
  valent pour cette occurrence ou pour toute la série.
* **Planification** : les rappels des 5 prochaines semaines (Android) ou 3
  semaines (iOS, au plus 60 car iOS n'en garde que 64) sont programmés dans le
  système, et recalculés à chaque ouverture de l'app, retour au premier plan,
  modification, synchro ou changement de fuseau horaire. Seuls les rappels
  modifiés sont reprogrammés ; tout est reprogrammé si les alarmes ont disparu
  (arrêt forcé, restauration) ou si une autorisation a changé. Les événements
  refusés ne sonnent pas ; ceux qui ont commencé sonnent jusqu'à leur dernier
  rappel.
* **Actualisation en arrière-plan** : environ toutes les 30 minutes sur Android
  (WorkManager, avec du réseau), quand le système le veut bien sur iOS
  (`BGTaskScheduler`), les calendriers sont synchronisés et les rappels
  recalculés sans ouvrir l'app. Se désactive dans Paramètres → Rappels.
* **Plusieurs alarmes en même temps** : une seule sonnerie, les écrans se
  suivent, chaque alarme s'arrête ou se répète séparément.
* **Rappels manqués** (Android) : une alarme restée sans réponse, ou due
  pendant que le téléphone était éteint, laisse une notification silencieuse.
* **Écran verrouillé** (Android) : l'écran de sonnerie s'affiche par-dessus
  l'écran verrouillé ; le calendrier reste masqué tant qu'il n'est pas affiché,
  et l'app repasse derrière l'écran verrouillé quand la sonnerie se ferme.
  Paramètres → Rappels → « Détails sur l'écran verrouillé » masque le titre et
  le lieu.
* **Autorisations** : la fenêtre du système est proposée une seule fois, à la
  création du premier rappel ; ensuite un message rappelle l'autorisation
  manquante et son bouton « Autoriser » ouvre les réglages. Si des événements
  déjà enregistrés ou synchronisés ont des rappels, une bannière reste affichée
  au-dessus du calendrier jusqu'à l'autorisation ou « Plus tard ». L'état des
  autorisations et des boutons de test sont dans Paramètres → Rappels.

Limites connues :

* iOS : le bouton « Répéter » des alarmes AlarmKit demande une extension
  Widget (Live Activity) à créer dans Xcode (`dart run alarm_kit:setup`), puis
  `alarmKitSnoozeEnabled = true` dans `notifications_reminder_platform.dart`.
  Sans elle, l'alarme iOS 26 propose seulement « Arrêter ».
* Android 14+ : l'autorisation « notifications plein écran » n'est accordée
  d'office qu'aux applications d'alarme ou d'appel ; sinon l'utilisateur
  l'active depuis Paramètres → Rappels (sans elle : notification normale, et
  l'alarme sonne quand même en boucle). Publication Play Store : déclarer
  `USE_EXACT_ALARM` (autorisé pour les agendas), `USE_FULL_SCREEN_INTENT` et le
  service au premier plan `systemExempted` (alarmes).
* Android : une alarme ne sonne pas si les notifications de TimeFix ou la
  catégorie « Alarmes » sont bloquées dans les réglages du téléphone.
* Les comptes Google ne sont pas actualisés quand l'app est fermée sur Android
  (la connexion silencieuse demande une fenêtre) : leurs changements arrivent à
  l'ouverture de l'app.
* iOS ne garantit pas l'actualisation en arrière-plan : elle dépend de l'usage
  de l'app et s'arrête si l'app est fermée de force.
* Les rappels sont programmés sur 5 semaines (Android) / 3 semaines et 60
  alertes (iOS), et recalculés à chaque ouverture de l'app. S'il reste des
  rappels non programmés, une notification « Ouvrez TimeFix pour programmer vos
  prochains rappels » est placée après la dernière alerte.
* Android : après un redémarrage, les alarmes ne sont reprogrammées qu'au
  premier déverrouillage (pas de démarrage direct). Une alarme due avant sonne à
  ce moment-là, sauf si son retard dépasse la durée de l'arrêt automatique :
  elle est alors signalée comme manquée.
* Android 8.0 minimum (canaux de notification).
* iOS : le texte de la demande d'autorisation AlarmKit est bilingue FR / EN
  (pas encore de fichiers `InfoPlist.strings`).

## Configurer Google Calendar

1. Dans la [Google Cloud Console](https://console.cloud.google.com/), créer un projet et
   activer l'**API Google Calendar**.
2. Configurer l'**écran de consentement OAuth** avec le scope
   `https://www.googleapis.com/auth/calendar` (ajouter vos comptes de test tant que
   l'app n'est pas validée).
3. Créer les identifiants OAuth :
   * client **Application Web** → son ID sert de `GOOGLE_SERVER_CLIENT_ID` ;
   * client **Android** : package `com.obnitram.timefix` + empreinte SHA-1 du keystore
     (`keytool -list -v -keystore ~/.android/debug.keystore -storepass android`), et un
     deuxième client avec l'empreinte de la clé de publication (voir plus bas) ;
   * client **iOS** : bundle ID `com.obnitram.timefix` → son ID sert de `GOOGLE_IOS_CLIENT_ID`.
4. iOS uniquement : ajouter dans `ios/Runner/Info.plist` le schéma d'URL
   correspondant à l'« iOS URL scheme » du client iOS (`com.googleusercontent.apps.…`)
   dans `CFBundleURLTypes`.
5. Lancer l'app avec les identifiants :

```bash
flutter run --dart-define=GOOGLE_SERVER_CLIENT_ID=xxx.apps.googleusercontent.com --dart-define=GOOGLE_IOS_CLIENT_ID=yyy.apps.googleusercontent.com
```

> Limite de cette version : `google_sign_in` ne garde qu'un seul compte connecté
> sur l'appareil, donc un seul compte Google à la fois. Le multi-compte passera
> par le backend (stockage des refresh tokens côté serveur).

## Publier l'application Android

Une version de publication est signée avec votre propre clé. Android n'accepte
une mise à jour que si elle est signée avec la même clé : gardez-en une copie en
lieu sûr.

1. Créer la clé, hors du dépôt :

```bash
keytool -genkeypair -v -keystore ~/timefix-release.jks -alias timefix -keyalg RSA -keysize 4096 -validity 10000
```

2. Créer `android/key.properties` (ignoré par git) :

```properties
storeFile=/home/moi/timefix-release.jks
storePassword=…
keyAlias=timefix
keyPassword=…
```

3. Compiler : `flutter build apk --release` (ou `appbundle`).

Sans `key.properties`, la compilation de publication s'arrête avec un message ;
pour un simple essai, `flutter build apk --release -P allowDebugSigning=true`
signe avec la clé de debug de l'ordinateur.

Passer d'un APK signé avec la clé de debug à un APK signé avec cette clé oblige
à désinstaller l'app une fois : déplacez d'abord vos événements **locaux** vers
un calendrier du serveur, ils seraient perdus.

L'icône iOS est dessinée par `python3 tool/app_icon.py` (Pillow), celle
d'Android est vectorielle (`android/app/src/main/res/drawable/ic_launcher_*.xml`).

## Tests

```bash
flutter analyze
TZ=Europe/Paris flutter test
```

Les changements d'heure ne sont vérifiés que si la machine est dans un fuseau
qui en a : c'est le rôle de `TZ`. La CI lance les tests dans quatre fuseaux.

Les tests couvrent le calcul des récurrences (y compris changement d'heure),
le parseur et le générateur iCal, le client CalDAV, les algorithmes de
placement, le stockage SQLite (dont la migration de schéma), la synchronisation
iCal / Google (API simulée) et les principaux parcours de l'interface : éditeur,
conflits, recherche, comptes, premier lancement.

Tests de bout en bout contre un vrai serveur TimeFix (ignorés sans serveur) :

```bash
cd ../backend && dotnet run --project src/TimeFix.Server --urls http://127.0.0.1:5080
```

```bash
TIMEFIX_CALDAV_URL=http://127.0.0.1:5080 TIMEFIX_CALDAV_ADMIN=admin:admin-dev-password flutter test test/integration/caldav_server_test.dart
```

Alarmes sur un émulateur Android, avec le même serveur de développement : téléphone
verrouillé et app fermée, téléphone en cours d'utilisation, redémarrage,
modification faite sur un autre appareil, changement de fuseau. La CI le fait sur
Android 12 et 16 et garde les captures d'écran. Le script règle l'horloge et le
code PIN de l'appareil : il refuse donc un vrai téléphone.

```bash
flutter build apk --debug
python3 ../.github/scripts/alarms_on_emulator.py build/app/outputs/flutter-apk/app-debug.apk 5080 build/emulator
```

Widget sur l'écran d'accueil du même émulateur : ajout depuis les paramètres,
flèches, toucher un événement, un jour ou « + », événement ajouté sur un autre
appareil pendant que l'app est fermée, mode sombre, redémarrage, minuit.

```bash
python3 ../.github/scripts/widget_on_emulator.py build/app/outputs/flutter-apk/app-debug.apk 5080 build/emulator/widget
```

Le dessin du widget Android a ses propres tests, sans émulateur (Java 21, après un
premier `flutter build apk`). Ils gardent des images dans
`build/timefix_widget/renderings/` :

```bash
cd android && ./gradlew :timefix_widget:testDebugUnitTest
```

Widget iOS, sur un Mac : `RunnerTests` vérifie les calculs et dessine le widget,
`WeekWidgetUITests` l'ajoute à l'écran d'accueil d'un simulateur et le touche. La CI
lance les deux.

```bash
flutter build ios --simulator --debug --config-only
xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner -destination 'platform=iOS Simulator,name=iPhone 17'
```

Captures d'écran des écrans principaux (générées dans `build/screenshots/`) :

```bash
flutter test test/screenshot_test.dart --update-goldens --dart-define=SCREENSHOTS=true
```

## Prochaines étapes

* Synchronisation Google et iCal côté serveur (multi-comptes Google).
* Modifier les invités et répondre aux invitations.
* Rappels : snooze AlarmKit (extension Widget) sur iOS.
