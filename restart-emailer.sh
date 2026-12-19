#!/bin/zsh
# Restarts the emailer daemon, or starts it if it was stopped, and shows what
# it did.
#
# The program runs as a launch daemon, /Library/LaunchDaemons/local.emailer.plist,
# so it starts at boot with nobody logged in. This script only pokes launchd;
# never start bin/emailer by hand, or two copies will send everything twice.
OUT="$HOME/.emailer/emailer.out"
PLIST=/Library/LaunchDaemons/local.emailer.plist

if [ ! -f "$PLIST" ]; then
   echo "The daemon is not installed. See the README, 'Running at boot'." >&2
   exit 1
fi

echo "Restarting the emailer daemon (this asks for your password)..."

# Start the log afresh, as late as this can be done: the file then holds the
# run about to start and nothing earlier, and launchd creates it again as it
# starts the program. Waiting until here means the script's own refusals --
# no daemon installed -- leave the last run's log to read; a password refused
# at the prompt above, or a launchctl that fails, still takes it, there being
# no way to delete the file between the password and the start. The program
# being replaced holds the deleted file open for the moment before launchd
# kills it, and writes to a copy that is already gone.
rm -f "$OUT"

if launchctl print system/local.emailer > /dev/null 2>&1; then
   sudo launchctl kickstart -k system/local.emailer || exit 1
else
   # It was stopped with bootout, which unloads it; loading it starts it.
   echo "The daemon was stopped; loading it again."
   sudo launchctl bootstrap system "$PLIST" || exit 1
fi

# Give it long enough to read every tab (each takes a second or two) before
# showing the log, so all of this run's tab summaries appear.
sleep 10
if pgrep -f "bin/emailer" > /dev/null; then
   echo "emailer is running (pid $(pgrep -f 'emailer')). Watch it with:  tail -f $OUT"
   # Everything since this run started, however many tabs there are.
   awk '/emailer process started/ { buf = "" } { buf = buf $0 ORS }
        END { printf "%s", buf }' "$OUT"
else
   echo "emailer did not come up. Its output:" >&2
   tail -20 "$OUT" >&2
   exit 1
fi
