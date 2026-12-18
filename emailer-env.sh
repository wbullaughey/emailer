# Loads everything bin/emailer reads from the environment, and names the two
# Scheduler sheets. This is sourced by run-emailer.sh, test.sh and
# test-tell.sh, never run on its own, so it has no shebang and never exits:
# the caller keeps control even when a secret is missing.
#
# Secrets come from the login Keychain, or from files in ~/.emailer when this
# runs at boot, where the Keychain is still locked. A value already in the
# environment always wins, so a caller can override one for a single run.

# The production Scheduler, which run-emailer.sh drives. Every other setting
# comes from the Options tab of the Scheduler and of the schedules it lists.
PRODUCTION_SHEET="https://docs.google.com/spreadsheets/d/1qAvS_qakfQ08PdJmaPS_ox3P97ATR439XHYegjrILG8/edit?gid=1971351835#gid=1971351835"

# The test Scheduler, which both test scripts drive. The first argument says
# which set of test schedules to work on, "all" when it is left out:
#
#    all     the test Scheduler, which lists Test1, Test2 and Test3
#    static  the Static test Scheduler, test_schedular_static
#
# A set is named by its first letter, so static, stat and a misspelt statc
# all choose the Static sheet; a name that is not the whole word is echoed
# back, so a run always says which sheet a shortened or mistyped name chose.
# A name beginning with any other letter is refused, rather than quietly
# running a sheet nobody asked for: this returns non-zero and leaves
# TEST_SHEET empty, so the caller stops.
case "${1:-all}" in
   a*)
      [ "$1" = "all" ] || echo "emailer-env.sh: \"$1\" taken as all" >&2
      TEST_SHEET="https://docs.google.com/spreadsheets/d/1FM9FRnfuiJrEKq30GnlhAC_SNvsqRofR94QwXNUsI6Y/edit?gid=1971351835#gid=1971351835"
      ;;
   s*)
      [ "$1" = "static" ] || echo "emailer-env.sh: \"$1\" taken as static" >&2
      TEST_SHEET="https://docs.google.com/spreadsheets/d/1LjYgHvyLM6cBY7i6lp_PSg_MmxO2tLKc7FnSLhBxv5g/edit?gid=2057161984#gid=2057161984"
      ;;
   *)
      TEST_SHEET=""
      echo "emailer-env.sh: \"$1\" is not a set of test schedules;" \
           "use all or static" >&2
      return 1
      ;;
esac

export GOOGLE_APPLICATION_CREDENTIALS="$HOME/.emailer/service-account.json"

# The Twilio auth token comes from the login Keychain, or
# ~/.emailer/twilio_auth_token. Finding the Keychain entry needs the account
# SID, read from a file because GitHub treats it as a secret and it must not be
# hardcoded. The SID is not exported: the program takes its own from TWILIO_SID
# on the Scheduler's Options tab.
if [ -z "$TWILIO_AUTH_TOKEN" ] && [ -r "$HOME/.emailer/twilio_sid" ]; then
   TWILIO_SID=$(tr -d '[:space:]' < "$HOME/.emailer/twilio_sid")
   TWILIO_AUTH_TOKEN=$(security find-generic-password -s emailer-twilio \
                       -a "$TWILIO_SID" -w 2> /dev/null)
   if [ -z "$TWILIO_AUTH_TOKEN" ] && [ -r "$HOME/.emailer/twilio_auth_token" ]
   then
      TWILIO_AUTH_TOKEN=$(tr -d '[:space:]' < "$HOME/.emailer/twilio_auth_token")
   fi
fi
export TWILIO_AUTH_TOKEN

# The Gmail app password comes from the login Keychain, or
# ~/.emailer/gmail_app_password.
if [ -z "$GMAIL_APP_PASSWORD" ]; then
   GMAIL_APP_PASSWORD=$(security find-generic-password -s emailer-gmail \
                        -a wayne-bu@ucwc-pa.org -w 2> /dev/null)
   if [ -z "$GMAIL_APP_PASSWORD" ] && [ -r "$HOME/.emailer/gmail_app_password" ]
   then
      GMAIL_APP_PASSWORD=$(tr -d '[:space:]' < "$HOME/.emailer/gmail_app_password")
   fi
fi
export GMAIL_APP_PASSWORD
