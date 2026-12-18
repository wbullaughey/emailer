#!/bin/zsh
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
# come, as in test.sh: each one starting with a hyphen is an option for
# bin/emailer, and the one that does not names the sheet -- all, the whole
# test Scheduler, static, the Static test one, or production, the real
# congregation. It is all by default, so nothing reaches the congregation
# unless this script is told to.
#
# This sends for real. Add --dry-run to see who would be told instead, which
# is also the safe way to try the production sheet.
cd "$(dirname "$0")" || exit 1

SHEET=all
MODE=--tell
OPTIONS=""
for argument in "$@"; do
   case "$argument" in
      --tell)      ;;                   # implied: never pass it twice
      --tell-redo) MODE=--tell-redo ;;  # send the saved message, type none
      -*) OPTIONS="$OPTIONS $argument" ;;
      *)  SHEET=$argument ;;
   esac
done

# production names the real Scheduler; anything else is a set of test
# schedules, which emailer-env.sh matches on its first letter.
case "$SHEET" in
   p*)
      source ./emailer-env.sh all || exit 1
      URL=$PRODUCTION_SHEET
      WHICH="the production Scheduler"
      ;;
   *)
      source ./emailer-env.sh "$SHEET" || exit 1
      URL=$TEST_SHEET
      WHICH="the test Scheduler"
      ;;
esac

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
bin/emailer "$URL" $MODE ${=OPTIONS}
