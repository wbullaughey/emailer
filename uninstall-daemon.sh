#!/usr/bin/env bash
# Removes the boot daemon (Label local.emailer) so it does not start at the
# next boot, the counterpart of install-daemon.sh. Stopping it is not enough:
# launchd reads every plist in /Library/LaunchDaemons at boot, and systemd
# starts whatever enable left a link to, so a daemon that was only stopped
# comes back. This takes the definition away.
#
# What it does not touch is ~/.emailer: the secrets, the sent log and the
# copies --log keeps all stay where they are, so a daemon installed again
# later knows what has already been sent and does not tell anybody twice.
#
# Needs sudo, unless it is already running as root. To stop the daemon and
# keep it installed, use ./stop-daemon.sh instead.
PLIST=/Library/LaunchDaemons/local.emailer.plist
UNIT=/etc/systemd/system/local.emailer.service
SERVICE=system/local.emailer
AGENT="gui/$(id -u)/local.emailer"
# Which init system this host uses, asked once: launchd on macOS,
# systemd on Linux. Every branch below tests $OS, so the shared work --
# the waiting, the reporting -- stays plainly shared.
OS="$(uname -s)"

# sudo where it is wanted and nothing where it is not; a host that works as
# root may have no sudo installed.
if [ "$(id -u)" -eq 0 ]; then
   AS_ROOT=()
else
   AS_ROOT=(sudo)
fi

case "$OS" in
   Darwin) INSTALLED="$PLIST" ;;
   Linux)  INSTALLED="$UNIT" ;;
   *)
      echo "uninstall-daemon.sh: $OS is neither macOS nor Linux." >&2
      exit 1
      ;;
esac

# Whether the init system has the job loaded, which is a separate question
# from whether the definition is installed: a stopped daemon is installed and
# not loaded, and a daemon whose file was deleted by hand can be loaded and
# not installed. Both are taken care of below, in that order.
if [ "$OS" = Darwin ]; then
   launchctl print "$SERVICE" > /dev/null 2>&1 && RUNNING=yes || RUNNING=no
else
   systemctl is-active --quiet local.emailer.service \
      && RUNNING=yes || RUNNING=no
fi

if [ "$RUNNING" = no ] && [ ! -f "$INSTALLED" ]; then
   echo "No daemon is installed. Nothing to remove."
   # Say what else is still sending, since neither of these is the daemon.
   if [ "$OS" = Darwin ] \
      && launchctl print "$AGENT" > /dev/null 2>&1; then
      echo "  The login agent is loaded, so the emailer is still running as" \
           "an agent. Remove that with:  ./remove_emailer.sh"
   elif pgrep -f "bin/emailer" > /dev/null; then
      echo "  A copy started by hand is running" \
           "(pid $(pgrep -f 'bin/emailer')). That one is not the init" \
           "system's; stop it where it was started."
   fi
   exit 0
fi

echo "Removing the emailer daemon (this asks for your password unless you" \
     "are root)..."

# Unload first, so nothing is started again between taking the file away and
# the job being let go. Failure is not reported: the job may already be out,
# which is the state this is trying to reach.
if [ "$OS" = Darwin ]; then
   "${AS_ROOT[@]}" launchctl bootout "$SERVICE" 2>/dev/null || true
else
   # disable as well as stop: stop leaves the link enable made, and the
   # service would start at the next boot even with nothing running now.
   "${AS_ROOT[@]}" systemctl disable --now local.emailer.service 2>/dev/null \
      || true
fi

# The program may still be finishing the tab it was reading, so wait rather
# than report a process that is on its way out.
for _ in 1 2 3 4 5 6 7 8 9 10; do
   pgrep -f "bin/emailer" > /dev/null || break
   sleep 1
done

if [ -f "$INSTALLED" ]; then
   "${AS_ROOT[@]}" rm -f "$INSTALLED" || exit 1
   echo "removed $INSTALLED"
else
   echo "$INSTALLED was not there; the job was loaded without it."
fi

# systemd holds the unit in memory until it is told to look again; launchd
# needs nothing, the bootout above having let the job go.
if [ "$OS" = Linux ]; then
   "${AS_ROOT[@]}" systemctl daemon-reload || exit 1
   "${AS_ROOT[@]}" systemctl reset-failed local.emailer.service 2>/dev/null \
      || true
fi

if pgrep -f "bin/emailer" > /dev/null; then
   echo "The daemon is removed, but emailer is still running" \
        "(pid $(pgrep -f 'bin/emailer')). It may be finishing a send, or be" \
        "a copy started by hand, which this script does not stop." >&2
   exit 1
fi

echo "The emailer daemon is removed and will not start at boot."
echo "  ~/.emailer is untouched, so the record of what has been sent is kept."
echo "  Install it again with:  ./install-daemon.sh"
exit 0
