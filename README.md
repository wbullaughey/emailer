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
  `9/20/2026`. A ticked checkbox means the person is scheduled for the
  nearest date above it in that column, such as a row of dates across the
  top. Unticked boxes and empty cells are ignored. Any other cell is
  logged once and ignored.
- Each person (one email address, even if it's on several rows) gets
  **one** email, about their **next upcoming date**. Past dates are
  skipped. So is anything after the next date. The email goes out once
  that date is DAYS_BEFORE days away or closer; if the program was down
  that day, it catches up. After that date passes, the person's following
  date becomes the next one.
- Sent reminders are recorded in `~/.emailer/sent.log`, so restarts don't
  resend them. Delete a line to send that reminder again.

Who hears about a date, in order:

| when | who | condition |
|---|---|---|
| DAYS days ahead (`--unassigned-early`) | everyone on the tab | no box ticked for that date |
| DAYS_BEFORE days ahead | the people with a box ticked | one email each |
| DAYS_BEFORE days ahead (`--unassigned`) | the alert recipients (`--alert-email`, `--alert-text`), or the first person on the tab if neither is set | still no box ticked |

## Message text

Without TEMPLATE_FILE the email reads "Reminder: {date}" and says "Hello
{name}, This is a reminder that you are scheduled for {date} ({when})". To
use your own text, write a template file:

```
Subject: Usher duty {when}: {date}

Hi {name},

You are ushering on {date}.
```

Placeholders: `{name}`, `{email}`, `{date}` (Sunday, September 20, 2026),
`{when}` (today / tomorrow / in 3 days), `{days}`, `{tab}` (the tab name,
so one template can serve several tabs).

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

| option | |
|---|---|
| `--tab=NAME` | a tab to watch; repeat it for several tabs. Without it, the tab named by the URL is used |
| `--tab=NAME:FILE` | the same, but that tab uses its own template file |
| `--unassigned=FILE` | template for telling the alert recipients (`--alert-email` and `--alert-text`) — or the first person on the tab when neither alert is set — that nobody is scheduled for a tab's next date. Sent at the same lead time as reminders, once per tab per date. Without this option, no such message is sent |
| `--status-tab=NAME` | tab holding one row per schedule tab: its name in column A, the date and time the program last checked it in column B, updated on every check, and in column C a note with the build that is running (rewritten after each rebuild). The Apps Script that rolls the dates reads column B |
| `--unassigned-early=DAYS:FILE` | an earlier warning about the same empty date, DAYS ahead, sent to **everyone** on the tab so anyone can take it. It only goes out while the date is further off than DAYS_BEFORE, so it never lands on the same day as the `--unassigned` message |
| `--phone-column=COL` | column of phone numbers (default C) |
| `--prefer-column=COL` | column saying Email, Text, Both or None (default D). An empty or unrecognised cell means email |
| `--twilio-sid=AC…` | Twilio account SID; the auth token comes from `TWILIO_AUTH_TOKEN` |
| `--twilio-from=MG…` | Twilio messaging service SID, or a `+1…` Twilio number. Texting is off unless both of these are given, and anyone asking for Text then gets email instead |
| `--alert-email=ADDRESS` | email this address about failures — sends that fail, tabs that cannot be read, status-tab writes that fail. A problem is held for one cycle first, so anything that clears itself ten minutes later is never mentioned. At most one message a day, listing everything since the last one. The day is recorded in the sent log, so a restart cannot repeat it |
| `--alert-text=PHONE` | also text a short failure summary to this number, once a day, on the same problems as `--alert-email`. Needs `--twilio-sid` and `--twilio-from`. Email and text are independent: give either, both or neither. When neither `--alert-email` nor `--alert-text` is given, the failure report is emailed to the first person on each tab instead |
| `--heartbeat=DAYS` | every DAYS days, email the alert address to say the program is still running, with what it is watching. Needs `--alert-email`. Silence then means something is wrong, not merely that nothing failed |
| `--notify-start` | email the alert address every time the program starts, including after a reboot or power cut. When `--alert-text` and Twilio are set, a matching text follows the email, so a restart is noticed even by someone not watching email. The text is best effort — the email is counted as sent first, so a texting failure is only logged, never a repeated email |
| `--responses=URL` | the form's responses sheet. Each cycle the latest answer per email address sets that volunteer's Notification Preference and Consent in the schedule. Needs Email, Notification Preference and Consent headings in it |
| `--signup-url=URL` | the public sign-up form, named in the message sent to someone whose form answer uses an email address that is not on the schedule. That message asks them to fill in the form again, once per address per day |
| `--consent-column=COL` | column holding Yes once a volunteer has ticked the text consent box (default E). Row 2 must say Consent, or the sync is skipped |
| `--dry-run` | for each person, show the email for their next date as it will read on the day it's sent (subject and body), even if that day is weeks away; send and record nothing |
| `--once` | check once and exit (non-zero on any failure) |
| `--tell` | read a one-off message from standard input — the first line is the subject, the rest the body, ending at a blank line or end of input — then send it once to each person on the tabs by email, text or both as their Notification Preference asks, and exit. Honours consent and `--dry-run` the same way reminders do. With `--tell` only the spreadsheet URL and a return address are required; the columns take their defaults (name A, email B, phone C, preference D, consent E) and the date column and days-before are ignored |
| `--from=ADDRESS` | the return address for `--tell`, instead of giving it as the positional argument after the URL |
| `--interval=MIN` | minutes between checks (default 10) |
| `--fast=SECONDS` | seconds between checks, instead of `--interval`; handy for testing. Giving both `--fast` and `--interval` is an error |
| `--log=FILE` | where sent reminders are recorded |

## One-time setup

**Google Sheets access (service account)**

1. At https://console.cloud.google.com create a project (or pick one).
2. APIs & Services → Library → enable **Google Sheets API**.
3. IAM & Admin → Service Accounts → create one. Under Keys, add a JSON
   key and save it, for example as `~/.emailer/service-account.json`
   (`chmod 600` it).
4. Share the spreadsheet with the service account's email
   (`...@...iam.gserviceaccount.com`). Viewer is enough for emailer;
   Editor if you use `Google_Sheets.Write`.

**Gmail sending (app password)**

1. Turn on 2-Step Verification for the Gmail account.
2. https://myaccount.google.com/apppasswords → create an app password.
3. Put it in `GMAIL_APP_PASSWORD`. Spaces are ignored.

The password and access tokens go to curl on standard input, so they
never appear in `ps`.

## Running at boot

The program runs as a launch daemon, so it starts at boot with nobody logged
in and restarts if it stops. Install it once with:

```
./install-daemon.sh         # asks for your password
```

`install-daemon.sh` fills the `@EMAILER_*@` placeholders in
`local.emailer.daemon.plist.in` with this repo's own path, your home and your
user name, writes the result to `/Library/LaunchDaemons/local.emailer.plist`
(root-owned, mode 644) and loads it. Because the path comes from wherever the
repo is checked out, the same files work on any machine without editing.
launchd does not expand `~` or `$HOME` in a plist, which is why the template is
substituted at install time rather than shipped as a finished plist.

After changing the program, a template or `run-emailer.sh`:

```
./restart-emailer.sh        # restarts the daemon and shows the log
./stop-emailer.sh           # halts the daemon until restarted
```

or `sudo launchctl kickstart -k system/local.emailer`. `stop-emailer.sh`
unloads the job (`sudo launchctl bootout system/local.emailer`) rather than
killing the process, since `KeepAlive` would otherwise restart it. Never start
or stop `bin/emailer` by hand while the daemon is loaded, or launchd will fight
you and two copies may send everything twice.

Because the login Keychain is locked before anyone logs in, `run-emailer.sh`
reads the Gmail password and Twilio token from `~/.emailer/gmail_app_password`
and `~/.emailer/twilio_auth_token` (mode 600) when the Keychain is
unavailable. On a Mac with FileVault on, a daemon cannot start before login at
all; use a launch agent in `~/Library/LaunchAgents` instead, which starts when
you log in and can read the Keychain. `local.emailer.agent.plist.in` in this
directory is the template for that; `launch_mailer.sh` fills in its paths the
same way and installs and loads it:

```
./launch_mailer.sh
```

Use the agent or the daemon, not both, or two copies will send everything
twice.

## Rolling the dates (Apps Script)

`apps-script/roll_dates.gs` keeps each tab the same length: once a date is
more than a month past, its column is deleted and a new date is added at the
far end. It runs inside the spreadsheet on a weekly trigger, so it does not
depend on this Mac.

It will not roll a tab whose entry in the status tab is more than a week old,
since that means the emailer is not sending; otherwise a stopped emailer would
let the schedule roll past the dates it still had to mail about. When the
emailer runs again and sends, the script rolls as many columns as it needs to
catch up.

Install: Extensions > Apps Script, paste the file in, Save, run `rollDates`
once to authorise it, then Triggers > Add trigger > `rollDates` > Time-driven >
Week timer. The spreadsheet gets a **Schedule** menu with "Roll dates now" and
"Show what rolling would do".

The constants at the top (tab names, `FIRST_DATE_COL`, `FIRST_PERSON_ROW`,
`STALE_DAYS`, `AGE_MONTHS`) must match the sheet's layout.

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
| `google_sheets` | general-purpose Sheets reader and writer: `Open (Url)`, `Open (Book, Tab)`, `Read`, `Write`, `Read_All` |
| `gmail_smtp` | sends mail through smtp.gmail.com |
| `json_lite`, `base64_codec`, `external_tools` | JSON, base64, running curl and openssl |
| `schedule_dates`, `sent_log`, `reminder_text` | emailer's date parsing, sent record, and templates |
| `emailer.adb` | the program |
