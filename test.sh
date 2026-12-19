#!/bin/zsh
# Runs the emailer once against the test Scheduler sheet. Secrets and the sheet
# URLs come from emailer-env.sh; every other setting comes from the Options tab
# of the test Scheduler and of the schedules it lists.
#
# This sends for real, to the people on the test schedules.
#
# The arguments are sorted by their first character, in whatever order they
# come: each one starting with a hyphen is an option for bin/emailer and is
# collected in OPTIONS, and the one that does not names the set of test
# schedules to drive -- all, the whole test Scheduler, or static, the Static
# one. So ./test.sh --dry-run static and ./test.sh static --dry-run do the
# same thing, and ./test.sh --dry-run drives all of them.
#
# emailer-env.sh is handed the set alone, never an option: it knows which
# sheet each set is, and all when none is named.
cd "$(dirname "$0")" || exit 1

SCHEDULES=all
OPTIONS=""
for argument in "$@"; do
   case "$argument" in
      -*) OPTIONS="$OPTIONS $argument" ;;
      *)  SCHEDULES=$argument ;;
   esac
done
source ./emailer-env.sh "$SCHEDULES" || exit 1

# Clear the test's sent log each run, so reminders already sent are shown again.
# The LOG row of the test Scheduler names a file in ~/.emailer, which belongs
# to the daemon; a run that is not the daemon keeps the name and writes it
# here instead, in the directory the program was started from, so this is the
# file to clear. ~/.emailer must not be touched from here at all: the
# daemon's record of what it has sent lives there.
SENT_LOG=./multi-log.txt
rm -f "$SENT_LOG"

bin/emailer "$TEST_SHEET" --once ${=OPTIONS}
