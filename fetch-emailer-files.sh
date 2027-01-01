#!/usr/bin/env bash
# Zips /root/.emailer on the host that has the daemon and brings the zip back
# to the directory this is run from. For looking at the daemon's own files --
# the log, the sent log, the copies --log keeps -- from here, where check.sh
# only ever shows the last few lines and check-remote.sh only the last one.
#
# Unlike the other scripts here it does not cd to the checkout: the zip lands
# in the current directory, which is what it is for.
#
# CAREFUL: .emailer holds the secrets as well as the logs -- the Gmail app
# password, the Twilio token and the service account key -- so the zip this
# brings back holds them too, in the clear. It is written mode 600, and the
# name it is given is in .gitignore, but a zip is a zip: do not mail it, and
# delete it when the look is over. Pass --logs-only to leave the secrets on
# the far side, which is usually what a look at the log actually needs.
#
# The host is the Linux machine the daemon was moved to. Give another as the
# first argument, or set EMAILER_HOST; EMAILER_USER is the login, root by
# default, whose home is where .emailer is looked for.
LOGS_ONLY=no
ARGUMENTS=()
for ARGUMENT in "$@"; do
   case "$ARGUMENT" in
      --logs-only) LOGS_ONLY=yes ;;
      -*)
         echo "fetch-emailer-files.sh: $ARGUMENT is not an option it knows;" \
              "only --logs-only" >&2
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
NAME="emailer-files-$HOST-$STAMP.zip"
REMOTE_ZIP="/tmp/$NAME"

# Zipped on the far side and fetched whole, rather than copying the directory
# across file by file: one transfer, one password, and the zip is what was
# asked for.
#
# The secrets are named outright when they are to be left out, rather than
# listing what to keep: a file added to .emailer later should turn up in the
# zip without this script having to be told about it, and a new secret is the
# one case where that is wrong -- so --logs-only names the ones that exist and
# says so, and a new one will have to be added here. The Twilio sid and from
# are named too: neither is a password, but a look at the log does not need
# them and they are kept mode 600 like the rest.
echo "Zipping $USER_AT@$HOST:~/.emailer ..."
if ! "${SSH[@]}" "$USER_AT@$HOST" \
      LOGS_ONLY="$LOGS_ONLY" REMOTE_ZIP="$REMOTE_ZIP" 'bash -s' <<'PROBE'
set -e
if [ ! -d "$HOME/.emailer" ]; then
   echo "there is no $HOME/.emailer on this host" >&2
   exit 1
fi
if ! command -v zip > /dev/null 2>&1; then
   echo "zip is not installed here; apt-get install zip (or dnf install zip)" >&2
   exit 1
fi
rm -f "$REMOTE_ZIP"
cd "$HOME"
if [ "$LOGS_ONLY" = yes ]; then
   zip -q -r "$REMOTE_ZIP" .emailer \
      -x '.emailer/gmail_app_password' \
         '.emailer/twilio_auth_token' \
         '.emailer/service-account.json' \
         '.emailer/linux_password' \
         '.emailer/twilio_sid' \
         '.emailer/twilio_from'
else
   zip -q -r "$REMOTE_ZIP" .emailer
fi
# du and not unzip -l: a host can have zip without unzip, and the size is
# all that is wanted here anyway.
echo "  zipped $(du -h "$REMOTE_ZIP" | cut -f1) from $HOME/.emailer"
PROBE
then
   echo "fetch-emailer-files.sh: could not zip the files on $HOST." >&2
   exit 1
fi

# 600 before anything is written into it, so the secrets are never readable by
# anyone else even for the moment the copy takes.
umask 077
echo "Copying it here ..."
if ! "${SCP[@]}" "$USER_AT@$HOST:$REMOTE_ZIP" "./$NAME"; then
   echo "fetch-emailer-files.sh: the zip was made on $HOST but could not be" \
        "copied; it is still at $REMOTE_ZIP there." >&2
   exit 1
fi
chmod 600 "./$NAME"

# Nothing is left in /tmp over there: it holds the secrets too, and a world
# readable /tmp is the last place for them.
"${SSH[@]}" "$USER_AT@$HOST" "rm -f '$REMOTE_ZIP'" > /dev/null 2>&1 \
   || echo "  (could not delete $REMOTE_ZIP on $HOST; do it by hand)" >&2

echo "$PWD/$NAME"
if [ "$LOGS_ONLY" = no ]; then
   echo "  It holds the secrets as well as the logs. Delete it when you are" \
        "done, and do not mail it."
fi
exit 0
