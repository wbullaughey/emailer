# Test the --tell option: send a one-off message to everyone on the tabs, by
# email, text or both as each person's Notification Preference asks, then exit.
# The message is piped in from tell-message.txt: its first line is the subject
# and the rest is the body.
#
# With --tell only the spreadsheet URL and a return address (--from) are needed;
# the columns take their defaults (name A, email B, phone C, preference D,
# consent E). The Twilio account SID is read from ~/.emailer/twilio_sid (GitHub
# treats it as a secret) and the MG... sender is hardcoded, so texts go out
# even while the production ~/.emailer/twilio_from is empty.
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

# Keep the test's own sent log, separate from the production ~/.emailer/sent.log.
SENT_LOG=/tmp/emailer_test_sent.log
rm -f "$SENT_LOG"

bin/emailer "https://docs.google.com/spreadsheets/d/1kzXlT0D0vcUmebO8fct5eLfdjZAjTBWPFw_trtU0-pU/edit?gid=0#gid=0" \
   --tell --from=wayne-bu@ucwc-pa.org \
   --twilio-sid="$TWILIO_SID" \
   --twilio-from=MGfe2f6bca200d7bd59d0127feebfd7a7e \
   --log="$SENT_LOG" \
   --tab="In House Sound" \
   < tell-message.txt
