# Turns raw collected facts (one object per server) into report rows with statuses.
# Inputs: $raw (--slurpfile: [array of server facts]), $th (thresholds from the conf), $now_ms.
include "common";

def row($cells; $status; $note): {cells: $cells, status: $status, note: ($note // "")};
def kv($rows): {cols: ["Check","Value"], show_status: true, show_note: true, rows: $rows};
def sec($title; $tables; $notes): {title: $title, tables: $tables, notes: $notes, skipped: null};
def skipped($title; $reason): {title: $title, tables: [], notes: [], skipped: $reason};
def errsec($title; $e): sec($title; [kv([row(["Could not read", $e]; "WARN"; "check the user has clusterMonitor and readAnyDatabase")])]; []);
def disk_status($p): if $p >= $th.disk_crit_pct then "CRITICAL" elif $p >= $th.disk_warn_pct then "WARN" else "OK" end;

def titles: ["Port open","Connectivity","Uptime","OS & kernel","Replication health","Drive space",
             "CPU & memory","Connections","Critical errors","Database status","Collection status"];

def port_section:
  if .port.state == "open" then sec("Port open"; [kv([row(["TCP port \(.port.port)", "open, \(.port.ms) ms"]; "OK"; "")])]; [])
  elif .port.state == "timeout" then sec("Port open"; [kv([row(["TCP port \(.port.port)", "no answer within \($th.port_check_timeout) sec (blocked by a firewall or host down)"]; "CRITICAL"; "port_check_timeout = \($th.port_check_timeout)")])]; [])
  else sec("Port open"; [kv([row(["TCP port \(.port.port)", "closed (connection refused or host name not found)"]; "CRITICAL"; "")])]; []) end;

def role:
  .m.hello as $h
  | if ($h|type) != "object" or $h.error then "unknown"
    elif $h.mongos then "mongos"
    elif $h.setName == null then "standalone"
    elif $h.primary then "PRIMARY (\($h.setName))"
    elif $h.secondary then "SECONDARY (\($h.setName))"
    elif $h.arbiter then "ARBITER (\($h.setName))"
    else "OTHER (\($h.setName))" end;

def topology:
  .m.hello as $h
  | if ($h|type) != "object" or $h.error then "unknown"
    elif $h.mongos then "mongos (sharded cluster router)"
    elif $h.setName == null then "standalone"
    else "replica set \($h.setName), role " + (role | sub(" \\(.*\\)$"; "")) end;

def connectivity:
  if .port.state != "open" then
    sec("Connectivity"; [kv([row(["Login", "not attempted"]; "N/A"; "not checked: port closed"),
      row(["Response time", "-"]; "N/A"; "not checked: port closed"),
      row(["MongoDB version", "-"]; "N/A"; "not checked: port closed"),
      row(["Topology", "-"]; "N/A"; "not checked: port closed")])]; [])
  elif (.m.ok | not) then
    sec("Connectivity"; [kv([row(["Login", "failed: \(.m.error // "no answer from mongosh")"]; "CRITICAL"; "user \($th.mongo_user), authSource \($th.auth_db)"),
      row(["Response time", "-"]; "N/A"; "not checked: login failed"),
      row(["MongoDB version", "-"]; "N/A"; "not checked: login failed"),
      row(["Topology", "-"]; "N/A"; "not checked: login failed")])]; [])
  else
    sec("Connectivity"; [kv([row(["Login", "ok (user \($th.mongo_user), authSource \($th.auth_db))"]; "OK"; ""),
      row(["Response time", "\(.m.response_ms) ms"]; (if .m.response_ms >= $th.response_warn_ms then "WARN" else "OK" end);
          (if .m.response_ms >= $th.response_warn_ms then "limit response_warn_ms = \($th.response_warn_ms)" else "" end)),
      row(["MongoDB version", (.m.build.version // "unknown")]; "OK"; ""),
      row(["Topology", topology]; "OK"; "")])]; [])
  end;

def uptime_section:
  ($th.recent_restart_hours * 3600) as $lim
  | .m.status as $s | .ssh as $ssh
  | if ($s|type) != "object" or $s.error then errsec("Uptime"; ($s.error // "serverStatus missing"))
    else
      ($s.uptime_sec < $lim) as $mrec
      | (if $ssh.enabled != true then {v: "not available", st: "N/A", n: "needs ssh = yes", rec: false}
         elif $ssh.ok != true then {v: "not available", st: "WARN", n: "SSH failed: \($ssh.error)", rec: false}
         else ($ssh.os_uptime_sec) as $u
           | {v: ((($now_ms - $u * 1000) | tlocal) + " (\($u | durshort) ago)"),
              st: (if $u < $lim then "WARN" else "OK" end),
              n: (if $u < $lim then "server rebooted within recent_restart_hours = \($th.recent_restart_hours)" else "via SSH" end),
              rec: ($u < $lim)} end) as $os
      | sec("Uptime"; [kv([
          row(["mongod uptime", ($s.uptime_sec | dur)]; (if $mrec then "WARN" else "OK" end);
              (if $mrec then "restarted within recent_restart_hours = \($th.recent_restart_hours)" else "" end)),
          row(["OS boot time", $os.v]; $os.st; $os.n),
          row(["Recent restart", (if $mrec or $os.rec then "yes" else "no" end)]; (if $mrec or $os.rec then "WARN" else "OK" end);
              "limit recent_restart_hours = \($th.recent_restart_hours)")])]; [])
    end;

def os_section:
  .m.host as $h
  | if ($h|type) != "object" or $h.error then errsec("OS & kernel"; ($h.error // "hostInfo missing"))
    else sec("OS & kernel"; [kv([
      row(["OS", ([$h.os_name, ($h.os_version | if . != null and test("^Kernel ") then null else . end)] | map(select(. != null and . != "")) | join(", "))]; "OK"; "from hostInfo"),
      row(["Kernel version", ($h.kernel // "-")]; "OK"; ""),
      row(["CPUs", ($h.cpus // "-" | tostring)]; "OK"; ""),
      row(["Total RAM", (if $h.ram_mb then ($h.ram_mb * 1048576 | bytes) else "-" end)]; "OK"; ""),
      row(["Host name", ($h.hostname // "-")]; "OK"; "")])]; []) end;

def repl_section:
  .m.repl as $r
  | if ($r|type) != "object" then errsec("Replication health"; "replSetGetStatus missing")
    elif $r.error then errsec("Replication health"; $r.error)
    elif $r.skipped then sec("Replication health"; [kv([row(["Replication", $r.skipped]; "N/A"; "")])]; [])
    else
      ([$r.members[] | select(.state == "PRIMARY")] | first) as $p
      | ([$r.members[] | select(.health == 1)] | length) as $up
      | ($r.members | length) as $all
      | sec("Replication health"; [{cols: ["Member","State","Health","Lag (sec)","Last heartbeat"], show_status: true, show_note: true,
          rows: [$r.members[] as $m
            | (if $p and $m.optime_ms and $p.optime_ms then ((($p.optime_ms - $m.optime_ms) / 1000) | if . < 0 then 0 else floor end) else null end) as $lag
            | ( if ($m.self | not) then ""
                elif $p == null then "CRITICAL"
                elif $m.health != 1 then "CRITICAL"
                elif $m.state == "PRIMARY" or $m.state == "ARBITER" then "OK"
                elif $m.state == "SECONDARY" then
                  (if $lag == null then "WARN" elif $lag >= $th.repl_lag_crit_sec then "CRITICAL" elif $lag >= $th.repl_lag_warn_sec then "WARN" else "OK" end)
                else "CRITICAL" end ) as $st
            | row([$m.name, $m.state, (if $m.health == 1 then "1 (up)" else "0 (down)" end),
                   (if $m.state == "ARBITER" or $lag == null then "-" else ($lag|tostring) end),
                   (if $m.self then "-" else ($m.heartbeat_ms | tlocal) end)];
                  $st;
                  (if $m.self then "this server" + (if $p == null then "; no PRIMARY in the set" elif $st == "WARN" or $st == "CRITICAL" then (if $m.health != 1 then "" else "; lag limits \($th.repl_lag_warn_sec) / \($th.repl_lag_crit_sec) sec" end) else "" end) else "" end))]}];
        ["Replica set \($r.set): \($up) of \($all) members up" + (if $p then ", PRIMARY is \($p.name)." else ", NO PRIMARY." end),
         "Only this server's row is coloured. Other members are coloured in their own sections."])
    end;

def drive_section:
  .m.disk as $d | .ssh as $ssh
  | (if ($d|type) != "object" or $d.error then [row(["data disk (dbPath)", "-", "-", "-", "-", "MongoDB"]; "WARN"; "could not read: \($d.error // "dbStats missing")")]
     elif $d.skipped then [row(["data disk (dbPath)", "-", "-", "-", "-", "MongoDB"]; "N/A"; $d.skipped)]
     else ($d.used_bytes / $d.total_bytes * 100) as $p
       | [row(["data disk (dbPath)", ($d.total_bytes|bytes), ($d.used_bytes|bytes), (($d.total_bytes - $d.used_bytes)|bytes), ($p|floor|tostring + "%"), "MongoDB"];
              disk_status($p); "")] end) as $mrows
  | (if $ssh.enabled == true and $ssh.ok == true then
       [$ssh.df[] | (if .size_k > 0 then .used_k / .size_k * 100 else 0 end) as $p
        | row([.mount, (.size_k*1024|bytes), (.used_k*1024|bytes), (.avail_k*1024|bytes), ($p|floor|tostring + "%"), "via SSH"]; disk_status($p); .fs)]
     else [] end) as $srows
  | sec("Drive space"; [{cols: ["Mount / path","Size","Used","Free","Used %","Source"], show_status: true, show_note: true, rows: ($mrows + $srows)}];
        [ "Limits: disk_warn_pct = \($th.disk_warn_pct), disk_crit_pct = \($th.disk_crit_pct)." ]
        + (if $ssh.enabled != true then ["Other drives: needs ssh = yes."] elif $ssh.ok != true then ["Other drives: SSH failed: \($ssh.error)"] else [] end));

def cpu_section:
  .m.status as $s | .m.host as $h | .ssh as $ssh
  | if ($s|type) != "object" or $s.error then errsec("CPU & memory"; ($s.error // "serverStatus missing"))
    else
      (if ($h|type) == "object" and $h.ram_mb and $s.mem_resident_mb then ($s.mem_resident_mb / $h.ram_mb * 100) else null end) as $mp
      | sec("CPU & memory"; [kv([
          row(["mongod memory (resident)", (if $s.mem_resident_mb == null then "-" else ($s.mem_resident_mb|commas) + " MB" + (if $mp then " (\($mp|pct) of RAM)" else "" end) end)];
              (if $mp != null and $mp >= $th.mem_warn_pct then "WARN" else "OK" end); "limit mem_warn_pct = \($th.mem_warn_pct)"),
          row(["mongod memory (virtual)", (if $s.mem_virtual_mb == null then "-" else ($s.mem_virtual_mb|commas) + " MB" end)]; "OK"; ""),
          (if $ssh.enabled != true then row(["Server CPU", "not available"]; "N/A"; "needs ssh = yes")
           elif $ssh.ok != true or $ssh.cpu_pct == null then row(["Server CPU", "not available"]; "WARN"; "SSH failed: \($ssh.error // "no CPU reading")")
           else row(["Server CPU", ($ssh.cpu_pct|pct)]; (if $ssh.cpu_pct >= $th.cpu_warn_pct then "WARN" else "OK" end); "via SSH; limit cpu_warn_pct = \($th.cpu_warn_pct)") end)])]; [])
    end;

def conn_section:
  .m.status as $s
  | if ($s|type) != "object" or $s.error then errsec("Connections"; ($s.error // "serverStatus missing"))
    else ($s.conn_current / ($s.conn_current + $s.conn_available) * 100) as $p
      | sec("Connections"; [kv([
          row(["Current", ($s.conn_current|commas)]; "OK"; ""),
          row(["Available", ($s.conn_available|commas)]; "OK"; ""),
          row(["Used %", ($p|pct)]; (if $p >= $th.conn_warn_pct then "WARN" else "OK" end); "limit conn_warn_pct = \($th.conn_warn_pct)")])]; [])
    end;

def errors_section:
  .m.log as $l | .m.status as $s
  | (if ($s|type) == "object" and ($s.asserts|type) == "object" then
       "Assertions since start: regular \($s.asserts.regular), warning \($s.asserts.warning), msg \($s.asserts.msg), user \($s.asserts.user), rollovers \($s.asserts.rollovers)"
     else "Assertions: not available" end) as $as
  | if ($l|type) != "object" or $l.error then errsec("Critical errors"; ($l.error // "getLog missing"))
    else sec("Critical errors"; [
        kv([row(["Fatal (F) log lines", ($l.fatal_n|tostring)]; (if $l.fatal_n > 0 then "CRITICAL" else "OK" end); "in the last \($l.scanned) log entries"),
            row(["Error (E) log lines", ($l.error_n|tostring)]; (if $l.error_n > 0 then "WARN" else "OK" end); "in the last \($l.scanned) log entries"),
            row(["Assertions", ($as | sub("^Assertions since start: "; ""))]; (if ($s.asserts.regular // 0) > 0 then "WARN" else "OK" end); "counts since mongod started")])]
        + (if ($l.lines|length) > 0 then [{cols: ["Time","Severity","Component","Message"], show_status: true, show_note: false,
              rows: [$l.lines[] | row([(.t_ms|tlocal), .s, .c, .msg]; (if .s == "F" then "CRITICAL" else "WARN" end); "")]}] else [] end);
        (if ($l.lines|length) > 0 then ["Newest \($l.lines|length) F/E lines shown (log_lines_max = \($th.log_lines_max))."] else [] end))
    end;

def db_section:
  .m.dbs as $d
  | if ($d|type) != "array" then errsec("Database status"; ($d.error // "listDatabases missing"))
    else sec("Database status"; [{cols: ["Database","Size","Collections","Indexes","Readable"], show_status: true, show_note: true,
        rows: [$d[] | row([.name, (.size_bytes|bytes), (.collections // "-" | tostring), (.indexes // "-" | tostring), (if .readable then "yes" else "no" end)];
                          (if .readable then "OK" else "WARN" end); (.error // ""))]}]; []) end;

def coll_section:
  .m.colls as $c
  | if ($c|type) != "object" or $c.error then errsec("Collection status"; ($c.error // "collection stats missing"))
    elif ($c.top|length) == 0 then sec("Collection status"; [kv([row(["Collections", "none found"]; "OK"; "skipped databases: \($th.collections_skip_dbs)")])]; [])
    else sec("Collection status"; [{cols: ["Collection","Documents","Data size","Storage size","Index size","Indexes"], show_status: false, show_note: true,
        rows: [$c.top[] | if .error then row([.ns, "-", "-", "-", "-", "-"]; ""; "could not read: \(.error)")
                          else row([.ns, (.docs|commas), (.data_bytes|bytes), (.storage_bytes|bytes), (.index_bytes|bytes), (.indexes|tostring)]; ""; "") end]}];
        ["Top \($c.top|length) by size on disk (collections_top_n = \($th.collections_top_n)); \($c.scanned) collections measured; skipped databases: \(if $th.collections_skip_dbs == "" then "none" else $th.collections_skip_dbs end)."]
        + (if $c.truncated then ["Stopped after collections_scan_max = \($th.collections_scan_max) collections."] else [] end)) end;

def server_model:
  . as $srv
  | (if .port.state != "open" then [port_section, connectivity] + [titles[2:][] | skipped(.; "port closed, so the script did not log in")]
     elif (.m.ok | not) then [port_section, connectivity] + [titles[2:][] | skipped(.; "login failed")]
     else [port_section, connectivity, uptime_section, os_section, repl_section, drive_section, cpu_section, conn_section,
           errors_section, db_section, coll_section] end) as $secs
  | ([$secs[].tables[].rows[].status] | worst_of) as $w
  | {name: .name, worst: $w, sections: $secs,
     summary: {port: (if .port.state == "open" then "Yes" else "No" end),
               connected: (if .port.state != "open" then "No" elif .m.ok then "Yes" else "No" end),
               version: (if .m.ok then (.m.build.version // "-") else "-" end),
               role: (if .m.ok then role else "-" end),
               uptime: (if .m.ok and (.m.status|type) == "object" then (.m.status.uptime_sec | durshort) else "-" end)}};

[$raw[0][] | server_model] as $servers
| {servers: $servers,
   worst: ([$servers[].worst] | worst_of),
   counts: {total: ($servers|length), ok: ([$servers[] | select(.worst == "OK")] | length),
            warn: ([$servers[] | select(.worst == "WARN")] | length), crit: ([$servers[] | select(.worst == "CRITICAL")] | length)}}
