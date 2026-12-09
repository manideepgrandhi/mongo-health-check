# Examples

The sample output below comes from real runs against a 3-member test replica set on one machine
(`127.0.0.1:27101-27103`) plus one closed port (`127.0.0.1:27199`). Your host names will appear instead.
Folder names in the paths are shortened to a typical install folder. Examples 6 and 8 use the recorded test data in `tests/fixtures`,
and example 9 shows the message the script prints on Git Bash.

## 1. Basic run

```bash
export MONGO_PASSWORD='...'
./mongo_health_check.sh
```

Output:

```
[1] 127.0.0.1:27101
[2] 127.0.0.1:27102
[3] 127.0.0.1:27103
[4] 127.0.0.1:27199

Overall status: CRITICAL (4 servers: 2 OK, 1 WARN, 1 CRITICAL)
Reports written:
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_180149.html
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_180149.txt
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_180149.csv
```

The exit code is `2` because one server is CRITICAL.

## 2. Summary at the top of the TXT report

```
MongoDB Health Check Report
==============================================================================
Run time        : 09 Dec 2026 18:01 IST
Servers checked : 4 (2 OK, 1 WARN, 1 CRITICAL)
Overall status  : CRITICAL

SUMMARY
------------------------------------------------------------------------------
Server           Port open  Connected  Version  Role             Uptime  Worst status
---------------  ---------  ---------  -------  ---------------  ------  ------------
127.0.0.1:27101  Yes        Yes        8.0.40   PRIMARY (rs0)    10m     OK
127.0.0.1:27102  Yes        Yes        8.0.40   SECONDARY (rs0)  10m     OK
127.0.0.1:27103  Yes        Yes        8.0.40   SECONDARY (rs0)  10m     WARN
127.0.0.1:27199  No         No         -        -                -       CRITICAL
```

## 3. A lagging secondary

The secondary `127.0.0.1:27103` was 40 seconds behind. In its own section, its row is WARN:

```
5. Replication health
---------------------
  Member           State      Health  Lag (sec)  Last heartbeat        Status  Note
  ---------------  ---------  ------  ---------  --------------------  ------  -----------------------------------
  127.0.0.1:27101  PRIMARY    1 (up)  0          09 Dec 2026 18:01:53  -
  127.0.0.1:27102  SECONDARY  1 (up)  0          09 Dec 2026 18:01:53  -
  127.0.0.1:27103  SECONDARY  1 (up)  40         -                     WARN    this server; lag limits 10 / 60 sec
  Note: Replica set rs0: 3 of 3 members up, PRIMARY is 127.0.0.1:27101.
  Note: Only this server's row is coloured. Other members are coloured in their own sections.
```

In the primary's section, the same member is plain (`-`), so the primary stays OK:

```
  127.0.0.1:27101  PRIMARY    1 (up)  0          -                     OK      this server
  127.0.0.1:27102  SECONDARY  1 (up)  0          09 Dec 2026 18:01:49  -
  127.0.0.1:27103  SECONDARY  1 (up)  40         09 Dec 2026 18:01:49  -
```

## 4. A closed port

```
1. Port open
------------
  Check           Value                                               Status    Note
  --------------  --------------------------------------------------  --------  ----
  TCP port 27199  closed (connection refused or host name not found)  CRITICAL

2. Connectivity
---------------
  Check            Value          Status  Note
  ---------------  -------------  ------  ------------------------
  Login            not attempted  N/A     not checked: port closed
  ...

3. Uptime - 11. Collection status
---------------------------------
  Not checked: port closed, so the script did not log in.
  Checks skipped: Uptime, OS & kernel, Replication health, Drive space, CPU & memory, Connections, Critical errors, Database status, Collection status.
```

## 5. Every drive, CPU and boot time over SSH

```
## in mongo_health_check.conf
ssh = yes
ssh_user = dbops
ssh_key = ~/.ssh/id_rsa
```

Output:

```
3. Uptime
---------
  Check           Value                                  Status  Note
  --------------  -------------------------------------  ------  ------------------------------
  mongod uptime   10m                                    OK
  OS boot time    08 Dec 2026 21:59:23 (20h 2m ago)      OK      via SSH

6. Drive space
--------------
  Mount / path        Size      Used      Free      Used %  Source   Status  Note
  ------------------  --------  --------  --------  ------  -------  ------  --------
  data disk (dbPath)  7.8 GB    732.1 MB  7.1 GB    9%      MongoDB  OK
  /                   127.4 GB  10.3 GB   117.1 GB  8%      via SSH  OK      /dev/vdc
  /mnt/bot            124.9 GB  11.1 GB   107.4 GB  8%      via SSH  OK      /dev/vdb

7. CPU & memory
---------------
  mongod memory (resident)  226 MB (1.4% of RAM)  OK      limit mem_warn_pct = 90
  mongod memory (virtual)   4,010 MB              OK
  Server CPU                16.7%                 OK      via SSH; limit cpu_warn_pct = 90
```

With `ssh = no`, these rows say `not available` and `needs ssh = yes`.

## 6. Recent errors from the server log

Sample output from the recorded test data (`tests/fixtures`):

```
9. Critical errors
------------------
  Check                Value                                             Status  Note
  -------------------  ------------------------------------------------  ------  ----------------------------
  Fatal (F) log lines  0                                                 OK      in the last 1024 log entries
  Error (E) log lines  2                                                 WARN    in the last 1024 log entries
  Assertions           regular 0, warning 0, msg 0, user 2, rollovers 0  OK      counts since mongod started

  Time                  Severity  Component  Message                                                         Status
  --------------------  --------  ---------  --------------------------------------------------------------  ------
  09 Dec 2026 12:05:00  E         REPL       Error in heartbeat: HostUnreachable: Connection closed by peer  WARN
  09 Dec 2026 12:10:00  E         NETWORK    Error sending response to client: "Broken pipe", 7/7 retries    WARN
  Note: Newest 2 F/E lines shown (log_lines_max = 5).
```

## 7. CSV for Excel

```
"=""server""","=""section""","=""check""","=""value""","=""status""","=""note"""
"=""127.0.0.1:27101""","=""Port open""","=""TCP port 27101""","=""open, 3 ms""","=""OK""","="""""
"=""127.0.0.1:27101""","=""Connectivity""","=""Login""","=""ok (user ci_dbops, authSource admin)""","=""OK""","="""""
```

In Excel this opens as plain columns: `127.0.0.1:27101 | Port open | TCP port 27101 | open, 3 ms | OK`.
Values like `7/7` stay as text.

## 8. Email with only the CSV attached

```
## in mongo_health_check.conf
email = yes
alert_emails = dba-team@example.com
mail_command = sendmail -t
email_attachments = csv
```

Output (end of the run):

```
Overall status: CRITICAL (4 servers: 2 OK, 1 WARN, 1 CRITICAL)
Email: email sent to dba-team@example.com (attached: csv)
```

The email body (sample from the recorded test data):

```
SUMMARY
------------------------------------------------------------------------------
Server           Port open  Connected  Version  Role             Uptime  Worst status
---------------  ---------  ---------  -------  ---------------  ------  ------------
127.0.0.1:37017  Yes        Yes        8.0.40   PRIMARY (rs0)    45d 3h  OK
127.0.0.1:37018  Yes        Yes        8.0.40   SECONDARY (rs0)  5h 40m  WARN
127.0.0.1:37019  Yes        Yes        8.0.40   SECONDARY (rs0)  45d 3h  OK
127.0.0.1:37099  No         No         -        -                -       CRITICAL

PROBLEMS (WARN and CRITICAL checks)
------------------------------------------------------------------------------
  WARN      127.0.0.1:37018  Replication health: 127.0.0.1:37018 | SECONDARY | 1 (up) | 25 | -  (this server; lag limits 10 / 60 sec)
  WARN      127.0.0.1:37018  Drive space: data disk (dbPath) | 500 GB | 420 GB | 80 GB | 84% | MongoDB
  CRITICAL  127.0.0.1:37099  Port open: TCP port 37099 | closed (connection refused or host name not found)
```

With `email_attachments =` (empty), only the summary is sent: `Email: email sent to ... (summary only, no attachments)`.

## 9. Email on Git Bash for Windows (no mail program)

```
WARNING: email NOT sent: mail program 'sendmail' was not found (Git Bash on Windows has no sendmail; run from Linux or set mail_command). The reports were still written.
Overall status: CRITICAL (4 servers: 2 OK, 1 WARN, 1 CRITICAL)
Email: email NOT sent: mail program 'sendmail' was not found (Git Bash on Windows has no sendmail; run from Linux or set mail_command)
Reports written:
  /c/Users/manideep/mongo-health-check/reports/mongo_health_20261209_180326.html  (C:\Users\manideep\mongo-health-check\reports\mongo_health_20261209_180326.html)
```

## 10. Another conf file and Windows paths

```bash
./mongo_health_check.sh -c /c/dba/prod_mongo.conf
```

```
## in prod_mongo.conf
servers_file = C:\dba\prod_servers.txt
output_dir = C:\dba\reports
mongosh_path = C:\tools\mongosh\mongosh.exe
```

## 11. A setting is missing

```
$ ./mongo_health_check.sh -c broken.conf
ERROR: setting 'disk_warn_pct' is missing from /home/dbops/broken.conf
$ echo $?
3
```

## 12. Password from an environment variable or from a password file

The conf names where the password comes from. It never holds the password itself.
The environment variable is checked first. If it is empty or not set, the password file is used.

**A. Environment variable** (good for a manual run)

```
## in mongo_health_check.conf
password_env = MONGO_PASSWORD
password_file =
```

Set the variable in the same terminal before the run (Linux and Git Bash are the same):

```bash
read -rs MONGO_PASSWORD      # type the password and press Enter; nothing is shown
export MONGO_PASSWORD
./mongo_health_check.sh
```

**B. Password file** (good for cron and scheduled runs)

```
## in mongo_health_check.conf
password_env =
password_file = /home/dbops/.mongo_pw
```

Create the file so only you can read it:

```bash
umask 077                                       # new file is created private
printf '%s\n' 'your-password' > /home/dbops/.mongo_pw
chmod 600 /home/dbops/.mongo_pw                 # owner can read and write, nobody else
ls -l /home/dbops/.mongo_pw
```

```
-rw------- 1 dbops dbops 33 Dec  9 20:09 /home/dbops/.mongo_pw
```

Windows note: `chmod 600` in Git Bash does not set Windows permissions. Use a folder only your Windows
account can open, or remove other users in the file's Properties > Security tab.

Output, the same for A and B (real run, 3 servers):

```
[1] 127.0.0.1:27101
[2] 127.0.0.1:27102
[3] 127.0.0.1:27103

Overall status: OK (3 servers: 3 OK, 0 WARN, 0 CRITICAL)
Reports written:
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_200939.html
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_200939.txt
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_200939.csv
```

All three servers logged in:

```
  Login            ok (user ci_dbops, authSource admin)  OK
```

In both runs the password was not found anywhere in the screen output or in the HTML, TXT and CSV reports.

## 13. Daily cron job on the Linux jump box

Use the password file, because cron has no terminal and nothing is typed in.

```
## in mongo_health_check.conf
password_env =
password_file = /home/dbops/.mongo_pw
mongosh_path = /opt/mongosh/bin/mongosh
jq_path = /usr/bin/jq
```

Cron has a minimal PATH, so a program that works in your terminal may not be found by cron.
Give full paths in `mongosh_path` and `jq_path`, or set PATH at the top of the crontab.

Add the job with `crontab -e`:

```
# every day at 07:00 IST
0 7 * * * /home/dbops/mongo-health-check/mongo_health_check.sh -c /home/dbops/mongo-health-check/mongo_health_check.conf >> /home/dbops/mongo-health-check/logs/mongo_health_check.log 2>&1
```

If the jump box clock is not on IST, put `CRON_TZ=Asia/Kolkata` on the line above the job.

Log file after the run (real run, started with a minimal PATH like cron's):

```
[1] 127.0.0.1:27101
[2] 127.0.0.1:27102
[3] 127.0.0.1:27103

Overall status: OK (3 servers: 3 OK, 0 WARN, 0 CRITICAL)
Reports written:
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_201018.html
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_201018.txt
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_201018.csv
```

## 14. Only HTML output

```
## in mongo_health_check.conf
output_formats = html
```

```bash
./mongo_health_check.sh
```

Output (real run): only the `.html` file is written, and only its path is printed.

```
[1] 127.0.0.1:27101
[2] 127.0.0.1:27102
[3] 127.0.0.1:27103

Overall status: OK (3 servers: 3 OK, 0 WARN, 0 CRITICAL)
Reports written:
  /home/dbops/mongo-health-check/reports/mongo_health_20261209_201004.html
```
