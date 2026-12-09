# mongo-health-check

A read-only health check for many MongoDB servers in one run. It writes an HTML, TXT and CSV report
and can email a summary. Runs on Linux and on Git Bash for Windows.

## What it checks (per server)

| # | Section | What you see |
|---|---|---|
| 1 | Port open | TCP check before login, so "port closed / firewall" is separate from "login failed" |
| 2 | Connectivity | Login, ping response time (ms), MongoDB version, topology (standalone, replica set role, mongos) |
| 3 | Uptime | mongod uptime, OS boot time (SSH), flag if restarted within `recent_restart_hours` |
| 4 | OS & kernel | OS name, kernel version, CPUs, RAM, host name (from `hostInfo`) |
| 5 | Replication health | Every member: state, health, lag (sec), last heartbeat |
| 6 | Drive space | Data disk used/free from MongoDB; every drive with `ssh = yes` |
| 7 | CPU & memory | mongod resident/virtual memory; server CPU with `ssh = yes` |
| 8 | Connections | Current, available, % used |
| 9 | Critical errors | Recent fatal (F) and error (E) lines from the server log, assertion counts |
| 10 | Database status | Each database: size, collections, indexes, readable yes/no |
| 11 | Collection status | Largest collections: documents, data, storage and index size, index count |

Each check gets **OK**, **WARN** or **CRITICAL** using the limits in the conf file.
The summary table at the top shows one row per server with its worst status.

In the replication table, only the server's own row is coloured. If mongo02 is lagging, its row
is plain in mongo01's section and shows WARN in mongo02's own section and in the summary.

The script only reads. It never writes to MongoDB.

## Requirements

- bash 4.3 or later (Linux, or Git Bash for Windows)
- [mongosh](https://www.mongodb.com/try/download/shell) and [jq](https://jqlang.org/download/)
- Optional: `ssh` (for server CPU, boot time and all drives), a mail program such as `sendmail` (for email)

## Quick start

1. Create a read-only monitoring user on each server (or once per replica set):

   ```javascript
   use admin
   db.createUser({ user: "ci_dbops", pwd: passwordPrompt(), roles: ["clusterMonitor", "readAnyDatabase"] })
   ```

2. List your servers:

   ```bash
   cp servers.txt.example servers.txt     # one host:port per line
   ```

3. Check the settings in `mongo_health_check.conf` (user, limits, output folder, email).

4. Give the password and run:

   ```bash
   export MONGO_PASSWORD='...'            # or set password_file in the conf
   ./mongo_health_check.sh
   ```

   The full paths of the reports are printed at the end.

## Settings

Every setting is in `mongo_health_check.conf`, with a `##` note above each one. The script has no
built-in values: if a setting is missing, it stops and names it. Use another conf file with
`-c /path/to/other.conf`.

| Group | Settings |
|---|---|
| Servers | `servers_file` |
| Login | `mongo_user`, `auth_db`, `password_env`, `password_file`, `mongosh_path`, `jq_path` |
| TLS | `tls`, `tls_ca_file`, `tls_cert_key_file`, `tls_allow_invalid` |
| Timeouts | `connect_timeout`, `check_timeout`, `port_check_timeout` |
| Limits | `response_warn_ms`, `disk_warn_pct`, `disk_crit_pct`, `conn_warn_pct`, `repl_lag_warn_sec`, `repl_lag_crit_sec`, `recent_restart_hours`, `mem_warn_pct`, `cpu_warn_pct` |
| Report size | `collections_top_n`, `collections_skip_dbs`, `collections_scan_max`, `log_lines_max` |
| SSH | `ssh`, `ssh_user`, `ssh_key`, `ssh_port`, `ssh_command`, `ssh_df_exclude` |
| Output | `output_dir`, `output_prefix`, `output_formats` (any of `html,txt,csv`) |
| Email | `email`, `alert_emails`, `alert_from`, `email_subject`, `mail_command`, `email_attachments` (any of `csv,txt,html`; empty = summary only) |

### Password

The password is never stored in the conf file, never passed on a command line (so it can't be seen in `ps`),
and never printed. The script reads it from the environment variable named in `password_env`, or from
the file in `password_file`. It then hands it to mongosh in that process's environment only.

## Reports

- **HTML**: one file with no outside links. It follows the device's light or dark mode, and on a phone each table row becomes a card.
- **TXT**: the same content as aligned plain text.
- **CSV**: one row per check (`server, section, check, value, status, note`). Every cell is written as `="value"`,
  so Excel keeps values like `7/7` or `1-2` as text and leading zeros stay.

File names: `<output_prefix>_YYYYMMDD_HHMMSS.<ext>` in `output_dir`.

## Email

With `email = yes`, the script sends a summary (the server table plus every WARN and CRITICAL check)
and attaches the formats listed in `email_attachments`. `mail_command` must accept a full message on stdin,
like `sendmail -t`.

Git Bash on Windows has no mail program. The reports are still written and the script prints
`WARNING: email NOT sent: mail program 'sendmail' was not found ...` instead of failing quietly.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | All checks OK |
| 1 | At least one WARN, no CRITICAL |
| 2 | At least one CRITICAL (for example a closed port, failed login, disk over `disk_crit_pct`) |
| 3 | Setup problem: conf file or setting missing or wrong, mongosh/jq not found, no password, no servers |

An email that could not be sent is shown as a warning. It does not change the exit code.

## Linux and Git Bash for Windows

- The script removes Windows line endings (`\r`) from everything mongosh, jq and ssh print.
- Windows paths such as `C:\reports` work in the conf file. The output paths are printed in both forms on Git Bash.
- Git Bash path rewriting is turned off inside the script, and file paths are converted for `mongosh.exe` and `jq.exe` by the script itself.
- The port check uses bash's `/dev/tcp` with `timeout`, which both systems have.

## Cron example (Linux)

```bash
# every day at 07:00; MONGO_PASSWORD comes from a file only the dbops user can read
0 7 * * * MONGO_PASSWORD="$(cat ~/.mongo_pw)" /opt/mongo-health-check/mongo_health_check.sh >> /var/log/mongo_health_check.log 2>&1
```

## Files

| File | Purpose |
|---|---|
| `mongo_health_check.sh` | The script |
| `mongo_health_check.conf` | All settings |
| `servers.txt.example` | Example server list |
| `lib/collect.js` | Read-only checks run inside mongosh |
| `lib/*.jq` | Status rules and the HTML, TXT and CSV layouts |
| `tests/` | Offline tests (recorded answers) and a real replica-set test |

See [EXAMPLES.md](EXAMPLES.md) for runs with sample output.

## Testing

```bash
bash tests/run_tests.sh                      # offline, recorded MongoDB answers
MHC_IT_PW=... bash tests/setup_test_rs.sh <mongodb bin folder> <data folder>
MHC_IT_PW=... MHC_IT_MONGOSH=<mongosh> bash tests/integration_real.sh
```

CI runs both on Linux and on Windows Git Bash, each against a real 3-member replica set.

## What's new

| Version | Date | What's new |
|---|---|---|
| 1.0.0 | unreleased | First version: 11 health sections per server, HTML/TXT/CSV reports, email with chosen attachments, optional SSH, Linux and Git Bash support |
