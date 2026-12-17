# Run the emailer against the production Scheduler and keep going until it is
# killed. Its Schedules tab lists the schedules to watch: Streaming, Dynamic.
#
# Anything given to this script is passed on, so ./run.sh --dry-run --once
# shows what would be sent and exits without sending or recording anything.
#
# Everything this script used to pass on the command line now lives in the
# sheets, because only --dry-run, --once, --tell and --help are still options.
# The positional "A B D 3 wayne-bu@ucwc-pa.org" were the name column, email
# column, first date column, days before and return address; they are now
# NAME_COLUMN, EMAIL_COLUMN, FIRST_DATE_COLUMN, DAYS_BEFORE and RETURN_ADDRESS
# on the Streaming schedule's own Options tab, and the three --tab options are
# its NUMBER-TABS and TAB-N rows. The old URL pointed straight at a schedule
# sheet; the program now wants the Scheduler sheet above it.
#
# From the Scheduler's Options tab: it checks every 10 minutes (INTERVAL),
# records what it sent in ~/.emailer/production-log.txt (LOG), and reads its
# templates from production/ (FOLDER). TWILIO_SID and TWILIO_FROM are set
# there, so texting is on; the auth token is read from the environment, below.

# The Twilio auth token comes from the login Keychain, or
# ~/.emailer/twilio_auth_token, unless it is already set in the environment. The
# account SID is only needed to find the Keychain entry, since the sheet now
# carries it; GitHub treats it as a secret, hence the file.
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

nohup bin/emailer "https://docs.google.com/spreadsheets/d/1qAvS_qakfQ08PdJmaPS_ox3P97ATR439XHYegjrILG8/edit" \
   "$@"
