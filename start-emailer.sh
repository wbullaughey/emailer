#!/bin/zsh
# Starts (or restarts) the emailer daemon and shows what it did.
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

sleep 5
if pgrep -f "bin/emailer" > /dev/null; then
   echo "emailer is running (pid $(pgrep -f 'bin/emailer')). Watch it with:  tail -f $OUT"
   tail -5 "$OUT"
else
   echo "emailer did not come up. Its output:" >&2
   tail -20 "$OUT" >&2
   exit 1
fi
