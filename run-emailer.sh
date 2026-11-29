#!/bin/zsh
# Runs emailer in the foreground for launchd (see local.emailer.plist).
# The Gmail app password comes from the login Keychain, stored with:
#   security add-generic-password -s emailer-gmail -a wayne-bu@ucwc-pa.org -w
cd "$(dirname "$0")" || exit 1

export GOOGLE_APPLICATION_CREDENTIALS="$PWD/service-account.json"

# Secrets come from the login Keychain when a person is logged in, and from
# files in ~/.emailer when this runs as a launch daemon at boot, where the
# Keychain is still locked. Both files are mode 600.
secret() {          # secret <keychain-service> <account> <fallback-file>
   local value
   value=$(security find-generic-password -s "$1" -a "$2" -w 2> /dev/null)
   if [ -z "$value" ] && [ -r "$3" ]; then
      value=$(tr -d '[:space:]' < "$3")
   fi
   printf '%s' "$value"
}

if [ -z "$GMAIL_APP_PASSWORD" ]; then
   GMAIL_APP_PASSWORD=$(secret emailer-gmail wayne-bu@ucwc-pa.org \
                               "$HOME/.emailer/gmail_app_password")
fi
export GMAIL_APP_PASSWORD

# Texting through Twilio. The account SID lives in ~/.emailer/twilio_sid and
# the sender (an MG... messaging service, or a +1... number) in
# ~/.emailer/twilio_from; GitHub treats the SID as a secret, so neither
# belongs in this file. The auth token is in the Keychain, or in
# ~/.emailer/twilio_auth_token for when this runs before anyone logs in:
#   security add-generic-password -s emailer-twilio -a <ACCOUNT_SID> -w
#
# Texting stays off while twilio_from is empty. Leave it empty until the A2P
# campaign is approved: carriers drop messages from an unregistered number
# (error 30034) while Twilio still reports success, so a "Text" person would
# hear nothing at all.
file_value() {      # file_value <path>
   [ -r "$1" ] && tr -d '[:space:]' < "$1"
}
TWILIO_SID=$(file_value "$HOME/.emailer/twilio_sid")
TWILIO_FROM=$(file_value "$HOME/.emailer/twilio_from")
TWILIO_ARGS=()
if [ -n "$TWILIO_SID" ] && [ -n "$TWILIO_FROM" ]; then
   TWILIO_AUTH_TOKEN=$(secret emailer-twilio "$TWILIO_SID" \
                              "$HOME/.emailer/twilio_auth_token")
   export TWILIO_AUTH_TOKEN
   if [ -z "$TWILIO_AUTH_TOKEN" ]; then
      echo "$(date '+%Y-%m-%d %H:%M:%S')  no Twilio auth token in the Keychain" \
           "(service emailer-twilio); texting is off" >&2
   else
      TWILIO_ARGS=(--twilio-sid="$TWILIO_SID" --twilio-from="$TWILIO_FROM")
   fi
fi
if [ -z "$GMAIL_APP_PASSWORD" ]; then
   echo "$(date '+%Y-%m-%d %H:%M:%S')  no Gmail app password in the Keychain" \
        "(service emailer-gmail); see run-emailer.sh" >&2
   exit 1
fi

# At boot this starts before the network is up, so the first checks would
# fail to resolve anything and would report a problem that fixed itself.
# Wait up to two minutes for DNS.
# dig can answer while curl still cannot resolve, so ask curl itself.
for attempt in $(seq 1 24); do
   if curl --silent --show-error --head --max-time 5 \
           https://oauth2.googleapis.com > /dev/null 2>&1; then
      break
   fi
   sleep 5
done

exec bin/emailer \
   "https://docs.google.com/spreadsheets/d/1kzXlT0D0vcUmebO8fct5eLfdjZAjTBWPFw_trtU0-pU/edit?gid=0#gid=0" \
   A B F 3 wayne-bu@ucwc-pa.org \
   --tab="Camera:camera_message.txt:camera_text.txt" \
   --tab="In House Sound:inhouse_sound_message.txt:inhouse_sound_text.txt" \
   --tab="Streaming Sound:streaming_sound_message.txt:streaming_sound_text.txt" \
   --unassigned=unassigned_message.txt:unassigned_text.txt \
   --unassigned-early=10:unassigned_early_message.txt:unassigned_early_text.txt \
   --status-tab="Emailer Status" \
   --alert=wayne-bu@ucwc-pa.org \
   --heartbeat=7 --notify-start \
   "${TWILIO_ARGS[@]}" 2>&1 | tee -a list.txt
