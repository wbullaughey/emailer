# Test the --tell option: email/text a one-off message to everyone on the tabs,
# by email, text or both as each person's Notification Preference asks, then
# exit. The message is piped in from tell-message.txt: its first line is the
# subject and the rest is the body.
#
# The Twilio account SID is read from ~/.emailer/twilio_sid; GitHub treats it as
# a secret, so it must not be hardcoded here. The MG... sender is hardcoded so
# this test texts even while the production ~/.emailer/twilio_from is empty.
# Set TWILIO_AUTH_TOKEN in the environment before running.
TWILIO_SID=$(tr -d '[:space:]' < "$HOME/.emailer/twilio_sid")

# Keep the test's own sent log, separate from the production ~/.emailer/sent.log.
SENT_LOG=/tmp/emailer_test_sent.log
rm -f "$SENT_LOG"

bin/emailer "https://docs.google.com/spreadsheets/d/1kzXlT0D0vcUmebO8fct5eLfdjZAjTBWPFw_trtU0-pU/edit?gid=0#gid=0" \
   A B F 3 wayne-bu@ucwc-pa.org --twilio-sid="$TWILIO_SID" \
   --twilio-from=MGfe2f6bca200d7bd59d0127feebfd7a7e \
   --log="$SENT_LOG" \
   --tell --tab=Camera --tab="In House Sound" --tab="Streaming Sound" \
   < tell-message.txt
