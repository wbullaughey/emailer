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
# test Scheduler, static, the Static test one, cards, the Scheduler of the
# scheduler cards, or production, the real congregation. Each is spelled out
# in full.
#
# Which sheet it is, though, is asked here rather than taken from that word:
# every run asks whether the production Scheduler is wanted, and answered no
# asks which set of test schedules to use instead. The word on the command
# line only sets what a bare Enter takes, so production there is a run that
# still has to say yes, and nothing reaches the congregation unless this
# script is told to twice.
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

# Which Scheduler is answered at the keyboard, as the message itself is, so a
# run with nothing to read from is stopped here rather than choosing one on
# its own. The choice this script makes is which people hear what is typed:
# left to a default it would be made by whatever the command line happened to
# say, which is the habit the asking is here to replace.
if [ ! -t 0 ]; then
   echo "tell.sh: this asks at the keyboard which Scheduler to use, and there" \
        "is no terminal to ask at" >&2
   exit 1
fi

# The question is asked however the command line read, and its default is no:
# the congregation is reached only by a yes that was typed out. Answered no,
# the name of a test set is read in its place, the word on the command line
# standing as that answer's default.
printf "Use the production Scheduler, the real congregation? [y/N] " >&2
if ! read reply; then
   echo "tell.sh: nothing to read, so no Scheduler was chosen" >&2
   exit 1
fi
case "$reply" in
   [Yy]*)
      SHEET=production
      ;;
   *)
      # No, so what a bare Enter takes must not be production, however the
      # command line read: an Enter after a no that still reached the
      # congregation would be the guard answering for itself. The word on the
      # command line stands as the default only while it names a test set.
      [ "$SHEET" = production ] && SHEET=all
      printf "Which set of test schedules? [%s] " "$SHEET" >&2
      if ! read reply; then
         echo "tell.sh: nothing to read, so no Scheduler was chosen" >&2
         exit 1
      fi
      # Anything typed is taken as it stands, production included: the whole
      # word is the saying-so the guard below wants, so a change of mind need
      # not mean starting the script again.
      [ -n "$reply" ] && SHEET=$reply
      ;;
esac

# production names the real Scheduler; anything else is a set of test
# schedules, which emailer-env.sh checks. Both want the whole word: a
# shortened or misspelt name is refused rather than guessed at, because this
# is the one script that can reach the congregation, and prod or prduction
# taken as production would tell all of them something nobody meant to send.
# emailer-env.sh says which test sets it knows; production is this script's
# own, so it is named here when a word is turned down.
REAL=
case "$SHEET" in
   production)
      source ./emailer-env.sh all || exit 1
      URL=$PRODUCTION_SHEET
      WHICH="the production Scheduler"
      # The program refuses a run that is not the daemon against a sheet
      # whose Options tab says PRODUCTION. Telling the congregation by hand
      # is what this script is for, and the answer above is the saying-so the
      # guard wants, so it is passed on.
      REAL=--production
      ;;
   *)
      if ! source ./emailer-env.sh "$SHEET"; then
         echo "tell.sh: or production, for the real congregation" >&2
         exit 1
      fi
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
bin/emailer "$URL" $MODE $REAL ${=OPTIONS}
