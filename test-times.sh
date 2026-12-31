#!/usr/bin/env bash
# Drives bin/emailer through the three time settings on a schedule's Options
# tab -- UNASSIGNED_EARLY_DAYS, DAYS_BEFORE and HOURS_BEFORE -- by running it
# at each moment where one of them begins to matter, and at the moment just
# before. What each setting does is only visible in time, so each case moves
# the program's idea of now with --date-offset and --time-offset and shows
# what that run would send. Nothing is sent: every case is a dry run.
#
# Each case also passes --due-now, without which a dry run shows every
# reminder as it will read on the day it goes out, whatever day the run is
# made on -- a fine way to read a message weeks early, and no way at all to
# see which of the three settings has brought one due.
#
#    ./test-times.sh --event=2026-12-29
#    ./test-times.sh cards --event=2026-12-29 --days-before=5
#
# The schedule set is named the way ./test.sh names it, "cards" by default.
# --event is the date one of its events falls on, and --time the time of day
# that event is at (9:30 by default, which is what the grocery card dates
# carry). The three settings default to what that schedule's Options tab says
# today; give them when the tab is changed, since the program reads them from
# the sheet and this script only has to work out which moments to try.
#
# Each case prints the moment it is pretending, what to look for, and the
# lines of the run that say what went out. Reading down the output, a setting
# is doing its job when the line appears in the case at its boundary and not
# in the case before it.
cd "$(dirname "$0")" || exit 1

SET=cards
EVENT=""
EVENT_TIME=9:30
DAYS_BEFORE=3
HOURS_BEFORE=4
EARLY_DAYS=10

for argument in "$@"; do
   case "$argument" in
      --event=*)        EVENT=${argument#*=} ;;
      --time=*)         EVENT_TIME=${argument#*=} ;;
      --days-before=*)  DAYS_BEFORE=${argument#*=} ;;
      --hours-before=*) HOURS_BEFORE=${argument#*=} ;;
      --early-days=*)   EARLY_DAYS=${argument#*=} ;;
      -*) echo "test-times.sh: unknown option $argument" >&2; exit 1 ;;
      *)  SET=$argument ;;
   esac
done

if [ -z "$EVENT" ]; then
   echo "test-times.sh: --event=YYYY-MM-DD, the date of one of the schedule's events" >&2
   exit 1
fi

# Midnight to midnight in seconds, so that a day either side of a clock change
# still counts as one day: the halving rounds the 23 or 25 hour day to 1.
epoch_of() { date -j -f "%Y-%m-%d %H:%M:%S" "$1 00:00:00" +%s 2>/dev/null; }
TODAY=$(epoch_of "$(date +%Y-%m-%d)")
AT_EVENT=$(epoch_of "$EVENT")
if [ -z "$AT_EVENT" ]; then
   echo "test-times.sh: $EVENT is not a date, write it as YYYY-MM-DD" >&2
   exit 1
fi
DAYS_AWAY=$(( (AT_EVENT - TODAY + 43200) / 86400 ))

# Seconds into the day, for the event's own time and for now: --time-offset is
# counted from the clock, so landing on a given hour means asking for the
# difference between that hour and this one.
SECONDS_AT() {
   local hour=${1%%:*} minute=${1##*:}
   echo $(( 10#$hour * 3600 + 10#$minute * 60 ))
}
EVENT_SECONDS=$(SECONDS_AT "$EVENT_TIME")
NOW_SECONDS=$(( 10#$(date +%H) * 3600 + 10#$(date +%M) * 60 + 10#$(date +%S) ))

# A count of seconds as the program wants it written: H:MM:SS, with a minus in
# front to go back.
offset_image() {
   local total=$1 sign=""
   if (( total < 0 )); then sign="-"; total=$(( - total )); fi
   printf "%s%d:%02d:%02d" "$sign" $(( total / 3600 )) \
      $(( (total % 3600) / 60 )) $(( total % 60 ))
}

CASES=0
FAILED=0

# One case: a name, how many days from the event, the time of day to pretend,
# and what the case is looking for.
run_case() {
   local name=$1 days_before_event=$2 at=$3 looking_for=$4
   local date_offset=$(( DAYS_AWAY - days_before_event ))
   local time_offset=$(offset_image $(( at - NOW_SECONDS )) )
   local when output said
   when=$(date -j -f "%s" \
      $(( TODAY + date_offset * 86400 + at )) "+%Y-%m-%d %H:%M" 2>/dev/null)

   CASES=$(( CASES + 1 ))
   printf '%s\n' ""
   printf '%s\n' "=============================================================="
   printf '%s\n' "$CASES. $name"
   printf '%s\n' "   pretending it is $when"
   printf '%s\n' "   looking for: $looking_for"
   printf '%s\n' "   ./test.sh $SET --dry-run --due-now --date-offset=$date_offset --time-offset=$time_offset"
   printf '%s\n' "--------------------------------------------------------------"

   output=$(./test.sh "$SET" --dry-run --due-now "--date-offset=$date_offset" \
      "--time-offset=$time_offset" 2>&1)
   if [ $? -ne 0 ]; then
      FAILED=$(( FAILED + 1 ))
      printf '%s\n' "$output" | sed 's/^/   /'
      printf '%s\n' "   ** the run itself failed **"
      return
   fi

   # What went out, or would have. The whole of a run says a good deal that
   # is the same every time -- which sheet, which folder, the startup note --
   # so a case shows the lines that answer what it asked. The subject comes
   # with them because it is the only thing that says which date or job a
   # message is about: a Static schedule watches several jobs at once, each
   # on its own day of the week, and without the subject their messages are
   # one indistinguishable heap.
   said=$(printf '%s\n' "$output" | grep -E "would send|would text|would ask|already asked|nobody is scheduled|is covering|covered |would clear|would show|could not|Subject:|checked [0-9]+ (people|person)")
   if [ -z "$said" ]; then
      printf '%s\n' "   (nothing at all)"
   else
      printf '%s\n' "$said" | sed 's/^/   /'
   fi
}

printf '%s\n' "the three time settings of the $SET schedule, as time goes by"
printf '%s\n' "   event:                 $EVENT at $EVENT_TIME, $DAYS_AWAY days from today"
printf '%s\n' "   UNASSIGNED_EARLY_DAYS: $EARLY_DAYS"
printf '%s\n' "   DAYS_BEFORE:           $DAYS_BEFORE"
printf '%s\n' "   HOURS_BEFORE:          $HOURS_BEFORE"
printf '%s\n' ""
printf '%s\n' "The three values must be what the schedule's Options tab says: the"
printf '%s\n' "program reads them from the sheet, and they are given here only to"
printf '%s\n' "work out which moments are worth trying. Nothing is sent."
printf '%s\n' ""
printf '%s\n' "A case can only show what the tab allows. DAYS_BEFORE and"
printf '%s\n' "HOURS_BEFORE are reminders to whoever is down for the date, so"
printf '%s\n' "they need somebody down for it; UNASSIGNED_EARLY_DAYS is the"
printf '%s\n' "warning that nobody is, so it needs a date nobody is down for --"
printf '%s\n' "and no date can be both at once. Point --event at a date that is"
printf '%s\n' "covered to try the two reminders, and at an empty one to try the"
printf '%s\n' "early warning and the substitutes' ask."

# UNASSIGNED_EARLY_DAYS: the early warning to everyone on the tab that nobody
# has signed up for the date, and with it the start of the substitutes' ask.
if (( EARLY_DAYS > 0 )); then
   run_case "the day before the early warning is due" \
      $(( EARLY_DAYS + 1 )) $EVENT_SECONDS \
      "nothing about the empty date: UNASSIGNED_EARLY_DAYS has not come"
   run_case "UNASSIGNED_EARLY_DAYS ahead" \
      $EARLY_DAYS $EVENT_SECONDS \
      "the early warning, and the substitutes asked to cover the date"
else
   printf '%s\n' ""
   printf '%s\n' "UNASSIGNED_EARLY_DAYS is 0: no early warning to try, and the"
   printf '%s\n' "substitutes are never asked, that being when the ask opens."
fi

# DAYS_BEFORE: the reminder to whoever is down for the date, and the notice to
# the supervisor when nobody is.
if (( DAYS_BEFORE > 0 )); then
   run_case "the day before the reminder is due" \
      $(( DAYS_BEFORE + 1 )) $EVENT_SECONDS \
      "no reminder for the date yet: DAYS_BEFORE has not come"
   run_case "DAYS_BEFORE ahead" \
      $DAYS_BEFORE $EVENT_SECONDS \
      "the reminder to whoever is down for the date, or the notice that nobody is"
else
   printf '%s\n' ""
   printf '%s\n' "DAYS_BEFORE is 0: no reminder days ahead, so only the hours one"
   printf '%s\n' "goes out, and the unassigned notice has no day of its own."
fi

# HOURS_BEFORE: the second reminder, counted back from the event itself, which
# needs the time the date cell carries.
if (( HOURS_BEFORE > 0 )); then
   run_case "ten minutes before the hours reminder is due" \
      0 $(( EVENT_SECONDS - HOURS_BEFORE * 3600 - 600 )) \
      "no second reminder yet: HOURS_BEFORE hours have not come"
   run_case "HOURS_BEFORE hours before the event" \
      0 $(( EVENT_SECONDS - HOURS_BEFORE * 3600 )) \
      "the second reminder, recorded apart from the DAYS_BEFORE one"
else
   printf '%s\n' ""
   printf '%s\n' "HOURS_BEFORE is 0: no reminder on the day, whatever time the"
   printf '%s\n' "date cell carries."
fi

# And past the event, which all three stop at.
run_case "half an hour after the event" \
   0 $(( EVENT_SECONDS + 1800 )) \
   "nothing for this date any more, and a substitute's cover cleared"

printf '%s\n' ""
printf '%s\n' "=============================================================="
printf '%s\n' "$CASES cases, none of which sent anything; $FAILED failed to run."
