#!/bin/zsh
# Test the --tell option: send a one-off message to everyone on the tabs, by
# email, text or both as each person's Notification Preference asks, then exit.
# Each person hears once even if they are on several tabs.
#
# The message is piped in from tell-message.txt, in the project directory: its
# first line is the subject and the rest is the body, up to a blank line. It
# sits beside this script rather than under templates/ because the program
# never reads it -- it is this test's input, not a template the sheets name.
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
#                on the test Scheduler's Options tab, so texting is on. The
#                auth token still comes from the environment, by way of
#                emailer-env.sh, which also names the sheet.
#
# --tell does not write to the sent log, so nothing here has to clear it, and a
# run can be repeated.
#
# A first argument of all or static chooses which test schedules to drive;
# all is the default. Everything else is passed on to bin/emailer, so both
# ./test-tell.sh --dry-run and ./test-tell.sh static --dry-run work.
SCHEDULES=all
case "$1" in
   ""|-*) ;;                      # an option, or nothing: the default set
   *) SCHEDULES=$1; shift ;;      # anything else names the set
esac
cd "$(dirname "$0")" || exit 1
source ./emailer-env.sh "$SCHEDULES" || exit 1

bin/emailer "$TEST_SHEET" --tell "$@" < tell-message.txt
