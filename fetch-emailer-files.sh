#!/usr/bin/env bash
# Zips the daemon's logs on the host that has the daemon and brings the zip
# back to the directory this is run from. For reading through a run from here,
# where check.sh only ever shows the last few lines and check-remote.sh only
# the last one.
#
# Unlike the other scripts here it does not cd to the checkout: the logs land
# under the current directory, in from_linux, which is what it is for. The zip
# is unzipped there and then deleted, so what is left to read is the logs.
#
# Only the logs. ~/.emailer holds the Gmail app password, the Twilio token and
# the service account key next to them, and a zip of the whole directory would
# have carried all three back in the clear. So the logs are named one by one
# and nothing else is taken: a secret added to .emailer later cannot turn up
# in the zip by default, which naming what to leave out could not promise.
# A log wanted that is not in this list has to be added to LOGS below.
#
# The host is the Linux machine the daemon was moved to. Give another as the
# first argument, or set EMAILER_HOST; EMAILER_USER is the login, root by
# default, whose home is where .emailer is looked for.

# The daemon's own files, in the order they are worth reading: what this run
# has printed, what the run before it printed, what has been sent, and the
# copies --log keeps of the messages themselves.
LOGS="emailer.out old_output.log production-log.txt text.log message.html"

# Where they are unzipped, under the directory this is run from. It is in
# .gitignore by this name, so EMAILER_FETCH_DIR pointing somewhere else inside
# a checkout is somewhere git is not being told to leave alone.
FROM_DIR="${EMAILER_FETCH_DIR:-from_linux}"

ARGUMENTS=()
for ARGUMENT in "$@"; do
   case "$ARGUMENT" in
      # What the script now does whatever is asked. Taken and ignored rather
      # than refused, so the flag that used to mean this does not fail.
      --logs-only) ;;
      -*)
         echo "fetch-emailer-files.sh: $ARGUMENT is not an option it knows" >&2
         exit 2
         ;;
      *) ARGUMENTS+=("$ARGUMENT") ;;
   esac
done
HOST="${ARGUMENTS[0]:-${EMAILER_HOST:-192.155.88.111}}"
USER_AT="${EMAILER_USER:-root}"

# How to sign in, the same way check-remote.sh does it: a key if there is one,
# else a password from ~/.emailer/linux_password or EMAILER_LINUX_PASSWORD,
# the file first because a cron job sees no variable exported from a login
# profile. The password goes to sshpass in the environment, never as -p on a
# command line where ps would show it. -eSSHPASS must stay attached: sshpass
# reads the next argument as the variable's name, so a bare -e would ask for
# one called "ssh".
PASSWORD=
if [ -r "$HOME/.emailer/linux_password" ]; then
   PASSWORD=$(tr -d '\n' < "$HOME/.emailer/linux_password")
elif [ -n "${EMAILER_LINUX_PASSWORD:-}" ]; then
   PASSWORD="$EMAILER_LINUX_PASSWORD"
fi

if [ -n "$PASSWORD" ]; then
   if ! command -v sshpass > /dev/null 2>&1; then
      echo "fetch-emailer-files.sh: a password is set but sshpass is not" \
           "installed. Install it with:  brew install sshpass" >&2
      echo "  Or install a key instead:  ssh-copy-id $USER_AT@$HOST" >&2
      exit 2
   fi
   export SSHPASS="$PASSWORD"
   SSH=(sshpass -eSSHPASS ssh -o NumberOfPasswordPrompts=1)
   SCP=(sshpass -eSSHPASS scp -o NumberOfPasswordPrompts=1)
else
   SSH=(ssh -o BatchMode=yes)
   SCP=(scp -o BatchMode=yes)
fi
unset PASSWORD
SSH+=(-o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
SCP+=(-o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)

# The name carries the host and the minute, so two looks a day apart do not
# overwrite each other and a zip found later says where it came from.
STAMP=$(date +%Y%m%d-%H%M)
NAME="emailer-logs-$HOST-$STAMP.zip"
REMOTE_ZIP="/tmp/$NAME"

# Zipped on the far side and fetched whole, rather than copying file by file:
# one transfer, one password, and the zip is what was asked for.
# The values it needs are written at the top of what goes down the pipe, not
# given to ssh as arguments: ssh joins its arguments into one string for the
# far side's shell, so the quoting round LOGS="$LOGS" was this shell's and was
# gone by the time the other one read it. It took the first word as the
# assignment and tried to run the second -- "old_output.log: command not
# found". printf %q quotes them for a shell to read, which is what the far
# side does with them.
echo "Zipping the logs in $USER_AT@$HOST:~/.emailer ..."
if ! {
   printf 'LOGS=%q\n' "$LOGS"
   printf 'REMOTE_ZIP=%q\n' "$REMOTE_ZIP"
   cat <<'PROBE'
set -e
if [ ! -d "$HOME/.emailer" ]; then
   echo "there is no $HOME/.emailer on this host" >&2
   exit 1
fi
if ! command -v zip > /dev/null 2>&1; then
   echo "zip is not installed here; apt-get install zip (or dnf install zip)" >&2
   exit 1
fi
cd "$HOME/.emailer"
# Only the ones that are there: old_output.log is absent until the first
# restart, and a name given to zip that does not exist is an error.
PRESENT=()
for LOG in $LOGS; do
   [ -f "$LOG" ] && PRESENT+=("$LOG")
done
if [ ${#PRESENT[@]} -eq 0 ]; then
   echo "none of the logs are in $HOME/.emailer yet" >&2
   exit 1
fi
rm -f "$REMOTE_ZIP"
# -j so the zip holds the files themselves and not a .emailer directory: it
# carries only the logs now, and a directory named for one that holds the
# secrets would say otherwise.
zip -q -j "$REMOTE_ZIP" "${PRESENT[@]}"
# du and not unzip -l: a host can have zip without unzip, and the size is all
# that is wanted here anyway.
echo "  ${#PRESENT[@]} logs, $(du -h "$REMOTE_ZIP" | cut -f1): ${PRESENT[*]}"
PROBE
} | "${SSH[@]}" "$USER_AT@$HOST" 'bash -s'
then
   echo "fetch-emailer-files.sh: could not zip the logs on $HOST." >&2
   exit 1
fi

echo "Copying it here ..."
if ! "${SCP[@]}" "$USER_AT@$HOST:$REMOTE_ZIP" "./$NAME"; then
   echo "fetch-emailer-files.sh: the zip was made on $HOST but could not be" \
        "copied; it is still at $REMOTE_ZIP there." >&2
   exit 1
fi

# Nothing is left in the far side's /tmp, where anyone on that host could read
# who has been written to and what they were told.
"${SSH[@]}" "$USER_AT@$HOST" "rm -f '$REMOTE_ZIP'" > /dev/null 2>&1 \
   || echo "  (could not delete $REMOTE_ZIP on $HOST; do it by hand)" >&2

# Unzipped where the logs are read and the zip taken away, so what is left is
# the logs themselves and not an archive to open every time. -o overwrites:
# the names are the same on every fetch, and the point of fetching again is to
# have the newer ones.
#
# The zip goes only once the unzip has worked. A fetch that got the file and
# could not open it has still got the file, and deleting it would throw away
# the one copy there is -- the far side's was deleted above.
if ! command -v unzip > /dev/null 2>&1; then
   echo "fetch-emailer-files.sh: unzip is not installed here, so the zip is" \
        "left as it is:" >&2
   echo "$PWD/$NAME" >&2
   exit 1
fi

mkdir -p "$FROM_DIR"
if ! unzip -q -o "./$NAME" -d "$FROM_DIR"; then
   echo "fetch-emailer-files.sh: could not unzip it, so it is left as it is:" \
        >&2
   echo "$PWD/$NAME" >&2
   exit 1
fi
rm -f "./$NAME"

echo "$PWD/$FROM_DIR"
for LOG in "$FROM_DIR"/*; do
   [ -f "$LOG" ] && echo "  $(basename "$LOG")"
done
echo "  The logs only. No password, token or key is among them."
exit 0
