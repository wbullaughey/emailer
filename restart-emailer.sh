#!/usr/bin/env bash
# Restarts the emailer daemon, or starts it if it was stopped, and shows what
# it did.
#
# The program runs as a boot daemon so it starts at boot with nobody logged
# in: /Library/LaunchDaemons/local.emailer.plist under launchd on macOS,
# /etc/systemd/system/local.emailer.service under systemd on Linux. This
# script only pokes the one that is there; never start bin/emailer by hand,
# or two copies will send everything twice.
OUT="$HOME/.emailer/emailer.out"
OLD="$HOME/.emailer/old_output.log"
PLIST=/Library/LaunchDaemons/local.emailer.plist
UNIT=/etc/systemd/system/local.emailer.service
# Which init system this host uses, asked once: launchd on macOS,
# systemd on Linux. Every branch below tests $OS, so the shared work --
# the paths, the log, the waiting -- stays plainly shared.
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
      echo "restart-emailer.sh: $OS is neither macOS nor Linux." >&2
      exit 1
      ;;
esac

if [ ! -f "$INSTALLED" ]; then
   echo "The daemon is not installed. See the README, 'Running at boot'." >&2
   exit 1
fi

echo "Restarting the emailer daemon (this may ask for your password,"\
     "unless a command just before it asked and sudo still has the"\
     "answer)..."

# Start the log afresh, as late as this can be done: the file then holds the
# run about to start and nothing earlier, and the init system creates it again
# as it starts the program. The run being replaced is kept as old_output.log,
# one restart deep -- mv replaces whatever that was, so the run before last is
# what goes -- which is what makes a daemon that died worth looking into
# after it has been restarted. Waiting until here means the script's own
# refusals, such as no daemon installed, leave both logs alone. The program
# being replaced holds the moved file open for the moment before it is
# killed, and goes on writing into old_output.log.
if [ -f "$OUT" ]; then
   mv -f "$OUT" "$OLD"
fi

if [ "$OS" = Darwin ]; then
   if launchctl print system/local.emailer > /dev/null 2>&1; then
      "${AS_ROOT[@]}" launchctl kickstart -k system/local.emailer || exit 1
   else
      # It was stopped with bootout, which unloads it; loading it starts it.
      echo "The daemon was stopped; loading it again."
      "${AS_ROOT[@]}" launchctl bootstrap system "$PLIST" || exit 1
   fi
else
   # systemctl restart starts a stopped service as well as replacing a
   # running one, so there is no second case to answer here. daemon-reload
   # first, in case the unit was edited since it was loaded.
   "${AS_ROOT[@]}" systemctl daemon-reload || exit 1
   "${AS_ROOT[@]}" systemctl restart local.emailer.service || exit 1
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
