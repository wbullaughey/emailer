#!/usr/bin/env bash
# Sends a one-off message with --tell, typed at the terminal. The program
# first asks whether every schedule is to hear it and, answered no, asks about
# each one in turn; then it reads the subject line and the body, up to a blank
# line. Nothing is piped in, so the questions and the message are answered
# here, at the keyboard.
#
# What is typed is saved in tell-message.txt, which --tell-redo sends again:
# pass --tell-redo to this script to send that saved message instead of typing
# a new one, and it is used in place of --tell rather than alongside it, the
# program taking only one of the two. When --tell-redo is not given and a saved
# message is already on hand, the script shows it and asks whether to send it
# again before reading a new one, defaulting to typing a new one.
#
# Secrets and the sheet URLs come from emailer-env.sh; every other setting
# comes from the Options tab of the chosen Scheduler and of the schedules it
# lists.
#
# The arguments are sorted by their first character, in whatever order they
# come, as in test.sh: each one starting with a hyphen is an option, and the
# one that does not names a set of test schedules -- all, the whole test
# Scheduler, static, the Static test one, or cards, the Scheduler of the
# scheduler cards -- read only when --test is given. Each is spelled out in
# full.
#
# This sends to the real congregation. That is what the script is for, so it
# is what a plain run does, against the production Scheduler and with no
# question asked first. Pass --test to send to a set of test schedules instead,
# the word after it saying which (default all). Add --dry-run, with or without
# --test, to see who would be told and send nothing.
cd "$(dirname "$0")" || exit 1

SHEET=all
MODE=--tell
TEST=false
OPTIONS=""
for argument in "$@"; do
   case "$argument" in
      --tell)      ;;                   # implied: never pass it twice
      --tell-redo) MODE=--tell-redo ;;  # send the saved message, type none
      --test)      TEST=true ;;         # a set of test schedules, not the real one
      -*) OPTIONS="$OPTIONS $argument" ;;
      *)  SHEET=$argument ;;            # which test set; read only with --test
   esac
done

# Typing a new message, or being offered the saved one, needs a keyboard; a
# --tell-redo sends what is already on file and needs none. So a run with no
# terminal is stopped only when it would otherwise have to read a message from
# one and send whatever the empty input became.
if [ "$MODE" = --tell ] && [ ! -t 0 ]; then
   echo "tell.sh: this types the message at the keyboard, and there is no" \
        "terminal to type at" >&2
   exit 1
fi

# The real congregation is reached by a plain run, against the production
# Scheduler and with nothing asked first: telling them by hand is what this
# script is for. --test picks a set of test schedules instead, which
# emailer-env.sh checks against the names it knows -- all, static or cards --
# refusing a misspelt one rather than guessing at it.
REAL=
if [ "$TEST" = true ]; then
   source ./emailer-env.sh "$SHEET" || exit 1
   URL=$TEST_SHEET
   WHICH="the test Scheduler"
else
   source ./emailer-env.sh all || exit 1
   URL=$PRODUCTION_SHEET
   WHICH="the production Scheduler"
   # The program refuses a run that is not the daemon against a sheet whose
   # Options tab says PRODUCTION; this is that run, told to by hand, so it says
   # so and is let through.
   REAL=--production
fi

# Unless --tell-redo already chose the saved message, offer it when one is on
# hand: show it and ask, so a new message need not be retyped. Default is no,
# which types a fresh one, leaving the old behaviour unchanged.
if [ "$MODE" = --tell ] && [ -s tell-message.txt ]; then
   echo "tell.sh: a saved message is in tell-message.txt:" >&2
   echo "----------------------------------------" >&2
   cat tell-message.txt >&2
   echo "----------------------------------------" >&2
   printf "Send this saved message instead of typing a new one? [y/N] " >&2
   read reply
   case "$reply" in
      [Yy]*) MODE=--tell-redo ;;
   esac
fi

echo "tell.sh: $MODE on $WHICH; the message is kept in tell-message.txt" >&2
bin/emailer "$URL" $MODE $REAL $OPTIONS
