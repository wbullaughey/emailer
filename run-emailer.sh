#!/bin/zsh
# Runs the emailer for launchd (see restart-emailer.sh), sending for real.
# Secrets and the sheet URLs come from emailer-env.sh; it names the production
# Scheduler sheet, and every other setting comes from its Options tab and those
# of the schedules it lists.
#
# Anything given to this script is passed on, so ./run-emailer.sh --dry-run
# --once shows what would be sent and exits without sending or recording. The
# plists name this script with no arguments of their own, so launchd keeps
# getting the real run.
cd "$(dirname "$0")" || exit 1

# No access check: it tests the test sheet, which this script never drives,
# and the daemon must not fail to start because the network was not up yet.
# The program reports what it cannot read, to the log, and keeps trying.
EMAILER_NO_ACCESS_CHECK=1 source ./emailer-env.sh all || exit 1

bin/emailer "$PRODUCTION_SHEET" "$@"
