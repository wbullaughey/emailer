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
# Two of those options are what a test run is for. --date-offset=N runs the
# program as though it were N days from now, and --time-offset=H:MM moves it
# within the day; either may be negative, to go back, and the two may be given
# together. Everything the program does with a date or a time follows them, so
# a schedule can be tried against a date that has not come without a date in
# the sheet being touched:
#
#    ./test.sh cards --dry-run --date-offset=1
#    ./test.sh cards --dry-run --date-offset=1 --time-offset=-4
#
# Given neither, the program runs on the clock, as it does in earnest.
#
# Every run made from here is given --test, which tells the templates so:
# see @_test_@ in the program's own --help.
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

# What --log writes, cleared for the same reason: each run is to be read on
# its own, and a page added to run after run buries the one just sent under
# the ones before it. They are only written when --log is given, and rm -f
# on a file that is not there says nothing. Same rule about ~/.emailer: these
# are the copies in the directory the program is started from, not the
# daemon's.
rm -f ./message.html ./text.log

# --test says in the templates that this is a test, as @_test_@, so a
# template can keep a line to a test run: the path of the template itself,
# say. It is passed here rather than typed, because a test run that forgot
# it would look like the real thing and quietly drop those lines. It does
# not stop anything being sent; --dry-run is what does that.
echo TEST_SHEET $TEST_SHEET
bin/emailer "$TEST_SHEET" --once --test ${=OPTIONS}
