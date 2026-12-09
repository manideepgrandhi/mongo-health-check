#!/usr/bin/env bash
# Runs mongo_health_check.sh against a REAL replica set started by tests/setup_test_rs.sh
# (127.0.0.1:27101-27103) plus one closed port (27199), and checks every section is filled in.
# Usage: MHC_IT_PW=<monitor password> MHC_IT_MONGOSH=<path to mongosh> bash tests/integration_real.sh [ssh-local]
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
: "${MHC_IT_PW:?set MHC_IT_PW}" "${MHC_IT_MONGOSH:?set MHC_IT_MONGOSH}"
T=${MHC_IT_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/mhc_it.XXXXXX")}
mkdir -p "$T"
echo "Output folder: $T"
PASS=0; FAIL=0
check() { local d=$1; shift; if "$@"; then PASS=$((PASS + 1)); echo "  ok   - $d"; else FAIL=$((FAIL + 1)); echo "  FAIL - $d"; fi; }
printf '127.0.0.1:27101\n127.0.0.1:27102\n127.0.0.1:27103\n127.0.0.1:27199\n' > "$T/servers.txt"
C="$T/mongo_health_check.conf"
SSH=no; [[ ${1:-} == ssh-local ]] && SSH=yes
S="$T/servers.txt" M="$MHC_IT_MONGOSH" O="$T/reports" SSHV="$SSH" SC="$HERE/stub/ssh" awk '
  /^servers_file *=/ {print "servers_file = " ENVIRON["S"]; next}
  /^mongosh_path *=/ {print "mongosh_path = " ENVIRON["M"]; next}
  /^password_env *=/ {print "password_env = MHC_IT_PW"; next}
  /^output_dir *=/   {print "output_dir = " ENVIRON["O"]; next}
  /^ssh *=/          {print "ssh = " ENVIRON["SSHV"]; next}
  /^ssh_command *=/  {print "ssh_command = " ENVIRON["SC"]; next}
  /^ssh_key *=/      {print "ssh_key ="; next}
  {print}' "$ROOT/mongo_health_check.conf" > "$C"
MHC_STUB_SSH_LOCAL=yes bash "$ROOT/mongo_health_check.sh" -c "$C" > "$T/run.out" 2> "$T/run.err"; rc=$?
cat "$T/run.out"
TXT=$(ls -t "$T/reports"/*.txt | head -n 1); CSV=$(ls -t "$T/reports"/*.csv | head -n 1); HTML=$(ls -t "$T/reports"/*.html | head -n 1)
check "exit code 2 because of the closed port (got $rc)" test "$rc" -eq 2
check "three servers logged in" test "$(grep -c 'Login            ok' "$TXT")" -eq 3
check "real MongoDB version shown" grep -qE 'MongoDB version  [0-9]+\.[0-9]+\.[0-9]+' "$TXT"
check "one PRIMARY and two SECONDARY roles" bash -c "grep -c 'PRIMARY (rs0)' '$TXT' | grep -qx 1 && grep -c 'SECONDARY (rs0)' '$TXT' | grep -qx 2"
check "uptime filled" grep -qE 'mongod uptime +[0-9]+' "$TXT"
check "kernel version filled" grep -qE 'Kernel version +[^ -]' "$TXT"
check "CPUs and RAM filled" bash -c "grep -qE 'CPUs +[0-9]+' '$TXT' && grep -qE 'Total RAM +[0-9.]+ [GMT]B' '$TXT'"
check "replication: 3 members in each reachable section" test "$(grep -cE '^  127\.0\.0\.1:2710[123] +(PRIMARY|SECONDARY)' "$TXT")" -eq 9
check "data disk read from MongoDB" grep -q 'data disk (dbPath)' "$TXT"
check "mongod resident memory filled" grep -qE 'mongod memory \(resident\) +[0-9,]+ MB' "$TXT"
check "connections filled" grep -qE '  Current +[0-9]+' "$TXT"
check "critical errors section read the log" grep -qE 'Fatal \(F\) log lines +[0-9]+' "$TXT"
check "database status lists orders" grep -qE '^  orders +[0-9.]+ [KMG]?B' "$TXT"
check "collection status lists orders.order_events" grep -q 'orders.order_events  50,000' "$TXT"
check "closed port is CRITICAL" grep -q 'TCP port 27199  closed' "$TXT"
check "html and csv written" test -s "$HTML" -a -s "$CSV"
check "no 'Could not read' errors (user roles are enough)" bash -c "! grep -q 'Could not read' '$TXT'"
if [[ $SSH == yes ]]; then
  check "SSH (local) drives, CPU and boot time" bash -c "grep -q 'via SSH' '$TXT' && grep -qE 'Server CPU +[0-9.]+%' '$TXT' && grep -q 'OS boot time .*ago' '$TXT'"
fi
echo ""
echo "Passed: $PASS  Failed: $FAIL"
[[ $FAIL -eq 0 ]]
