# Changelog

## 1.0.0 (unreleased)

First version.

- Checks many MongoDB servers from `servers.txt`: port open, login and response time, version and topology,
  uptime and recent restarts, OS and kernel, replication members and lag, data-disk space, mongod memory,
  connections, recent fatal/error log lines and assertions, database status and the largest collections.
- Optional SSH for server CPU, OS boot time and every drive.
- HTML (light/dark, phone friendly), TXT and Excel-safe CSV reports; full paths printed at the end.
- Email summary with your choice of attachments (`email_attachments`).
- All settings in `mongo_health_check.conf`. Read-only on MongoDB.
- Works on Linux and Git Bash for Windows; CI runs both against a real replica set.
