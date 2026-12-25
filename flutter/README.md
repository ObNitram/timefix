# TimeFix — application mobile (Flutter)

Clone de l'application mobile Google Calendar, pour Android et iOS.

## Fonctionnalités

| Domaine | Détail |
|---|---|
| **Vues** | **Planning** (liste infinie dans les deux sens, bannières de mois illustrées, ligne « maintenant »), **Semaine** (grille horaire, zone « toute la journée », événements qui se chevauchent côte à côte, swipe entre semaines, zoom à deux doigts), **Mois** (grille 5–6 semaines, barres multi-jours continues, « +N », feuille de détail du jour) |
| **Navigation** | Tiroir latéral (vues + calendriers à cocher), titre du mois cliquable avec mini-calendrier, bouton « aujourd'hui », recherche |
| **Événements** | Création / modification / suppression, journée entière, multi-jours, fuseau horaire, lieu, description, 24 couleurs ; déplacement entre calendriers. Une fin avant le début est signalée, jamais corrigée en silence. Les invités et leurs réponses s'affichent en lecture seule |
| **Récurrence** | Choix rapides ou répétition personnalisée : tous les N jours / semaines / mois / ans, jours de la semaine, « le 21 » ou « le troisième mardi » ou « le dernier mardi », fin à une date ou après N fois. Les règles venues d'autres apps sont décrites et gardées telles quelles. Modification ou suppression de « cet événement », « cet événement et les suivants » ou « tous les événements » |
| **Recherche** | Titre, lieu et description ; aujourd'hui et les prochains événements d'abord (prochaine date des séries), les passés ensuite |
| **Comptes** | Serveur **TimeFix** ou autre serveur **CalDAV** compatible (testé avec TimeFix) en lecture + écriture · compte **Google** en lecture + écriture · liens **iCal** (`https://`, `webcal://`) en lecture seule · calendriers gardés **sur l'appareil** |
| **Premier lancement** | « Me connecter à mon serveur TimeFix » ou « Utiliser sans compte » |
| **Synchro** | Au démarrage, au retour au premier plan, et via « Actualiser ». Sans connexion, les changements des calendriers CalDAV sont gardés sur l'appareil puis envoyés |
| **Rappels** | Trois types : **notification**, **plein écran**, **alarme** (sonne comme un réveil, Arrêter / Répéter). Délais intégrés + **presets perso**, rappels par défaut (événements / journée entière), réglages de l'alarme (sonnerie, répétition, arrêt automatique, vibration) |
| **Paramètres** | Calendrier et durée par défaut, premier jour de la semaine, événements refusés, thème clair / sombre, couleurs du fond d'écran (Android 12+), version et licences. Français ou anglais et format de l'heure suivent le téléphone |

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
│   └── event_service.dart   création / modification / suppression (appareil, Google ou CalDAV)
├── state/           providers Riverpod (données, paramètres, navigation, synchro)
├── ui/
│   ├── views/       planning, semaine, mois
│   ├── layout/      algorithmes de placement (chevauchements, couloirs multi-jours)
│   ├── event/       détail et éditeur d'événement, répétition personnalisée
│   ├── search/      recherche
│   ├── onboarding/  premier lancement
│   ├── home/        écran principal, tiroir, mini-calendrier
│   ├── calendars/   ajout de calendriers et de comptes
│   ├── settings/    paramètres, gestion des comptes, modifications à vérifier
│   ├── widgets/     éléments communs, bandeau de synchronisation
│   └── errors.dart  messages d'erreur
└── l10n/            traductions (app_fr.arb, app_en.arb) + code généré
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
  encore envoyé », puis envoyé à la synchronisation suivante.
* **Modifié des deux côtés** : chaque envoi est conditionnel (`If-Match`), une
  version plus récente n'est donc pas écrasée sans le dire. Dans l'éditeur, la
  version du serveur s'affiche et « Reprendre mes modifications » y remet les
  vôtres. Pour un changement fait hors ligne, l'écran « Modifications à vérifier »
  propose de garder l'une ou l'autre version.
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
* Pas de tâches, de pièces jointes, de visioconférence ni de widget d'écran
  d'accueil.
* Une règle de répétition que l'écran « Répétition personnalisée » ne sait pas
  représenter est affichée et conservée, mais ne peut qu'être remplacée.
* Les couleurs au-delà des onze premières ne sont pas proposées par l'API de
  Google pour un événement : sur un compte Google, c'est la plus proche des onze
  qui est enregistrée.
* Les changements d'un compte Google demandent une connexion ; seuls ceux des
  calendriers CalDAV attendent hors ligne.
* Seul le serveur TimeFix est testé. Les autres serveurs CalDAV devraient
  fonctionner mais ne sont pas vérifiés.

## Rappels et alarmes

Chaque événement peut avoir plusieurs rappels. Un rappel = un délai + un type.

| Type | Android | iOS |
|---|---|---|
| Notification | Notification (canal « Rappels ») | Notification |
| Plein écran | Notification plein écran par-dessus l'écran verrouillé, écran TimeFix avec Fermer / Répéter | Notification **urgente** (Time Sensitive, passe les modes Concentration) : Apple n'autorise pas le plein écran |
| Alarme | Alarme exacte : sonnerie d'alarme en boucle + vibration jusqu'à **Arrêter**, **Répéter** (snooze), arrêt automatique ; écran de sonnerie plein écran | iOS 26+ : vraie alarme **AlarmKit** (comme l'app Horloge) ; avant iOS 26 : notification urgente avec une sonnerie de 28 s |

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
  modification ou synchro. Seuls les rappels modifiés sont reprogrammés ; tout
  est reprogrammé si les alarmes ont disparu (arrêt forcé, restauration) ou si
  une autorisation a changé.
* **Écran verrouillé** (Android) : l'écran de sonnerie s'affiche par-dessus
  l'écran verrouillé ; le calendrier reste masqué tant qu'il n'est pas affiché,
  et l'app repasse derrière l'écran verrouillé quand la sonnerie se ferme.
* **Autorisations** : la fenêtre du système est proposée une seule fois, à la
  création du premier rappel ; ensuite un message rappelle l'autorisation
  manquante et son bouton « Autoriser » ouvre les réglages. L'état des
  autorisations et des boutons de test sont dans Paramètres → Rappels.

Limites connues :

* iOS : le bouton « Répéter » des alarmes AlarmKit demande une extension
  Widget (Live Activity) à créer dans Xcode (`dart run alarm_kit:setup`), puis
  `alarmKitSnoozeEnabled = true` dans `notifications_reminder_platform.dart`.
  Sans elle, l'alarme iOS 26 propose seulement « Arrêter ».
* Android 14+ : l'autorisation « notifications plein écran » n'est accordée
  d'office qu'aux applications d'alarme ou d'appel ; sinon l'utilisateur
  l'active depuis Paramètres → Rappels (sans elle : notification normale qui
  sonne quand même en boucle). Publication Play Store : déclarer
  `USE_EXACT_ALARM` (autorisé pour les agendas) et `USE_FULL_SCREEN_INTENT`.
* Les rappels sont programmés sur 5 semaines (Android) / 3 semaines et 60
  alertes (iOS), et recalculés à chaque ouverture de l'app. S'il reste des
  rappels non programmés, une notification « Ouvrez TimeFix pour programmer vos
  prochains rappels » est placée après la dernière alerte.
* Android : après un redémarrage, les alarmes sont reprogrammées au premier
  déverrouillage (pas de démarrage direct) ; une alarme due avant ce
  déverrouillage sonne à ce moment-là.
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
     (`keytool -list -v -keystore ~/.android/debug.keystore -storepass android`) ;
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

## Tests

```bash
flutter analyze
TZ=Europe/Paris flutter test
```

Les changements d'heure ne sont vérifiés que si la machine est dans un fuseau
qui en a : c'est le rôle de `TZ`. La CI lance les tests dans trois fuseaux.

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

Captures d'écran des écrans principaux (générées dans `build/screenshots/`) :

```bash
flutter test test/screenshot_test.dart --update-goldens --dart-define=SCREENSHOTS=true
```

## Prochaines étapes

* Synchronisation Google et iCal côté serveur (multi-comptes Google).
* Modifier les invités et répondre aux invitations.
* Rappels : rafraîchissement en arrière-plan (WorkManager / BGTaskScheduler) pour ne
  plus dépendre de l'ouverture de l'app, et snooze AlarmKit (extension Widget).
