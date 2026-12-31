#!/usr/bin/env bash
# Installs and loads the boot daemon (Label local.emailer) from wherever this
# repo is checked out, so emailer starts at boot with nobody logged in. It runs
# as root, which is what the template says and what the installed daemon has
# been running as. Fills the @EMAILER_*@ placeholders in
# local.emailer.daemon.plist.in with this repo's absolute path and your home,
# so it works unchanged on any machine. Needs sudo. See README
# "Running at boot". Use the login agent (launch_mailer.sh) instead under
# FileVault; do not run both, or everything is sent twice.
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
DEST=/Library/LaunchDaemons/local.emailer.plist
TMP="$(mktemp)"

sed -e "s|@EMAILER_DIR@|$DIR|g" \
    -e "s|@EMAILER_HOME@|$HOME|g" \
    "$DIR/local.emailer.daemon.plist.in" > "$TMP"

echo "Installing the daemon from $DIR (this asks for your password)..."
sudo cp "$TMP" "$DEST"
rm -f "$TMP"
sudo chown root:wheel "$DEST"
sudo chmod 644 "$DEST"

# Reload, so reinstalling after moving the repo picks up the new path.
sudo launchctl bootout system/local.emailer 2>/dev/null || true
sudo launchctl bootstrap system "$DEST"
echo "loaded the daemon from $DIR"
