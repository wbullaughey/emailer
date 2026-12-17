# Test the --tell option: send a one-off message to everyone on the tabs, by
# email, text or both as each person's Notification Preference asks, then exit.
# Each person hears once even if they are on several tabs.
#
# The message is piped in from tell-message.txt, in the project directory: its
# first line is the subject and the rest is the body, up to a blank line. It
# sits beside this script rather than under templates/ because the program
# never reads it -- it is this test's input, not a template the sheets name.
# The path is relative to the project directory, so run this from there.
#
# Anything given to this script is passed on, so ./test-tell.sh --dry-run logs
# who would be told without telling them. Without that it sends for real.
#
# This drives the test Scheduler, the same sheet test.sh uses. --tell visits
# every Dynamic schedule, so it covers Test-2's three tabs -- Camera, In House
# Sound and Streaming Sound -- and skips Test-1, which is Static. It is not
# restricted to one tab: the old --tab option is now the TAB-N rows of the
# schedule's Options tab, and there is no way to narrow it from here.
#
# Those three tabs all name the same address and the same number, so a run
# reports telling one person, not three: --tell deliberately reaches each
# address and each number once.
#
# Everything this script used to pass on the command line now lives in the
# sheets, because only --dry-run, --once, --tell and --help are still options:
#   --from       is FROM on the Scheduler's Options tab, which exists for
#                --tell, falling back to the schedule's RETURN_ADDRESS
#   --log        is LOG on the Scheduler's Options tab
#   --tab        is NUMBER-TABS and TAB-N on the schedule's Options tab
#   --twilio-sid and --twilio-from are TWILIO_SID and TWILIO_FROM, both already
#                on the test Scheduler's Options tab, so texting is on and the
#                hardcoded MG... sender this script used to pass is no longer
#                needed. The auth token is still read from the environment.
#
# --tell does not write to the sent log, so nothing here has to clear it, and a
# run can be repeated.

# The Twilio auth token comes from the login Keychain, or
# ~/.emailer/twilio_auth_token, unless it is already set in the environment. The
# account SID is no longer passed here, so it is read only to find the Keychain
# entry; GitHub treats it as a secret, hence the file.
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

export GOOGLE_APPLICATION_CREDENTIALS="$HOME/.emailer/service-account.json"

# The Gmail password comes from the login Keychain, or
# ~/.emailer/gmail_app_password, unless it is already set in the environment.
if [ -z "$GMAIL_APP_PASSWORD" ]; then
   GMAIL_APP_PASSWORD=$(security find-generic-password -s emailer-gmail \
                        -a wayne-bu@ucwc-pa.org -w 2> /dev/null)
   if [ -z "$GMAIL_APP_PASSWORD" ] && [ -r "$HOME/.emailer/gmail_app_password" ]
   then
      GMAIL_APP_PASSWORD=$(tr -d '[:space:]' < "$HOME/.emailer/gmail_app_password")
   fi
fi
export GMAIL_APP_PASSWORD

bin/emailer "https://docs.google.com/spreadsheets/d/1FM9FRnfuiJrEKq30GnlhAC_SNvsqRofR94QwXNUsI6Y/edit?gid=1971351835#gid=1971351835" \
   --tell "$@" \
   < tell-message.txt
