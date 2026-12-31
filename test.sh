#!/usr/bin/env bash
# Runs the emailer once against the test Scheduler sheet. Secrets and the sheet
# URLs come from emailer-env.sh; every other setting comes from the Options tab
# of the test Scheduler and of the schedules it lists.
#
# This sends for real, to the people on the test schedules.
#
# The program is run from the test directory, as ../bin/emailer, so that
# everything it writes lands there rather than beside the sources. A run that
# is not the daemon keeps each file's name and writes it in the directory it
# was started from, so the sent log and the copies --log keeps all land in
# test/, and emptying that directory is enough to make a run stand on its own.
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

# Where the program is run from, and so where every file it writes lands.
TEST_DIR="$PWD/test"
mkdir -p "$TEST_DIR" || exit 1
cd "$TEST_DIR" || exit 1

# Clear the directory, so each run is read on its own: reminders already sent
# are shown again, and the page --log writes is not buried under the ones sent
# before it. Everything is deleted rather than named files, because the sent
# log's name comes from the test Scheduler's LOG row and this script cannot
# know it -- naming ./multi-log.txt here missed static-log.txt entirely, and
# the run then resent nothing. Regular files only, and only at the top level,
# so a subdirectory of fixtures is left as it is, and so is the templates
# link below, which -type f does not match. ~/.emailer must not be
# touched from here at all: the daemon's record of what it has sent lives
# there. The guard is in case TEST_DIR is ever wrong: an empty cd would leave
# the glob standing in the repository itself.
[[ "${PWD##*/}" == test ]] || { printf \'%s\n\' "test.sh: not in the test directory, nothing deleted" >&2; exit 1; }
find . -maxdepth 1 -type f -delete

# The Options tab's FOLDER row names templates/ relative to the directory the
# program was started from, and the templates are the repository's, one level
# up. The daemon runs from the repository itself, so the row cannot be changed
# to ../templates without breaking it; a link here leaves the sheet alone. It
# is a link and not a regular file, so the clearing above leaves it, and it is
# remade each run in case the directory was emptied by hand.
ln -sfn ../templates templates

# --test says in the templates that this is a test, as @_test_@, so a
# template can keep a line to a test run: the path of the template itself,
# say. It is passed here rather than typed, because a test run that forgot
# it would look like the real thing and quietly drop those lines. It does
# not stop anything being sent; --dry-run is what does that.
echo TEST_SHEET $TEST_SHEET
../bin/emailer "$TEST_SHEET" --once --test $OPTIONS
