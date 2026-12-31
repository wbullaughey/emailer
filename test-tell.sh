#!/usr/bin/env bash
# Test the --tell option: send a one-off message to everyone on the tabs, by
# email, text or both as each person's Notification Preference asks, then exit.
# Each person hears once even if they are on several tabs.
#
# This script asks which of the two options to use before it starts the
# program: tell, to type a new message, or redo, to send the one already
# saved. The program takes only one of them, and refuses both.
#
# Either way the message is tell-message.txt, in the project directory: its
# first line is the subject and the rest is the body, up to a blank line. It
# sits beside this script rather than under templates/ because the sheets
# never name it -- it is where --tell saves the message it was given and
# where --tell-redo reads it from again. It is not in the repository, being
# whatever was last sent rather than a fixture, so answering tell overwrites
# the only copy of the message before it.
#
# Nothing is piped in, so the program's own questions -- whether to send to
# all schedules and, answered no, which ones -- and the message itself are
# answered here at the keyboard. Piping works all the same, the answer to this
# script's question coming first: printf 'redo\nyes\n' | ./test-tell.sh
#
# Anything given to this script is passed on, so ./test-tell.sh --dry-run logs
# who would be told without telling them. Without that it sends for real.
#
# This drives the test Scheduler, the same sheet test.sh uses. --tell visits
# every schedule it finds, Static and Dynamic alike, and every tab each one
# watches: the old --tab option is now the TAB-N rows of the schedule's
# Options tab, and there is no way to narrow it from here.
#
# Tabs often name the same person, so a run can report telling fewer people
# than there are rows: --tell deliberately reaches each address and each
# number once.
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
#
# Every run made from here is given --test, which tells the templates so:
# see @_test_@ in the program's own --help.
SCHEDULES=all
case "$1" in
   ""|-*) ;;                      # an option, or nothing: the default set
   *) SCHEDULES=$1; shift ;;      # anything else names the set
esac
cd "$(dirname "$0")" || exit 1
source ./emailer-env.sh "$SCHEDULES" || exit 1

# Which message to send. Blank takes redo, the saved message, which is what
# this script sent before it asked. The end of input takes it as well, so a
# script that pipes nothing in still runs.
MODE=""
while [ -z "$MODE" ]; do
   printf 'tell, to type a new message, or redo, to send the saved one? [redo] '
   read -r answer
   case "$answer" in
      ""|r*|R*) MODE=--tell-redo ;;
      t*|T*)    MODE=--tell ;;
      *)        echo "answer tell or redo" >&2 ;;
   esac
done

# --test says in the templates that this is a test, as test.sh does: these
# runs drive the test schedules, so a template that keeps a line to a test
# run keeps it here too. Passed rather than typed, for the same reason.
bin/emailer "$TEST_SHEET" $MODE --test "$@"
