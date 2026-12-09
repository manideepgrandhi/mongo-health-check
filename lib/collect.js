// mongo-health-check collector. Runs inside: mongosh --nodb --norc --quiet lib/collect.js
// Read-only: it only runs hello, ping, buildInfo, serverStatus, hostInfo, replSetGetStatus,
// getLog, listDatabases, dbStats, listCollections and $collStats. It never writes.
// Connection details come from environment variables set by mongo_health_check.sh,
// so the password is never on the command line (not visible in ps).
const env = process.env;
const out = { ok: false, collected_ms: Date.now() };

function num(x) {
  if (x === null || x === undefined) return null;
  if (typeof x === 'object' && typeof x.toNumber === 'function') return x.toNumber();
  const v = Number(x);
  return Number.isFinite(v) ? v : null;
}
function ms(d) { if (!d) return null; const v = new Date(d).getTime(); return Number.isFinite(v) && v > 0 ? v : null; }
function err(e) { return String((e && (e.errmsg || e.message)) || e).replace(/\s+/g, ' ').slice(0, 400); }
function run(db, cmd) { const r = db.runCommand(cmd); if (!r || r.ok !== 1) throw new Error((r && r.errmsg) || 'command failed'); return r; }
function section(name, fn) { try { out[name] = fn(); } catch (e) { out[name] = { error: err(e) }; } }

let conn;
try {
  const enc = encodeURIComponent;
  const t = Number(env.MHC_CONNECT_TIMEOUT_SEC) * 1000;
  let uri = 'mongodb://' + enc(env.MHC_USER) + ':' + enc(Buffer.from(env.MHC_PASSWORD_HEX || '', 'hex').toString('utf8')) + '@' + env.MHC_HOST + ':' + env.MHC_PORT +
    '/?authSource=' + enc(env.MHC_AUTH_DB) + '&directConnection=true&readPreference=nearest' +
    '&serverSelectionTimeoutMS=' + t + '&connectTimeoutMS=' + t + '&appName=mongo-health-check';
  if (env.MHC_TLS === 'yes') {
    uri += '&tls=true';
    if (env.MHC_TLS_CA_FILE) uri += '&tlsCAFile=' + enc(env.MHC_TLS_CA_FILE);
    if (env.MHC_TLS_CERT_KEY_FILE) uri += '&tlsCertificateKeyFile=' + enc(env.MHC_TLS_CERT_KEY_FILE);
    if (env.MHC_TLS_ALLOW_INVALID === 'yes') uri += '&tlsAllowInvalidCertificates=true&tlsAllowInvalidHostnames=true';
  }
  conn = new Mongo(uri);
  const admin = conn.getDB('admin');
  run(admin, { ping: 1 });               // first command = login
  const t0 = Date.now();
  run(admin, { ping: 1 });
  out.response_ms = Date.now() - t0;
  out.ok = true;
} catch (e) {
  out.error = err(e);
}

if (out.ok) {
  const admin = conn.getDB('admin');
  section('build', () => ({ version: run(admin, { buildInfo: 1 }).version }));
  section('hello', () => {
    const h = run(admin, { hello: 1 });
    return { setName: h.setName || null, primary: !!h.isWritablePrimary, secondary: !!h.secondary,
             arbiter: !!h.arbiterOnly, mongos: h.msg === 'isdbgrid', me: h.me || null };
  });
  section('status', () => {
    const s = run(admin, { serverStatus: 1 });
    return { process: s.process, uptime_sec: num(s.uptime), local_time_ms: ms(s.localTime),
             mem_resident_mb: num(s.mem && s.mem.resident), mem_virtual_mb: num(s.mem && s.mem.virtual),
             conn_current: num(s.connections && s.connections.current), conn_available: num(s.connections && s.connections.available),
             asserts: s.asserts ? { regular: num(s.asserts.regular), warning: num(s.asserts.warning), msg: num(s.asserts.msg),
                                    user: num(s.asserts.user), rollovers: num(s.asserts.rollovers) } : null };
  });
  section('host', () => {
    const h = run(admin, { hostInfo: 1 });
    const osName = String((h.os && h.os.name) || '').replace(/^PRETTY_NAME=/, '').replace(/^"|"$/g, '');
    return { os_name: osName || null, os_version: (h.os && h.os.version) || null,
             kernel: (h.extra && h.extra.kernelVersion) || (h.os && h.os.version) || null, /* Windows has no kernelVersion */ cpus: num(h.system && h.system.numCores),
             ram_mb: num(h.system && h.system.memSizeMB), hostname: (h.system && h.system.hostname) || null };
  });
  section('repl', () => {
    if (out.hello && out.hello.mongos) return { skipped: 'mongos: replication is checked on each shard' };
    if (out.hello && !out.hello.setName) return { skipped: 'standalone: not a replica set member' };
    const r = run(admin, { replSetGetStatus: 1 });
    return { set: r.set, members: r.members.map(m => ({ name: m.name, state: m.stateStr, health: num(m.health),
             optime_ms: ms(m.optimeDate), heartbeat_ms: ms(m.lastHeartbeat), self: !!m.self })) };
  });
  section('disk', () => {
    const d = run(admin, { dbStats: 1 });
    if (d.fsTotalSize === undefined) return { skipped: 'filesystem size not reported by this server' };
    return { total_bytes: num(d.fsTotalSize), used_bytes: num(d.fsUsedSize) };
  });
  section('log', () => {
    const max = Number(env.MHC_LOG_LINES_MAX);
    const lines = run(admin, { getLog: 'global' }).log || [];
    const bad = [];
    for (const l of lines) {
      let j; try { j = JSON.parse(l); } catch (e) { continue; }
      if (j.s !== 'F' && j.s !== 'E') continue;
      let m = j.msg || '';
      if (j.attr) { const a = j.attr.error || j.attr.reason || j.attr.status || j.attr.message;
        if (a) m += ': ' + (typeof a === 'object' ? JSON.stringify(a) : String(a)); }
      bad.push({ t_ms: ms(j.t && j.t.$date), s: j.s, c: j.c || '', msg: m.replace(/\s+/g, ' ').slice(0, 300) });
    }
    return { scanned: lines.length, fatal_n: bad.filter(b => b.s === 'F').length, error_n: bad.filter(b => b.s === 'E').length,
             lines: bad.slice(-max) };
  });
  section('dbs', () => {
    const l = run(admin, { listDatabases: 1 });
    return l.databases.map(d => {
      const row = { name: d.name, size_bytes: num(d.sizeOnDisk) };
      try { const s = run(conn.getDB(d.name), { dbStats: 1 });
        row.collections = num(s.collections); row.indexes = num(s.indexes); row.readable = true;
        if (row.size_bytes === null) row.size_bytes = num(s.storageSize) + num(s.indexSize);
      } catch (e) { row.readable = false; row.error = err(e); }
      return row;
    });
  });
  section('colls', () => {
    const skip = (env.MHC_COLL_SKIP_DBS || '').split(',').map(s => s.trim()).filter(Boolean);
    const scanMax = Number(env.MHC_COLL_SCAN_MAX);
    const res = []; let scanned = 0, truncated = false;
    for (const d of (Array.isArray(out.dbs) ? out.dbs : [])) {
      if (skip.includes(d.name) || !d.readable) continue;
      const db = conn.getDB(d.name);
      const infos = db.getCollectionInfos({ type: 'collection' }, { nameOnly: true, authorizedCollections: true });
      for (const c of infos) {
        if (c.name.startsWith('system.')) continue;
        if (scanned >= scanMax) { truncated = true; break; }
        scanned++;
        try {
          const docs = db.getCollection(c.name).aggregate([{ $collStats: { storageStats: {} } }]).toArray();
          let count = 0, size = 0, storage = 0, idx = 0, nidx = 0;
          for (const s of docs) { const st = s.storageStats || {}; count += num(st.count) || 0; size += num(st.size) || 0;
            storage += num(st.storageSize) || 0; idx += num(st.totalIndexSize) || 0; nidx = Math.max(nidx, num(st.nindexes) || 0); }
          res.push({ ns: d.name + '.' + c.name, docs: count, data_bytes: size, storage_bytes: storage, index_bytes: idx, indexes: nidx });
        } catch (e) { res.push({ ns: d.name + '.' + c.name, error: err(e) }); }
      }
      if (truncated) break;
    }
    res.sort((a, b) => ((b.storage_bytes || 0) + (b.index_bytes || 0)) - ((a.storage_bytes || 0) + (a.index_bytes || 0)));
    return { scanned, truncated, top: res.slice(0, Number(env.MHC_COLL_TOP_N)) };
  });
}
print('MHC_JSON:' + JSON.stringify(out));
