# emailer

Sends reminder emails on a schedule kept in a Google Sheet. It checks the
sheet every 10 minutes and runs until killed.

```
emailer URL NAME_COLUMN EMAIL_COLUMN FIRST_DATE_COLUMN DAYS_BEFORE RETURN_ADDRESS [TEMPLATE_FILE]
```

Example: names in column A, addresses in B, and dates in C onward. Each
reminder goes out 3 days before its date:

```
export GOOGLE_APPLICATION_CREDENTIALS=~/.emailer/service-account.json
export GMAIL_APP_PASSWORD='abcd efgh ijkl mnop'
./emailer "https://docs.google.com/spreadsheets/d/1AbC.../edit#gid=0" A B C 3 you@gmail.com
```

## How the schedule is read

- Columns can be letters (`C`) or numbers (`3`).
- The tab is the one the URL points at (its `gid=`), or the first tab.
  With `--tab` you can watch several tabs in one run; each is read in turn
  on every check, and its name starts each log line. A person listed on two
  tabs gets one email per tab.
- A row counts when its email cell holds an address, so a header row is
  skipped automatically.
- Every cell from FIRST_DATE_COLUMN rightward is either a date or a
  checkbox. A date can be a real date cell, or text like `2026-09-20` or
  `9/20/2026`. It can carry the event's time as well, as `12/13/2026 9:30`,
  which `HOURS_BEFORE` needs and everything else ignores. A ticked checkbox
  means the person is scheduled for the nearest date above it in that
  column, such as a row of dates across the top, and takes that cell's time
  with it. Unticked boxes and empty cells are ignored. Any other cell is
  logged once and ignored.
- Each person (one email address, even if it's on several rows) is told
  about their **next upcoming date**. Past dates are skipped. So is anything
  after the next date. The email goes out once that date is DAYS_BEFORE days
  away or closer; if the program was down that day, it catches up. With
  HOURS_BEFORE set they are told again that many hours before the event
  itself, which needs the date cell to carry a time. After that date passes,
  the person's following date becomes the next one.
- Sent reminders are recorded in the sent log, so restarts don't resend them.
  A line goes in only once the mail has actually gone: all of a check's email
  is held and sent together over one connection, and the log is written for
  what got through. Dying in between loses mail that the next check sends
  again, which is the safe way round -- a line written early would stop the
  next check from sending a message this one never managed to.
  Only the daemon writes it in `~/.emailer`; see "Where the files go". Each line has the date and time it was sent, the person's name,
  a description, and the record the program itself reads. A message sent by
  both email and text has one line, ending `email+text` and the phone number. A
  text alone ends `text` and the number, and an email alone has neither. Delete
  a line to send that reminder again.

Who hears about a date, in order:

| when | who | condition |
|---|---|---|
| DAYS days ahead (`UNASSIGNED_EARLY_DAYS`, `UNASSIGNED_EARLY_EMAIL`) | everyone on the tab | no box ticked for that date |
| DAYS_BEFORE days ahead | the people with a box ticked | one email each |
| HOURS_BEFORE hours before the event | the same people | a second message, nearer the time |
| DAYS_BEFORE days ahead (`UNASSIGNED_EMAIL`) | the alert recipients (`--alert-email`, `--alert-text`), or the first person on the tab if neither is set | still no box ticked |

With `SUBSTITUTE_EMAIL` set, the substitutes are asked from the first of those
windows onwards, for as long as the date stays empty; see "Substitutes".

## Substitutes

A Dynamic schedule can list people who are not on the rota but can be asked
to cover a date nobody signed up for. They go on a tab of their own, named
`Substitutes`, in the same columns as everyone else: name, email, phone,
preference, consent. A heading row is skipped like anywhere else, a row
counting only when its email cell holds an address.

A schedule that watches several tabs can keep a list for each, on a tab named
after it, such as `Camera Substitutes`; the plain `Substitutes` serves any tab
that has no such list. A list holds one date at a time, there being one date
cell on the whole tab, so a list shared by several tabs covers one of their
dates at a time.

Two columns of that tab, named on the Options tab, make it work:

| row | what it is |
|---|---|
| `SUBSTITUTE_COLUMN` | the box a substitute ticks to say they will take the date they were asked about |
| `SUBSTITUTE_DATE` | the column whose first row holds the date in question: the one being asked about, and then the one a substitute has taken |

Both are read on the substitutes' tab, so they are free of the dates
entirely; they must only be clear of the name, email, phone, preference and
consent columns, which that tab is read in as well. The program checks that
when it starts, and refuses the schedule rather than write in the wrong cell.

How a date gets covered:

- The first row of the `SUBSTITUTE_DATE` column holds the date, and is the
  only cell of that column the program reads or writes. It names the date the
  substitutes are for, so that somebody ticking the box can see which date
  they are taking: the tab's next date, today's own if the tab has one, while
  nobody has signed up for it. Once a substitute has taken it the cell goes on
  naming it, the ticked box saying who and the cell saying what for. Anything
  there that is not a date, such as a heading, is left alone, as is a first
  row that holds an email address and so is somebody's own: there is then
  nowhere to say which date, and nothing is asked. It is written only when the
  date changes, the cell being compared as a date and not as text.
- The ask starts `UNASSIGNED_EARLY_DAYS` ahead, when the early warning goes
  out, so the rota has had first refusal, and it stays open right up to the
  event: the last few days are when a substitute is needed most. Each
  substitute is asked once per date, by email or text as they prefer, in the
  `SUBSTITUTE_EMAIL` and `SUBSTITUTE_TEXT` wording. Nobody whose box is
  already ticked is asked again.
- Ticking the box takes the date the cell names, and is itself the
  commitment: on its next check the date counts as filled, the unassigned
  notices stop, and the substitute is sent the ordinary `DAYS_BEFORE` and
  `HOURS_BEFORE` reminders for it, from the same templates everyone else
  gets. A box ticked before the program has had the chance to write the date
  is still an answer to the date being asked about.
- Two substitutes who tick at once are settled by row order: the first row
  takes the date, and the other box is cleared, with a line in the log. A box
  ticked for a date that somebody has since signed up for is cleared too, so
  that a tick meant for one date cannot quietly take a later one.
- Once the event has been and gone -- past the time its date cell carries, or
  past the day itself when the date carries no time -- the date cell and the
  box are cleared, and the substitutes are free to be asked again. Until
  then the cell is the standing record of who is covering what, which is why
  it is not cleared the moment the date is taken.
- A substitute is never told about the tab's other empty dates. Being a
  substitute is answering when asked, not watching the rota.
- A dry run writes nothing: no box or date is set or cleared.
- With `SUBSTITUTE_EMAIL` set and no such tab in the sheet, the schedule says
  so on every check and the daily report carries it, rather than passing over
  an instruction it cannot follow.
- A row of the schedule tab itself whose first column says `Substitutes` ends
  the rota, as `Special Events` does. People left under one are read by
  nobody; move them to the tab.

## Special events

A schedule tab, Dynamic or Static, can have a second table below the people,
for events that each have their own date and time. It starts with a row whose
first column says `Special Events`, and that row has the headings
`Description`, `Date`, `Time` and `Person`, in any columns. The schedule above
it ends at the row before.

- Person is a name from the tab's name column. The email address, phone number,
  preference and consent come from that person's row.
- The person is told `DAYS_BEFORE` days ahead, by email or text as they prefer.
  They hear about every event, not just the next one. The message names the
  event; its wording is built in, the tab's template files are not used.
- With Person empty, the notices for a date or job nobody is scheduled for go
  out, to the same people and as many days ahead, if the Options tab has them.
- Once the date and time have passed, the description, date and time are erased
  from the sheet. The person stays. An event without a time it can read is
  erased the day after. A dry run erases nothing.
- A changed description, date or time makes it a new event, which is announced
  again.
- A name that isn't on the tab, or a date or time it can't read, is logged and
  included in the daily failure report.

## Static schedules

A schedule whose Mode is Static on the Scheduler's Schedules tab has a column
for each job instead of a column for each date. Jobs repeat every week.

- The Options tab gives `FIRST_JOB_COLUMN` in place of `FIRST_DATE_COLUMN`.
  Without `NUMBER_TABS`, the tab called `Schedule` is read.
- Each row with an email address is a person. Rows sharing an address are
  separate people. A ticked checkbox gives that person the column's job.
- A job column is headed by the job's name, and there is a tab of that name
  of name and value pairs, the name in column A and the value in column B:
  `Description`, `Day`, a day of the week such as `Saturday`, and `Time`, when
  the job starts. Row 1 can be column headings. The description also appears
  in the sent log. `Time` is needed only for `HOURS_BEFORE`, and a schedule
  that sets it refuses to start on a job tab without one.
- Everyone ticked for a job gets one message a week for it, `DAYS_BEFORE` days
  ahead of that day: 0 to 6. Somebody ticked after the message time hears at
  the next check, up to the end of the day. With `HOURS_BEFORE` set they get a
  second message that many hours before the job's `Time`, counted and recorded
  apart from the first.
- The sent log has no job date. A message counts as sent for this week's job
  when its line's time is no more than 6 days before the job's day. So if a
  job's day is changed after its messages went out, they are not sent again
  that week.
- Rows with the same name and address count as one person when messages are
  sent, so nobody gets the same message twice.
- When nobody is ticked for a job, the `UNASSIGNED_EMAIL` notice goes to everyone on
  the tab, by email or text (`UNASSIGNED_TEXT`) as each prefers, at the same
  time reminders would. Without an `UNASSIGNED_EMAIL` row no such message is sent.
  `UNASSIGNED_EARLY_DAYS` is ignored, there being no separate lead time to
  set, but `UNASSIGNED_EARLY_EMAIL` and `UNASSIGNED_EARLY_TEXT` are not: when
  they are given, everyone is told in their wording instead, still at
  `DAYS_BEFORE` and at most once a week per job.
- `--tell` covers every schedule it is told to, Static and Dynamic alike: it
  reads each watched tab and reaches everyone with an address on it.

Message files are in the `static` subfolder of `FOLDER`.

## Message text

Without TEMPLATE_FILE the email reads "Reminder: @_date_@" and says "Hello
@_name_@, This is a reminder that you are scheduled for @_date_@
(@_when_@)". To use your own text, write a template file:

```
Subject: Usher duty @_when_@: @_date_@

Hi @_name_@,

You are ushering on @_date_@.
```

Templates are expanded by `Ada_Lib.Template.Compile`, so they may also use
its commands -- `@@IF@@` ... `@@ELSE@@` ... `@@END_IF@@`, `@@TABLE@@`,
`@@EVAL@@`.

### A schedule's own wording

A schedule's own message files go in a folder below its mode, named for the
schedule: `templates/dynamic/GroceryCards/substitute_message.txt`. A file that
folder does not hold is taken from the one beside it, which every schedule of
that mode shares, so a schedule carries only the wording that differs.

The folder's name need only match the schedule's `Name` cell on the Schedules
tab but for its case, its spaces, its hyphens and its underscores:
`dynamic/grocery_cards` serves a schedule named `GroceryCards`. The name of
the file itself is not treated that way -- the Options tab names it letter for
letter -- and a schedule whose `Name` cell is blank has only the shared
wording.

Variables: `@_name_@`, `@_email_@`, `@_date_@` (Sunday, September 20, 2026),
`@_when_@` (today / tomorrow / in 3 days), `@_days_@`, `@_tab_@` (the tab
name, so one template can serve several tabs), `@_sheet_@` (the schedule's
name from the Schedules tab).
In a Static schedule there are also `@_job_@` and `@_description_@`. Notices
that nobody is scheduled for a special event can also use `@_description_@`
and `@_time_@`.

A variable a template names but nothing defines is an error, reported against
that message and included in the daily failure report. It does not reach the
recipient as literal text, which is what the curly-brace placeholders this
replaced used to do.

### Who to contact

Templates hold no phone numbers and no email addresses. Who to contact comes
from the schedule spreadsheet's Options tab, from the `SUPERVISOR` row of a
Static schedule or the `SUPERVISOR-N` row of the tab being sent for, as three
variables:

| Variable | What it holds |
|---|---|
| `@_supervisor.name_@` | the person responsible for this tab |
| `@_supervisor.email_@` | their email address |
| `@_supervisor.phone_@` | their phone number |
| `@_manager_name_@` | whoever runs the schedule as a whole, from its `MANAGER_NAME` row |

So a template says

```
Can't make it? Text @_supervisor.name_@ at @_supervisor.phone_@.
```

and the same wording serves every tab, each message naming that tab's own
supervisor. `MANAGER_NAME` is the same idea for the schedule rather than one
of its tabs, for a message that is the schedule's own: the ask that goes to
the substitutes, say, which is better signed by whoever runs the schedule
than by the supervisor of the tab a date happens to be empty on. Nothing in the repository holds a number or an address: the
templates are committed, the spreadsheets are not.

A supervisor row names the person in column B, their email address in column
C, their phone number in column D and, in column E, how the program should
write to them: `Email`, `Text` or `Both`, in whatever case the sheet prefers.
A Static schedule has one such row and a Dynamic schedule one per tab, and the
columns mean the same in both, so both are read by the same code:

```
supervisor    | Wayne  | wayne@example.org  | 484-678-7757 | Email
supervisor-1  | Wayne  | wayne@example.org  | 484-678-7757 | Email
supervisor-2  | Leland | leland@example.org | 419-602-7236 | Text
```

Only the address is required. A template that names a variable the row leaves
out expands it to nothing rather than failing, and a tab with no supervisor row
of its own leaves all four empty.

Column E governs the notice that nobody is scheduled, which is the only
message the program sends a supervisor as a supervisor; the reminders they get
about their own dates follow their Notification Preference on the tab, as
anyone else's do. A row asking for `Text` or `Both` needs the number in
column D, which the program insists on at startup rather than finding out when
the notice is due.

An empty column E is taken as email, so the notice still goes out, and is
reported in the daily problem report until the cell is filled in: a row meaning
to say `Text` looks no different from one nobody has got to yet, and the
difference decides whether anyone reads the notice. It is logged once per tab
and, like any other problem with what is in the sheet, has to still be there
on the next cycle before it reaches the inbox, so the first report comes about
twenty minutes after a start. A tab with no supervisor row at all is not
reported -- nothing has been left half-said there. Where `TWILIO_SID` and
`TWILIO_FROM` are not set there is nothing to text with, so `Text` falls back
to the email rather than going nowhere. `None` is not offered: the row exists
to have somebody told, and a schedule that wants nobody told leaves it out.

The text goes to the supervisor's own number, from column D. It used to go to
`ALERT_TEXT` even where the email went to a supervisor, there being no way to
ask for a text to the supervisor before column E, so the two halves of one
notice could reach two different people. A tab with no supervisor row still
tells `ALERT_EMAIL` and `ALERT_TEXT`, which is what those are set for.

Column E is read only on these rows. An Options tab written before the column
existed keeps its own Description column in E rather than in F, so the
program looks at E nowhere else: a description sitting there is ignored, as it
always was.

### Operators

A message is prose, so every word in it is prose. "find someone to cover it,
or sign up" says what it says, and so do "and", "not" and a hyphen standing
by itself.

`Ada_Lib.Template`'s operators are written the way its variables are, between
`@_` and `_@`:

```
@_+_@ @_-_@ @_and_@ @_or_@ @_not_@ @_=_@ @_/=_@ @_<>_@ @_>_@ @_>=_@ @_<_@ @_<=_@
```

So the condition of an `@@IF@@` reads `@@IF@@ @_days_@ @_>_@ 3`, and an
operator on its own puts its answer in the text: `@_+_@ 2 3` expands to `5`.
The commands keep the other spelling, between `@@` and `@@`: `@@IF@@`,
`@@ELSE@@`, `@@ELSIF@@`, `@@END_IF@@`, `@@TABLE@@`, `@@END_TABLE@@`,
`@@EVAL@@`.

It used to be the other way about: a bare `and`, `or` or `-` was read as an
operator wherever it fell, so an ordinary sentence was refused when the
message was expanded. Templates written before that changed still work -- a
bare operator inside an `@@IF@@` condition is still read as one.

## Form answers

Only the last form answer for each name is used. If that answer's email address
is not on the schedule, the emailer emails that address and asks the person to
fill in the form again, with the email address the coordinator has for them.
The schedule is left alone until a matching answer arrives.

## Consent for texts

Texts go only to volunteers whose latest form answer ticks the text consent
box and whose preference is Text or Both. A Text or Both volunteer without
consent is emailed instead. Email-only volunteers are never texted.

After Twilio accepts a text the program follows its delivery status for a few
seconds. A number Twilio rejects, or accepts but cannot deliver (for example a
number not registered for A2P, error 30034), counts as a failure rather than a
silent success. When a text to someone fails for a bad number, that reminder
is emailed instead so they still hear about the date; a momentary Twilio or
network problem is left to retry on the next cycle and does not switch them to
email.

## Options

On an Options tab, column A is the option's name and column B its value. An
option with several values has one in each of columns B, C and D. A name the
program does not know is an error, so that a misspelling is caught rather
than quietly doing nothing; to keep something else on the tab, such as a list
feeding one of the sheet's own dropdowns, put a row whose column A says `end
options` above it and nothing below that row is read.

| Option | Value | Value 2 | Value 3 | Description |
|---|---|---|---|---|
| `TAB_1` | tab name | email template | text template (optional) | notes, ignored |
| `TEMPLATE_FILE` | email template | text template (optional) | | |

| option | |
|---|---|
| `DAYS_BEFORE` (Options tab) | days before the date to send a reminder (a Static schedule: 0 to 6). Zero sends no reminder at this lead time |
| `HOURS_BEFORE` (Options tab) | hours before the event itself to send another reminder, as well as the `DAYS_BEFORE` one; zero sends none. It needs to know when the event starts: in a Dynamic schedule the date cell carries the time (`12/13/2026 9:30`), and in a Static one the job tab's `Time` row does. The two reminders are recorded under separate keys, so neither counts as a repeat of the other and neither silences it. A date written without a time gets the `DAYS_BEFORE` reminder only |
| `FOLDER` (Scheduler Options tab) | where the message files are: `templates`, whose `dynamic` and `static` subfolders hold the templates for each kind of schedule. One tree serves every schedule, test and live alike. A schedule's own wording goes in a folder named for it below its mode; see "A schedule's own wording" |
| `--tab=NAME` | a tab to watch; repeat it for several tabs. Without it, the tab named by the URL is used |
| `--tab=NAME:FILE` | the same, but that tab uses its own template file |
| `UNASSIGNED_EMAIL` (Options tab) | email template for telling the alert recipients (`--alert-email` and `--alert-text`) — or the first person on the tab when neither alert is set — that nobody is scheduled for a tab's next date. Sent at the same lead time as reminders, once per tab per date. Without this option, no such message is sent |
| `UNASSIGNED_TEXT` (Options tab) | shorter template for the same notice sent as a text. Without it, texts use the body of `UNASSIGNED_EMAIL`, which must also be given |
| `--status-tab=NAME` | tab holding one row per schedule tab: its name in column A, the date and time the program last checked it in column B, updated on every check, and in column C a note with the build that is running (rewritten after each rebuild) |
| `UNASSIGNED_EARLY_DAYS` (Options tab) | how many days ahead the early warning goes out (default 10) |
| `AGE_WEEKS` (Options tab) | weeks of passed dates a Dynamic schedule keeps; a column is a week, so it is also the number of passed columns kept. Left out, 2. Once a day, after the reminders are out, the program drops the older columns and adds as many at the far end. Anything but a whole number of one or more is refused |
| `UNASSIGNED_EARLY_EMAIL`, `UNASSIGNED_EARLY_TEXT` (Options tab) | in a Dynamic schedule, the earlier warning to everyone on the tab, `UNASSIGNED_EARLY_DAYS` ahead. In a Static schedule, what everyone on the schedule is told when a job has no box ticked, sent at `DAYS_BEFORE` and at most once a week per job; `UNASSIGNED_EARLY_DAYS` does not apply there. A Static schedule that sets no early templates tells everyone with the `UNASSIGNED` ones instead, as it did before, so these rows are optional |
| `SUPERVISOR-1`, `SUPERVISOR-2`, … (Options tab) | **Dynamic schedules only.** One row per watched tab, numbered to match the `TAB-N` rows: who is told that nobody is scheduled for that tab's next date, with their name in column B, their email address in column C, their phone number in column D and `Email`, `Text` or `Both` in column E. The name is what the sent log records. An empty column E means email and is reported in the daily problem report until it is filled in; `Text` and `Both` need the number in column D. A tab with no row of its own tells `ALERT_EMAIL` and `ALERT_TEXT` instead. The number must not exceed the tabs actually watched. On a Static schedule these rows are refused |
| `SUPERVISOR` (Options tab) | **Static schedules only.** A Static schedule reads one tab, so it has one supervisor: the person told that nobody has ticked a job. The same four columns as `SUPERVISOR-N`. Without it `ALERT_EMAIL` and `ALERT_TEXT` are told. Everyone on the schedule is told as well, so anyone can take the job. On a Dynamic schedule this row is refused |
| `UNASSIGNED_EARLY_TEXT` (Options tab) | shorter template for the early warning sent as a text. Without it, texts use the body of `UNASSIGNED_EARLY_EMAIL`, which must also be given |
| `UNASSIGNED_EARLY_EMAIL` (Options tab) | email template for an earlier warning about the same empty date, `UNASSIGNED_EARLY_DAYS` ahead, sent to **everyone** on the tab so anyone can take it. It only goes out while the date is further off than DAYS_BEFORE, so it never lands on the same day as the `UNASSIGNED_EMAIL` notice |
| `SUBSTITUTE_EMAIL`, `SUBSTITUTE_TEXT` (Options tab) | Dynamic only: the wording the substitutes are asked with, from `UNASSIGNED_EARLY_DAYS` ahead until the event itself, while nobody has signed up for it. Needs `SUBSTITUTE_COLUMN` and `SUBSTITUTE_DATE`; see "Substitutes" |
| `SUBSTITUTE_COLUMN`, `SUBSTITUTE_DATE` (Options tab) | columns of the Substitutes tab: the box a substitute ticks, and the one whose first row holds the date in question |
| `--phone-column=COL` | column of phone numbers (default C) |
| `--prefer-column=COL` | column saying Email, Text, Both or None (default D). An empty or unrecognised cell means email |
| `--twilio-sid=AC…` | Twilio account SID; the auth token comes from `TWILIO_AUTH_TOKEN` |
| `--twilio-from=MG…` | Twilio messaging service SID, or a `+1…` Twilio number. Texting is off unless both of these are given, and anyone asking for Text then gets email instead |
| `--alert-email=ADDRESS` | email this address about failures — sends that fail, tabs that cannot be read, status-tab writes that fail. A problem is held for one cycle first, so anything that clears itself ten minutes later is never mentioned. At most one message a day, listing everything since the last one. The day is recorded in the sent log, so a restart cannot repeat it |
| `--alert-text=PHONE` | also text a short failure summary to this number, once a day, on the same problems as `--alert-email`. Needs `--twilio-sid` and `--twilio-from`. Email and text are independent: give either, both or neither. When neither `--alert-email` nor `--alert-text` is given, the failure report is emailed to the first person on each tab instead |
| `--heartbeat=DAYS` | every DAYS days, email the alert address to say the program is still running, with what it is watching. Needs `--alert-email`. Silence then means something is wrong, not merely that nothing failed |
| `--notify-start` | email the alert address every time the program starts, including after a reboot or power cut |
| `--responses=URL` | the form's responses sheet. Each cycle the latest answer per email address sets that volunteer's Notification Preference and Consent in the schedule. Needs Email, Notification Preference and Consent headings in it |
| `--consent-column=COL` | column holding Yes once a volunteer has ticked the text consent box (default E). Row 2 must say Consent, or the sync is skipped |
| `--dry-run` | for each person, show the email for their next date as it will read on the day it's sent (subject and body), even if that day is weeks away; send and record nothing |
| `--once` | check once and exit (non-zero on any failure) |
| `--log` | keep a copy of every message sent: the emails in `message.html` and the texts in `text.log`, in the directory the program is run from, or in `~/.emailer` when launchd started it, as the other files it writes are. An email entry has the time, the address, the subject and the body; a text entry has the time, the number and the body. The entry opens with the time at the start of the line and the rest is indented two spaces, so no line of a message can be read as the start of another entry. `--log=DIR` writes the two in `DIR` instead, which is how `run-emailer.sh` keeps the real schedules' record in `~/.emailer` whoever started it: it passes a bare `--log` on as `--log=$HOME/.emailer`, by name rather than by claiming to be the daemon, which would move the sent log there too. Both files are added to, run after run, and nothing deletes them in `~/.emailer`; `test.sh` clears only the copies in the directory it runs from. A message is written once it has gone, so one the server refused is not in the file and a dry run writes nothing. This is the wording that was sent, which neither of the other two logs holds: the console log says what the program did, and the sent log records only that a reminder went |
| `--due-now` | with `--dry-run`, show only what is due at the moment the run is for, instead of each person's next reminder as it will read on the day it is sent. A plain dry run answers "what will this say?" and never "when will it go?": it forces the send day to the day the message would go out, and treats the hours reminder as due whatever the hour, so on its own it cannot try `DAYS_BEFORE`, `HOURS_BEFORE` or `UNASSIGNED_EARLY_DAYS` at all. With this and `--date-offset`, it can |
| `--date-offset=N` | run as though it were N days from now, to try a schedule out against dates that have not come: N may be negative, to go back. Everything the program does with a date or a time follows it -- which reminders are due, whether an event has been and gone, what a substitute is covering -- and so do the log's own stamps and the sent log's, so a log the program reads back is read as it was written. It does not pretend anywhere else: the startup note's "Started" is when the process really started. An ordinary run leaves it at zero |
| `--time-offset=H:MM` | as `--date-offset`, within the day: `H`, `H:MM` or `H:MM:SS`, with a leading minus to go back. The first part is hours however it is written, so `--time-offset=4` is four hours on. The two may be given together, as in `--date-offset=1 --time-offset=-4` for this time tomorrow less four hours |
| `--roll-only` | roll each Dynamic schedule's dates on and send nothing at all, then exit: no reminders, no notices, no heartbeat, and the form responses are not read. Drops every date column more than `AGE_WEEKS` weeks past and adds as many at the far end, which is what a run that sends also does once a day; it is how to roll a schedule by hand. A Static schedule is left alone, its dates not being rolled. It goes ahead whether or not the dates were already rolled today, since it was asked for; rolling twice in a day drops nothing the first did not. With `--dry-run` it says what it would roll and changes nothing. It cannot be used with `--tell` or `--tell-redo`, which exist to send |
| `--roll-what` | say what rolling would do and change nothing: a line for each column, naming the date it would remove and the one it would add and the columns they sit in, then one line listing all of each. The same as `--roll-only --dry-run`, under a name that cannot be mistyped into a real roll |
| `--production` | this run means the real congregation. Only wanted by a run that is not the daemon, against a Scheduler sheet whose Options tab says `PRODUCTION`; without it such a run is refused. The daemon needs nothing, saying what it is by `EMAILER_DAEMON` in its plist |
| `--tell` | ask on standard input whether the message should go to all schedules; answered no, ask about each schedule in turn, so only those answered yes are told. Then read a one-off message from standard input — the first line is the subject, the rest the body, ending at a blank line or end of input — and send it once to each person on the chosen schedules' tabs by email, text or both as their Notification Preference asks, and exit. A question takes yes, y, true or t for yes and no, n, false or f for no; a blank line or the end of input takes the default shown in brackets, which is yes for all the schedules and no for each one asked about singly. An empty message is refused rather than sent, and the message is shown before anything goes out. It is saved in `tell-message.txt`, in the directory the program is run from, for `--tell-redo`; that file is not in the repository, being whatever was last sent. Honours consent and `--dry-run` the same way reminders do. With `--tell` only the spreadsheet URL and a return address are required; the columns take their defaults (name A, email B, phone C, preference D, consent E) and the date column and days-before are ignored |
| `--tell=NAME` | as `--tell`, but tell only the schedule whose `Name` on the Schedules tab is `NAME`, and ask nothing at all -- a run told which schedule to tell has already said which. The name is matched whatever its case, and must be the whole of it: `--tell=Grocery` is refused where the schedule is `Grocery Cards`. A name holding a blank needs quoting, as `"--tell=Grocery Cards"`, which also means `EMAILER_OPTIONS` cannot carry one, its words being separated by blanks. A name no schedule carries is refused, and the refusal lists the names that are there. More than one schedule is told only when two rows of the Schedules tab share a `Name`. Everything else -- reading the message, consent, `--dry-run`, saving to `tell-message.txt` -- is as `--tell` |
| `--tell-redo` | as `--tell`, but take the message from `tell-message.txt` rather than reading one. The schedules are still asked about. It is an error to give both `--tell` and `--tell-redo`, in either's named form, or to give `--tell-redo` when that file is missing or empty |
| `--tell-redo=NAME` | as `--tell=NAME`, but take the message from `tell-message.txt` rather than reading one. The name is read and matched exactly as `--tell=NAME`'s is, which schedule is told having nothing to do with where the message came from |
| `EMAILER_OPTIONS` (environment) | options for a run that is given none on the command line, separated by blanks, such as `--log --once`. launchd starts the daemon with no arguments at all, and `restart-emailer.sh` passes none either -- it asks launchd to restart the job, which launchd starts from the plist -- so this is the only way to tell a daemon anything without editing the plist. Any option typed on the command line puts the whole setting aside rather than adding to it, so what was typed is what happens. The Scheduler URL does not count as an option, naming the sheet being no part of how the run behaves, and a word in the setting that is not an option is refused. A run that takes them says so in its log. `run-emailer.sh` reads the setting too: it refuses `--test` there as on the command line, and rewrites a bare `--log` to `--log=$HOME/.emailer` |
| `--from=ADDRESS` | the return address for `--tell`, instead of giving it as the positional argument after the URL |
| `--interval=MIN` | minutes between checks (default 10) |
| `--fast=SECONDS` | seconds between checks, instead of `--interval`; handy for testing. Giving both `--fast` and `--interval` is an error |
| `LOG` (Scheduler Options tab) | where sent reminders are recorded, `~/.emailer/sent.log` when no row says. The daemon writes the file named; every other run writes a file of that name in the directory it was started from. See "Where the files go" |
| `SYSTEM_EMAIL` (Scheduler Options tab) | one address for notes about the program rather than about any one schedule: that it started, naming the host and the schedules watched; the still-running note every `HEARTBEAT` days; the daily failure report; and the notice that it stopped after an error. Each is sent once for the program, not once per schedule. Since `HEARTBEAT` is a per-schedule row, the still-running note repeats on the shortest period any schedule asks for. With this set, `ALERT_EMAIL` is used only for the failure text fallback; each schedule still tells its own `ALERT_EMAIL` that the program started, if `NOTIFY_START` says so |
| `MANAGER_NAME` (Options tab) | who runs this schedule, as the templates' `@_manager_name_@`; see "Who to contact" |
| `@_signup_url_@` (no row) | where a message sends someone to sign up: the schedule's own sheet, as the Schedules tab of the Scheduler gives it. There is no row for it. A template puts it behind a phrase, `<a href="@_signup_url_@">Schedule</a>`, and the message to someone whose form answer uses an address that is not on the schedule names it too. It was a `SIGNUP_URL` row on each schedule's Options tab, which repeated what the Scheduler already said and was empty on every schedule but one, so those templates sent `<a href="">` |
| `PRODUCTION` (Scheduler Options tab) | `yes` marks the sheet as the real congregation's, and a run that is not the daemon is then refused rather than mailing them: a run by hand writes its sent log beside itself rather than in `~/.emailer`, so the daemon would never learn what it sent and would send the same reminders again. `--dry-run` is let through, having nothing to send, and so is `--roll-only`. `--production` says a hand run means it, which `tell.sh` passes when asked for `production`. The value must be `yes` or `no`: anything else stops the run rather than being read as `no`, since a mistyped value that quietly left the guard down would be worse. Absent, it is `no`. **An emailer built before this option existed refuses any sheet carrying the row, as an unknown option, so add the row only once every machine that runs it has this release** |
| `SHEET_NAME` (Scheduler Options tab) | what the templates call a schedule whose Name cell on the Schedules tab is blank: its `@_sheet_@` (default `Scheduler`). A schedule with a name uses that instead, so this is only a fallback |

## One-time setup

**Google Sheets access (service account)**

1. At https://console.cloud.google.com create a project (or pick one).
2. APIs & Services → Library → enable **Google Sheets API**.
3. IAM & Admin → Service Accounts → create one. Under Keys, add a JSON
   key and save it, for example as `~/.emailer/service-account.json`
   (`chmod 600` it).
4. Share the spreadsheet with the service account's email
   (`...@...iam.gserviceaccount.com`). Viewer is enough for emailer;
   Editor if the program also writes to it (status tab, sign-up form
   answers).

**Gmail sending (app password)**

1. Turn on 2-Step Verification for the Gmail account.
2. https://myaccount.google.com/apppasswords → create an app password.
3. Put it in `GMAIL_APP_PASSWORD`. Spaces are ignored.

The password and access tokens go to curl on standard input, so they
never appear in `ps`.

## Running at boot

The program runs as a launch daemon, so it starts at boot with nobody logged
in and restarts if it stops. `install-daemon.sh` fills the `@EMAILER_*@`
placeholders in `local.emailer.daemon.plist.in` with this repo's own location
and your home, so it works unchanged wherever the repo is checked out. It runs
as `root`, which the template says outright. Install it once (it asks for your
password):

```
./install-daemon.sh
```

The template sets `EMAILER_OPTIONS` to `--log`, so the daemon keeps a copy of
every message it sends in `~/.emailer/message.html` and `~/.emailer/text.log`.
launchd passes `run-emailer.sh` no arguments at all, so that variable is the
only way to give the daemon an option; anything else wanted there goes in the
same string, separated by blanks. Nothing trims either file, so both grow for
as long as the daemon runs. Changing it means editing the template and running
`install-daemon.sh` again, since `restart-emailer.sh` restarts the job from the
definition launchd already holds and does not re-read the plist.

After changing the program, a template or `run-emailer.sh`:

```
./restart-emailer.sh        # restarts the daemon and shows the log
```

or `sudo launchctl kickstart -k system/local.emailer`. Never start
`bin/emailer` by hand while the daemon is loaded, or two copies will send
everything twice.

```
./stop-daemon.sh            # stops it, and says so if it was not running
```

Stopping boots the daemon out, which unloads it, so `KeepAlive` does not start
it again: it stays stopped until `./restart-emailer.sh` or the next boot after
`install-daemon.sh`. When there is nothing to stop the script says which of
the ways it was not running -- installed but unloaded, or not installed -- and
points out a login agent or a copy started by hand, neither of which is the
daemon though both still send.

Stopping is not removing. launchd reads every plist in `/Library/LaunchDaemons`
at boot, so a daemon that was only stopped comes back at the next one. To take
the definition away:

```
./uninstall-daemon.sh       # unloads it and deletes the plist
```

It leaves `~/.emailer` alone -- the secrets, the sent log and the `--log`
copies all stay -- so a daemon installed again later knows what has already
been sent and does not tell anybody twice. When there is nothing to remove it
says so, and points out a login agent or a copy started by hand, neither of
which it stops.

launchd writes the program's output and errors to `~/.emailer/emailer.out`,
failures included, and appends to it for as long as the daemon lives. At the
moment it starts the daemon, the script moves that file to
`~/.emailer/old_output.log`, replacing whatever was there, so

| File | Holds |
| --- | --- |
| `emailer.out` | the run that is going now |
| `old_output.log` | the run it replaced, and no further back |

and the log of a daemon that died can still be read after it has been
restarted. The moving happens as late in the script as it can, so a restart
the script itself refuses, because the daemon is not installed, leaves both
files alone.

Because the login Keychain is locked before anyone logs in, `run-emailer.sh`
reads the Gmail password and Twilio token from `~/.emailer/gmail_app_password`
and `~/.emailer/twilio_auth_token` (mode 600) when the Keychain is
unavailable. On a Mac with FileVault on, a daemon cannot start before login at
all; run `./launch_mailer.sh` instead, which installs a login agent in
`~/Library/LaunchAgents` (from `local.emailer.agent.plist.in`) that starts when
you log in and can read the Keychain. Run the daemon or the agent, not both, or
everything is sent twice.

### On a Linux host

launchd is macOS only. On a systemd host `install-daemon.sh` fills the same
`@EMAILER_*@` placeholders in `local.emailer.service.in` instead and installs
it as `/etc/systemd/system/local.emailer.service`, so the same three commands
do the same work:

```
./install-daemon.sh         # installs the unit, enables it and starts it
./restart-emailer.sh        # restarts it and shows the log
./stop-daemon.sh            # stops it, and says so if it was not running
./uninstall-daemon.sh       # disables it, deletes the unit and reloads
```

`uninstall-daemon.sh` disables as well as stops: `install-daemon.sh` runs
`enable --now`, and it is `enable` that leaves the link systemd starts the
service from at boot, so stopping alone would not keep it off.

The unit says what the plist says: `root`, this checkout as the working
directory, `HOME` and `PATH` set, `EMAILER_DAEMON=1`, `EMAILER_OPTIONS=--log`,
output and errors appended to `~/.emailer/emailer.out`, and a restart after 60
seconds if it stops, which is `KeepAlive` with `ThrottleInterval`. `HOME` is
set outright because systemd does not set it for a service and the program
would otherwise look for `~/.emailer` in `/`. Two differences are worth
knowing:

* `restart-emailer.sh` runs `systemctl daemon-reload` first, so on Linux it
  *does* pick up an edited unit, where on macOS editing the plist needs
  `install-daemon.sh` again.
* `StandardOutput=append:` needs systemd 240 or newer. On anything older drop
  those two lines from the template and read the log with
  `journalctl -u local.emailer`, but then `restart-emailer.sh` has no file to
  move aside and the `old_output.log` table above does not apply.

To ask from here whether it is running over there:

```
./check-remote.sh                      # the Linux host
./check-remote.sh other.example.com    # or any other
```

It reports the service, the process, how long ago the log was written, the
last line of the sent log and which commit is checked out, and sets its exit
status: 0 running, 1 not running or wedged, 2 the host could not be reached.
Being up is not enough to pass -- the daemon writes a line to the log every
hour per schedule, so a log that has not moved in 90 minutes counts as stuck,
a program still in `ps` having stopped doing the one thing it is for. It goes
over ssh with `BatchMode`, so it needs a key on that host and fails at once
rather than waiting at a password prompt no cron job can answer.

There is no login agent to worry about: that is the FileVault answer and has
no systemd counterpart. The sent log, the secrets and the `--log` copies all
live in that machine's own `~/.emailer`, which is why only one machine may run
the daemon at a time -- see "Where the files go".

## Where the files go

`~/.emailer` belongs to the daemon. It is the one run whose sent log has to be
found where it was left: a test run that wrote there could record a reminder
the daemon had not sent, or take the record of one it had, and either way the
daemon would send the wrong thing. So a run that is not the daemon keeps the
file's name and writes it in the directory it was started from, and says so as
it starts:

    not the daemon, so sent reminders are recorded in ./multi-log.txt,
    not /Users/wayne/.emailer/multi-log.txt

The daemon is told apart by `EMAILER_DAEMON`, which both plists set and
nothing else does, so passing the same arguments by hand cannot make a run
claim to be it.

The program writes two files, and both follow that rule:

| What it holds | As the daemon | Run by hand |
| --- | --- | --- |
| the sent log, so a restart resends nothing | `~/.emailer/sent.log`, or what the `LOG` row names | the same file name, in the current directory |
| the `--tell` message, for `--tell-redo` to send again | `~/.emailer/tell-message.txt` | `./tell-message.txt` |

Two more files in `~/.emailer` are nothing to do with the program: launchd
writes `emailer.out` from its output and errors, and `restart-emailer.sh`
moves that to `old_output.log` as it starts a new run. Neither is a file the
program opens, which is why a run from a terminal prints to the terminal
instead.

While sending, each email and each call to Sheets, Gmail or Twilio gets a
directory of its own from `mkdtemp` under `$TMPDIR`, mode 0700, holding the
message and the curl settings — the settings are a file so that no password
ever appears in the process list — and it is deleted as soon as the transfer
is over, whether it worked or not. Nothing of that is kept, so the rule above
does not apply to it.

Secrets are read from `~/.emailer` by every run, the daemon or not: the Gmail
password, the Twilio token and the service account key live there, and nothing
writes them.

## Rolling the dates

A Dynamic tab keeps the same length: once a date is more than `AGE_WEEKS`
weeks past, its column is deleted and a new date is added at the far end. The
dates are a week apart, so `AGE_WEEKS` is also the number of columns of passed
dates kept: at 2 a date rolls away a fortnight after it passed, where the old
month-based rule kept about four.

**The program rolls them itself**, once a day for each tab, at the end of the
run that checked it -- after the reminders have gone out, so a column is never
taken away before the reminders that read it are sent. The once-a-day gate is
a `roll <schedule> <tab>` line in the sent log, so a program that looks at a
schedule every few minutes still moves the dates once. A dry run says what it
would roll and changes nothing. Every date that goes and every date that
comes is named in the log, a line for each column and then one for the roll:

    Grocery Cards: removed 2026-11-15, added 2027-03-14 in column V
    Grocery Cards: removed 2026-11-22, added 2027-03-21 in column V
    Grocery Cards: removed 2026-11-15, 2026-11-22 and added 2027-03-14, 2027-03-21

The dates it removed also go in the status tab, in two columns past the
three a check writes:

| Column | Holds |
| --- | --- |
| D, `1st date dropped` | the first date that roll deleted |
| E, `last date dropped` | the last date it deleted |

A roll that drops nothing leaves them alone, so they always name the last
dates actually dropped rather than emptying on a quiet week. The headings are
written when column A says `Tab` and both cells are empty, so a status tab
that already has them keeps the wording it was given.

A new column is added with the sheet's own "insert column" behaviour, so it
takes its width, date format and checkboxes from the column to its left; the
date in it is written as `=U1+7`, a formula counting from the date before it,
so the row stays in step if the first date is ever changed by hand. The
column that follows the one being deleted is written out as a plain value
first, since it is usually such a formula and would otherwise be left counting
from a cell that is no longer there. `Ada_Lib.Sheet.Delete_Columns` and
`Insert_Columns` do the two edits.

**The Apps Script that used to do this is gone.** Before the program could
roll the dates, each spreadsheet held a copy of `apps-script/roll_dates.gs`,
pasted in by hand, which did the same job from a `Schedule` menu or a
time-driven trigger. The program rolls every Dynamic tab it checks, and
`--roll-only` rolls without sending, which is what rolling a schedule by hand
used to be for, so the file was deleted; `git log -- apps-script/roll_dates.gs`
still finds it.

A spreadsheet that still holds a copy does no harm. The two share the same
rule for what has passed, so whichever goes first leaves the other nothing to
drop, and the script will not roll a tab whose status-tab entry is more than a
week old, which was its guard against rolling past dates the emailer had yet
to mail about. To be rid of it: Extensions > Apps Script, delete the trigger
under Triggers, then the project; the `Schedule` menu goes with it.

A copy that ran may have left a `roll_dates.gs` row in the status tab, naming
the version that was installed. The emailer keeps a row per schedule tab and
leaves every other row alone, so that row stays until it is deleted by hand.

## Trying the three time settings

Three settings decide when a schedule's messages go out: `UNASSIGNED_EARLY_DAYS`,
`DAYS_BEFORE` and `HOURS_BEFORE`. What each does is only visible in time, so
`test-times.sh` runs the program at each moment where one of them begins to
matter, and at the moment just before:

```
./test-times.sh --event=2026-12-29
./test-times.sh cards --event=2026-12-29 --days-before=5
```

`--event` is the date one of the schedule's events falls on and `--time` the
time of day it is at (9:30 by default); the three settings default to what the
cards schedule's Options tab says, and are given only so the script knows which
moments to try -- the program itself reads them from the sheet. Every case is a
dry run with `--due-now`, moved by `--date-offset` and `--time-offset`, so
nothing is sent. A setting is doing its job when a message appears in the case
at its boundary and not in the case before it.

A case can only show what the tab allows. `DAYS_BEFORE` and `HOURS_BEFORE` are
reminders to whoever is down for the date, so they need somebody down for it;
`UNASSIGNED_EARLY_DAYS` is the warning that nobody is, so it needs a date
nobody is down for -- and no date can be both at once. Point `--event` at a
covered date to try the two reminders and at an empty one to try the early
warning, remembering that a schedule only ever looks at its next date, so the
early warning can only be seen while the empty date is that one.

## Testing without the real services

`test/mock_server.py` stands in for Google Sheets, Google sign-in, Twilio and
Gmail, so a full run can be exercised without touching anyone's mailbox:

```
python3 test/mock_server.py &
HOME=$PWD/test/fakehome GOOGLE_APPLICATION_CREDENTIALS=$PWD/test/key.json \
GMAIL_APP_PASSWORD=pw TWILIO_AUTH_TOKEN=tok \
  bin/emailer "https://docs.google.com/spreadsheets/d/1SheetID_x/edit#gid=777" \
  A B E 3 me@ucwc-pa.org --tab="Camera:camera_message.txt:camera_text.txt" \
  --once --log=test/sent.log
```

It works by pointing curl at the local ports through `test/fakehome/.curlrc`,
so the program itself needs no test setting. Mail lands in `test/mail.txt`,
texts and API calls in `test/mock.log`. Certificates and a fake service
account key are created on first run.

## Building

```
git submodule update --init   # once after cloning, fetches ada_lib
./build.sh          # builds ./emailer and ./test_emailer
./test_emailer      # offline tests
```

Requires `curl` and `openssl` on PATH (macOS has both).

`build.sh` writes `src/build_info.ads` and `src/build_info.adb` with the
build time, which `Build_Info.Built_At` returns. They are generated and
gitignored, so build with `./build.sh` rather than `alr build` alone.

## Source

| file | |
|---|---|
| `ada_lib/` | submodule; its `Ada_Lib.Sheet` package does all reading and writing of Google Sheets, and `Ada_Lib.Template.Compile` expands the message templates. `ada_lib_sheet.gpr` compiles just the units it needs |
| `sheet_columns` | columns given as letters or numbers in the Options tabs |
| `gmail_smtp` | sends mail through smtp.gmail.com. All of a check's mail goes out together: `Hold` puts a message by, `Send_Held` gives curl the lot as a transfer each, and curl logs in once and sends the rest over the same connection. Every message asked for on its own costs a login, and Gmail answers a burst of logins by refusing one -- in words that read exactly like a wrong password. `Send` still sends a single message on a connection of its own, for the notice sent as the program dies, which cannot wait for a batch. A message carries `Reply-To` as well as `From`, both the schedule's RETURN_ADDRESS: Gmail overwrites `From` with the account that signed in unless that address is a verified "send as" alias of it, and says so only in a header nobody reads, so without `Reply-To` a reply goes to the login account instead of to whoever sent the reminder |
| `json_lite`, `base64_codec`, `external_tools` | JSON, base64, running curl. A failed transfer is reported with what the far end said, not only with curl's verdict: a refused login and a wrong password are one exit code to curl, and only the server tells them apart. curl is run verbose to get it, so `Server_Trouble` keeps the replies the server sent that carry a 4xx or 5xx code and drops everything curl sent -- those lines carry the login and the password, on a line with nothing to recognise them by, and this text goes into the log and into the failure email |
| `schedule_dates`, `sent_log`, `reminder_text` | emailer's date parsing, sent record, and templates |
| `reminder_due` | when a reminder is due: the arithmetic behind `DAYS_BEFORE`, `HOURS_BEFORE` and `UNASSIGNED_EARLY_DAYS`, with every input a parameter and no state. Kept apart so it can be tried at any date and time, for any value of the three, without a sheet or a clock; `test_emailer` does that. It knows nothing of dry runs -- whether a run is previewing a message rather than asking what is due is settled by `Previewing` in `emailer.adb`, at the one place that works out which day it is judging from |
| `emailer.adb` | the program |
