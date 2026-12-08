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

# Keep the test's own sent log, separate from the production ~/.emailer/sent.log,
# and clear it each run so already-sent reminders are resent for testing.
SENT_LOG=/tmp/emailer_test_sent.log
rm -f "$SENT_LOG"

bin/emailer "https://docs.google.com/spreadsheets/d/1kzXlT0D0vcUmebO8fct5eLfdjZAjTBWPFw_trtU0-pU/edit?gid=0#gid=0" \
   A B F 3 wayne-bu@ucwc-pa.org --twilio-sid="$TWILIO_SID" \
   --twilio-from=MGfe2f6bca200d7bd59d0127feebfd7a7e \
   --alert-email=wayne-bu@ucwc-pa.org --alert-text=4846787757 \
   --log="$SENT_LOG" \
   --fast=15 --tab=Camera --tab="In House Sound" --tab="Streaming Sound"
