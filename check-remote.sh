#!/usr/bin/env bash
# Says whether the emailer is running on the host that has the daemon, and
# not merely whether a process is there: a program that is up and has stopped
# checking the schedules sends nothing, and looks no different to ps.
#
# check.sh is the same question asked of this machine, which is the one line
# it takes when the log is local. This one asks over ssh, reads the answer and
# sets the exit status by it, so it can be put in a cron job or a status line:
#
#    0  running, and the log has moved recently
#    1  not running, or running and wedged
#    2  the host could not be reached, so nothing is known either way
#
# The host is the Linux machine the daemon was moved to. Give another as the
# first argument, or set EMAILER_HOST, for a second host or when the address
# changes; nothing here is particular to this one.
#
# It signs in with an ssh key if there is one, and otherwise with a password
# from ~/.emailer/linux_password or EMAILER_LINUX_PASSWORD, which needs
# sshpass. A key is better and needs no extra program: ssh-copy-id asks for
# the password once and then nothing needs it again.
HOST="${1:-${EMAILER_HOST:-192.155.88.111}}"
USER_AT="${EMAILER_USER:-root}"

# The daemon writes a "still running; checked the schedule" line once an hour
# per schedule, so a log that has not moved in well over an hour says the
# program has stopped doing the one thing it is for. Ninety minutes leaves
# room for a slow cycle without calling a healthy daemon wedged.
STALE_AFTER=$((90 * 60))

# How to sign in. A key is the first choice and needs nothing here: BatchMode
# then makes a host that wants a password fail at once instead of sitting at a
# prompt no cron job can answer.
#
# Failing a key, a password: EMAILER_LINUX_PASSWORD from the environment, or
# ~/.emailer/linux_password, which is where this repo keeps its other secrets
# and the only one of the two a cron job or a launchd job can read, neither of
# them having a login profile. The file is read over the variable, the same
# way emailer-env.sh prefers its files, so a stale password exported from a
# profile cannot stand in for the one that was put there on purpose.
#
# The password goes to sshpass in the environment, never as -p on a command
# line where ps would show it, for the reason curl is given its config on
# standard input everywhere else here. BatchMode has to go when a password is
# used, since it is what refuses one, and NumberOfPasswordPrompts=1 keeps a
# wrong password from being offered three times over.
#
# -eSSHPASS names the variable outright, attached to the letter. sshpass takes
# an optional variable name after -e and reads the next argument as that name
# whatever it is, so a bare -e followed by the command gives
# "-e option given but \"ssh\" environment variable is not set", and -e -- gives
# the same about "--": it does not honour -- either. Attached is the only form
# that works, so leave it attached.
PASSWORD=
if [ -r "$HOME/.emailer/linux_password" ]; then
   PASSWORD=$(tr -d '\n' < "$HOME/.emailer/linux_password")
elif [ -n "${EMAILER_LINUX_PASSWORD:-}" ]; then
   PASSWORD="$EMAILER_LINUX_PASSWORD"
fi

if [ -n "$PASSWORD" ]; then
   if ! command -v sshpass > /dev/null 2>&1; then
      echo "check-remote.sh: a password is set but sshpass is not installed," \
           "so it cannot be used. Install it with:  brew install sshpass" >&2
      echo "  Or install a key instead, which needs no extra program:" \
           " ssh-copy-id $USER_AT@$HOST" >&2
      exit 2
   fi
   export SSHPASS="$PASSWORD"
   SSH=(sshpass -eSSHPASS ssh -o NumberOfPasswordPrompts=1)
else
   SSH=(ssh -o BatchMode=yes)
fi
unset PASSWORD

REMOTE=$("${SSH[@]}" -o ConnectTimeout=10 \
            -o StrictHostKeyChecking=accept-new \
            "$USER_AT@$HOST" 'bash -s' <<'PROBE' 2>&1
LOG="$HOME/.emailer/emailer.out"
SENT="$HOME/.emailer/production-log.txt"
echo "active=$(systemctl is-active local.emailer.service 2>/dev/null || echo unknown)"
echo "enabled=$(systemctl is-enabled local.emailer.service 2>/dev/null || echo unknown)"
echo "pids=$(pgrep -f 'bin/emailer' | tr '\n' ' ')"
if [ -f "$LOG" ]; then
   echo "log_age=$(( $(date +%s) - $(stat -c %Y "$LOG") ))"
   echo "log_last=$(tail -1 "$LOG")"
else
   echo "log_age=-1"
fi
if [ -f "$SENT" ]; then
   echo "sent_count=$(wc -l < "$SENT" | tr -d ' ')"
   echo "sent_last=$(tail -1 "$SENT")"
else
   echo "sent_count=-1"
fi
# Which build is over there, since the wrong one has been the trouble before.
if [ -d "$HOME/emailer/.git" ]; then
   echo "commit=$(git -C "$HOME/emailer" log --oneline -1 2>/dev/null)"
fi
PROBE
)
SSH_STATUS=$?

if [ $SSH_STATUS -ne 0 ]; then
   echo "Could not reach $USER_AT@$HOST, so whether the emailer is running" \
        "is not known:" >&2
   echo "$REMOTE" | sed 's/^/  /' >&2
   exit 2
fi

# Read the probe's answers. Only the names it writes are taken, so a line of
# something else in there cannot set a variable of its own.
ACTIVE=; ENABLED=; PIDS=; LOG_AGE=; LOG_LAST=; SENT_COUNT=; SENT_LAST=; COMMIT=
while IFS='=' read -r NAME VALUE; do
   case "$NAME" in
      active)     ACTIVE="$VALUE" ;;
      enabled)    ENABLED="$VALUE" ;;
      pids)       PIDS="$VALUE" ;;
      log_age)    LOG_AGE="$VALUE" ;;
      log_last)   LOG_LAST="$VALUE" ;;
      sent_count) SENT_COUNT="$VALUE" ;;
      sent_last)  SENT_LAST="$VALUE" ;;
      commit)     COMMIT="$VALUE" ;;
   esac
done <<< "$REMOTE"

echo "$USER_AT@$HOST"
echo "  service:   ${ACTIVE:-unknown} (${ENABLED:-unknown} at boot)"
if [ -n "${PIDS// /}" ]; then
   echo "  process:   running, pid ${PIDS% }"
else
   echo "  process:   none"
fi
if [ "${LOG_AGE:--1}" -ge 0 ] 2>/dev/null; then
   echo "  log:       last written $((LOG_AGE / 60)) minutes ago"
   echo "             $LOG_LAST"
else
   echo "  log:       no ~/.emailer/emailer.out over there"
fi
if [ "${SENT_COUNT:--1}" -ge 0 ] 2>/dev/null; then
   echo "  sent log:  $SENT_COUNT lines, last:"
   echo "             $SENT_LAST"
else
   echo "  sent log:  none, so it has sent nothing from this host yet"
fi
[ -n "$COMMIT" ] && echo "  build:     $COMMIT"

# The verdict. Active and a process is not enough; the log has to be moving.
if [ "$ACTIVE" != active ] || [ -z "${PIDS// /}" ]; then
   echo "The emailer is NOT running on $HOST." >&2
   exit 1
fi
if [ "${LOG_AGE:--1}" -lt 0 ] 2>/dev/null; then
   echo "The emailer is running on $HOST, but there is no log to show for" \
        "it." >&2
   exit 1
fi
if [ "$LOG_AGE" -gt "$STALE_AFTER" ]; then
   echo "The emailer is running on $HOST, but its log has not moved in" \
        "$((LOG_AGE / 60)) minutes, where it writes a line every hour." \
        "Something has it stuck." >&2
   exit 1
fi
echo "The emailer is running on $HOST."
exit 0
