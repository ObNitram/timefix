# TimeFix — serveur CalDAV auto-hébergé (C#)

Serveur CalDAV écrit en C# (ASP.NET Core, .NET 10), déployé avec Docker, avec
PostgreSQL ou SQLite au choix. Il stocke les calendriers des utilisateurs de
l'application TimeFix, qui s'y connecte comme à n'importe quel serveur CalDAV.

## Démarrage rapide (Docker)

```bash
cd backend
cp .env.example .env
openssl rand -hex 16    # affiche un mot de passe au hasard, une fois par mot de passe
```

Ouvrir `.env` et remplir `TIMEFIX_ADMIN_PASSWORD` (compte administrateur) et
`POSTGRES_PASSWORD` (base de données). Docker refuse de démarrer tant qu'ils sont
vides, et le serveur refuse les mots de passe d'exemple de ce dépôt.

Choisir ensuite la base de données dans `.env` :

* PostgreSQL, recommandé à plusieurs utilisateurs :
  `COMPOSE_FILE=docker-compose.yml` (déjà le cas) ;
* SQLite, un seul conteneur, idéal pour un usage personnel :
  `COMPOSE_FILE=docker-compose.sqlite.yml` (`POSTGRES_PASSWORD` est alors
  inutile).

```bash
docker compose up -d
curl http://localhost:8080/health    # répond « ok », depuis la même machine
```

Au premier démarrage, le serveur crée le compte administrateur, avec un
calendrier « Personnel ».

## HTTPS

L'authentification est en HTTP Basic, comme pour tous les serveurs CalDAV : le
mot de passe est envoyé à chaque requête. Le serveur **doit** donc être derrière
un reverse proxy en HTTPS. Pour cette raison, le port 8080 n'est ouvert que sur
la machine elle-même (`127.0.0.1`).

### Avec le proxy fourni

Il faut un nom de domaine qui pointe vers la machine, les ports 80 et 443
ouverts, et Docker 27 avec Compose 2.32 ou plus récents. Dans `.env`, ajouter
`docker-compose.https.yml` et le nom de domaine :

```
COMPOSE_FILE=docker-compose.yml:docker-compose.https.yml
TIMEFIX_DOMAIN=cal.exemple.fr
```

Puis lancer `docker compose up -d`. Caddy obtient et renouvelle le certificat,
il n'y a rien d'autre à régler. (Sous Windows, séparer les fichiers par `;`.)

Si Docker refuse de créer le réseau IPv6 (version plus ancienne, ou machine sans
IPv6), ajouter `TIMEFIX_IPV6=false`. Tous les clients en IPv6 partagent alors les
mêmes limites d'essais de mots de passe.

### Avec un autre reverse proxy

Mettre `TIMEFIX_BEHIND_PROXY=true` dans `.env`, relancer `docker compose up -d`,
puis configurer le proxy.

* Proxy installé sur la machine, par exemple Caddy :

  ```
  cal.exemple.fr {
      header Strict-Transport-Security "max-age=31536000"
      reverse_proxy localhost:8080
  }
  ```

  Avec nginx, ajouter
  `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;` et
  `proxy_set_header X-Forwarded-Proto $scheme;`.
* Proxy dans un autre conteneur : le relier au réseau du serveur
  (`docker network connect backend_default NOM_DU_PROXY`) et utiliser l'adresse
  `server:8080`.

`TIMEFIX_BEHIND_PROXY=true` sert à limiter les essais de mots de passe pour
chaque client, et non pour tous ensemble. L'en-tête `X-Forwarded-For` n'est
accepté que s'il vient de la machine ou d'un réseau privé. Si le proxy a une
adresse publique, l'indiquer dans `TIMEFIX_PROXY_NETWORKS`, et choisir l'adresse
d'écoute avec `TIMEFIX_BIND`.

Pour servir sous un sous-chemin (`https://exemple.fr/agenda`), définir
`TIMEFIX_PATH_BASE=/agenda`. Le proxy doit transmettre l'adresse complète, sans
retirer `/agenda`.

### Essai sur le réseau local, sans HTTPS

`TIMEFIX_BIND=0.0.0.0` ouvre le port à tout le réseau, par exemple pour essayer
l'application avec un téléphone. Les mots de passe circulent alors en clair : à
réserver à un réseau de confiance. Un pare-feu comme `ufw` ne filtre pas les
ports ouverts par Docker.

## Connecter l'application

**Ajouter un calendrier → Serveur TimeFix ou CalDAV**, avec l'adresse du serveur
(`https://cal.exemple.fr`, ou `https://exemple.fr/agenda` sous un sous-chemin),
l'identifiant et le mot de passe.

## Gestion des comptes

Il n'y a pas d'inscription publique : l'administrateur crée les comptes avec
l'API d'administration. Chaque nouveau compte reçoit un calendrier « Personnel ».
Dans les exemples, `curl` demande le mot de passe de l'administrateur.

```bash
# Créer un utilisateur
curl -u admin -H 'Content-Type: application/json' -d '{"username":"marie","password":"…"}' https://cal.exemple.fr/api/admin/users
```

```bash
# Lister les utilisateurs
curl -u admin https://cal.exemple.fr/api/admin/users
```

```bash
# Réinitialiser un mot de passe
curl -u admin -X PUT -H 'Content-Type: application/json' -d '{"password":"…"}' https://cal.exemple.fr/api/admin/users/marie/password
```

```bash
# Supprimer un utilisateur (et ses calendriers)
curl -u admin -X DELETE https://cal.exemple.fr/api/admin/users/marie
```

| Méthode | Route | Accès | Rôle |
|---|---|---|---|
| `GET` | `/api/me` | utilisateur | Infos du compte et URL CalDAV |
| `PUT` | `/api/me/password` | utilisateur | Changer son mot de passe |
| `GET` | `/api/admin/users` | admin | Lister les comptes |
| `POST` | `/api/admin/users` | admin | Créer un compte (`username`, `password`, `isAdmin`) |
| `PUT` | `/api/admin/users/{username}/password` | admin | Réinitialiser un mot de passe |
| `DELETE` | `/api/admin/users/{username}` | admin | Supprimer un compte (pas le dernier admin) |

L'identifiant fait 2 à 32 caractères (`a-z`, `0-9`, `.`, `_`, `-`) et le mot de
passe au moins 8.

`GET /api/me` répond :

```json
{
  "username": "marie",
  "isAdmin": false,
  "principalUrl": "/dav/principals/marie/",
  "calendarHomeUrl": "/dav/calendars/marie/"
}
```

`PUT /api/me/password` attend `{"currentPassword": "…", "newPassword": "…"}` et
répond `204`. L'ancien mot de passe est refusé dès la requête suivante.

| Code | Cause |
|---|---|
| `400` | Champ absent, mot de passe trop court ou identifiant non valide |
| `401` | Identifiant ou mot de passe incorrect |
| `403` | `currentPassword` incorrect, ou droits d'administrateur nécessaires |
| `404` | Compte inconnu |
| `409` | Ce compte existe déjà, ou c'est le dernier administrateur |
| `429` | Trop d'essais ou de requêtes : attendre le nombre de secondes de `Retry-After` |

### Mots de passe

`TIMEFIX_ADMIN_PASSWORD` ne sert qu'à créer le compte administrateur. Le modifier
ensuite dans `.env` ne change rien (le serveur le signale dans son journal).
Chacun, administrateur compris, change son mot de passe avec :

```bash
curl -u admin -X PUT -H 'Content-Type: application/json' -d '{"currentPassword":"…","newPassword":"…"}' https://cal.exemple.fr/api/me/password
```

Si l'administrateur a perdu le sien, cette commande en affiche un nouveau :

```bash
docker compose exec server dotnet TimeFix.Server.dll reset-password admin
```

De même, PostgreSQL ne lit `POSTGRES_PASSWORD` qu'à la création de sa base. Pour
en changer, le faire d'abord dans la base, puis dans `.env`, et relancer
`docker compose up -d` :

```bash
docker compose exec db psql -U timefix -c '\password'
```

### Essais de mots de passe

Après 10 mots de passe différents refusés en 5 minutes pour un compte, ce compte
est bloqué pour ce client jusqu'à la fin des 5 minutes (code `429`). Les autres
comptes et les autres clients ne sont pas concernés, et un appareil qui s'est
connecté dans les deux dernières heures continue de fonctionner, sauf si plus de
300 autres essais arrivent de la même adresse pendant ces 5 minutes : il doit
alors attendre lui aussi. Un client qui échoue 100 fois, tous comptes confondus,
ne peut plus essayer de comptes jamais utilisés depuis son adresse. Un client est
une adresse IPv4 ou un réseau IPv6 (`/64`). Le journal du serveur indique son
adresse, une seule fois par période de 5 minutes.

## Mise à jour

Les migrations de la base sont appliquées automatiquement au démarrage. Si le
fichier `.env` date d'avant l'ajout de `COMPOSE_FILE`, lire d'abord la partie
suivante.

```bash
git pull
docker compose pull --ignore-buildable
docker compose build --pull
docker compose up -d
```

À faire de temps en temps, même sans nouvelle version de TimeFix : ces commandes
récupèrent aussi les correctifs de sécurité de .NET et de Caddy. Ne pas changer
la version majeure de PostgreSQL (17) dans le compose : ses données ne sont pas
compatibles d'une version majeure à l'autre.

Les règles d'heure de chaque pays viennent de la bibliothèque NodaTime. Quand un
pays en change, mettre sa dernière version dans
`src/TimeFix.Server/TimeFix.Server.csproj`, puis reconstruire l'image.

### Installation sans `COMPOSE_FILE` dans `.env`

Avant `docker compose up -d`, ajouter dans `.env` le fichier avec lequel le
serveur a été créé :

* `COMPOSE_FILE=docker-compose.sqlite.yml` s'il était lancé avec
  `docker compose -f docker-compose.sqlite.yml up -d` ;
* `COMPOSE_FILE=docker-compose.yml` sinon (PostgreSQL).

Avec le mauvais fichier, le serveur démarre sur une base **vide**, et les
téléphones retirent alors tous leurs événements. Les données restent dans leur
volume Docker : corriger la ligne et relancer `docker compose up -d` les fait
revenir.

Le port 8080 n'est plus ouvert que sur la machine elle-même. Si des téléphones ou
un proxy installé sur une autre machine s'y connectent directement, ajouter
`TIMEFIX_BIND=0.0.0.0`, ou l'adresse locale de la machine (voir
[HTTPS](#https)).

## Configuration

Variables d'environnement du serveur (`__` sépare les niveaux). Dans `.env`, les
fichiers Docker Compose donnent les plus utiles sous un nom plus simple, voir
[`.env.example`](.env.example).

| Variable | Défaut | Description |
|---|---|---|
| `Database__Provider` | `Sqlite` | `Sqlite` ou `Postgres` |
| `Database__ConnectionString` | `Data Source=/data/timefix.db` | Chaîne de connexion |
| `Database__Password` | — | Mot de passe PostgreSQL, s'il n'est pas dans la chaîne de connexion |
| `Admin__Username` / `Admin__Password` | — | Administrateur créé s'il n'y en a aucun |
| `DefaultCalendarName` | `Personnel` | Nom du calendrier créé pour chaque compte |
| `ReverseProxy__Enabled` | `false` | Lire l'adresse du client dans `X-Forwarded-For` / `X-Forwarded-Proto` |
| `ReverseProxy__KnownNetworks` | machine et réseaux privés | Adresses ou réseaux du proxy, séparés par des virgules |
| `PathBase` | — | Préfixe d'URL si servi sous un sous-chemin |
| `CalDav__MaxResourceSize` | `1000000` | Taille maximale d'un événement (octets) |
| `CalDav__MaxCalendarsPerUser` | `100` | Calendriers par compte (`0` : pas de limite) |
| `CalDav__MaxObjectsPerCalendar` | `50000` | Événements par calendrier (`0` : pas de limite) |
| `CalDav__MaxBytesPerUser` | `1000000000` | Taille totale des événements d'un compte, en octets (`0` : pas de limite) |
| `RateLimit__PermitsPerMinute` | `600` | Requêtes par minute et par client, sans mot de passe valide |
| `RateLimit__AuthenticatedPermitsPerMinute` | `10000` | Requêtes par minute et par utilisateur connecté |

## Protocole

| URL | Ressource |
|---|---|
| `/.well-known/caldav`, et `/` pour `PROPFIND` | Redirection vers `/dav/` (découverte, RFC 6764) |
| `/dav/principals/{user}/` | Principal (`calendar-home-set`) |
| `/dav/calendars/{user}/` | Liste des calendriers |
| `/dav/calendars/{user}/{calendrier}/` | Calendrier (un `GET` exporte un seul fichier `.ics`) |
| `/dav/calendars/{user}/{calendrier}/{nom}.ics` | Événement |

### Méthodes

| Méthode | Rôle |
|---|---|
| `PROPFIND` | Propriétés d'une ressource et, avec `Depth: 1`, de son contenu |
| `PROPPATCH` | Nom, description, couleur ; les propriétés propres à un client (`calendar-order`, `calendar-timezone`…) sont conservées telles quelles |
| `MKCALENDAR` | Crée un calendrier, avec les types qu'il accepte (`supported-calendar-component-set`) |
| `REPORT` | Voir ci-dessous |
| `GET` / `HEAD` | Un événement, ou tout un calendrier dans un seul fichier ; `304` si rien n'a changé |
| `PUT` / `DELETE` | Avec les préconditions `If-Match` / `If-None-Match` |
| `COPY` / `MOVE` | Copie ou déplace un événement, aussi d'un calendrier à l'autre |

Chaque modification est faite dans une transaction qui verrouille d'abord le
calendrier : si deux appareils modifient en même temps la même version d'un
événement, un seul réussit et l'autre reçoit `412`.

### Rapports

* `calendar-query` : tous les filtres de la RFC 4791 (composants, propriétés,
  paramètres, texte, absence, plage de dates). Un filtre inconnu est refusé
  avec `403`, jamais ignoré.
* `calendar-multiget` : 5000 adresses au plus par requête.
* `sync-collection` (RFC 6578) : seulement ce qui a changé depuis un jeton, avec
  `limit` si le client le demande. Les suppressions sont conservées un an. Un
  jeton plus ancien, ou plus récent que la sauvegarde qui vient d'être restaurée,
  est refusé (`valid-sync-token`) et le client retélécharge le calendrier.
* `free-busy-query` : les heures occupées d'un calendrier, sans aucun détail. Ce
  qui ne peut pas être calculé (fuseau inconnu, règle de répétition non valide)
  est annoncé largement, comme « occupé, à confirmer » (`BUSY-TENTATIVE`). Les
  journées entières et les heures sans fuseau sont comptées dans le fuseau de la
  requête, sinon dans celui du calendrier (`calendar-timezone`), sinon en UTC.

`calendar-data` accepte `expand` (les occurrences d'une série, en UTC),
`limit-recurrence-set` et le choix des composants et propriétés. Une série
impossible à développer (fuseau inconnu, plus de 5000 occurrences ou de 10 Mo…)
est envoyée entière.

### Ce que le serveur modifie ou refuse

* Les événements sont stockés tels que le client les a envoyés. Seuls les
  caractères interdits en XML sont retirés, et les textes qui ne sont pas en
  UTF-8 convertis ; la réponse ne contient alors pas d'`ETag`, pour que le
  client relise l'événement.
* `403` : données invalides, `VEVENT` sans `DTSTART`, propriété `METHOD`, `UID`
  déjà utilisé dans le calendrier ou différent de celui de l'événement remplacé,
  type refusé par le calendrier, nom contenant `/` ou `%2F`.
* `507` avec `quota-not-exceeded` : une des limites de la configuration est
  atteinte. Modifier ou supprimer reste possible, sauf si un événement grossit
  au-delà de la taille totale.

### Limites de cette version

* Testé avec l'application TimeFix et la bibliothèque python-caldav, pas avec
  les autres clients.
* Pas de partage de calendriers entre utilisateurs, d'invitations (CalDAV
  scheduling) ni de rappels côté serveur.
* Les droits d'accès sont en lecture seule : la méthode `ACL` et les rapports de
  recherche d'utilisateurs (`principal-property-search`, `expand-property`)
  n'existent pas.
* Une journée entière ou une heure sans fuseau est cherchée dans le fuseau donné
  par la requête (`timezone`, `timezone-id`) ou par le calendrier
  (`calendar-timezone`). Sans fuseau connu, la recherche est large de ±14 h : elle
  peut renvoyer quelques événements en trop, jamais en moins. Il en va de même
  pour une règle de répétition impossible à calculer.
* Un fuseau est reconnu à son nom (IANA ou Windows). La définition `VTIMEZONE`
  jointe à un événement est gardée, mais pas interprétée.

## Développement

```bash
cd backend
dotnet run --project src/TimeFix.Server          # SQLite local, admin / admin-dev-password
dotnet test                                       # tests sur SQLite
```

```bash
# Mêmes tests sur PostgreSQL (une base temporaire par classe de tests)
TIMEFIX_TEST_POSTGRES="Host=localhost;Username=postgres;Password=…" dotnet test
```

Les migrations EF Core existent pour chaque fournisseur. Après une modification
du modèle :

```bash
dotnet tool install --global dotnet-ef
cd src/TimeFix.Server
dotnet ef migrations add NomDeLaMigration --context SqliteTimeFixDbContext --output-dir Data/Migrations/Sqlite
dotnet ef migrations add NomDeLaMigration --context PostgresTimeFixDbContext --output-dir Data/Migrations/Postgres
```

Organisation du code :

```
src/TimeFix.Server/
├── CalDav/      protocole
│   ├── CalDavHandler*.cs    requêtes : propriétés, calendriers, événements, rapports
│   ├── Dav*.cs, SyncToken.cs    XML WebDAV, chemins, jetons de synchronisation
│   ├── Ics*.cs    lecture et écriture d'iCalendar : texte, composants, dates, contrôles
│   └── Calendar*.cs, OccurrenceFinder.cs…    filtres, occurrences, export, heures occupées
├── Auth/        authentification Basic, limites d'essais et de requêtes, reverse proxy
├── Users/       comptes (création, mots de passe, admin initial)
├── Api/         API JSON d'administration
├── Data/        Entity Framework Core (SQLite / PostgreSQL) et migrations
└── Program.cs   configuration, routes, commandes healthcheck et reset-password
```
