#!/bin/zsh
# Restarts the emailer daemon and shows what it did.
#
# The program runs as a launch daemon, /Library/LaunchDaemons/local.emailer.plist,
# so it starts at boot with nobody logged in. This script only pokes launchd;
# never start bin/emailer by hand, or two copies will send everything twice.
OUT="$HOME/.emailer/emailer.out"

if [ ! -f /Library/LaunchDaemons/local.emailer.plist ]; then
   echo "The daemon is not installed. See the README, 'Running at boot'." >&2
   exit 1
fi

echo "Restarting the emailer daemon (this asks for your password)..."
sudo launchctl kickstart -k system/local.emailer || exit 1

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
