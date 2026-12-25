# Linux Incident Diagnostic — v1.6.1

Script Bash de prédiagnostic des incidents système et applicatifs sous Linux. Il identifie les services, les ressources, les configurations et les pistes de panne sans réparation automatique ni redémarrage.

## Démarrage rapide

Depuis le dépôt GitHub de test :

```bash
wget -qO /tmp/diagnostic.sh https://raw.githubusercontent.com/Lonmar1/linux-incident-diagnostic/main/diagnostic.sh && bash /tmp/diagnostic.sh
```

En production, privilégier un dépôt GitLab privé, une URL RAW de version fixe et vérifiée, et contrôler le script avant son exécution. Exemple (URL à adapter) :

```bash
wget -qO /tmp/diagnostic.sh 'https://gitlab.example.org/groupe/linux-incident-diagnostic/-/raw/v1.6.1/diagnostic.sh' && less /tmp/diagnostic.sh
sudo bash /tmp/diagnostic.sh
```

Le tag doit avoir été créé au préalable. Ne pas transmettre de jeton dans l'URL ni exécuter directement un flux distant avec `wget | bash`.

## Modes de lecture

| Commande | Usage |
| --- | --- |
| `bash diagnostic.sh` | Diagnostic standard compact, avec conclusion |
| `bash diagnostic.sh --inventory` | Cartographie applicative, Compose et TLS |
| `bash diagnostic.sh --verbose` | Sorties techniques détaillées |
| `bash diagnostic.sh --inventory --deep-scan` | Cartographie avec recherche locale approfondie |
| `bash diagnostic.sh --help` | Aide |

Le mode standard effectue également la recherche applicative. Le budget d'affichage est de 72 lignes avant conclusion, avec quotas par section ; le nombre de lignes visibles dépend aussi de la largeur du terminal. Les modes spécialisés ne désactivent pas les contrôles généraux. `--deep-scan` est une option complémentaire, pas un mode d'affichage.

## Contrôles

- Système : OS, uptime, CPU, RAM, swap, charge, processus, disques, inodes, montages, limites et horloge.
- Services : systemd, applications, bases de données, supervision, services oneshot et timers.
- Réseau : interfaces, routes, sockets, pare-feu, résolution DNS et tests TCP ciblés.
- Conteneurs : Docker, Podman selon disponibilité, projets Compose et états des conteneurs.
- Incidents : journaux système/kernel, pistes dans les logs applicatifs, modifications de fichiers sous `/etc` depuis 24 h, signatures d'erreurs et conclusion.

### Cartographie applicative

Recherche des répertoires et fichiers usuels Apache (`/etc/apache2`, `/etc/httpd`), Nginx, HAProxy, PHP, PostgreSQL, MariaDB/MySQL, Redis, Tomcat, WildFly/JBoss et Spring Boot. Détection de certains chemins Java actifs (JAR/WAR et paramètres connus) et propriétés systemd sélectionnées (`FragmentPath`, `WorkingDirectory`, `EnvironmentFiles`). Un fichier candidat ne prouve pas son utilisation effective.

### Docker Compose

Exploitation des labels Compose des conteneurs et de `docker compose ls --all` lorsque disponibles. Recherche sur `/` et les montages locaux reconnus (ext2/3/4, XFS, Btrfs, ZFS, F2FS), indépendamment de `/opt`. Noms standards et variantes commençant par `compose` ou `docker-compose`, extensions YAML/YML. Un fichier trouvé ne signifie pas qu'un projet est déployé. Certains répertoires techniques sont exclus.

### Certificats TLS

Recherche prioritaire dans `/etc/letsencrypt`, `/etc/tls`, `/etc/pki/tls`, `/etc/certs`, `/etc/ssl`, ainsi que d'autres chemins usuels et candidats de la recherche locale. Inventaire X509 (PEM/DER), dates d'expiration, empreintes SHA256, doublons, liens cassés, références textuelles Apache/Nginx/HAProxy et sondes TLS locales sur 443 ou explicites. Les keystores P12/PFX/JKS/JCEKS/keystore sont localisés mais non ouverts.

Les certificats archivés ou références non confirmées sont informatifs. Une absence de TLS n'est pas en soi une panne. Une empreinte identique ne prouve pas le chemin effectivement chargé ; la chaîne, le SAN, la confiance et la correspondance avec la clé privée ne sont pas validés par cet audit.

## Options de ciblage

| Option | Fonction |
| --- | --- |
| `--service NOM` | Service systemd |
| `--url URL` | Requête HTTP(S), sans identifiants, query ni fragment |
| `--host HOTE` | Résolution d'une dépendance |
| `--port PORT` | Test TCP, nécessite `--host` |
| `--path CHEMIN` | Vérification d'un chemin local |
| `--tls HOTE:PORT` | Sonde TLS avec SNI, répétable (DNS/IPv4) |
| `--cert-dir CHEMIN` | Répertoire supplémentaire existant, absolu, répétable |
| `--since DUREE` | Fenêtre journalctl, défaut `2 hours ago` |
| `--output FICHIER` | Nouveau fichier de rapport, ne pas utiliser un fichier existant |

```bash
bash diagnostic.sh --service nginx --url https://application.example.org/health
bash diagnostic.sh --host db.example.org --port 5432
bash diagnostic.sh --tls application.example.org:443 --cert-dir /data/certificats
bash diagnostic.sh --since '24 hours ago'
```

## Lecture du résultat

Commencer par `CONCLUSION / LIMITES` : alertes, preuves disponibles et pistes d'investigation. `[ALERTE]` signale une anomalie, `[ATTENTION]` un point à qualifier, `[NON_TESTE]` un contrôle indisponible ou partiel, `[INFO]` un contexte et `[OK]` un résultat ponctuel. Le rapport technique est créé par défaut dans `/tmp/diagnostic-<serveur>-XXXXXXXX.txt` avec permissions restrictives. Consulter le chemin exact affiché en fin d'exécution.

## Prérequis, sécurité et limites

Bash, utilitaires GNU/Linux usuels (notamment coreutils, findutils, procps, util-linux, iproute2). Les contrôles spécialisés dépendent de systemd, OpenSSL, curl, Docker/Podman et des outils présents. Aucun paquet n'est installé automatiquement. Root est recommandé pour une visibilité suffisante.

La recherche locale est bornée à 15 secondes et profondeur 12 (120 secondes et profondeur 100 en deep-scan) ; l'inventaire TLS a ses propres limites, dont 150 candidats (500 en deep-scan). Ces durées ne constituent pas une limite globale d'exécution. Les montages distants, chemins exclus, fichiers inaccessibles ou noms atypiques peuvent échapper à la recherche. Les journaux applicatifs texte ne sont pas filtrés par date de ligne. Les mesures de ressources sont ponctuelles ; les signatures d'erreur sont heuristiques. Aucun diagnostic métier exhaustif ni validation des dépendances distantes n'est garanti.

Le script ne modifie volontairement ni configuration ni service, mais écrit un rapport, effectue des lectures et peut envoyer des requêtes réseau (notamment GET HTTP). Utiliser uniquement des URL de santé autorisées et sans effet de bord. Les rapports peuvent contenir des informations sensibles issues des journaux, chemins et processus : relire et expurger avant partage.

## Compatibilité et état des tests

Cible : Debian et RHEL. Les versions précédentes ont été testées sur des VM Debian 13 ; la V1.6 finale reste à valider sur ces VM, ainsi que sur RHEL, Docker, Java et TLS actif. Ne pas assimiler une validation syntaxique à une qualification de production.

Voir `MODE_OPERATOIRE.txt` pour la procédure courte et `CHANGELOG.txt` pour l'historique.

## Qualification v1.6.1

Le quota standard est souple : les informations prioritaires et les anomalies
peuvent le depasser. Les CA systeme sont exclues du scan TLS generique, mais
les certificats references par une configuration restent controles. Les
alertes TLS de meme cible logique et empreinte sont regroupees; les sondes
restent distinctes. Un code Docker non nul est une attention, car un arret
volontaire reste possible. Les chemins de configuration ne prouvent pas leur
activation. RHEL et la regression sur VM Debian restent a qualifier.
