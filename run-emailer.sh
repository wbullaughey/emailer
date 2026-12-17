#!/bin/zsh
# Runs the emailer for launchd (see restart-emailer.sh), sending for real.
# URL is the production Scheduler sheet; every other setting comes from its
# Options tab and those of the schedules it lists.
#
# Anything given to this script is passed on, so ./run-emailer.sh --dry-run
# --once shows what would be sent and exits without sending or recording. The
# plists name this script with no arguments of their own, so launchd keeps
# getting the real run.
URL="https://docs.google.com/spreadsheets/d/1qAvS_qakfQ08PdJmaPS_ox3P97ATR439XHYegjrILG8/edit?gid=2057161984#gid=2057161984"

cd "$(dirname "$0")" || exit 1
export GOOGLE_APPLICATION_CREDENTIALS="$HOME/.emailer/service-account.json"

# Secrets come from the login Keychain, or from files in ~/.emailer when this
# runs at boot, where the Keychain is still locked.
GMAIL_APP_PASSWORD=$(security find-generic-password -s emailer-gmail \
                     -a wayne-bu@ucwc-pa.org -w 2> /dev/null)
if [ -z "$GMAIL_APP_PASSWORD" ]; then
   GMAIL_APP_PASSWORD=$(tr -d '[:space:]' < "$HOME/.emailer/gmail_app_password")
fi
export GMAIL_APP_PASSWORD

# The Twilio account SID is read from a file; GitHub treats it as a secret, so
# it must not be hardcoded here.
TWILIO_SID=$(tr -d '[:space:]' < "$HOME/.emailer/twilio_sid")

# The auth token comes from the login Keychain, or ~/.emailer/twilio_auth_token,
# unless it is already set in the environment.
if [ -z "$TWILIO_AUTH_TOKEN" ]; then
   TWILIO_AUTH_TOKEN=$(security find-generic-password -s emailer-twilio \
                       -a "$TWILIO_SID" -w 2> /dev/null)
   if [ -z "$TWILIO_AUTH_TOKEN" ] && [ -r "$HOME/.emailer/twilio_auth_token" ]
   then
      TWILIO_AUTH_TOKEN=$(tr -d '[:space:]' < "$HOME/.emailer/twilio_auth_token")
   fi
fi
export TWILIO_AUTH_TOKEN

bin/emailer "$URL" "$@"
