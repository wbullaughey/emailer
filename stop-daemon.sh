#!/usr/bin/env bash
# Stops the emailer daemon, and says so if it was not running.
#
# The daemon is /Library/LaunchDaemons/local.emailer.plist, which
# install-daemon.sh installs and restart-emailer.sh restarts. Booting it out
# unloads it, so KeepAlive does not start it again and it stays stopped until
# ./restart-emailer.sh, or the next boot after install-daemon.sh is run again.
SERVICE=system/local.emailer
PLIST=/Library/LaunchDaemons/local.emailer.plist
AGENT="gui/$(id -u)/local.emailer"

if launchctl print "$SERVICE" > /dev/null 2>&1; then
   echo "Stopping the emailer daemon (this asks for your password)..."
   sudo launchctl bootout "$SERVICE" || exit 1

   # bootout returns as soon as launchd has taken the job; the program itself
   # may still be finishing the tab it was reading, so wait rather than
   # report a process that is on its way out.
   for _ in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -f "bin/emailer" > /dev/null || break
      sleep 1
   done

   if pgrep -f "bin/emailer" > /dev/null; then
      echo "The daemon was unloaded, but emailer is still running" \
           "(pid $(pgrep -f 'bin/emailer')). It may be finishing a send." >&2
      exit 1
   fi
   echo "The emailer daemon is stopped. Start it again with:  ./restart-emailer.sh"
   exit 0
fi

# Nothing to stop. Say which of the ways it was not running, since "no daemon"
# on its own cannot tell an uninstalled daemon from one that was booted out,
# and a login agent or a copy started by hand is not the daemon but is still
# sending.
echo "No daemon is running."
if [ -f "$PLIST" ]; then
   echo "  It is installed ($PLIST) but not loaded; ./restart-emailer.sh" \
        "loads it."
else
   echo "  It is not installed either. See the README, 'Running at boot'."
fi
if launchctl print "$AGENT" > /dev/null 2>&1; then
   echo "  The login agent is loaded, so the emailer is running as an agent." \
        "Stop that with:  ./remove_emailer.sh"
elif pgrep -f "bin/emailer" > /dev/null; then
   # Only when no agent is loaded: an agent's own process answers to pgrep
   # too, and calling that one "started by hand" would send the reader
   # looking for a terminal that does not exist.
   echo "  A copy started by hand is running (pid $(pgrep -f 'bin/emailer'))." \
        "That one is not launchd's; stop it where it was started."
fi
exit 0
