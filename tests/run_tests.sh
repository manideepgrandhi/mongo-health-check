#!/usr/bin/env bash
# Offline tests for mongo_health_check.sh using recorded MongoDB answers (stub mongosh, ssh, sendmail).
# Runs on Linux and Git Bash for Windows. Needs: bash, jq, python (only to open test TCP ports).
# Usage: bash tests/run_tests.sh
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
SCRIPT="$ROOT/mongo_health_check.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/mhc_tests.XXXXXX")
echo "Test folder: $T"
PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { local d=$1; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
has()  { grep -qF -- "$2" "$1"; }
hasnt() { ! grep -qF -- "$2" "$1"; }

PY=""
for p in python3 python; do "$p" --version > /dev/null 2>&1 && { PY=$p; break; }; done   # skips the Windows Store python3 alias
[[ -n $PY ]] || { echo "python is needed to open test ports"; exit 1; }
"$PY" "$HERE/listen.py" 37017 37018 37019 > "$T/listen.log" 2>&1 &
LPID=$!
for _ in $(seq 1 50); do grep -q listening "$T/listen.log" 2>/dev/null && break; sleep 0.2; done
trap 'kill $LPID 2>/dev/null' EXIT

export MHC_STUB_FIXTURES="$HERE/fixtures" MHC_STUB_EXPECT_PW='/s3cr"et pass;word' MHC_STUB_MAIL_OUT="$T/mail.eml"
export TEST_MONGO_PW="$MHC_STUB_EXPECT_PW"

make_conf() { # name key=value...
  local f="$T/$1.conf"; shift
  cp "$ROOT/mongo_health_check.conf" "$f"
  local kv k v
  for kv in "$@"; do k=${kv%%=*}; v=${kv#*=}
    # values go through the environment: awk -v would eat the backslashes in Windows paths
    K=$k V=$v awk '$0 ~ "^"ENVIRON["K"]"[ ]*=" {print ENVIRON["K"]" = "ENVIRON["V"]; next} {print}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  done
  printf '%s' "$f"
}
printf '127.0.0.1:37017\n127.0.0.1:37018\n# comment line\n\n127.0.0.1:37019\n127.0.0.1:37099\n' > "$T/servers.txt"
COMMON=(servers_file="$T/servers.txt" password_env=TEST_MONGO_PW mongosh_path="$HERE/stub/mongosh" output_dir="$T/out")

latest() { ls -t "$1"/*."$2" 2>/dev/null | head -n 1; }

echo "1. Full run: three servers + one closed port"
C=$(make_conf full "${COMMON[@]}")
bash "$SCRIPT" -c "$C" > "$T/full.out" 2> "$T/full.err"; rc=$?
check "exit code 2 when a server is CRITICAL (got $rc)" test "$rc" -eq 2
TXT=$(latest "$T/out" txt); HTML=$(latest "$T/out" html); CSV=$(latest "$T/out" csv)
check "txt, html and csv written" test -s "$TXT" -a -s "$HTML" -a -s "$CSV"
check "full output paths printed" has "$T/full.out" "$T/out/"
for s in "1. Port open" "2. Connectivity" "3. Uptime" "4. OS & kernel" "5. Replication health" "6. Drive space" \
         "7. CPU & memory" "8. Connections" "9. Critical errors" "10. Database status" "11. Collection status"; do
  check "section '$s' in txt" has "$TXT" "$s"
done
check "kernel version shown" has "$TXT" "6.1.112-122.189.amzn2023.x86_64"
check "closed port is CRITICAL" has "$TXT" "closed (connection refused"
check "closed server skips sections 3-11 in one block" has "$TXT" "3. Uptime - 11. Collection status"
check "lagging secondary has WARN overall" grep -q "127.0.0.1:37018 .*WARN$" "$TXT"
check "disk 84% is WARN" grep -q "data disk (dbPath).*84%.*WARN" "$TXT"
check "error log lines shown" has "$TXT" "Error in heartbeat"
check "recent restart flagged" has "$TXT" "restarted within recent_restart_hours"
check "no carriage returns in txt" hasnt "$TXT" $'\r'
check "summary table first" bash -c "head -n 12 '$TXT' | grep -q SUMMARY"

echo "2. Replication colouring: only this server's own row"
awk '/^SERVER: 127.0.0.1:37017/{f=1} /^SERVER: 127.0.0.1:37018/{f=0} f' "$TXT" > "$T/prim.txt"
awk '/^SERVER: 127.0.0.1:37018/{f=1} /^SERVER: 127.0.0.1:37019/{f=0} f' "$TXT" > "$T/lagr.txt"
check "in the primary's section the lagging member is neutral" bash -c "grep '127.0.0.1:37018  SECONDARY' '$T/prim.txt' | grep -qv WARN"
check "the primary's own worst status is OK" has "$T/prim.txt" "SERVER: 127.0.0.1:37017    Worst status: OK"
check "in its own section the lagging member is WARN" bash -c "grep '127.0.0.1:37018  SECONDARY' '$T/lagr.txt' | grep -q 'WARN.*this server'"
check "html primary section has no badge on other members" bash -c \
  "awk '/id=\"s/{n++} n==1' '$HTML' | grep '127.0.0.1:37018</td>' | grep -qv 'b warn'"

echo "3. CSV is Excel-safe"
check "csv uses CRLF line endings" bash -c "head -n 1 '$CSV' | od -c | grep -q '\\\\r'"
check "csv header" bash -c "head -n 1 '$CSV' | tr -d '\r' | grep -qx '\"=\"\"server\"\"\",\"=\"\"section\"\"\",\"=\"\"check\"\"\",\"=\"\"value\"\"\",\"=\"\"status\"\"\",\"=\"\"note\"\"\"'"
check "every csv cell is wrapped as =\"...\"" bash -c "tr -d '\r' < '$CSV' | awk -F'\",\"' '{ for (i=1;i<=NF;i++) { c=\$i; gsub(/^\"/,\"\",c); gsub(/\"\$/,\"\",c); if (c !~ /^=\"\"/) bad=1 } } END { exit bad }'"
check "7/7 kept as text inside a cell" has "$CSV" '7/7 retries'
check "csv has one row per skipped check (N/A)" bash -c "grep -c '127.0.0.1:37099.*N/A' '$CSV' | grep -qx 13"

echo "4. Password safety"
check "password not in console output" bash -c "! grep -qF -- \"\$TEST_MONGO_PW\" '$T/full.out' '$T/full.err'"
check "password not in reports" bash -c "! grep -qF -- \"\$TEST_MONGO_PW\" '$TXT' '$HTML' '$CSV'"
check "stub got the password through the environment (logins ok)" has "$TXT" "Login            ok"
C=$(make_conf badpw "${COMMON[@]}" password_env=WRONG_PW_VAR)
WRONG_PW_VAR=nope bash "$SCRIPT" -c "$C" > /dev/null 2>&1; rc=$?
check "wrong password -> CRITICAL login failed (rc $rc)" test "$rc" -eq 2
check "login failure shown" has "$(latest "$T/out" txt)" "failed: Authentication failed."
pwf="$T/pw.txt"; printf '%s\r\n' "$TEST_MONGO_PW" > "$pwf"
C=$(make_conf pwfile "${COMMON[@]}" password_env= password_file="$pwf")
bash "$SCRIPT" -c "$C" > /dev/null 2>&1; rc=$?
check "password file with CRLF works (rc $rc)" bash -c "test $rc -eq 2 && grep -q 'Login            ok' '$(latest "$T/out" txt)'"
C=$(make_conf nopw "${COMMON[@]}" password_env=NOT_SET_VAR)
bash "$SCRIPT" -c "$C" > /dev/null 2> "$T/nopw.err"; rc=$?
check "no password -> exit 3" test "$rc" -eq 3

echo "5. Settings"
C=$(make_conf txtonly "${COMMON[@]}" output_dir="$T/out_txt" output_formats=txt)
bash "$SCRIPT" -c "$C" > /dev/null 2>&1
check "output_formats = txt writes only txt" bash -c "ls '$T/out_txt' | grep -q 'txt$' && ! ls '$T/out_txt' | grep -q 'html$\|csv$'"
C=$(make_conf missing "${COMMON[@]}"); grep -v '^disk_warn_pct' "$C" > "$C.2"
bash "$SCRIPT" -c "$C.2" > /dev/null 2> "$T/missing.err"; rc=$?
check "missing setting -> exit 3 with a clear message" bash -c "test $rc -eq 3 && grep -q \"'disk_warn_pct' is missing\" '$T/missing.err'"
C=$(make_conf crlf "${COMMON[@]}" output_dir="$T/out_crlf"); awk '{printf "%s\r\n", $0}' "$C" > "$C.crlf"
bash "$SCRIPT" -c "$C.crlf" > /dev/null 2>&1; rc=$?
check "conf saved with Windows line endings works (rc $rc)" test "$rc" -eq 2
C=$(make_conf thr "${COMMON[@]}" output_dir="$T/out_thr" disk_warn_pct=90 disk_crit_pct=95 repl_lag_warn_sec=30 recent_restart_hours=1)
printf '127.0.0.1:37018\n' > "$T/one.txt"; sed -i.bak "s#^servers_file = .*#servers_file = $T/one.txt#" "$C"
bash "$SCRIPT" -c "$C" > /dev/null 2>&1; rc=$?
check "thresholds come from the conf: lagging server OK when limits raised (rc $rc)" bash -c "test $rc -eq 1 && grep -q 'data disk (dbPath).*84%.*OK' '$(latest "$T/out_thr" txt)'"
check "exit code 1 for WARN only" test "$rc" -eq 1
if command -v cygpath > /dev/null 2>&1; then
  W=$(cygpath -w "$T/out_win")
  C=$(make_conf winpath "${COMMON[@]}" output_dir="$W")
  bash "$SCRIPT" -c "$C" > "$T/win.out" 2>&1
  check "Windows path in output_dir ($W)" bash -c "ls '$T/out_win' | grep -q html"
  check "Windows form of the path printed" has "$T/win.out" "$W"
fi

echo "6. SSH (stub)"
C=$(make_conf ssh "${COMMON[@]}" output_dir="$T/out_ssh" ssh=yes ssh_command="$HERE/stub/ssh" ssh_key=)
bash "$SCRIPT" -c "$C" > /dev/null 2>&1
S=$(latest "$T/out_ssh" txt)
check "drives via SSH listed" has "$S" "/var/log"
check "/var/log 85% is WARN" grep -q "/var/log .*85%.*via SSH  WARN" "$S"
check "server CPU via SSH" grep -q "Server CPU .*50%" "$S"
check "OS boot time via SSH" grep -q "OS boot time .*ago" "$S"
C=$(make_conf sshfail "${COMMON[@]}" output_dir="$T/out_sshf" ssh=yes ssh_command="$HERE/stub/ssh" ssh_key=)
MHC_STUB_SSH_FAIL=yes bash "$SCRIPT" -c "$C" > /dev/null 2>&1
check "SSH failure is shown, not silent" has "$(latest "$T/out_sshf" txt)" "SSH failed: ssh: connect to host"

echo "7. Email"
C=$(make_conf mail1 "${COMMON[@]}" output_dir="$T/out_m1" email=yes mail_command="$HERE/stub/sendmail -t" email_attachments=csv)
bash "$SCRIPT" -c "$C" > "$T/m1.out" 2>&1
check "email sent message printed" has "$T/m1.out" "email sent to"
check "only csv attached" bash -c "grep -q 'filename=\".*\\.csv\"' '$T/mail.eml' && ! grep -q 'filename=\".*\\.html\"' '$T/mail.eml'"
check "subject has worst status" grep -q "^Subject: MongoDB health check: CRITICAL" "$T/mail.eml"
check "summary lists problems" has "$T/mail.eml" "PROBLEMS"
check "mail command got -t" grep -qx -- "-t" "$T/mail.eml.args"
C=$(make_conf mail2 "${COMMON[@]}" output_dir="$T/out_m2" email=yes mail_command="$HERE/stub/sendmail -t" email_attachments=)
bash "$SCRIPT" -c "$C" > "$T/m2.out" 2>&1
check "empty email_attachments = summary only" bash -c "! grep -q 'filename=' '$T/mail.eml' && grep -q 'summary only' '$T/m2.out'"
C=$(make_conf mail3 "${COMMON[@]}" output_dir="$T/out_m3" email=yes mail_command="$HERE/stub/sendmail -t" email_attachments="html, txt,csv")
bash "$SCRIPT" -c "$C" > /dev/null 2>&1
check "all three attached" test "$(grep -c 'filename=' "$T/mail.eml")" -eq 3
C=$(make_conf mail4 "${COMMON[@]}" output_dir="$T/out_m4" email=yes mail_command="no_such_mailer_xyz -t")
bash "$SCRIPT" -c "$C" > "$T/m4.out" 2> "$T/m4.err"; rc=$?
check "missing mail program -> clear warning" has "$T/m4.err" "email NOT sent: mail program 'no_such_mailer_xyz' was not found"
check "reports still written and exit code still health-based (rc $rc)" bash -c "test $rc -eq 2 && ls '$T/out_m4' | grep -q html"

echo ""
echo "Passed: $PASS  Failed: $FAIL"
[[ $FAIL -eq 0 ]]
