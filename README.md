# TimeFix

Clone mobile de Google Calendar.

| Dossier | Contenu | État |
|---|---|---|
| [`flutter/`](flutter/README.md) | Application mobile Android / iOS (Flutter) : planning, jour, 3 jours, semaine, mois ; calendriers locaux, iCal, Google et CalDAV | ✅ |
| [`backend/`](backend/README.md) | Serveur CalDAV auto-hébergé en C# (ASP.NET Core), Docker, PostgreSQL ou SQLite | ✅ |

Démarrage rapide du serveur :

```bash
cd backend
cp .env.example .env    # puis remplir les deux mots de passe (openssl rand -hex 16)
docker compose up -d
```

Le serveur n'est alors joignable que depuis la même machine, sans HTTPS. Pour
l'utiliser avec un téléphone, suivre la partie
[HTTPS](backend/README.md#https) : avec un nom de domaine, deux lignes à changer
dans `.env` suffisent. Puis, dans l'application : **Ajouter un
calendrier → Serveur TimeFix ou CalDAV**.

Voir [flutter/README.md](flutter/README.md) et [backend/README.md](backend/README.md).
