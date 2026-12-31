#!/usr/bin/env bash
# Installs and loads the login agent (Label local.emailer) for the current
# user, from wherever this repo is checked out. The agent runs while you are
# logged in and can read the Keychain. Fills the @EMAILER_*@ placeholders in
# local.emailer.agent.plist.in with this repo's absolute path and your home, so
# it works unchanged on any machine. See README "Running at boot". Use the boot
# daemon (install-daemon.sh) instead if it must run before login; do not run
# both, or everything is sent twice.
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
PLIST="$HOME/Library/LaunchAgents/local.emailer.plist"

mkdir -p "$HOME/Library/LaunchAgents"
sed -e "s|@EMAILER_DIR@|$DIR|g" \
    -e "s|@EMAILER_HOME@|$HOME|g" \
    "$DIR/local.emailer.agent.plist.in" > "$PLIST"

# Reload, so reinstalling after moving the repo picks up the new path.
launchctl bootout "gui/$(id -u)/local.emailer" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "loaded the login agent for $(id -un) from $DIR"
