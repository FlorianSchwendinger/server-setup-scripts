#!/bin/bash
# Inbound SSH / SFTP / scp / rsync / Samba activity

START_TIME="1 year ago"
AUDIT_START_DATE=$(date -d "$START_TIME" "+%m/%d/%Y")

journalctl -t sshd -t sshd-session -t internal-sftp --since "$START_TIME" --no-pager 2>/dev/null |
  grep -E 'Accepted|Failed|Invalid user|session opened|open |close |remove |rename '

zgrep -hE 'Accepted|Failed|Invalid user|internal-sftp' /var/log/auth.log* /var/log/secure* 2>/dev/null

ausearch -k inbound-xfer -ts "$AUDIT_START_DATE" 00:00:00 -i 2>/dev/null | grep -E 'type=EXECVE|addr='

journalctl --since "$START_TIME" --no-pager 2>/dev/null | grep smbd_audit
zgrep -h "connect to service" /var/log/samba/log.* 2>/dev/null

