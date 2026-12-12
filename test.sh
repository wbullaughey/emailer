# sheet URL
# name column
# email column
# first date column,
# days before
# return address. Columns can be letters or numbers. It checks the sheet every 10 minutes and runs until killed.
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

# Clear the test's sent log each run, so reminders already sent are shown again.
# This must be the file named by the log option in the test Scheduler's Options
# tab, and never the production log, ~/.emailer/sent.log.
SENT_LOG="$HOME/.emailer/multi-log.txt"
rm -f "$SENT_LOG"

bin/emailer "https://docs.google.com/spreadsheets/d/1FM9FRnfuiJrEKq30GnlhAC_SNvsqRofR94QwXNUsI6Y/edit?gid=1971351835#gid=1971351835" \
--dry-run --once
