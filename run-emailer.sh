#!/usr/bin/env bash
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

# --test belongs to test.sh. This script drives the real congregation's
# schedules, so a run from here is never a test, whoever asks: the marker
# would reach the people on them. EMAILER_OPTIONS is read here too, because
# the program takes its options from there when the command line gives none,
# and a refusal that only read the command line would be no refusal at all.
for argument in "$@" $EMAILER_OPTIONS; do
   if [ "$argument" = "--test" ]; then
      echo "run-emailer.sh: --test is for test.sh; this sends to the real" \
           "schedules" >&2
      exit 1
   fi
done

# --log keeps a copy of every message sent. Whatever starts this script, it
# drives the real congregation's schedules, so that record belongs with the
# daemon's own files and not in whichever directory somebody happened to be
# in: a bare --log here is passed on as --log=~/.emailer. Said by name
# rather than by setting EMAILER_DAEMON, which would move the sent log there
# too -- and a run by hand writing the daemon's sent log could tell it a
# reminder had gone out when it had not. --log=DIR given outright is left
# alone, for a run that wants its own copy somewhere else.
ARGUMENTS=()
for argument in "$@"; do
   if [ "$argument" = "--log" ]; then
      ARGUMENTS+=("--log=$HOME/.emailer")
   else
      ARGUMENTS+=("$argument")
   fi
done

# The same for a bare --log left in EMAILER_OPTIONS, which the program reads
# when the command line gives it nothing: the record belongs in the same
# place whichever of the two asked for it.
if [ -n "$EMAILER_OPTIONS" ]; then
   SETTING=()
   for argument in $EMAILER_OPTIONS; do
      if [ "$argument" = "--log" ]; then
         SETTING+=("--log=$HOME/.emailer")
      else
         SETTING+=("$argument")
      fi
   done
   export EMAILER_OPTIONS="${SETTING[*]}"
fi

bin/emailer "$PRODUCTION_SHEET" "${ARGUMENTS[@]}"
