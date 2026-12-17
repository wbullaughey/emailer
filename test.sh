# sheet URL
#
# The Twilio account SID is read from ~/.emailer/twilio_sid; GitHub treats it as
# a secret, so it must not be hardcoded here. The MG... sender is hardcoded so
# this test texts even while the production ~/.emailer/twilio_from is empty.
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

# This sends for real, to the people on the test schedules. To see the messages
# without sending them, add --dry-run to the bin/emailer command below.
#
# Clear the test's sent log each run, so reminders already sent are shown again.
# This must be the file named by the log option in the test Scheduler's Options
# tab, and never the production log, ~/.emailer/sent.log.
SENT_LOG="$HOME/.emailer/multi-log.txt"
rm -f "$SENT_LOG"

# Anything given to this script is passed on, so ./test.sh --dry-run shows the
# messages without sending them.
bin/emailer "https://docs.google.com/spreadsheets/d/1FM9FRnfuiJrEKq30GnlhAC_SNvsqRofR94QwXNUsI6Y/edit?gid=1971351835#gid=1971351835" \
--once "$@"
