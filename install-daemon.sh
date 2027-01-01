#!/usr/bin/env bash
# Installs and loads the boot daemon (Label local.emailer) from wherever this
# repo is checked out, so emailer starts at boot with nobody logged in. It runs
# as root, which is what the template says and what the installed daemon has
# been running as. Fills the @EMAILER_*@ placeholders in
# local.emailer.daemon.plist.in (macOS) or local.emailer.service.in (systemd)
# with this repo's absolute path and your home, so it works unchanged on any
# machine. Needs sudo, unless it is already running as root. See README
# "Running at boot". Use the login agent (launch_mailer.sh) instead under
# FileVault; do not run both, or everything is sent twice.
#
# Whichever host this installs on, it installs one daemon. The emailer keeps
# its record of what has been sent in that machine's own ~/.emailer, so two
# machines running it do not know what the other has sent and the people on
# the schedules are told twice. Stop the other one first.
set -e
#  zsh's ${0:A:h} followed a symlink to the script itself; dirname alone
#  does not, and a link run from elsewhere would name the link's directory
#  as the checkout. Follow the links by hand: readlink -f is GNU only.
SELF="${BASH_SOURCE[0]}"
while [ -L "$SELF" ]; do
   TARGET="$(readlink -- "$SELF")"
   case "$TARGET" in
      /*) SELF="$TARGET" ;;
      *)  SELF="$(dirname -- "$SELF")/$TARGET" ;;
   esac
done
DIR="$(cd -- "$(dirname -- "$SELF")" > /dev/null 2>&1 && pwd -P)"
# Which init system this host uses, asked once: launchd on macOS,
# systemd on Linux. Every branch below tests $OS, so the shared work --
# the paths, the log, the waiting -- stays plainly shared.
OS="$(uname -s)"

# sudo where it is wanted and nothing where it is not: on a host where the
# work is done as root there may be no sudo installed at all, and asking for
# it would fail for want of the program rather than the password.
if [ "$(id -u)" -eq 0 ]; then
   AS_ROOT=()
else
   AS_ROOT=(sudo)
fi

case "$OS" in
Darwin)
   DEST=/Library/LaunchDaemons/local.emailer.plist
   TMP="$(mktemp)"

   sed -e "s|@EMAILER_DIR@|$DIR|g" \
       -e "s|@EMAILER_HOME@|$HOME|g" \
       "$DIR/local.emailer.daemon.plist.in" > "$TMP"

   echo "Installing the daemon from $DIR (this asks for your password)..."
   "${AS_ROOT[@]}" cp "$TMP" "$DEST"
   rm -f "$TMP"
   "${AS_ROOT[@]}" chown root:wheel "$DEST"
   "${AS_ROOT[@]}" chmod 644 "$DEST"

   # Reload, so reinstalling after moving the repo picks up the new path.
   "${AS_ROOT[@]}" launchctl bootout system/local.emailer 2>/dev/null || true
   "${AS_ROOT[@]}" launchctl bootstrap system "$DEST"
   echo "loaded the daemon from $DIR"
   ;;
Linux)
   # systemd, not launchd: /Library/LaunchDaemons is a macOS directory and
   # cp into it on Linux fails for the missing parent, which is what this
   # branch is here to stop.
   if ! command -v systemctl > /dev/null 2>&1; then
      echo "install-daemon.sh: no systemctl, so this host does not run" \
           "systemd. Start run-emailer.sh under whatever this host uses to" \
           "run a program at boot, keeping the settings in" \
           "local.emailer.service.in." >&2
      exit 1
   fi
   DEST=/etc/systemd/system/local.emailer.service
   TMP="$(mktemp)"

   sed -e "s|@EMAILER_DIR@|$DIR|g" \
       -e "s|@EMAILER_HOME@|$HOME|g" \
       "$DIR/local.emailer.service.in" > "$TMP"

   # The log is opened by systemd itself, before the program runs, and a
   # missing directory is a start-up failure rather than something the
   # program could report.
   mkdir -p "$HOME/.emailer"

   echo "Installing the daemon from $DIR (this asks for your password" \
        "unless you are root)..."
   "${AS_ROOT[@]}" cp "$TMP" "$DEST"
   rm -f "$TMP"
   "${AS_ROOT[@]}" chown root:root "$DEST"
   "${AS_ROOT[@]}" chmod 644 "$DEST"

   # daemon-reload so a reinstall after moving the repo picks up the new
   # path; enable --now both starts it and has it start at boot, which is
   # RunAtLoad and the plist being in LaunchDaemons together.
   "${AS_ROOT[@]}" systemctl daemon-reload
   "${AS_ROOT[@]}" systemctl enable --now local.emailer.service
   echo "loaded the daemon from $DIR"
   ;;
*)
   echo "install-daemon.sh: $OS is neither macOS nor Linux; there is" \
        "no template for it. Start run-emailer.sh under whatever this host" \
        "uses to run a program at boot." >&2
   exit 1
   ;;
esac
