# Linux Incident Diagnostic

Script Bash de prediagnostic d'incident sur serveurs Linux Debian / RHEL.

## Objectif

Identifier rapidement les pannes systeme evidentes, collecter des faits,
et cibler un service, une URL, une connexion TCP ou un chemin disque.
Ce script ne constitue PAS un test fonctionnel de l'application.

## Installation GitLab

Creer un depot GitLab (idealement prive), y ajouter `diagnostic.sh` et `README.md`.
Utiliser la **Raw URL** de `diagnostic.sh` sur une branche ou un tag de confiance.

Telechargement controle :

```bash
wget -qO /tmp/diagnostic.sh 'https://gitlab.example.org/groupe/linux-incident-diagnostic/-/raw/v1.0.0/diagnostic.sh'
less /tmp/diagnostic.sh
sudo bash /tmp/diagnostic.sh --service nginx --url https://app.example.org/health
```

Ne pas utiliser `wget -qO- URL | bash` en production : cela execute directement
un script distant modifiable, sans possibilite de controle prealable.
Si GitLab requiert un jeton, preferer un deploy token ou un mecanisme de
telechargement autorise avec les autorisations minimales ; ne pas passer
un jeton en clair dans l'URL, dans l'historique shell ou dans les logs.

## Exemples

```bash
sudo bash diagnostic.sh
sudo bash diagnostic.sh --service apache2 --url https://web.example.org/health
sudo bash diagnostic.sh --service nginx --host db.example.org --port 5432
sudo bash diagnostic.sh --path /var/lib/app --since '30 minutes ago'
sudo bash diagnostic.sh --output /root/rapport-incident.txt
```

`--url` refuse les URL avec userinfo, parametres query ou fragment pour limiter
les fuites de secrets. Le script ne force pas de certificat TLS non valide.

## Sortie et interpretation

- `[ALERTE]` : fait anormal ou a qualifier (ex: service cible inactif).
- `[ATTENTION]` : contexte pouvant expliquer une panne, sans preuve suffisante.
- `[NON TESTE]` : controle indisponible ou outil manquant.
- `[OK]` : controle ponctuel uniquement, non une validation metier.

Un rapport horodate en mode 600 est cree dans `/tmp` par defaut.
Ce rapport peut contenir des IP, chemins, noms de services, sorties `ps`,
ainsi que des extraits de logs contenant potentiellement des identifiants.
Verifier/expurger avant partage dans un ticket GLPI.

## Couverture

Systeme: OS, uptime, kernel, disque, inode, montages, RO, RAM, swap,
pressure stall, load, CPU, top processus, vmstat, systemd, timers, journaux,
interfaces IP, routes, DNS, sockets, firewall (etat), SELinux, Docker,
Podman (contexte courant), chronologie, limites systeme.

Cible: systemd, URL HTTP(S), connectivite TCP, chemin local.

## Limites

- Les bases de donnees, API metier, files de messages, LDAP, authentification,
  certificats entre services, NFS fige, et flux d'une VIP ne sont pas valides
  sans test adapte.
- La charge est instantanee, elle ne remplace pas l'historique Grafana/Zabbix.
- Les conteneurs rootless Podman d'autres utilisateurs ne sont pas parcourus.
- Une unite systemd inactive peut etre normale.
- Les journaux sont limites ; une fuite de secrets y reste possible.
- Des commandes de consultation sollicitent legerement la machine ; utiliser
  avec discernement pendant une saturation critique.
- Aucune alteration volontaire, aucun redemarrage, aucun appel a des API
  applicatives d'ecriture.

## Version

1.0.0 — socle de prediagnostic et controles cibles.
