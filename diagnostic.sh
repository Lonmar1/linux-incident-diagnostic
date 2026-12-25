#!/usr/bin/env bash
# Linux Incident Diagnostic v1.6 - Debian/RHEL - audit en lecture seule
set -u
set -o pipefail
export LC_ALL=C
umask 077
DIAG_VERSION='1.6.1'
VIEW=standard; CURRENT_SECTION=''

DISPLAY_LINES=0; DISPLAY_LIMIT=76; SECTION_LINES=0; SECTION_LIMIT=8; OMITTED=0; FINAL_PHASE=0; HEADER_SHOWN=0
INCIDENTS=(); HINTS=()
DEEP_SCAN=0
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
  --inventory          Affichage detaille cartographie, Compose et TLS
  --deep-scan          Recherche locale approfondie (120 secondes)
  --verbose            Affiche aussi les commandes et sorties brutes
  --help               Affiche l'aide
Exemples:
  sudo bash diagnostic.sh
  sudo bash diagnostic.sh --inventory --deep-scan
  sudo bash diagnostic.sh --verbose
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
   --inventory) VIEW=inventory; shift;;
   --deep-scan) DEEP_SCAN=1; shift;;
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
visible_section(){
 [[ "$VIEW" == standard || "$CURRENT_SECTION" == CONTEXTE || "$CURRENT_SECTION" == 'CONCLUSION / LIMITES' ]] && return 0
 case "$VIEW:$CURRENT_SECTION" in
 inventory:CARTOGRAPHIE*|inventory:DOCKER*|inventory:CERTIFICATS*|inventory:CONTAINERS) return 0;;
 esac
 return 1
}
human(){ local status="$1"; shift; local c=36
 if ((!FINAL_PHASE)); then
   printf '[%s] %s\n' "$status" "$*"
   ((VERBOSE)) && return 0
   visible_section || return 0
   if [[ "$VIEW" == standard && "$status" == INFO && ${PRIORITY:-0} == 0 ]] && ((DISPLAY_LINES>=DISPLAY_LIMIT || SECTION_LINES>=SECTION_LIMIT)); then ((OMITTED+=1)); return 0; fi
   if ((!HEADER_SHOWN)); then printf '\n--- %s ---\n' "$CURRENT_SECTION" >&3; HEADER_SHOWN=1; ((DISPLAY_LINES+=2)); fi
   ((DISPLAY_LINES+=1)); ((SECTION_LINES+=1))
 fi
 case "$status" in OK) c=32;; ALERTE) c=31;; ATTENTION) c=33;; esac
 if ((color)); then printf '\033[%sm[%-10s]\033[0m %s\n' "$c" "$status" "$*" >&3; else printf '[%-10s] %s\n' "$status" "$*" >&3; fi
}
brief(){ human INFO "$*"; }
important(){ local PRIORITY=1; human INFO "$*"; }
detail(){ if [[ "$VIEW" == inventory && $VERBOSE == 0 ]]; then human INFO "$*"; else printf '[INFO] %s\n' "$*"; fi; }

has(){ command -v "$1" >/dev/null 2>&1; }
header(){ CURRENT_SECTION="$1"; HEADER_SHOWN=0; SECTION_LINES=0; SECTION_LIMIT=8; case "$1" in
 'STOCKAGE ET MONTAGES') SECTION_LIMIT=10;;
 'CERTIFICATS TLS / SSL'|'DOCKER COMPOSE / PROJETS'|'CARTOGRAPHIE APPLICATIVE') SECTION_LIMIT=3;;
 'TACHES PLANIFIEES') SECTION_LIMIT=3;;
 'RESEAU / SOCKETS / FIREWALL') SECTION_LIMIT=6;;
 esac
 printf '\n========== %s ==========\n' "$1"; }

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
header 'DOCKER COMPOSE / PROJETS'
declare -A compose_known=()
if has docker && timeout 6s docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then
 if projects=$(timeout 8s docker ps -a --filter label=com.docker.compose.project --format '{{.Label "com.docker.compose.project"}} | {{.Label "com.docker.compose.project.working_dir"}} | {{.Label "com.docker.compose.project.config_files"}}' 2>&1); then
   printf '%s\n' "$projects"; while IFS= read -r line; do [[ -n "$line" ]] || continue; important "Projet Compose identifie (labels): $line"; paths=${line##* | }; IFS=, read -ra configs <<< "$paths"; for f in "${configs[@]}"; do [[ -n "$f" ]] && compose_known["$(readlink -f -- "$f" 2>/dev/null || echo "$f")"]=1; done; done < <(printf '%s\n' "$projects" | sort -u)
 else skip 'Labels Compose indisponibles'; fi
fi
# Recherche des montages locaux, y compris partitions dediees.
if has docker && timeout 5s docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then
 run docker compose ls --all
fi
roots=(/)
if has findmnt; then
 while IFS= read -r d; do
   printf -v d '%b' "$d"
   [[ "$d" == / || ! -d "$d" || "$d" == /var/lib/docker* || "$d" == /var/lib/containers* ]] && continue
   roots+=("$d")
 done < <(findmnt -rn -t ext2,ext3,ext4,xfs,btrfs,zfs,f2fs -o TARGET --raw)
fi
scan_seconds=15; depth=12
if ((DEEP_SCAN)); then scan_seconds=120; depth=100; fi
files=$(timeout "$scan_seconds" find "${roots[@]}" -xdev -maxdepth "$depth"  \( -type d \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /var/lib/docker -o -path /var/lib/containers -o -path /var/lib/containerd -o -name .git -o -name node_modules -o -name .venv -o -name vendor \) -prune \) -o \( \( -type f -o -type l \) \( -iname 'compose*.yml' -o -iname 'compose*.yaml' -o -iname 'docker-compose*.yml' -o -iname 'docker-compose*.yaml' -o -name server.xml -o -name context.xml -o -name catalina.properties -o -name standalone.xml -o -name domain.xml -o -name 'application*.properties' -o -name 'application*.yml' -o -name 'application*.yaml' -o -name httpd.conf -o -name apache2.conf -o -name nginx.conf -o -name my.cnf -o -name postgresql.conf -o -name pg_hba.conf -o -name redis.conf -o -name '*.war' -o -iname '*.crt' -o -iname '*.cer' -o -iname '*.pem' -o -iname '*.cert' -o -iname '*.der' -o -iname '*.p12' -o -iname '*.pfx' -o -iname '*.jks' -o -iname '*.jceks' -o -iname '*.keystore' \) -print \) 2>/dev/null); rc=$?
all_candidates="$files"
files=$(printf '%s\n' "$all_candidates" | grep -Ei '/(docker-)?compose[^/]*\.ya?ml$' || true)
printf '%s\n' "$files"
if [[ -n "$files" ]]; then
 while IFS= read -r line; do
 [[ -n "$line" ]] || continue
 real=$(readlink -f -- "$line" 2>/dev/null || echo "$line")
 [[ -z "${compose_known[$real]:-}" ]] || continue
 case "$line" in */ansible_collections/*|*/tests/*|*/examples/*) detail "Candidat Compose exemple/test: $line";; *) brief "Candidat Compose (deploiement non confirme): $line";; esac
 done < <(sort -u <<< "$files")
else brief 'Aucun candidat Compose trouve dans le perimetre parcouru'; fi
((rc==0)) || skip 'Recherche locale Compose/config/TLS partielle (delai ou droits)'
header 'CARTOGRAPHIE APPLICATIVE'
for d in /etc/apache2 /etc/httpd /etc/nginx /etc/haproxy /etc/tomcat* /etc/php /etc/php-fpm.d /etc/mysql /etc/my.cnf.d /etc/postgresql /etc/redis; do
 [[ -d "$d" ]] && detail "Configuration presente (activation non confirmee): $d"
done
for d in /etc/apache2/sites-enabled /etc/nginx/sites-enabled /etc/httpd/conf.d /etc/nginx/conf.d; do
 [[ -d "$d" ]] || continue
 for f in "$d"/*; do [[ -f "$f" ]] && brief "Configuration candidate: $f"; done
done
while IFS= read -r f; do
 [[ -n "$f" ]] || continue
 case "$f" in /etc/zabbix/*|*/ansible_collections/*|*/tests/*) continue;; */server.xml|*/context.xml|*/catalina.properties|*/standalone.xml|*/domain.xml|*/application*.properties|*/application*.yml|*/application*.yaml|*/httpd.conf|*/apache2.conf|*/nginx.conf|*/my.cnf|*/postgresql.conf|*/pg_hba.conf|*/redis.conf|*.war) brief "Fichier applicatif candidat: $f";; esac
done <<< "$all_candidates"
# Only paths, not full command lines or environment values.
for proc in /proc/[0-9]*; do
 [[ -r "$proc/comm" ]] || continue
 read -r comm < "$proc/comm" || continue
 case "$comm" in java|apache2|httpd|nginx|haproxy|postgres|mysqld|mariadbd|redis-server|php-fpm*) ;; *) continue;; esac
 cwd=$(readlink "$proc/cwd" 2>/dev/null || true); exe=$(readlink "$proc/exe" 2>/dev/null || true)
 [[ -n "$exe" ]] && { if [[ "$comm" == java ]]; then important "$comm | executable: $exe | cwd: $cwd"; else detail "$comm | executable: $exe | cwd: $cwd"; fi; }
 if [[ "$comm" == java ]]; then
  while IFS= read -r -d '' arg; do
   case "$arg" in -Dcatalina.base=*|-Dcatalina.home=*|-Djboss.server.base.dir=*|-Dspring.config.location=*|-Dspring.config.additional-location=*)
     val=${arg#*=}; [[ "$val" == /* && -e "$val" ]] && important "Java chemin actif: $val";;
    /*.jar|/*.war|/*/server.xml) [[ -f "$arg" ]] && important "Java fichier actif: $arg";; esac
  done < "$proc/cmdline"
 fi
done
if has systemctl; then
 for unit in "$SERVICE" apache2 httpd nginx haproxy tomcat tomcat9 tomcat10 wildfly mariadb mysql postgresql redis; do
  [[ -n "$unit" ]] || continue
  props=$(timeout 2s systemctl show "$unit" -p FragmentPath -p WorkingDirectory -p EnvironmentFiles 2>/dev/null || true)
  while IFS= read -r prop; do
   [[ "$prop" == *=/* ]] && brief "$unit | $prop"
  done <<< "$props"
 done
fi
header 'CERTIFICATS TLS / SSL'
if has openssl; then
 declare -A cert_seen=() cert_ref=() cert_fp=() cert_end=() fp_first=()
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
   if [[ -n "$fp" ]]; then if [[ -n "${fp_first[$fp]:-}" ]]; then brief "Doublon X509: $file = ${fp_first[$fp]}"; else fp_first[$fp]="$file"; fi; fi
   cert_fp[$real]="$fp"; cert_end[$real]="$end"; ((cert_count+=1))
   printf '%s | %s | %s\n%s\n' "$status" "$real" "$days jours" "$data"
   if [[ -n "${cert_ref[$real]:-}" ]]; then
     important "CONFIG: $file | $status | $end | ${cert_ref[$real]}"
      : # Une reference textuelle seule ne confirme pas son activation.
   elif [[ "$status" != OK ]]; then important "DISQUE: $file | $status | $end (usage non confirme)"
   else detail "DISQUE: $file | valide jusqu'au $end"; fi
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
 roots_tls=(); for d in /etc/letsencrypt /etc/tls /etc/pki/tls /etc/certs /etc/ssl /etc/pki /etc/apache2 /etc/httpd /etc/nginx /etc/haproxy /opt /srv /data /var/www "${CERT_ROOTS[@]}"; do [[ -d "$d" ]] && roots_tls+=("$d"); done
 if ((${#roots_tls[@]})) || [[ -n "$all_candidates" ]]; then
   files_tls=""; rc=0
   if ((${#roots_tls[@]})); then files_tls=$(timeout 10s find "${roots_tls[@]}" -xdev -maxdepth 7 \( -type d \( -name .git -o -name node_modules -o -name .venv -o -name site-packages -o -name vendor -o -name private -o -name certs -path /etc/ssl/certs -o -name ca-trust \) -prune \) -o \( \( -type f -o -type l \) \( -iname '*.crt' -o -iname '*.cer' -o -iname '*.pem' -o -iname '*.der' -o -iname '*.p12' -o -iname '*.pfx' -o -iname '*.jks' -o -iname '*.cert' -o -iname '*.jceks' -o -iname '*.keystore' \) -print \) 2>/dev/null); rc=$?
   fi
   ((rc==0)) || skip 'Inventaire TLS partiel (delai ou droits)'
   files_tls=$( { printf '%s\n' "$files_tls"; printf '%s\n' "$all_candidates" | grep -Ei '\.(crt|cer|pem|cert|der|p12|pfx|jks|jceks|keystore)$' || true; } | awk 'NF && !seen[$0]++')
   scanned=0
   while IFS= read -r file; do
     [[ -n "$file" ]] || continue
     if [[ -L "$file" && ! -e "$file" ]]; then brief "Lien certificat casse (usage non confirme): $file"; continue; fi
     real=$(readlink -f -- "$file" 2>/dev/null || echo "$file")
     case "$real" in /usr/share/ca-certificates/*|/usr/share/pki/*|/etc/pki/ca-trust/*|/etc/ssl/certs/ca-certificates.crt) continue;; esac
     [[ -z "${cert_seen[$real]:-}" ]] || continue
     ((scanned+=1)); if ((scanned>150 && !DEEP_SCAN || scanned>500)); then skip 'Inventaire TLS borne (150 candidats, 500 en deep-scan)'; break; fi
     case "$file" in *.p12|*.pfx|*.jks|*.jceks|*.keystore) brief "Keystore: $file (non ouvert, mot de passe possible)";; *) cert_info "$file";; esac
   done <<< "$files_tls"
 fi
 brief "Certificats X509 lisibles inventories: $cert_count (premier certificat de chaque fichier)"
 # Cibles explicites SNI; test local par defaut si 443 est en ecoute.
 if has ss && timeout 3s ss -H -lnt 'sport = :443' 2>/dev/null | grep -q .; then
   TLS_TARGETS+=("$(hostname -f 2>/dev/null || hostname):443@local")
   if has apache2ctl || has apachectl; then
     ctl=apachectl; has apache2ctl && ctl=apache2ctl
     vhosts=$(timeout 5s "$ctl" -S 2>&1 || true); printf '%s\n' "$vhosts"
     while read -r name; do
       [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] && TLS_TARGETS+=("$name:443@local")
     done < <(awk '/port 443 namevhost/ {print $4} /:443[[:space:]]+[^ ]+/ && $2 != "is" {print $2}' <<< "$vhosts" | sort -u | head -n 12)
   fi
 fi
 ((${#TLS_TARGETS[@]})) || brief 'Aucun endpoint TLS cible (non applicable au test reseau)' 
 declare -A tested_tls=() tls_incidents=()
 for target in "${TLS_TARGETS[@]}"; do
   [[ -z "${tested_tls[$target]:-}" ]] || continue
   tested_tls[$target]=1
   name=${target%:*}; port=${target##*:}; connect="$target"
   if [[ "$target" == *@local ]]; then port=443; connect=127.0.0.1:443; name=${target%:*}; fi
   data=$(timeout 6s openssl s_client -connect "$connect" -servername "$name" </dev/null 2>/dev/null | openssl x509 -noout -subject -enddate -fingerprint -sha256 2>/dev/null); rc=$?
   if [[ -z "$data" ]]; then
     if [[ "$target" == *@local ]]; then brief "TLS non confirme: $target (port ouvert, protocole ou SNI a verifier)"; else warn "TLS non obtenu: $target (cible explicite)"; fi
     continue
   fi
   fp=$(sed -n 's/.*Fingerprint=//p' <<< "$data"); end=$(sed -n 's/^notAfter=//p' <<< "$data")
   important "PRESENTE: $target | $end"; printf '%s\n' "$data"
   epoch=$(date -d "$end" +%s 2>/dev/null || echo 0); now=$(date +%s)
   key="${target%@local}|${fp:-$target}"
   if [[ -z "${tls_incidents[$key]:-}" ]]; then
     tls_incidents[$key]=1
     if ((epoch>0 && epoch<=now)); then note "Certificat presente expire: $target"; elif ((epoch>0 && epoch-now<=2592000)); then warn "Certificat presente expire sous 30 jours: $target"; fi
   fi
   matched=0; for file in "${!cert_fp[@]}"; do if [[ -n "$fp" && "${cert_fp[$file]}" == "$fp" ]]; then important "EMPREINTE IDENTIQUE: $file"; matched=1; fi; done
   ((matched)) || brief 'Aucun fichier inventorie avec cette empreinte'
 done
 brief 'TLS: empreinte identique ne prouve pas le chemin charge; chaine et confiance non validees ici.'
else skip 'Audit TLS: openssl absent'; fi

header 'STOCKAGE ET MONTAGES'
run df -hPT
if disk=$(timeout 8s df -hPT -x tmpfs -x devtmpfs -x overlay 2>&1); then
 while IFS= read -r line; do status=OK; use=$(awk '{print $2}' <<< "$line"); use=${use%\%}; [[ "$use" =~ ^[0-9]+$ ]] && { if ((use>=90)); then status=ALERTE; elif ((use>=80)); then status=ATTENTION; warn "Disque a surveiller: $line"; fi; }; human "$status" "$line"; done < <(printf '%s\n' "$disk" | awk 'NR>1 {printf "%-20s %5s | total %s | libre %s\n",$7,$6,$3,$5}')
else skip 'Lecture des disques incomplete'; fi
run df -iP
if inode_data=$(timeout 8s df -liP -x tmpfs -x devtmpfs 2>/dev/null); then
 brief "Inodes: $(awk 'NR>1 && $5 ~ /%$/ {v=$5; sub(/%/,"",v); if(!n++ || v+0>m){m=v+0;p=$6}} END {if(n) printf "%s%% max (%s)",m,p; else print "non applicable"}' <<< "$inode_data")"
else skip 'Lecture inodes locaux incomplete'; fi
if has findmnt; then run findmnt -rn -o TARGET,SOURCE,FSTYPE,OPTIONS; fi
while read -r use mount; do
  [[ "$use" =~ ^[0-9]+$ ]] || continue
  ((use >= 90)) && note "Occupation disque >=90%: $mount ($use%)"
done < <(timeout 8s df -P -x overlay 2>/dev/null | awk 'NR>1 {gsub(/%/,"",$5); print $5, $6}')
while read -r use mount; do
  [[ "$use" =~ ^[0-9]+$ ]] || continue
  ((use >= 90)) && note "Occupation inodes >=90%: $mount ($use%)"
done < <(timeout 8s df -iP -x overlay 2>/dev/null | awk 'NR>1 {gsub(/%/,"",$5); print $5, $6}')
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
for metric in cpu mem; do
 brief "Top 3 $metric (CPU moyenne depuis lancement): $(ps -eo pid,ppid,%cpu,%mem,comm --sort=-%$metric | awk -v self="$$" 'NR>1 && $1!=self && $2!=self && $5!="ps" && $5!="awk" && $5!="bash" && n++<3 {printf "%s[%s] CPU:%s%% RAM:%s%%; ",$5,$1,$3,$4}')"
done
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
     HINTS+=("$explanation | $action"); printf 'Piste: %s | %s\n' "$explanation" "$action"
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
 sys_state=$(timeout 8s systemctl is-system-running 2>/dev/null || true); brief "Etat systemd: ${sys_state:-inconnu}"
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
   [[ "$unit" != sshd-keygen.service && "$unit" != sshd@sshd-keygen.service ]] || continue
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
   active_names=()
   while IFS='|' read -r status line; do [[ -n "$status" ]] && { printf '%s | %s\n' "$status" "$line"; if [[ "$status" == OK && ( "$group" == SYSTEME || "$group" == SUPERVISION ) ]]; then active_names+=("${line%% |*}"); else human "$status" "$line"; fi; }; done <<< "${groups[$group]}"
   if ((${#active_names[@]})); then human OK "$(IFS=,; echo "${active_names[*]}")"; fi
 done
 if timers=$(timeout 8s systemctl list-timers --all --no-pager --no-legend 2>/dev/null); then
   header 'TACHES PLANIFIEES'
   count_system=0
   while read -r timer; do
     [[ -n "$timer" ]] || continue
     fragment=$(timeout 2s systemctl show "$timer" -p FragmentPath --value 2>/dev/null || true)
     if [[ "$fragment" == /etc/systemd/system/* || "$fragment" == /usr/local/* ]]; then
       next=$(timeout 2s systemctl show "$timer" -p NextElapseUSecRealtime --value 2>/dev/null || true)
       timer_state=$(timeout 2s systemctl show "$timer" -p SubState --value 2>/dev/null || true); brief "$timer | ${timer_state:-inconnu} | prochain: ${next:-non determine}"
     else ((count_system+=1)); fi
   done < <(awk 'NF && $(NF-1) ~ /\.timer$/ {print $(NF-1)}' <<< "$timers")
   brief "$count_system timers hors unites locales (rapport complet)"
 fi
 else skip 'Inventaire systemd indisponible'; fi
 if failed=$(timeout 8s systemctl --no-legend --plain --failed --type=service 2>&1); then
 while read -r unit rest; do
   [[ "$unit" == *.service ]] || continue
   note "Service en echec: $unit"
   props=$(timeout 8s systemctl show "$unit" -p Result -p ExecMainCode -p ExecMainStatus -p NRestarts -p FragmentPath -p WorkingDirectory 2>/dev/null || true)
   printf '%s\n' "$props"
   execpath=$(timeout 3s systemctl show "$unit" -p ExecStart --value 2>/dev/null | sed -nE 's/.*path=([^ ;}]+).*/\1/p' | head -n 1 || true)
   [[ -z "$execpath" ]] || printf 'Executable ExecStart: %s\n' "$execpath"
   INCIDENTS+=("$unit | executable=${execpath:-inconnu} | $(grep -E '^(Result|ExecMainStatus|FragmentPath)=' <<< "$props" | paste -sd ";" -)")
   logs=''
   if logs=$(timeout 8s journalctl -u "$unit" --since "$SINCE" --no-pager -n 25 -o short-iso 2>&1); then
     printf '%s\n' "$logs"
     evidence=$(grep -Ei 'Unable to locate executable|Failed at step|No space left|Permission denied|Address already in use|out of memory|certificate.*expired|connection refused|timed out|203/EXEC|200/CHDIR' <<< "$logs" | head -n 1 || true)
     [[ -n "$evidence" ]] || evidence=$(tail -n 1 <<< "$logs")
     INCIDENTS+=("$unit | $evidence")
   else skip "Journal inaccessible: $unit"; fi
   interpret "${logs:-}"
   printf 'Investigation: journalctl -u %s -n 100 --no-pager\n' "$unit"
 done <<< "$failed"
 else skip 'Liste des services en echec inaccessible'; fi
 if [[ -n "$SERVICE" ]]; then
   unit="$SERVICE"; [[ "$unit" == *.service ]] || unit="${unit}.service"
   state=$(systemctl show -p ActiveState --value "$unit" 2>/dev/null || true)
   if [[ -z "$state" ]]; then warn "Service introuvable/inaccessible: $unit"
   elif [[ "$state" != active ]]; then note "Service cible $unit: ActiveState=$state"
   else important "Service cible $unit actif"; fi
   run systemctl show "$unit" -p LoadState -p ActiveState -p SubState -p Result -p NRestarts -p ExecMainStatus -p MainPID
   printf '\nJournal service cible (max 60 lignes):\n'
   show_limited 60 journalctl --no-pager --since "$SINCE" -u "$unit" -n 60 -o short-iso
 fi
else skip 'systemd non disponible'; if ((!VERBOSE)); then human NON_TESTE 'systemd non disponible'; fi; fi
header 'RESEAU / SOCKETS / FIREWALL'
has ip && { brief "Interfaces: $(ip -br addr | awk '$1!="lo" {print $1 " " $2 " " $3}' | paste -sd ";" -)"; run ip -br addr; run ip route; run ip -6 route; }
has ss && { if sockets=$(timeout 8s ss -H -lntp 2>&1); then
 while IFS= read -r line; do important "$line"; done < <(printf '%s\n' "$sockets" | awk 'NF {p=$6; sub(/^users:\(\("/,"",p); sub(/".*/,"",p); if(p=="sshd-session") next; a=$4; sub(/^0\.0\.0\.0:/,"*:",a); sub(/^\[::\]:/,"*:",a); sub(/^\[::1\]:/,"127.0.0.1:",a); print "TCP " a " | " p}' | sort -u)
 else skip 'Sockets TCP indisponibles'; fi; printf '\nSockets TCP en ecoute:\n'; show_limited 100 ss -lntp; printf '\nStatistiques sockets:\n'; run ss -s; }
if has resolvectl; then show_limited 60 resolvectl status; elif [[ -r /etc/resolv.conf ]]; then run cat /etc/resolv.conf; fi
if has firewall-cmd; then important "Firewalld: $(timeout 8s firewall-cmd --state 2>/dev/null || true)"; run firewall-cmd --state; run firewall-cmd --get-active-zones
elif has ufw; then run ufw status
elif has nft; then printf '[INFO] nftables present; regles non affichees (sensibilite/volume)\n'; fi
if has getenforce; then run getenforce; fi
if [[ -n "$HOST" ]]; then
 if has getent; then
   if dns=$(timeout 8s getent ahosts "$HOST") && [[ -n "$dns" ]]; then printf '%s\n' "$dns" | head -n 6; important "Resolution DNS: $HOST OK"; printf '[INFO] Verification DNS effectuee\n'; else note "Resolution DNS impossible: $HOST"; fi
 fi
 if [[ -n "$PORT" ]]; then
   if has timeout && timeout 4s bash -c 'exec 9<>/dev/tcp/$1/$2' _ "$HOST" "$PORT" 2>/dev/null; then
     important "TCP $HOST:$PORT accessible"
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
     else important "HTTP $http_code : reponse recue, fonctionnalite non garantie"; fi
   fi
 else skip 'curl absent'; fi
fi
header 'CONTAINERS'
if has docker; then
 if has timeout && timeout 6s docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then
  brief 'Docker daemon accessible'
  show_limited 80 docker ps -a --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
  while IFS='|' read -r name status ports; do
    [[ -n "$name" ]] || continue
    important "Docker: $name | $status | $ports"
    state=$(timeout 5s docker inspect --format '{{.State.Status}}|{{.State.ExitCode}}|{{.State.OOMKilled}}|{{.RestartCount}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$name" 2>/dev/null) || { skip "Etat Docker indisponible: $name"; continue; }
    IFS='|' read -r phase code oom restarts health <<< "$state"
    printf 'Docker etat: %s | %s | exit=%s | OOM=%s | restarts=%s | health=%s\n' "$name" "$phase" "$code" "$oom" "$restarts" "$health"
    if [[ "$health" == unhealthy || "$phase" == restarting || "$phase" == dead || "$oom" == true ]]; then note "Conteneur Docker: $name ($phase, exit=$code, OOM=$oom, health=$health)"
    elif [[ "$phase" == exited && "$code" != 0 ]]; then warn "Conteneur Docker arrete avec code non nul: $name (exit=$code; arret volontaire possible)"; fi
  done < <(timeout 6s docker ps -a --format '{{.Names}}|{{.Status}}|{{.Ports}}' 2>/dev/null || true)
 else warn 'Docker installe mais daemon inaccessible ou droits insuffisants'; fi
else brief 'Docker non installe (non applicable)'; fi
if has podman; then
 printf '\nPodman (contexte utilisateur courant, max 60):\n'
 show_limited 63 podman ps -a --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
fi
header 'JOURNAUX / KERNEL'
if has journalctl; then
 printf '\nJournal erreurs systeme depuis %s (max 80 lignes):\n' "$SINCE"
 if errors=$(timeout 8s journalctl --quiet --no-pager --since "$SINCE" -p err -n 80 -o short-iso 2>&1); then
 printf '%s\n' "$errors"
 if [[ -n "$errors" && "$errors" != '-- No entries --' ]]; then
  current_errors=''; historical=0
  while IFS= read -r entry; do
    unit=$(sed -nE 's/.*systemd\[1\]: Failed to start ([^ ]+\.service).*/\1/p' <<< "$entry")
    if [[ -n "$unit" ]] && systemctl is-active --quiet "$unit" 2>/dev/null; then
      printf 'Historique: %s (service actuellement actif)\n' "$entry"; ((historical+=1))
    else current_errors+="$entry"$'\n'; fi
  done <<< "$errors"
  [[ -z "$current_errors" ]] || interpret "$current_errors"
  ((historical==0)) || important "Journal: $historical echec(s) de demarrage historique(s), service actuellement actif"
  warn "Erreurs journal systeme recentes (historiques possibles, max 80): $(printf '%s\n' "$errors" | wc -l) ligne(s)"
  [[ ${#INCIDENTS[@]} -gt 0 || -z "$current_errors" ]] || INCIDENTS+=("Journal | $(printf '%s' "$current_errors" | tail -n 1)")
 else brief 'Aucune erreur systeme retournee sur la periode'; fi
else skip 'Lecture journal systeme impossible'; fi
 printf '\nEvenements kernel critiques (filtre, max 50):\n'
 if has timeout; then timeout 8s journalctl -k --no-pager --since "$SINCE" -o short-iso 2>/dev/null | grep -Ei 'out of memory|oom|killed process|i/o error|read-only file system|ext4-fs error|xfs.*error|segfault|nvme.*error|blocked for more than|connection tracking table full' | tail -n 50 || true; fi
else skip 'journalctl absent'; fi
header 'JOURNAUX APPLICATIFS / CHANGEMENTS'
# Lecture bornee des fichiers texte usuels, sans archives ni journaux binaires.
logfiles=$(timeout 5s find /var/log -xdev -maxdepth 4 -type f \( -name '*.log' -o -name error_log -o -name error.log -o -name messages -o -name syslog \) -mmin -120 -print 2>/dev/null); rc=$?
((rc==0)) || skip 'Recherche journaux applicatifs partielle'
count=0
while IFS= read -r f; do
 [[ -n "$f" ]] || continue
 ((count+=1)); if ((count>20)); then skip 'Journaux applicatifs limites a 20 fichiers'; break; fi
 hits=$(timeout 2s tail -n 100 -- "$f" 2>/dev/null | grep -iE 'error|fatal|exception|permission denied|no space left|certificate.*expired' | tail -n 3 || true)
 if [[ -n "$hits" ]]; then brief "Pistes journal (date des lignes non filtree): $f"; printf '%s\n' "$hits"; interpret "$hits"; fi
done <<< "$logfiles"
changes=$(timeout 5s find /etc -xdev -maxdepth 5 -type f \( -name '*.conf' -o -name '*.service' -o -name '*.timer' -o -name '*.ini' -o -name '*.yaml' -o -name '*.yml' \) -mmin -1440 -print 2>/dev/null); rc=$?
((rc==0)) || skip 'Recherche changements /etc partielle'
printf '%s\n' "$changes"
if [[ -n "$changes" ]]; then
 brief 'Configurations modifiees depuis 24h (mtime, lien incident non confirme):'
 while IFS= read -r f; do brief "$f"; done < <(head -n 10 <<< "$changes")
else brief 'Aucune modification recente trouvee dans le perimetre /etc'; fi
header 'HORLOGE / LIMITES / AUTRES' 
if has timedatectl; then run timedatectl status; brief "Synchronisation NTP: $(timeout 8s timedatectl show -p NTPSynchronized --value 2>/dev/null || echo inconnue)"; fi
run cat /proc/sys/fs/file-nr
run cat /proc/sys/fs/file-max
run cat /proc/sys/kernel/pid_max
FINAL_PHASE=1
header 'CONCLUSION / LIMITES'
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
 for x in "${INCIDENTS[@]:0:2}"; do human INFO "$x"; done
 if ((${#HINTS[@]})); then
   mapfile -t unique_hints < <(printf '%s\n' "${HINTS[@]}" | sort -u)
   for x in "${unique_hints[@]:0:2}"; do human INFO "Piste: $x"; done
 fi
 for x in "${WARNINGS[@]}"; do human ATTENTION "$x"; done
 for x in "${SKIPPED[@]}"; do human NON_TESTE "$x"; done
 if ((${#FINDINGS[@]}==0 && ${#WARNINGS[@]}==0 && ${#SKIPPED[@]}==0)); then human OK 'Aucune anomalie remontee par les controles effectues'; fi
 if ((OMITTED>0)); then human INFO 'Affichage borne : autres details dans le rapport'; fi
 printf '\nRapport technique complet : %s\nUn diagnostic systeme ne valide pas les fonctions metier.\n' "$OUT" >&3
fi
