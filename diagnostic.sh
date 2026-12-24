#!/usr/bin/env bash
# Linux Incident Diagnostic v1.3 - Debian/RHEL - audit en lecture seule
set -u
set -o pipefail
export LC_ALL=C
umask 077
DIAG_VERSION='1.3.0'
VERBOSE=0
TLS_TARGETS=()
CERT_ROOTS=()
SUMMARY=()
SERVICE='' URL='' HOST='' PORT='' CHECK_PATH='' SINCE='2 hours ago' OUT='' 
WARNINGS=() ; FINDINGS=() ; SKIPPED=()
usage() {
cat <<'HELP'
Usage: bash diagnostic.sh [options]
  --service NOM        Service systemd a diagnostiquer (ex: nginx)
  --url URL            URL HTTP(S) a tester (sans identifiant/token/query)
  --host HOTE          Nom DNS ou adresse IP de la dependance a tester
  --port PORT          Port TCP distant (avec --host)
  --path CHEMIN        Chemin local a verifier (ex: /var/lib/app)
  --since '2 hours ago' Fenetre journalctl, par defaut 2 heures
  --output FICHIER     Emplacement du rapport (defaut: /tmp/...)
  --tls HOTE:PORT      Certificat presente avec SNI (repetable)
  --cert-dir CHEMIN    Repertoire supplementaire de certificats (repetable)
  --verbose            Affiche aussi les commandes et sorties brutes
  --help               Affiche l'aide
Exemples:
  sudo bash diagnostic.sh
  sudo bash diagnostic.sh --service nginx --url https://application.example.org/health
  sudo bash diagnostic.sh --host db.example.org --port 5432 --path /var/lib/app
N'effectue aucune reparation, modification de configuration ni redemarrage.
Rapport confidentiel (journaux, noms internes, processus, adresses).
HELP
}
fail(){ printf 'Erreur : %s\n' "$*" >&2; exit 2; }
while (($#)); do
 case "$1" in
   --service|--url|--host|--port|--path|--since|--output)
     (($# >= 2)) || fail "Valeur manquante pour $1"
     case "$1" in
       --service) SERVICE="$2";; --url) URL="$2";; --host) HOST="$2";;
       --port) PORT="$2";; --path) CHECK_PATH="$2";; --since) SINCE="$2";; --output) OUT="$2";;
     esac; shift 2;;
   --tls|--cert-dir)
     (($# >= 2)) || fail "Valeur manquante pour $1"
     if [[ "$1" == --tls ]]; then [[ "$2" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*:[0-9]{1,5}$ ]] || fail "Cible TLS invalide"; TLS_TARGETS+=("$2"); else [[ "$2" == /* && -d "$2" ]] || fail "Repertoire invalide"; CERT_ROOTS+=("$2"); fi; shift 2;;
   --verbose) VERBOSE=1; shift;;
   --help|-h) usage; exit 0;;
   *) fail "Option inconnue: $1";;
 esac
done
[[ -z "$PORT" || "$PORT" =~ ^[0-9]{1,5}$ ]] || fail 'Port invalide'
if [[ -n "$PORT" ]]; then ((10#$PORT >= 1 && 10#$PORT <= 65535)) || fail 'Port hors plage'; [[ -n "$HOST" ]] || fail '--port requiert --host'; fi
[[ -z "$SERVICE" || "$SERVICE" =~ ^[a-zA-Z0-9_.@:-]+$ ]] || fail 'Service invalide'
[[ -z "$HOST" || "$HOST" != -* ]] || fail 'Hote invalide'
if [[ -n "$URL" ]]; then
 [[ "$URL" =~ ^https?://[^[:space:]]+$ ]] || fail 'URL HTTP(S) invalide'
 [[ "$URL" != *'@'* && "$URL" != *'?'* && "$URL" != *'#'* ]] || fail 'Ne pas fournir identifiants, query ou fragment dans URL'
fi
[[ -z "$OUT" || "$OUT" != -* ]] || fail 'Chemin de rapport invalide'
if [[ -z "$OUT" ]]; then
 OUT="$(mktemp "/tmp/diagnostic-$(hostname -s 2>/dev/null | tr -cd 'A-Za-z0-9_.-')-XXXXXXXX.txt")" || fail 'Impossible de creer le rapport'
else
 (umask 077; set -o noclobber; : > "$OUT") || fail 'Impossible d ecrire le rapport'; chmod 600 "$OUT" 2>/dev/null || true
fi
exec 3>&1
exec >>"$OUT" 2>&1
if ((VERBOSE)); then exec > >(tee -a "$OUT" >&3) 2>&1; fi
color=0; [[ -t 3 && -z "${NO_COLOR:-}" ]] && color=1
human(){ local status="$1"; shift; local c=36; case "$status" in OK) c=32;; ALERTE) c=31;; ATTENTION) c=33;; esac
 if ((color)); then printf '\033[%sm[%-10s]\033[0m %s\n' "$c" "$status" "$*" >&3; else printf '[%-10s] %s\n' "$status" "$*" >&3; fi
}
brief(){ SUMMARY+=("$*"); if ((!VERBOSE)); then human INFO "$*"; fi; }

has(){ command -v "$1" >/dev/null 2>&1; }
header(){ if ((!VERBOSE)); then printf '\n--- %s ---\n' "$1" >&3; fi; printf '\n========== %s ==========\n' "$1"; }
note(){ FINDINGS+=("$*"); printf '[ALERTE] %s\n' "$*"; }
warn(){ WARNINGS+=("$*"); printf '[ATTENTION] %s\n' "$*"; }
skip(){ SKIPPED+=("$*"); printf '[NON TESTE] %s\n' "$*"; }
run(){ printf '\n$'; printf ' %q' "$@"; printf '\n'; if has timeout; then timeout 8s "$@" || true; else "$@" || true; fi; }
show_limited(){ local lines="$1"; shift; if has timeout; then timeout 8s "$@" 2>&1 | head -n "$lines" || true; else "$@" 2>&1 | head -n "$lines" || true; fi; }
header 'CONTEXTE'
printf 'Version: %s | Date: %s | Hostname: %s | UID: %s\n' "$DIAG_VERSION" "$(date -Is)" "$(hostname -f 2>/dev/null || hostname)" "$EUID"
printf 'Rapport: %s\n' "$OUT"
[[ "$EUID" == 0 ]] || warn 'Sans root: journaux, sockets et certains diagnostics potentiellement incomplets'
[[ -r /etc/os-release ]] && { . /etc/os-release; printf 'OS: %s\n' "${PRETTY_NAME:-inconnu}"; }
brief "Version $DIAG_VERSION | $(hostname -f 2>/dev/null || hostname) | ${PRETTY_NAME:-Linux} | $(uptime -p)"
run uname -r
run uptime
run who -b
header 'STOCKAGE ET MONTAGES'
run df -hPT
if disk=$(timeout 8s df -hPT -x tmpfs -x devtmpfs 2>&1); then
 while IFS= read -r line; do status=OK; use=$(awk '{print $2}' <<< "$line"); use=${use%\%}; [[ "$use" =~ ^[0-9]+$ ]] && { if ((use>=90)); then status=ALERTE; elif ((use>=80)); then status=ATTENTION; warn "Disque a surveiller: $line"; fi; }; if ((!VERBOSE)); then human "$status" "$line"; fi; done < <(printf '%s\n' "$disk" | awk 'NR>1 {printf "%-20s %5s | total %s | libre %s\n",$7,$6,$3,$5}')
else skip 'Lecture des disques incomplete'; fi
run df -iP
if has findmnt; then run findmnt -rn -o TARGET,SOURCE,FSTYPE,OPTIONS; fi
while read -r use mount; do
  [[ "$use" =~ ^[0-9]+$ ]] || continue
  ((use >= 90)) && note "Occupation disque >=90%: $mount ($use%)"
done < <(timeout 8s df -P 2>/dev/null | awk 'NR>1 {gsub(/%/,"",$5); print $5, $6}')
while read -r use mount; do
  [[ "$use" =~ ^[0-9]+$ ]] || continue
  ((use >= 90)) && note "Occupation inodes >=90%: $mount ($use%)"
done < <(timeout 8s df -iP 2>/dev/null | awk 'NR>1 {gsub(/%/,"",$5); print $5, $6}')
if has findmnt; then
  while IFS='|' read -r mount opts; do
    [[ ",$opts," == *,ro,* ]] && warn "Montage en lecture seule: $mount"
  done < <(findmnt -rn -t xfs,ext4,ext3,btrfs,nfs,nfs4,cifs -o TARGET,OPTIONS -P 2>/dev/null | sed -n 's/^TARGET="\([^"]*\)" OPTIONS="\([^"]*\)".*/\1|\2/p')
fi
if [[ -n "$CHECK_PATH" ]]; then
 if [[ -e "$CHECK_PATH" ]]; then
  run stat -c '%A %U:%G %n' -- "$CHECK_PATH"
  has namei && run namei -l -- "$CHECK_PATH"
  has findmnt && run findmnt -T "$CHECK_PATH"
 else note "Chemin absent: $CHECK_PATH"; fi
fi
header 'CPU / RAM / SWAP / PROCESSUS'
run free -h
brief "$(free -h | awk '/^Mem:/ {print "RAM: " $7 " disponibles / " $2} /^Swap:/ {print "Swap: " $3 " utilises / " $2}' | paste -sd ';' -)"
brief "Charge (1/5/15 min): $(cut -d' ' -f1-3 /proc/loadavg) | CPU: $(nproc)"
cpu_sample(){ awk '/^cpu / {for(i=2;i<=9;i++) t+=$i; print t,$5+$6; exit}' /proc/stat; }
read -r t1 i1 < <(cpu_sample); sleep 1; read -r t2 i2 < <(cpu_sample)
if ((t2>t1)); then
 cpu=$((100*(t2-t1-i2+i1)/(t2-t1))); brief "CPU utilise: $cpu% (echantillon 1 seconde)"; ((cpu>=90)) && warn "CPU >=90% sur un echantillon"; fi
brief "$(awk '/MemTotal:/ {t=$2} /MemAvailable:/ {a=$2} /SwapTotal:/ {s=$2} /SwapFree:/ {f=$2} END {if(t) printf "RAM utilisee: %.0f%%",100*(t-a)/t; if(s) printf " | Swap utilisee: %.0f%%",100*(s-f)/s; else printf " | Swap absente"}' /proc/meminfo)"
run cat /proc/pressure/cpu
run cat /proc/pressure/memory
run cat /proc/pressure/io
run cat /proc/loadavg
run ps -eo pid,ppid,stat,%cpu,%mem,comm --sort=-%cpu
run ps -eo pid,ppid,stat,%cpu,%mem,comm --sort=-%mem
if has vmstat; then run vmstat 1 2; fi
mem_avail=$(awk '/MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null || true)
mem_total=$(awk '/MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || true)
if [[ "$mem_avail" =~ ^[0-9]+$ && "$mem_total" =~ ^[0-9]+$ ]] && ((mem_total > 0)); then
 mem_pct=$((100*mem_avail/mem_total))
 ((mem_pct < 10)) && note "Memoire disponible <10% ($mem_pct%)"
fi
interpret(){
 local logs="$1" pattern explanation action
 while IFS='|' read -r pattern explanation action; do
   if grep -Eiq "$pattern" <<< "$logs"; then
     brief "Piste: $explanation | $action"
     printf 'Signature: %s\n' "$pattern"
   fi
 done <<'SIGNATURES'
203/EXEC|Executable absent ou inaccessible|Verifier ExecStart, droits et interpreteur
200/CHDIR|Repertoire de travail inaccessible|Verifier WorkingDirectory
Permission denied|Acces refuse|Verifier droits, ACL et SELinux
No space left on device|Espace ou inodes epuises|Verifier df -h et df -i
Address already in use|Conflit de port|Verifier ss -lntup
Connection refused|Connexion rejetee|Verifier ecoute et service distant
Connection timed out|Connexion trop lente ou filtree|Verifier route, firewall et dependance
Out of memory|Pression memoire ou OOM|Verifier journal kernel et limites cgroup
Certificate has expired|Certificat expire|Comparer certificat configure et presente
Too many open files|Limite de descripteurs|Verifier limites du processus
Read-only file system|Montage en lecture seule|Verifier findmnt et journal kernel
Access denied for user|Authentification BDD refusee|Verifier compte et autorisations
SIGNATURES
}
header 'SYSTEMD / SERVICES / TIMERS' 
if has systemctl && [[ -d /run/systemd/system ]]; then
 run systemctl is-system-running
 brief "Etat systemd: $(timeout 8s systemctl is-system-running 2>/dev/null || true)"
 run systemctl --no-pager --plain --failed
 printf '\nServices actifs (max 80):\n'
 show_limited 83 systemctl --no-pager --plain list-units --type=service --state=running
 printf '\nTimers (max 40):\n'
 show_limited 43 systemctl --no-pager --plain list-timers --all
 # Inventaire des unites connues et locales, sans demarrer de service.
 if inventory=$(timeout 8s systemctl list-unit-files --type=service --no-legend --no-pager --plain 2>&1) && loaded=$(timeout 8s systemctl list-units --all --type=service --no-legend --no-pager --plain 2>&1); then
 printf '\nInventaire des services installes:\n%s\n' "$inventory"
 declare -A groups=()
 while read -r unit enabled; do
   [[ "$unit" == *.service && "$unit" != *@.service ]] || continue
   [[ "$enabled" != alias ]] || continue
   case "$unit" in
     apache*|httpd*|nginx*|haproxy*|caddy*|traefik*|tomcat*|php*fpm*|gunicorn*|uvicorn*|nodejs*|postgresql*|mariadb*|mysql*|mongod*|oracle*|redis*|memcached*|rabbitmq*|kafka*|docker*|podman*|containerd*|zabbix*|prometheus*|grafana*|alloy*|node-exporter*|ssh*|cron*|chrony*|snmpd*|firewalld*|fail2ban*) ;;
     *) [[ -f "/etc/systemd/system/$unit" || -f "/usr/local/lib/systemd/system/$unit" ]] || continue;;
   esac
   state=$(awk -v u="$unit" '$1==u {print $3 "/" $4; exit}' <<< "$loaded")
   state=${state:-inactive/non-charge}
   case "$state" in active/running) status=OK;; active/exited) status=INFO;; failed/*) status=ALERTE;; *) status=INFO;; esac
   case "$unit" in
     postgresql*|mariadb*|mysql*|mongod*|oracle*|redis*) group='BASES DE DONNEES / CACHE';;
     ssh*|cron*|chrony*|snmpd*|firewalld*|fail2ban*) group='SYSTEME';;
     zabbix*|prometheus*|grafana*|alloy*|node-exporter*) group='SUPERVISION';;
     docker*|podman*|containerd*) group='CONTENEURS';;
     *) group='APPLICATIONS';;
   esac
   if [[ "$state" == inactive/* && "$enabled" == static ]]; then
     kind=$(timeout 3s systemctl show -p Type --value "$unit" 2>/dev/null || true)
     [[ "$kind" != oneshot ]] || state='oneshot/inactif (normal hors execution)'
   fi
   groups[$group]+="$status|$unit | $state | $enabled"$'\n'
   printf '%s | %s | %s\n' "$unit" "$state" "$enabled"
 done < <( { printf '%s\n' "$inventory" | awk '{print $1,$2}'; printf '%s\n' "$loaded" | awk '$1 ~ /@.+\.service$/ {print $1,"instance"}'; } | sort -k1,1 -u)
 for group in 'APPLICATIONS' 'BASES DE DONNEES / CACHE' 'SYSTEME' 'SUPERVISION' 'CONTENEURS'; do
   [[ -n "${groups[$group]:-}" ]] || continue
   header "$group"
   while IFS='|' read -r status line; do [[ -n "$status" ]] && { printf '%s | %s\n' "$status" "$line"; if ((!VERBOSE)); then human "$status" "$line"; fi; }; done <<< "${groups[$group]}"
 done
 if timers=$(timeout 8s systemctl list-timers --all --no-pager --no-legend 2>/dev/null); then
   while IFS= read -r line; do [[ -n "$line" ]] && brief "Timer: $line"; done < <(printf '%s\n' "$timers" | awk 'NF && $NF ~ /\.service$/ {print}' | head -n 15)
 fi
 else skip 'Inventaire systemd indisponible'; fi
 if failed=$(timeout 8s systemctl --no-legend --plain --failed --type=service 2>&1); then
 while read -r unit rest; do
   [[ "$unit" == *.service ]] || continue
   note "Service en echec: $unit"
   run systemctl show "$unit" -p Result -p ExecMainCode -p ExecMainStatus -p NRestarts
   if logs=$(timeout 8s journalctl -u "$unit" --since "$SINCE" --no-pager -n 25 -o short-iso 2>&1); then
     printf '%s\n' "$logs"; while IFS= read -r line; do brief "$line"; done < <(printf '%s\n' "$logs" | tail -n 5)
   else skip "Journal inaccessible: $unit"; fi
   interpret "${logs:-}"
   brief "Investigation: journalctl -u $unit -n 100 --no-pager"
 done <<< "$failed"
 else skip 'Liste des services en echec inaccessible'; fi
 if [[ -n "$SERVICE" ]]; then
   unit="$SERVICE"; [[ "$unit" == *.service ]] || unit="${unit}.service"
   state=$(systemctl show -p ActiveState --value "$unit" 2>/dev/null || true)
   if [[ -z "$state" ]]; then warn "Service introuvable/inaccessible: $unit"
   elif [[ "$state" != active ]]; then note "Service cible $unit: ActiveState=$state"
   else brief "Service cible $unit actif"; fi
   run systemctl show "$unit" -p LoadState -p ActiveState -p SubState -p Result -p NRestarts -p ExecMainStatus -p MainPID
   printf '\nJournal service cible (max 60 lignes):\n'
   show_limited 60 journalctl --no-pager --since "$SINCE" -u "$unit" -n 60 -o short-iso
 fi
else skip 'systemd non disponible'; if ((!VERBOSE)); then human NON_TESTE 'systemd non disponible'; fi; fi
header 'RESEAU / SOCKETS / FIREWALL'
has ip && { brief "Interfaces: $(ip -br addr | awk '$1!="lo" {print $1 " " $2 " " $3}' | paste -sd ";" -)"; run ip -br addr; run ip route; run ip -6 route; }
has ss && { if sockets=$(timeout 8s ss -H -lntp 2>&1); then
 while IFS= read -r line; do brief "$line"; done < <(printf '%s\n' "$sockets" | awk 'NF {p=$6; sub(/^users:\(\("/,"",p); sub(/".*/,"",p); print "TCP " $4 " | " p}' | sort -u | head -n 25)
 else skip 'Sockets TCP indisponibles'; fi; printf '\nSockets TCP en ecoute:\n'; show_limited 100 ss -lntp; printf '\nStatistiques sockets:\n'; run ss -s; }
if has resolvectl; then show_limited 60 resolvectl status; elif [[ -r /etc/resolv.conf ]]; then run cat /etc/resolv.conf; fi
if has firewall-cmd; then brief "Firewalld: $(timeout 8s firewall-cmd --state 2>/dev/null || true)"; run firewall-cmd --state; run firewall-cmd --get-active-zones
elif has ufw; then run ufw status
elif has nft; then printf '[INFO] nftables present; regles non affichees (sensibilite/volume)\n'; fi
if has getenforce; then run getenforce; fi
if [[ -n "$HOST" ]]; then
 if has getent; then
   if dns=$(timeout 8s getent ahosts "$HOST") && [[ -n "$dns" ]]; then printf '%s\n' "$dns" | head -n 6; brief "Resolution DNS: $HOST OK"; printf '[INFO] Verification DNS effectuee\n'; else note "Resolution DNS impossible: $HOST"; fi
 fi
 if [[ -n "$PORT" ]]; then
   if has timeout && timeout 4s bash -c 'exec 9<>/dev/tcp/$1/$2' _ "$HOST" "$PORT" 2>/dev/null; then
     brief "TCP $HOST:$PORT accessible"
   else note "Connexion TCP impossible: $HOST:$PORT (DNS/filtrage/ecoute/route possibles)"; fi
 fi
fi
if [[ -n "$URL" ]]; then
 if has curl; then
   printf '\nRequete HTTP cible:\n'
   curl_result=$(curl --silent --show-error --location --max-redirs 3 --connect-timeout 4 --max-time 12 --output /dev/null --write-out 'code=%{http_code} ip=%{remote_ip} temps=%{time_total}s tls=%{ssl_verify_result}\n' -- "$URL" 2>&1); rc=$?
   printf '%s\n' "$curl_result"
   if ((rc != 0)); then note "Echec HTTP/TLS reseau, curl rc=$rc"
   else
     http_code=$(printf '%s' "$curl_result" | sed -n 's/^code=\([0-9][0-9][0-9]\).*/\1/p' | head -1)
     if [[ "$http_code" =~ ^[0-9]{3}$ ]] && ((10#$http_code >= 500)); then note "HTTP $http_code (erreur serveur)"
     elif [[ "$http_code" =~ ^[0-9]{3}$ ]] && ((10#$http_code >= 400)); then warn "HTTP $http_code (selon route et authentification, pas necessairement panne)"
     else brief "HTTP $http_code : reponse recue, fonctionnalite non garantie"; fi
   fi
 else skip 'curl absent'; fi
fi
header 'CONTAINERS'
if has docker; then
 if has timeout && timeout 6s docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then
  brief 'Docker daemon accessible'
  show_limited 80 docker ps -a --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
  while IFS='|' read -r name status; do
    [[ -z "$name" ]] && continue
    brief "Docker: $name | $status"
    if [[ "$status" == *unhealthy* || "$status" == Exited* || "$status" == Restarting* || "$status" == Dead* ]]; then note "Conteneur Docker: $name ($status)"; fi
  done < <(timeout 6s docker ps -a --format '{{.Names}}|{{.Status}}' 2>/dev/null || true)
 else warn 'Docker installe mais daemon inaccessible ou droits insuffisants'; fi
else brief 'Docker non installe (non applicable)'; fi
if has podman; then
 printf '\nPodman (contexte utilisateur courant, max 60):\n'
 show_limited 63 podman ps -a --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
fi
header 'DOCKER COMPOSE / PROJETS'
if has docker && timeout 6s docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then
 if projects=$(timeout 8s docker ps -a --filter label=com.docker.compose.project --format '{{.Label "com.docker.compose.project"}} | {{.Label "com.docker.compose.project.working_dir"}} | {{.Label "com.docker.compose.project.config_files"}}' 2>&1); then
   printf '%s\n' "$projects"; while IFS= read -r line; do [[ -n "$line" ]] && brief "$line"; done < <(printf '%s\n' "$projects" | sort -u)
 else skip 'Labels Compose indisponibles'; fi
fi
# Recherche bornee, sans traverser les montages ni suivre les liens.
roots=(); for d in /opt /srv /etc /home /root /var/www /usr/local; do [[ -d "$d" ]] && roots+=("$d"); done
if ((${#roots[@]})); then
 files=$(timeout 10s find "${roots[@]}" -xdev -maxdepth 7 \( -type d \( -name .git -o -name node_modules -o -name .venv -o -name vendor \) -prune \) -o \( -type f \( -name compose.yml -o -name compose.yaml -o -name docker-compose.yml -o -name docker-compose.yaml \) -print \) 2>/dev/null); rc=$?
 printf '%s\n' "$files"
 if [[ -n "$files" ]]; then while IFS= read -r line; do brief "Fichier trouve (deploiement non confirme): $line"; done < <(printf '%s\n' "$files" | head -n 30); else brief 'Aucun fichier Compose standard trouve dans les chemins recherches'; fi
 ((rc==0)) || skip 'Recherche Compose partielle (delai ou droits)'
fi
header 'CERTIFICATS TLS / SSL'
if has openssl; then
 declare -A cert_seen=() cert_ref=() cert_fp=() cert_end=()
 cert_count=0
 cert_info(){
   local file="$1" data fp end days status now epoch real
   real=$(readlink -f -- "$file" 2>/dev/null) || return
   [[ -f "$real" && -r "$real" ]] || return
   [[ -z "${cert_seen[$real]:-}" ]] || return
   cert_seen[$real]=1
   data=$(timeout 3s openssl x509 -in "$real" -noout -subject -issuer -enddate -fingerprint -sha256 2>/dev/null) || data=$(timeout 3s openssl x509 -inform DER -in "$real" -noout -subject -issuer -enddate -fingerprint -sha256 2>/dev/null) || return
   fp=$(sed -n 's/.*Fingerprint=//p' <<< "$data")
   end=$(sed -n 's/^notAfter=//p' <<< "$data")
   epoch=$(date -d "$end" +%s 2>/dev/null) || return
   now=$(date +%s); days=$(( (epoch-now)/86400 )); status=OK
   ((epoch<=now)) && status=EXPIRE
   if ((epoch>now && days<=30)); then status=BIENTOT; fi
   cert_fp[$real]="$fp"; cert_end[$real]="$end"; ((cert_count+=1))
   printf '%s | %s | %s\n%s\n' "$status" "$real" "$days jours" "$data"
   if [[ -n "${cert_ref[$real]:-}" ]]; then
     brief "CONFIG: $file | $status | $end | ${cert_ref[$real]}"
     [[ "$status" == OK ]] || warn "Certificat reference ($status): $file (usage effectif a confirmer)"
   elif [[ "$status" != OK ]]; then brief "DISQUE: $file | $status | $end (usage non confirme)"
   else brief "DISQUE: $file | valide jusqu'au $end"; fi
 }
 # Directives textuelles usuelles; jamais afficher les cles ou le contenu des PEM.
 config_roots=(); for d in /etc/apache2 /etc/httpd /etc/nginx /etc/haproxy; do [[ -d "$d" ]] && config_roots+=("$d"); done
 if ((${#config_roots[@]})); then
   refs=$(timeout 8s grep -rIHnE '^[[:space:]]*(SSLCertificateFile|ssl_certificate|bind)[[:space:]]' "${config_roots[@]}" 2>/dev/null); rc=$?
   ((rc<=1)) || skip 'Recherche directives TLS partielle'
   while IFS= read -r line; do
     [[ -n "$line" ]] || continue
     loc=${line%%:*}; rest=${line#*:}; lineno=${rest%%:*}; directive=${rest#*:}
     path=$(awk '{if(tolower($1)=="sslcertificatefile" || $1=="ssl_certificate") print $2; else if($1=="bind") for(i=2;i<NF;i++) if($i=="crt") {print $(i+1);break}}' <<< "$directive")
     path=${path%\;}; path=${path%\"}; path=${path#\"}
     [[ -n "$path" ]] || continue
     if [[ "$path" != /* || "$path" == *'$'* ]]; then brief "Directive non resolue: $loc:$lineno"; continue; fi
     if [[ -f "$path" ]]; then real=$(readlink -f -- "$path"); cert_ref[$real]="${cert_ref[$real]:-} $loc:$lineno"
     else brief "Reference a verifier: $loc:$lineno -> $path (absent ou repertoire)"; fi
   done <<< "$refs"
 fi
 for file in "${!cert_ref[@]}"; do cert_info "$file"; done
 roots_tls=(); for d in /etc/ssl /etc/pki /etc/letsencrypt /etc/apache2 /etc/httpd /etc/nginx /etc/haproxy /opt /srv /var/www "${CERT_ROOTS[@]}"; do [[ -d "$d" ]] && roots_tls+=("$d"); done
 if ((${#roots_tls[@]})); then
   files_tls=$(timeout 10s find "${roots_tls[@]}" -xdev -maxdepth 7 \( -type d \( -name .git -o -name node_modules -o -name .venv -o -name vendor -o -name private -o -name certs -path /etc/ssl/certs -o -name ca-trust \) -prune \) -o \( \( -type f -o -type l \) \( -iname '*.crt' -o -iname '*.cer' -o -iname '*.pem' -o -iname '*.der' -o -iname '*.p12' -o -iname '*.pfx' -o -iname '*.jks' \) -print \) 2>/dev/null); rc=$?
   ((rc==0)) || skip 'Inventaire TLS partiel (delai ou droits)'
   scanned=0
   while IFS= read -r file; do
     [[ -n "$file" ]] || continue
     ((scanned+=1)); if ((scanned>150)); then skip 'Inventaire TLS limite a 150 candidats'; break; fi
     case "$file" in *.p12|*.pfx|*.jks) brief "Keystore: $file (non ouvert, mot de passe possible)";; *) cert_info "$file";; esac
   done <<< "$files_tls"
 fi
 brief "Certificats X509 lisibles inventories: $cert_count (premier certificat de chaque fichier)"
 # Cibles explicites SNI; test local par defaut si 443 est en ecoute.
 if has ss && timeout 3s ss -H -lnt 'sport = :443' 2>/dev/null | grep -q .; then TLS_TARGETS+=("$(hostname -f 2>/dev/null || hostname):443@local"); fi
 for target in "${TLS_TARGETS[@]}"; do
   name=${target%:*}; port=${target##*:}; connect="$target"
   if [[ "$target" == *@local ]]; then port=443; connect=127.0.0.1:443; fi
   data=$(timeout 6s openssl s_client -connect "$connect" -servername "$name" </dev/null 2>/dev/null | openssl x509 -noout -subject -enddate -fingerprint -sha256 2>/dev/null); rc=$?
   if [[ -z "$data" ]]; then warn "TLS non obtenu: $target (ecoute, SNI ou reseau a verifier)"; continue; fi
   fp=$(sed -n 's/.*Fingerprint=//p' <<< "$data"); end=$(sed -n 's/^notAfter=//p' <<< "$data")
   brief "PRESENTE: $target | $end"; printf '%s\n' "$data"
   epoch=$(date -d "$end" +%s 2>/dev/null || echo 0); now=$(date +%s)
   if ((epoch>0 && epoch<=now)); then note "Certificat presente expire: $target"; elif ((epoch>0 && epoch-now<=2592000)); then warn "Certificat presente expire sous 30 jours: $target"; fi
   matched=0; for file in "${!cert_fp[@]}"; do if [[ -n "$fp" && "${cert_fp[$file]}" == "$fp" ]]; then brief "EMPREINTE IDENTIQUE: $file"; matched=1; fi; done
   ((matched)) || brief 'Aucun fichier inventorie avec cette empreinte'
 done
 brief 'TLS: empreinte identique ne prouve pas le chemin charge; chaine et confiance non validees ici.'
else skip 'Audit TLS: openssl absent'; fi

header 'JOURNAUX / KERNEL'
if has journalctl; then
 printf '\nJournal erreurs systeme depuis %s (max 80 lignes):\n' "$SINCE"
 if errors=$(timeout 8s journalctl --quiet --no-pager --since "$SINCE" -p err -n 80 -o short-iso 2>&1); then
 printf '%s\n' "$errors"
 if [[ -n "$errors" && "$errors" != '-- No entries --' ]]; then
  interpret "$errors"
  warn "Erreurs journal systeme recentes (max 80): $(printf '%s\n' "$errors" | wc -l) ligne(s)"
  while IFS= read -r line; do brief "$line"; done < <(printf '%s\n' "$errors" | tail -n 3)
 else brief 'Aucune erreur systeme retournee sur la periode'; fi
else skip 'Lecture journal systeme impossible'; fi
 printf '\nEvenements kernel critiques (filtre, max 50):\n'
 if has timeout; then timeout 8s journalctl -k --no-pager --since "$SINCE" -o short-iso 2>/dev/null | grep -Ei 'out of memory|oom|killed process|i/o error|read-only file system|ext4-fs error|xfs.*error|segfault|nvme.*error|blocked for more than|connection tracking table full' | tail -n 50 || true; fi
else skip 'journalctl absent'; fi
header 'HORLOGE / LIMITES / AUTRES'
if has timedatectl; then run timedatectl status; brief "Synchronisation NTP: $(timeout 8s timedatectl show -p NTPSynchronized --value 2>/dev/null || echo inconnue)"; fi
run cat /proc/sys/fs/file-nr
run cat /proc/sys/fs/file-max
run cat /proc/sys/kernel/pid_max
header 'SYNTHESE / LIMITES'
printf 'Alertes: %s | Attentions: %s | Tests indisponibles: %s\n' "${#FINDINGS[@]}" "${#WARNINGS[@]}" "${#SKIPPED[@]}"
for x in "${FINDINGS[@]}"; do printf '[ALERTE] %s\n' "$x"; done
for x in "${WARNINGS[@]}"; do printf '[ATTENTION] %s\n' "$x"; done
for x in "${SKIPPED[@]}"; do printf '[NON TESTE] %s\n' "$x"; done
printf '\nUn etat ACTIF, un port ouvert ou HTTP 200 ne valide pas les fonctionnalites metier.\n'
printf 'Les dependances (DB, API, LDAP, F5/VIP, ACL reseau) exigent des cibles et tests specifiques.\n'
printf 'Aucun changement systeme volontaire n a ete effectue. Rapport confidentiel: %s\n' "$OUT"

if ((!VERBOSE)); then
 printf '\nBILAN : %s alerte(s), %s attention(s), %s non teste(s)\n' "${#FINDINGS[@]}" "${#WARNINGS[@]}" "${#SKIPPED[@]}" >&3
 for x in "${FINDINGS[@]}"; do human ALERTE "$x"; done
 for x in "${WARNINGS[@]}"; do human ATTENTION "$x"; done
 for x in "${SKIPPED[@]}"; do human NON_TESTE "$x"; done
 printf '\nRapport technique complet : %s\nUn diagnostic systeme ne valide pas les fonctions metier.\n' "$OUT" >&3
fi
