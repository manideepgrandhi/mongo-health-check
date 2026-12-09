#!/usr/bin/env bash
# mongo_health_check.sh - read-only health check for many MongoDB servers.
# Writes HTML, TXT and CSV reports and can email a summary.
# Runs on Linux and on Git Bash for Windows. All settings come from mongo_health_check.conf.
#
# Exit codes: 0 = all OK, 1 = at least one WARN, 2 = at least one CRITICAL,
#             3 = setup problem (bad conf, missing program, no servers, no password).
set -u
VERSION="1.0.0"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CONF_FILE="$SCRIPT_DIR/mongo_health_check.conf"

usage() {
  cat <<USAGE
Usage: mongo_health_check.sh [-c CONF_FILE] [-h] [--version]

  -c, --conf FILE   settings file (default: mongo_health_check.conf next to this script)
  -h, --help        show this help
  --version         show the version

Exit codes: 0 all OK, 1 WARN found, 2 CRITICAL found, 3 setup problem.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -c|--conf) [[ $# -ge 2 ]] || { echo "ERROR: $1 needs a file name" >&2; exit 3; }; CONF_FILE=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --version) echo "mongo_health_check.sh $VERSION"; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 3 ;;
  esac
done

die()  { echo "ERROR: $*" >&2; exit 3; }
warn() { echo "WARNING: $*" >&2; }
info() { echo "$*" >&2; }

# ---------------------------------------------------------------- Windows / Git Bash support
IS_WIN=no
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) IS_WIN=yes ;; esac
# Stop Git Bash from rewriting arguments that look like paths (e.g. "/data"); we convert file paths ourselves.
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

# Run a command, remove Windows carriage returns (\r) from its output, keep its exit status.
run_nocr() { "$@" | tr -d '\r'; return "${PIPESTATUS[0]}"; }

# Path as this bash understands it: expands ~, turns C:\x into /c/x on Git Bash,
# and makes relative paths relative to the conf file folder.
to_posix() {
  local p=$1
  [[ -z $p ]] && { printf ''; return; }
  [[ $p == "~" ]] && p=$HOME
  [[ $p == "~/"* ]] && p="$HOME/${p:2}"
  if [[ $p =~ ^[A-Za-z]:[\\/] ]]; then
    if command -v cygpath >/dev/null 2>&1; then p=$(cygpath -u "$p"); else p=${p//\\//}; fi
  elif [[ $p != /* ]]; then
    p="$CONF_DIR/$p"
  fi
  printf '%s' "$p"
}
# Path for native Windows programs (mongosh.exe, jq.exe): C:/x/y. Unchanged on Linux.
to_native() {
  if [[ $IS_WIN == yes ]] && command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}
# Absolute path for printing (on Git Bash also shows the Windows form).
show_path() {
  local d f
  d=$(cd "$(dirname "$1")" && pwd); f="$d/$(basename "$1")"
  if [[ $IS_WIN == yes ]] && command -v cygpath >/dev/null 2>&1; then printf '%s  (%s)' "$f" "$(cygpath -w "$f")"; else printf '%s' "$f"; fi
}
now_ms() {
  if [[ -n ${EPOCHREALTIME:-} ]]; then local t=${EPOCHREALTIME/[.,]/}; printf '%s' "${t:0:${#t}-3}"; else printf '%s000' "$(date +%s)"; fi
}

# ---------------------------------------------------------------- read the conf file
[[ -f $CONF_FILE ]] || die "settings file not found: $CONF_FILE"
CONF_DIR=$(cd "$(dirname "$CONF_FILE")" && pwd)
CONF_FILE="$CONF_DIR/$(basename "$CONF_FILE")"

REQUIRED_KEYS="servers_file mongo_user auth_db password_env password_file mongosh_path jq_path tls tls_ca_file
tls_cert_key_file tls_allow_invalid connect_timeout check_timeout port_check_timeout response_warn_ms disk_warn_pct
disk_crit_pct conn_warn_pct repl_lag_warn_sec repl_lag_crit_sec recent_restart_hours mem_warn_pct cpu_warn_pct
collections_top_n collections_skip_dbs collections_scan_max log_lines_max ssh ssh_user ssh_key ssh_port ssh_command
ssh_df_exclude output_dir output_prefix output_formats email alert_emails alert_from email_subject mail_command
email_attachments"
NUMBER_KEYS="connect_timeout check_timeout port_check_timeout response_warn_ms disk_warn_pct disk_crit_pct conn_warn_pct
repl_lag_warn_sec repl_lag_crit_sec recent_restart_hours mem_warn_pct cpu_warn_pct collections_top_n collections_scan_max
log_lines_max ssh_port"
YESNO_KEYS="tls tls_allow_invalid ssh email"

declare -A CFG=()
while IFS= read -r line || [[ -n $line ]]; do
  line=${line%$'\r'}
  [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
  [[ $line =~ ^[[:space:]]*([A-Za-z0-9_]+)[[:space:]]*=[[:space:]]*(.*)$ ]] || die "bad line in $CONF_FILE: $line"
  key=${BASH_REMATCH[1]}; val=${BASH_REMATCH[2]}
  val=${val%"${val##*[![:space:]]}"}
  CFG[$key]=$val
done < "$CONF_FILE"
for k in $REQUIRED_KEYS; do [[ -v CFG[$k] ]] || die "setting '$k' is missing from $CONF_FILE"; done
for k in $NUMBER_KEYS; do [[ ${CFG[$k]} =~ ^[0-9]+$ ]] || die "setting '$k' must be a whole number (now: '${CFG[$k]}')"; done
for k in $YESNO_KEYS; do [[ ${CFG[$k]} == yes || ${CFG[$k]} == no ]] || die "setting '$k' must be yes or no (now: '${CFG[$k]}')"; done

# Programs
resolve_prog() { local p=$1; if [[ $p == */* || $p == *\\* ]]; then p=$(to_posix "$p"); [[ -x $p ]] && { printf '%s' "$p"; return 0; }; return 1; fi; command -v "$p" 2>/dev/null; }
MONGOSH=$(resolve_prog "${CFG[mongosh_path]}") || die "mongosh not found ('${CFG[mongosh_path]}'). Install mongosh or set mongosh_path."
JQ=$(resolve_prog "${CFG[jq_path]}") || die "jq not found ('${CFG[jq_path]}'). Install jq or set jq_path."
jqx() { run_nocr "$JQ" "$@"; }
HAVE_TIMEOUT=no
timeout --version 2>/dev/null | grep -qi coreutils && HAVE_TIMEOUT=yes

LIB_N=$(to_native "$SCRIPT_DIR/lib")
SERVERS_FILE=$(to_posix "${CFG[servers_file]}")
[[ -f $SERVERS_FILE ]] || die "servers file not found: $SERVERS_FILE (setting servers_file)"
OUT_DIR=$(to_posix "${CFG[output_dir]}")
mkdir -p "$OUT_DIR" || die "cannot create output_dir: $OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)

FORMATS=()
IFS=',' read -ra _f <<< "${CFG[output_formats]}"
for f in "${_f[@]}"; do f=${f// /}; [[ -z $f ]] && continue
  case $f in html|txt|csv) FORMATS+=("$f") ;; *) die "output_formats: unknown format '$f' (use html, txt, csv)" ;; esac; done
[[ ${#FORMATS[@]} -gt 0 ]] || die "output_formats is empty: choose at least one of html, txt, csv"

# Password: env var named in the conf first, then the password file. Never printed, never on a command line.
PASSWORD=""
if [[ -n ${CFG[password_env]} ]]; then
  [[ ${CFG[password_env]} =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "password_env must be an environment variable name"
  PASSWORD=${!CFG[password_env]:-}
fi
if [[ -z $PASSWORD && -n ${CFG[password_file]} ]]; then
  pf=$(to_posix "${CFG[password_file]}")
  [[ -r $pf ]] || die "password file not readable: $pf (setting password_file)"
  IFS= read -r PASSWORD < "$pf" || true
  PASSWORD=${PASSWORD%$'\r'}
fi
[[ -n $PASSWORD ]] || die "no password: set the environment variable named in password_env (${CFG[password_env]:-none}) or set password_file"
# Hex-encode so Git Bash never rewrites it (a value starting with / would be treated as a path).
PASSWORD_HEX=$(printf '%s' "$PASSWORD" | od -An -v -tx1 | tr -d ' \n\r')
unset PASSWORD

# ---------------------------------------------------------------- work folder (removed at the end)
WORK=$(mktemp -d "$(to_posix "${TMPDIR:-/tmp}")/mongo_health_check.XXXXXX") || die "cannot create a temp folder"
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------- checks
port_check() { # host port -> PC_STATE (open|refused|timeout), PC_MS
  local h=$1 p=$2 t0 rc pid n=0 max
  t0=$(now_ms)
  if [[ $HAVE_TIMEOUT == yes ]]; then
    timeout "${CFG[port_check_timeout]}" bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$h" "$p" 2>/dev/null; rc=$?
  else
    ( exec 3<>"/dev/tcp/$h/$p" ) 2>/dev/null & pid=$!
    max=$(( ${CFG[port_check_timeout]} * 10 ))
    while kill -0 "$pid" 2>/dev/null && (( n < max )); do sleep 0.1; n=$((n + 1)); done
    if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rc=124; else wait "$pid"; rc=$?; fi
  fi
  PC_MS=$(( $(now_ms) - t0 ))
  case $rc in 0) PC_STATE=open ;; 124) PC_STATE=timeout ;; *) PC_STATE=refused ;; esac
}

mongo_collect() { # host port outfile
  local out rc
  local -a cmd=("$MONGOSH" --nodb --norc --quiet "$(to_native "$SCRIPT_DIR/lib/collect.js")")
  [[ $HAVE_TIMEOUT == yes ]] && cmd=(timeout "${CFG[check_timeout]}" "${cmd[@]}")
  out=$(MHC_USER=${CFG[mongo_user]} MHC_PASSWORD_HEX=$PASSWORD_HEX MHC_AUTH_DB=${CFG[auth_db]} MHC_HOST=$1 MHC_PORT=$2 \
        MHC_CONNECT_TIMEOUT_SEC=${CFG[connect_timeout]} MHC_TLS=${CFG[tls]} \
        MHC_TLS_CA_FILE=$( [[ -n ${CFG[tls_ca_file]} ]] && to_native "$(to_posix "${CFG[tls_ca_file]}")" ) \
        MHC_TLS_CERT_KEY_FILE=$( [[ -n ${CFG[tls_cert_key_file]} ]] && to_native "$(to_posix "${CFG[tls_cert_key_file]}")" ) \
        MHC_TLS_ALLOW_INVALID=${CFG[tls_allow_invalid]} MHC_LOG_LINES_MAX=${CFG[log_lines_max]} \
        MHC_COLL_SKIP_DBS=${CFG[collections_skip_dbs]} MHC_COLL_SCAN_MAX=${CFG[collections_scan_max]} \
        MHC_COLL_TOP_N=${CFG[collections_top_n]} run_nocr "${cmd[@]}" 2>"$WORK/mongosh.err")
  rc=$?
  out=$(printf '%s\n' "$out" | grep '^MHC_JSON:' | tail -n 1)
  if [[ -n $out ]] && printf '%s' "${out#MHC_JSON:}" | jqx -e . >/dev/null 2>&1; then
    printf '%s' "${out#MHC_JSON:}" > "$3"
  else
    local why
    if [[ $rc -eq 124 ]]; then why="checks did not finish within check_timeout = ${CFG[check_timeout]} sec"
    else why=$(tr -d '\r' < "$WORK/mongosh.err" | grep -v '^[[:space:]]*$' | tail -n 1 | cut -c1-300); why=${why:-"mongosh exited with code $rc and no result"}; fi
    jqx -n --arg e "$why" '{ok:false, error:$e}' > "$3"
  fi
}

ssh_collect() { # host outfile
  local h=$1 out rc ex="" t
  if [[ ${CFG[ssh]} != yes ]]; then echo '{"enabled":false}' > "$2"; return; fi
  IFS=',' read -ra _x <<< "${CFG[ssh_df_exclude]}"
  for t in "${_x[@]}"; do t=${t// /}; [[ -n $t ]] && ex+=" -x $t"; done
  local remote="LC_ALL=C; export LC_ALL; echo ---UP; cat /proc/uptime; echo ---DF; df -Pk$ex; echo ---CPU; head -n 1 /proc/stat; sleep 1; head -n 1 /proc/stat"
  local -a cmd=("${CFG[ssh_command]}" -o BatchMode=yes -o ConnectTimeout="${CFG[connect_timeout]}" -p "${CFG[ssh_port]}")
  [[ -n ${CFG[ssh_key]} ]] && cmd+=(-i "$(to_posix "${CFG[ssh_key]}")")
  cmd+=("${CFG[ssh_user]}@$h" "$remote")
  [[ $HAVE_TIMEOUT == yes ]] && cmd=(timeout "${CFG[check_timeout]}" "${cmd[@]}")
  out=$(run_nocr "${cmd[@]}" 2>"$WORK/ssh.err" < /dev/null); rc=$?
  if [[ $rc -ne 0 ]]; then
    jqx -n --arg e "$(tr -d '\r' < "$WORK/ssh.err" | grep -v '^[[:space:]]*$' | tail -n 1 | cut -c1-200)" --arg rc "$rc" \
      '{enabled:true, ok:false, error:(if $e == "" then "ssh exit code " + $rc else $e end)}' > "$2"
    return
  fi
  printf '%s\n' "$out" | awk '
    /^---/ { sec=$0; next }
    sec=="---UP"  { printf "UP\t%s\n", $1 }
    sec=="---DF" && $1 != "Filesystem" && NF >= 6 { m=$6; for (i=7;i<=NF;i++) m=m" "$i; printf "DF\t%s\t%s\t%s\t%s\t%s\n", $1, $2, $3, $4, m }
    sec=="---CPU" && $1=="cpu" { n++; idle=$5+$6; tot=0; for (i=2;i<=NF;i++) tot+=$i; if (n==1) { i1=idle; t1=tot } else if (tot>t1) printf "CPU\t%.1f\n", 100*(1-(idle-i1)/(tot-t1)) }
  ' | jqx -R -s '
      split("\n") | map(select(length > 0) | split("\t")) as $l
      | {enabled: true, ok: true,
         os_uptime_sec: ([$l[] | select(.[0] == "UP") | .[1] | tonumber] | first),
         cpu_pct: ([$l[] | select(.[0] == "CPU") | .[1] | tonumber] | first),
         df: [$l[] | select(.[0] == "DF") | {fs: .[1], size_k: (.[2]|tonumber), used_k: (.[3]|tonumber), avail_k: (.[4]|tonumber), mount: .[5]}]}
      | if .os_uptime_sec == null then .ok = false | .error = "no /proc/uptime answer (is the server Linux?)" else . end' > "$2" \
    || echo '{"enabled":true,"ok":false,"error":"could not read the SSH answer"}' > "$2"
}

# ---------------------------------------------------------------- run
RUN_STAMP=$(date +%Y%m%d_%H%M%S)
RUN_TIME=$(date '+%d %b %Y %H:%M %Z')
# Git Bash time zone names are unreliable (UTC shows as "CUT"), so show the offset there instead.
[[ $IS_WIN == yes ]] && RUN_TIME=$(date '+%d %b %Y %H:%M UTC%:z')
NOW_MS=$(now_ms)
n=0
while IFS= read -r line || [[ -n $line ]]; do
  line=${line%$'\r'}; line=${line%%#*}; line=${line//[[:space:]]/}
  [[ -z $line ]] && continue
  [[ $line =~ ^(.+):([0-9]+)$ ]] || die "bad line in $SERVERS_FILE: '$line' (use host:port)"
  host=${BASH_REMATCH[1]}; port=${BASH_REMATCH[2]}
  n=$((n + 1))
  info "[$n] $host:$port"
  port_check "$host" "$port"
  if [[ $PC_STATE == open ]]; then
    mongo_collect "$host" "$port" "$WORK/m$n.json"
    ssh_collect "$host" "$WORK/s$n.json"
  else
    echo '{"ok":false,"error":"port not open"}' > "$WORK/m$n.json"
    echo '{"enabled":false}' > "$WORK/s$n.json"
  fi
  jqx -n --arg name "$host:$port" --arg host "$host" --argjson port "$port" --arg st "$PC_STATE" --argjson ms "$PC_MS" \
      --slurpfile m "$(to_native "$WORK/m$n.json")" --slurpfile s "$(to_native "$WORK/s$n.json")" \
      '{name:$name, host:$host, port:{port:$port, state:$st, ms:$ms}, m:$m[0], ssh:$s[0]}' > "$WORK/raw$n.json" \
    || die "internal error building results for $host:$port"
done < "$SERVERS_FILE"
[[ $n -gt 0 ]] || die "no servers listed in $SERVERS_FILE"

raw_files=()
for ((i = 1; i <= n; i++)); do raw_files+=("$(to_native "$WORK/raw$i.json")"); done
jqx -s . "${raw_files[@]}" > "$WORK/raw.json" || die "internal error collecting results"

THRESHOLDS_JSON=$(jqx -n \
  --arg mongo_user "${CFG[mongo_user]}" --arg auth_db "${CFG[auth_db]}" --arg collections_skip_dbs "${CFG[collections_skip_dbs]}" \
  --argjson port_check_timeout "${CFG[port_check_timeout]}" --argjson response_warn_ms "${CFG[response_warn_ms]}" \
  --argjson disk_warn_pct "${CFG[disk_warn_pct]}" --argjson disk_crit_pct "${CFG[disk_crit_pct]}" \
  --argjson conn_warn_pct "${CFG[conn_warn_pct]}" --argjson repl_lag_warn_sec "${CFG[repl_lag_warn_sec]}" \
  --argjson repl_lag_crit_sec "${CFG[repl_lag_crit_sec]}" --argjson recent_restart_hours "${CFG[recent_restart_hours]}" \
  --argjson mem_warn_pct "${CFG[mem_warn_pct]}" --argjson cpu_warn_pct "${CFG[cpu_warn_pct]}" \
  --argjson collections_top_n "${CFG[collections_top_n]}" --argjson collections_scan_max "${CFG[collections_scan_max]}" \
  --argjson log_lines_max "${CFG[log_lines_max]}" '$ARGS.named')

jqx -L "$LIB_N" --slurpfile raw "$(to_native "$WORK/raw.json")" --argjson th "$THRESHOLDS_JSON" --argjson now_ms "$NOW_MS" \
    -n -f "$LIB_N/evaluate.jq" > "$WORK/model.json" || die "internal error evaluating results"

# ---------------------------------------------------------------- reports
BASE="$OUT_DIR/${CFG[output_prefix]}_$RUN_STAMP"
OUTPUTS=()
for f in "${FORMATS[@]}"; do OUTPUTS+=("$(show_path "$BASE.$f")"); done
OUTPUTS_JSON=$(printf '%s\n' "${OUTPUTS[@]}" | jqx -R -s 'split("\n") | map(select(length > 0))')
META_JSON=$(jqx -n --arg run_time "$RUN_TIME" --arg conf "$(show_path "$CONF_FILE")" --arg version "$VERSION" \
  --argjson outputs "$OUTPUTS_JSON" --argjson th "$THRESHOLDS_JSON" '
  {run_time:$run_time, conf:$conf, version:$version, outputs:$outputs,
   thresholds: [
     ["port_check_timeout",  $th.port_check_timeout,   "seconds to wait for the TCP port"],
     ["response_warn_ms",    $th.response_warn_ms,     "ping response time (ms) at or above this = WARN"],
     ["disk_warn_pct",       $th.disk_warn_pct,        "disk used % at or above this = WARN"],
     ["disk_crit_pct",       $th.disk_crit_pct,        "disk used % at or above this = CRITICAL"],
     ["conn_warn_pct",       $th.conn_warn_pct,        "connections used % at or above this = WARN"],
     ["repl_lag_warn_sec",   $th.repl_lag_warn_sec,    "secondary lag (sec) at or above this = WARN"],
     ["repl_lag_crit_sec",   $th.repl_lag_crit_sec,    "secondary lag (sec) at or above this = CRITICAL"],
     ["recent_restart_hours",$th.recent_restart_hours, "uptime (hours) below this = WARN (recent restart)"],
     ["mem_warn_pct",        $th.mem_warn_pct,         "mongod resident memory % of RAM at or above this = WARN"],
     ["cpu_warn_pct",        $th.cpu_warn_pct,         "server CPU % (via SSH) at or above this = WARN"],
     ["collections_top_n",   $th.collections_top_n,    "largest collections listed per server"],
     ["log_lines_max",       $th.log_lines_max,        "newest F/E log lines shown per server"]
   ] | map(map(tostring))}')

render() { # format file
  case $1 in
    html) jqx -r -L "$LIB_N" --argjson meta "$META_JSON" -j -f "$LIB_N/render_html.jq" "$(to_native "$WORK/model.json")" > "$2" ;;
    txt)  jqx -r -L "$LIB_N" --argjson meta "$META_JSON" --arg mode full -j -f "$LIB_N/render_txt.jq" "$(to_native "$WORK/model.json")" > "$2" ;;
    csv)  jqx -r -L "$LIB_N" -j -f "$LIB_N/render_csv.jq" "$(to_native "$WORK/model.json")" | awk '{ printf "%s\r\n", $0 }' > "$2" ;;
  esac
}
for f in "${FORMATS[@]}"; do render "$f" "$BASE.$f" || die "could not write $BASE.$f"; done

WORST=$(jqx -r .worst "$(to_native "$WORK/model.json")")
COUNTS=$(jqx -r '.counts | "\(.total) servers: \(.ok) OK, \(.warn) WARN, \(.crit) CRITICAL"' "$(to_native "$WORK/model.json")")

# ---------------------------------------------------------------- email
EMAIL_NOTE=""
send_email() {
  local -a mailcmd atts=()
  read -ra mailcmd <<< "${CFG[mail_command]}"
  [[ ${#mailcmd[@]} -gt 0 ]] || { EMAIL_NOTE="email NOT sent: mail_command is empty"; return 1; }
  if ! command -v "${mailcmd[0]}" >/dev/null 2>&1; then
    EMAIL_NOTE="email NOT sent: mail program '${mailcmd[0]}' was not found"
    [[ $IS_WIN == yes ]] && EMAIL_NOTE+=" (Git Bash on Windows has no sendmail; run from Linux or set mail_command)"
    return 1
  fi
  [[ -n ${CFG[alert_emails]} ]] || { EMAIL_NOTE="email NOT sent: alert_emails is empty"; return 1; }
  local a f
  IFS=',' read -ra _a <<< "${CFG[email_attachments]}"
  for a in "${_a[@]}"; do a=${a// /}; [[ -z $a ]] && continue
    case $a in html|txt|csv) ;; *) warn "email_attachments: unknown format '$a' ignored"; continue ;; esac
    if [[ " ${FORMATS[*]} " == *" $a "* ]]; then atts+=("$a"); else warn "email_attachments: '$a' is not in output_formats, so it is not attached"; fi
  done
  jqx -r -L "$LIB_N" --argjson meta "$META_JSON" --arg mode summary -j -f "$LIB_N/render_txt.jq" "$(to_native "$WORK/model.json")" > "$WORK/summary.txt" || return 1
  local b="mhc_${RUN_STAMP}_$$" enc=(base64)
  command -v base64 >/dev/null 2>&1 || enc=(openssl base64)
  {
    printf 'From: %s\r\nTo: %s\r\nSubject: %s: %s (%s)\r\nMIME-Version: 1.0\r\n' "${CFG[alert_from]}" "${CFG[alert_emails]}" "${CFG[email_subject]}" "$WORST" "$COUNTS"
    printf 'Content-Type: multipart/mixed; boundary="%s"\r\n\r\n--%s\r\n' "$b" "$b"
    printf 'Content-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n'
    cat "$WORK/summary.txt"
    for a in "${atts[@]}"; do
      f="$BASE.$a"
      case $a in html) ct=text/html ;; txt) ct=text/plain ;; csv) ct=text/csv ;; esac
      printf '\r\n--%s\r\nContent-Type: %s; charset=UTF-8; name="%s"\r\nContent-Disposition: attachment; filename="%s"\r\nContent-Transfer-Encoding: base64\r\n\r\n' \
        "$b" "$ct" "$(basename "$f")" "$(basename "$f")"
      "${enc[@]}" < "$f"
    done
    printf '\r\n--%s--\r\n' "$b"
  } > "$WORK/mail.eml"
  if "${mailcmd[@]}" < "$WORK/mail.eml" 2>"$WORK/mail.err"; then
    EMAIL_NOTE="email sent to ${CFG[alert_emails]}"; [[ ${#atts[@]} -gt 0 ]] && EMAIL_NOTE+=" (attached: ${atts[*]})" || EMAIL_NOTE+=" (summary only, no attachments)"
    return 0
  fi
  EMAIL_NOTE="email NOT sent: '${CFG[mail_command]}' failed: $(tr -d '\r' < "$WORK/mail.err" | tail -n 1)"
  return 1
}
if [[ ${CFG[email]} == yes ]]; then send_email || warn "$EMAIL_NOTE. The reports were still written."; fi

# ---------------------------------------------------------------- finish
echo ""
echo "Overall status: $WORST ($COUNTS)"
[[ -n $EMAIL_NOTE ]] && echo "Email: $EMAIL_NOTE"
echo "Reports written:"
for o in "${OUTPUTS[@]}"; do echo "  $o"; done
case $WORST in CRITICAL) exit 2 ;; WARN) exit 1 ;; *) exit 0 ;; esac
