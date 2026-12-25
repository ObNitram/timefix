# TimeFix — serveur CalDAV auto-hébergé (C#)

Serveur CalDAV écrit en C# (ASP.NET Core, .NET 10), déployé avec Docker, avec
PostgreSQL ou SQLite au choix. Il stocke les calendriers des utilisateurs de
l'application TimeFix, qui s'y connecte comme à n'importe quel serveur CalDAV.

## Démarrage rapide (Docker)

### Avec PostgreSQL (recommandé à plusieurs utilisateurs)

```bash
cd backend
cp .env.example .env    # puis changer les mots de passe
docker compose up -d
```

### Avec SQLite (un seul conteneur, idéal pour un usage personnel)

```bash
cd backend
cp .env.example .env    # POSTGRES_PASSWORD est alors inutile
docker compose -f docker-compose.sqlite.yml up -d
```

Au premier démarrage, le compte administrateur défini par
`TIMEFIX_ADMIN_USERNAME` / `TIMEFIX_ADMIN_PASSWORD` est créé avec un calendrier
« Personnel ». Le serveur écoute sur le port `TIMEFIX_PORT` (8080 par défaut).

Dans l'application : **Ajouter un calendrier → Compte CalDAV**, avec l'adresse
du serveur, l'identifiant et le mot de passe.

## HTTPS

L'authentification est en HTTP Basic, comme pour tous les serveurs CalDAV : le
serveur **doit** être exposé en HTTPS derrière un reverse proxy. Exemple avec
Caddy, qui obtient le certificat automatiquement :

```
cal.exemple.fr {
    reverse_proxy localhost:8080
}
```

Mettre alors `TIMEFIX_BEHIND_PROXY=true` (pour que la limitation de débit et le
blocage anti-force brute utilisent la vraie adresse du client) et ne plus
exposer le port 8080 publiquement. Pour servir sous un sous-chemin
(`https://exemple.fr/agenda`), définir `PathBase=/agenda`.

## Gestion des comptes

Il n'y a pas d'inscription publique : l'administrateur crée les comptes avec
l'API d'administration. Chaque nouveau compte reçoit un calendrier « Personnel ».

```bash
# Créer un utilisateur
curl -u admin:MOT_DE_PASSE_ADMIN -H 'Content-Type: application/json' -d '{"username":"marie","password":"un-mot-de-passe"}' https://cal.exemple.fr/api/admin/users
```

```bash
# Lister les utilisateurs
curl -u admin:MOT_DE_PASSE_ADMIN https://cal.exemple.fr/api/admin/users
```

```bash
# Réinitialiser un mot de passe
curl -u admin:MOT_DE_PASSE_ADMIN -X PUT -H 'Content-Type: application/json' -d '{"password":"nouveau-mot-de-passe"}' https://cal.exemple.fr/api/admin/users/marie/password
```

```bash
# Supprimer un utilisateur (et ses calendriers)
curl -u admin:MOT_DE_PASSE_ADMIN -X DELETE https://cal.exemple.fr/api/admin/users/marie
```

| Méthode | Route | Accès | Rôle |
|---|---|---|---|
| `GET` | `/api/me` | utilisateur | Infos du compte et URL CalDAV |
| `PUT` | `/api/me/password` | utilisateur | Changer son mot de passe (`currentPassword`, `newPassword`) |
| `GET` | `/api/admin/users` | admin | Lister les comptes |
| `POST` | `/api/admin/users` | admin | Créer un compte (`username`, `password`, `isAdmin`) |
| `PUT` | `/api/admin/users/{username}/password` | admin | Réinitialiser un mot de passe |
| `DELETE` | `/api/admin/users/{username}` | admin | Supprimer un compte (pas le dernier admin) |

Règles : identifiant de 2 à 32 caractères (`a-z`, `0-9`, `.`, `_`, `-`),
mot de passe d'au moins 8 caractères. Après 10 échecs d'authentification en
5 minutes, l'adresse IP est bloquée temporairement.

## Configuration

Variables d'environnement (`__` sépare les niveaux) :

| Variable | Défaut | Description |
|---|---|---|
| `Database__Provider` | `Sqlite` | `Sqlite` ou `Postgres` |
| `Database__ConnectionString` | `Data Source=/data/timefix.db` | Chaîne de connexion |
| `Admin__Username` / `Admin__Password` | — | Premier administrateur, créé si la base est vide |
| `DefaultCalendarName` | `Personnel` | Nom du calendrier créé pour chaque compte |
| `ReverseProxy__Enabled` | `false` | Faire confiance à `X-Forwarded-For` / `X-Forwarded-Proto` |
| `PathBase` | — | Préfixe d'URL si servi sous un sous-chemin |
| `CalDav__MaxResourceSize` | `1000000` | Taille maximale d'un événement (octets) |
| `CalDav__MaxCalendarsPerUser` | `100` | Calendriers par compte (`0` : pas de limite) |
| `CalDav__MaxObjectsPerCalendar` | `50000` | Événements par calendrier (`0` : pas de limite) |
| `CalDav__MaxBytesPerUser` | `1000000000` | Taille totale des événements d'un compte, en octets (`0` : pas de limite) |
| `RateLimit__PermitsPerMinute` | `600` | Requêtes par minute et par adresse IP |

Les migrations de la base sont appliquées automatiquement au démarrage.

## Protocole

| URL | Ressource |
|---|---|
| `/.well-known/caldav` | Redirection vers `/dav/` (découverte, RFC 6764) |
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
* `free-busy-query` : les heures occupées d'un calendrier, sans aucun détail.

`calendar-data` accepte `expand` (les occurrences d'une série, en UTC),
`limit-recurrence-set` et le choix des composants et propriétés. Une série
impossible à développer (fuseau inconnu, plus de 5000 occurrences…) est envoyée
entière.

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
├── Auth/        authentification Basic (cache des vérifications, blocage anti-force brute)
├── Users/       comptes (création, mots de passe, admin initial)
├── Api/         API JSON d'administration
├── Data/        Entity Framework Core (SQLite / PostgreSQL) et migrations
└── Program.cs   configuration, limitation de débit, routes, healthcheck Docker
```
