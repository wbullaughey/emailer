#!/bin/zsh
# Halts the emailer daemon and confirms it is down.
#
# The program runs as a launch daemon, /Library/LaunchDaemons/local.emailer.plist,
# with KeepAlive set, so launchd restarts it if it merely dies. To stop it for
# good you must unload (bootout) the job, which is what this does. Bring it back
# with ./restart-emailer.sh. Never kill bin/emailer by hand -- launchd would
# just start it again.
OUT="$HOME/.emailer/emailer.out"

echo "Halting the emailer daemon (this asks for your password)..."

# bootout exits non-zero when the job is not loaded; that is not an error here,
# it just means the emailer was already stopped. The real test is whether any
# process survives, checked below, so ignore the exit status.
sudo launchctl bootout system/local.emailer 2>/dev/null \
   && echo "unloaded the daemon." \
   || echo "the daemon was not loaded (already stopped)."

# Give launchd a moment to tear the process down before checking.
sleep 2
if pgrep -f "bin/emailer" > /dev/null; then
   echo "emailer is STILL running (pid $(pgrep -f 'bin/emailer')). Something is" \
        "wrong; check it with:  tail -f $OUT" >&2
   exit 1
fi

echo "emailer is stopped."
