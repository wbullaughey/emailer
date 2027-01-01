#!/usr/bin/env bash
# Stops the emailer daemon, and says so if it was not running.
#
# The daemon is /Library/LaunchDaemons/local.emailer.plist under launchd on
# macOS and /etc/systemd/system/local.emailer.service under systemd on Linux,
# which install-daemon.sh installs and restart-emailer.sh restarts. Stopping
# it keeps it stopped -- launchd's bootout unloads the job so KeepAlive does
# not start it again, and an explicit systemctl stop is not a failure, so
# Restart=always does not either -- until ./restart-emailer.sh, or the next
# boot, the daemon still being installed.
# To take the definition away so it does not come back at all, use
# ./uninstall-daemon.sh.
PLIST=/Library/LaunchDaemons/local.emailer.plist
UNIT=/etc/systemd/system/local.emailer.service
SERVICE=system/local.emailer
AGENT="gui/$(id -u)/local.emailer"
# Which init system this host uses, asked once: launchd on macOS,
# systemd on Linux. Every branch below tests $OS, so the shared work --
# the paths, the log, the waiting -- stays plainly shared.
OS="$(uname -s)"

if [ "$(id -u)" -eq 0 ]; then
   AS_ROOT=()
else
   AS_ROOT=(sudo)
fi

case "$OS" in
   Darwin) INSTALLED="$PLIST" ;;
   Linux)  INSTALLED="$UNIT" ;;
   *)
      echo "stop-daemon.sh: $OS is neither macOS nor Linux." >&2
      exit 1
      ;;
esac

# Whether the init system has the job loaded and not merely installed. Kept
# in a variable rather than read from $? after the branch, where the next
# command added above the test would quietly become the thing being tested.
if [ "$OS" = Darwin ]; then
   launchctl print "$SERVICE" > /dev/null 2>&1 && RUNNING=yes || RUNNING=no
else
   systemctl is-active --quiet local.emailer.service \
      && RUNNING=yes || RUNNING=no
fi

if [ "$RUNNING" = yes ]; then
   echo "Stopping the emailer daemon (this asks for your password)..."
   if [ "$OS" = Darwin ]; then
      "${AS_ROOT[@]}" launchctl bootout "$SERVICE" || exit 1
   else
      "${AS_ROOT[@]}" systemctl stop local.emailer.service || exit 1
   fi

   # Stopping returns as soon as the init system has taken the job; the
   # program itself may still be finishing the tab it was reading, so wait
   # rather than report a process that is on its way out.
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
# on its own cannot tell an uninstalled daemon from one that was stopped, and
# a login agent or a copy started by hand is not the daemon but is still
# sending.
echo "No daemon is running."
if [ -f "$INSTALLED" ]; then
   echo "  It is installed ($INSTALLED) but not running;" \
        "./restart-emailer.sh starts it."
else
   echo "  It is not installed either. See the README, 'Running at boot'."
fi
# The login agent is macOS only: it is what launch_mailer.sh installs for a
# FileVault machine, and systemd has nothing installed beside the service.
if [ "$OS" = Darwin ] \
   && launchctl print "$AGENT" > /dev/null 2>&1; then
   echo "  The login agent is loaded, so the emailer is running as an agent." \
        "Stop that with:  ./remove_emailer.sh"
elif pgrep -f "bin/emailer" > /dev/null; then
   # Only when no agent is loaded: an agent's own process answers to pgrep
   # too, and calling that one "started by hand" would send the reader
   # looking for a terminal that does not exist.
   echo "  A copy started by hand is running (pid $(pgrep -f 'bin/emailer'))." \
        "That one is not the init system's; stop it where it was started."
fi
exit 0
