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
#    cards   the Scheduler of the scheduler cards# A set is named by its first letter, so static, stat and a misspelt statc
# all choose the Static sheet; a name that is not the whole word is echoed
# back, so a run always says which sheet a shortened or mistyped name chose.
# A name beginning with any other letter is refused, rather than quietly
# running a sheet nobody asked for: this returns non-zero and leaves
# TEST_SHEET empty, so the caller stops.
SET="${1:-all}"
case "$SET" in
   a*)
      [ "$SET" = "all" ] || echo "emailer-env.sh: \"$SET\" taken as all" >&2
      TEST_SHEET="https://docs.google.com/spreadsheets/d/1FM9FRnfuiJrEKq30GnlhAC_SNvsqRofR94QwXNUsI6Y/edit?gid=1971351835#gid=1971351835"
      ;;
   s*)
      [ "$SET" = "static" ] || echo "emailer-env.sh: \"$SET\" taken as static" >&2
      TEST_SHEET="https://docs.google.com/spreadsheets/d/1LjYgHvyLM6cBY7i6lp_PSg_MmxO2tLKc7FnSLhBxv5g/edit?gid=2057161984#gid=2057161984"
      ;;
   c*)
      [ "$SET" = "cards" ] || echo "emailer-env.sh: \"$SET\" taken as cards" >&2
      TEST_SHEET="https://docs.google.com/spreadsheets/d/11wbFmXeR_YHKHKNd0W2dVIq1-P5jIvxMriCx-S-E4NE/edit?gid=1971351835#gid=1971351835"
      ;;
   *)
      TEST_SHEET=""
      echo "emailer-env.sh: \"$SET\" is not a set of test schedules;" \
           "use all, static or cards" >&2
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

# Check that the service account can actually read the sheet that was chosen.
# The program signs in as the service account in service-account.json, not as
# whoever is logged in, so a sheet that opens in the browser may still be
# closed to it; unchecked, that surfaces as the program's usage dump with one
# line of HTTP 403 buried above it. The token is minted here the way the
# program mints it -- a short-lived JWT signed with the account's key -- and
# spent on the cheapest call there is, the sheet's title.
#
# Both the token and the key stay in files read through curl's --config and a
# private directory, never on a command line, where ps would show them. Set
# EMAILER_NO_ACCESS_CHECK to skip the two round trips; run-emailer.sh does,
# the daemon having no test sheet to check and no business failing to start
# over a network hiccup.
if [ -z "$EMAILER_NO_ACCESS_CHECK" ] && [ -n "$TEST_SHEET" ]; then
   if ! (
      umask 077
      SHEET_ID=${TEST_SHEET#*/spreadsheets/d/}
      SHEET_ID=${SHEET_ID%%/*}
      if [ ! -r "$GOOGLE_APPLICATION_CREDENTIALS" ]; then
         echo "emailer-env.sh: no service account key in" \
              "$GOOGLE_APPLICATION_CREDENTIALS" >&2
         exit 1
      fi
      WORK=$(mktemp -d) || exit 1
      trap 'rm -rf "$WORK"' EXIT

      # The key and the account name, taken from the JSON without printing it.
      python3 -I -c 'import json, sys
key = json.load(open(sys.argv[1]))
open(sys.argv[2], "w").write(key["private_key"])
open(sys.argv[3], "w").write(key["client_email"])' \
         "$GOOGLE_APPLICATION_CREDENTIALS" "$WORK/key.pem" "$WORK/account" \
         || exit 1
      ACCOUNT=$(cat "$WORK/account")

      b64url () { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
      NOW=$(date +%s)
      SIGNED=$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | b64url).$(printf '%s' \
         "{\"iss\":\"$ACCOUNT\",\"scope\":\"https://www.googleapis.com/auth/spreadsheets.readonly\",\"aud\":\"https://oauth2.googleapis.com/token\",\"iat\":$NOW,\"exp\":$((NOW + 300))}" \
         | b64url)
      SIGNATURE=$(printf '%s' "$SIGNED" \
                  | openssl dgst -sha256 -sign "$WORK/key.pem" -binary | b64url)

      cat > "$WORK/token.conf" <<CONF
url = "https://oauth2.googleapis.com/token"
data-urlencode = "grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer"
data-urlencode = "assertion=$SIGNED.$SIGNATURE"
silent
max-time = 30
CONF
      TOKEN=$(curl --config "$WORK/token.conf" \
              | python3 -I -c 'import json, sys
try:
   print(json.load(sys.stdin).get("access_token", ""))
except Exception:
   print("")')
      if [ -z "$TOKEN" ]; then
         echo "emailer-env.sh: could not sign in as $ACCOUNT;" \
              "is the key in $GOOGLE_APPLICATION_CREDENTIALS still good," \
              "and is there a network?" >&2
         exit 1
      fi

      cat > "$WORK/sheet.conf" <<CONF
url = "https://sheets.googleapis.com/v4/spreadsheets/$SHEET_ID?fields=properties.title"
header = "Authorization: Bearer $TOKEN"
silent
output = "/dev/null"
write-out = "%{http_code}"
max-time = 30
CONF
      STATUS=$(curl --config "$WORK/sheet.conf")
      case "$STATUS" in
         200) ;;
         403)
            echo "emailer-env.sh: $ACCOUNT cannot read the sheet you chose." \
                 "Share it with that address, and the sheets its Schedules" \
                 "tab names, as Editor." >&2
            exit 1
            ;;
         404)
            echo "emailer-env.sh: there is no spreadsheet $SHEET_ID;" \
                 "check the URL in this file" >&2
            exit 1
            ;;
         *)
            echo "emailer-env.sh: could not reach the sheet (HTTP $STATUS)" >&2
            exit 1
            ;;
      esac
   ); then
      TEST_SHEET=""
      return 1
   fi
fi
