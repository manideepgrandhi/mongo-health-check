#!/usr/bin/env bash
# Starts a throw-away 3-member replica set on 127.0.0.1:27101-27103 for the real-MongoDB test,
# creates a read-only user (clusterMonitor + readAnyDatabase) and some test data.
# Works on Linux and Git Bash for Windows.
# Usage: MHC_IT_PW=<monitor password> bash tests/setup_test_rs.sh <folder with mongod and mongosh> <data folder>
set -eu
BIN=$1; BASE=$2
: "${MHC_IT_PW:?set MHC_IT_PW}"
export MSYS_NO_PATHCONV=1
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
MONGOD="$BIN/mongod"; MONGOSH="$BIN/mongosh"
[[ -x $MONGOD || -x $MONGOD.exe ]] || { echo "mongod not found in $BIN"; exit 1; }
mkdir -p "$BASE"
ADMIN_PW=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
printf '%s' "$ADMIN_PW" > "$BASE/admin_pw"
od -An -N48 -tx1 /dev/urandom | tr -d ' \n' > "$BASE/keyfile"; chmod 600 "$BASE/keyfile"
for i in 1 2 3; do
  mkdir -p "$BASE/n$i"
  "$MONGOD" --replSet rs0 --port 2710$i --dbpath "$(native "$BASE/n$i")" --bind_ip 127.0.0.1 --keyFile "$(native "$BASE/keyfile")" \
    --logpath "$(native "$BASE/n$i.log")" --wiredTigerCacheSizeGB 0.25 > /dev/null 2>&1 &
done
sh_() { "$MONGOSH" --quiet --norc "$@" | tr -d '\r'; }
for _ in $(seq 1 60); do sh_ --port 27101 --eval 'db.runCommand({ping:1}).ok' 2>/dev/null | grep -q 1 && break; sleep 1; done
sh_ --port 27101 --eval 'rs.initiate({_id:"rs0",members:[{_id:0,host:"127.0.0.1:27101",priority:2},{_id:1,host:"127.0.0.1:27102"},{_id:2,host:"127.0.0.1:27103"}]}).ok'
for _ in $(seq 1 60); do sh_ --port 27101 --eval 'db.hello().isWritablePrimary' 2>/dev/null | grep -q true && break; sleep 1; done
# First user through the localhost exception; passwords go in through a temp JS file, not the command line.
cat > "$BASE/users.js" <<JS
const pw = require('fs').readFileSync('$(native "$BASE/admin_pw")', 'utf8');
db.getSiblingDB('admin').createUser({user: 'admin', pwd: pw, roles: ['root']});
JS
sh_ --port 27101 "$(native "$BASE/users.js")"
printf '%s' "$MHC_IT_PW" > "$BASE/monitor_pw"
cat > "$BASE/data.js" <<JS
const fs = require('fs');
const c = new Mongo('mongodb://admin:' + fs.readFileSync('$(native "$BASE/admin_pw")', 'utf8') + '@127.0.0.1:27101/?authSource=admin&directConnection=true');
const a = c.getDB('admin');
a.createUser({user: 'ci_dbops', pwd: fs.readFileSync('$(native "$BASE/monitor_pw")', 'utf8'), roles: ['clusterMonitor', 'readAnyDatabase']});
const o = c.getDB('orders');
o.orders.insertMany(Array.from({length: 20000}, (_, i) => ({_id: i, cust: i % 500, amt: i * 1.5})));
o.orders.createIndex({cust: 1});
o.order_events.insertMany(Array.from({length: 50000}, (_, i) => ({o: i % 20000, p: 'x'.repeat(50)})));
o.customers.insertMany(Array.from({length: 500}, (_, i) => ({_id: i, name: 'cust' + i})));
c.getDB('reports').daily.insertMany(Array.from({length: 1000}, (_, i) => ({d: i})));
let up = 0;
for (let t = 0; t < 60 && up < 3; t++) { up = a.runCommand({replSetGetStatus: 1}).members.filter(m => m.stateStr === 'PRIMARY' || m.stateStr === 'SECONDARY').length; if (up < 3) sleep(1000); }
print('members ready: ' + up);
JS
sh_ --nodb "$(native "$BASE/data.js")"
echo "replica set ready on 127.0.0.1:27101-27103 (data in $BASE)"
