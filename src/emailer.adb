--  emailer: send reminder emails on a schedule kept in a Google Sheet.
--
--  emailer URL NAME_COLUMN EMAIL_COLUMN FIRST_DATE_COLUMN DAYS_BEFORE
--          RETURN_ADDRESS [TEMPLATE_FILE] [options]
--
--  Each row with an email address may have dates in FIRST_DATE_COLUMN and
--  any columns to its right, or checkboxes; a ticked checkbox stands for
--  the nearest date above it in its column. Each person gets one email,
--  about their next date that has not passed, once that date is at most
--  DAYS_BEFORE days away. Later dates wait until they become the next one.
--  Runs until killed.
--
--  A tab may have a second table below the people, of special events. It
--  starts with a row of headings whose first column says Special Events.

with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones;
with Ada.Characters.Handling;
with Ada.Command_Line;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Ordered_Sets;
with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada_Lib.OS;
with Ada_Lib.Sheet;
with Ada_Lib.Sheet.Lookup;
with Ada_Lib.Trace;
with Build_Info;
with External_Tools;
with Gmail_Smtp;
with Twilio_Sms;
with Reminder_Due;
with Reminder_Text;
with Message_Log;
with Schedule_Dates;         use type Schedule_Dates.Day_Number;
with Sent_Log;
with Sheet_Columns;

procedure Emailer is

   use Ada.Strings.Unbounded;
   use Ada.Exceptions;

   package Text_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);

   Usage_Error : exception;
   Help_Wanted : exception;   --  -h or --help: show the usage and stop

   --  Whether launchd started this run. Both plists set EMAILER_DAEMON and
   --  nothing else does, so a run from a terminal never claims to be the
   --  daemon even when it is given the same arguments.
   Is_Daemon : constant Boolean :=
     Ada.Environment_Variables.Value ("EMAILER_DAEMON", "") /= "";

   --  Where a file the program writes belongs. ~/.emailer is the daemon's:
   --  it is the one run that must find its own files where it left them, and
   --  a run by hand that wrote there could tell it a reminder had gone out
   --  when it had not, or lose the record of one that had. Every other run
   --  keeps the file's name and writes it in the directory it was started
   --  from. Only writing moves: the secrets in ~/.emailer are read by any
   --  run.
   function Where_To_Write (Path : String) return String is
      Cut : constant Natural :=
        Ada.Strings.Fixed.Index (Path, "/", Ada.Strings.Backward);
   begin
      if Is_Daemon or else Cut = 0 then
         return Path;
      end if;
      return "./" & Path (Cut + 1 .. Path'Last);
   end Where_To_Write;

   --  The daemon's directory, which is also where the secrets are kept.
   Emailer_Dir : constant String :=
     Ada.Environment_Variables.Value ("HOME", ".") & "/.emailer";

   --  Where --tell saves the message it was given and --tell-redo finds it:
   --  the daemon's directory, ~/.emailer, so that a run by hand and the
   --  daemon share the one message rather than each keeping its own, whoever
   --  typed it last. A test run is the exception, keeping its copy beside
   --  itself as it does every file it writes. The body is below, once
   --  Test_Run is known; Usage names the file, so the declaration is here.
   function Tell_File return String;

   --  Where --log writes what was sent: the emails in a page of their own
   --  and the texts in a file of lines.
   --
   --  Plain --log follows the same rule as every other file the program
   --  writes, so a run by hand fills the ones in the directory it was
   --  started from and leaves the daemon's alone. --log=DIR names the
   --  directory outright, for a run that is not the daemon but whose
   --  record belongs with the daemon's: run-emailer.sh drives the real
   --  schedules whoever starts it, so what it sends belongs in the one
   --  file. It asks for ~/.emailer by name rather than claiming to be the
   --  daemon, which would move the sent log there too and let a run by
   --  hand tell the daemon a reminder had gone out when it had not.
   Log_Dir : Unbounded_String;

   function Message_Log_File return String is
     (if Log_Dir = Null_Unbounded_String
      then Where_To_Write (Emailer_Dir & "/message.html")
      else To_String (Log_Dir) & "/message.html");
   function Text_Log_File return String is
     (if Log_Dir = Null_Unbounded_String
      then Where_To_Write (Emailer_Dir & "/text.log")
      else To_String (Log_Dir) & "/text.log");

   procedure Usage is
      procedure Say (Line : String) is
      begin
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Line);
      end Say;
   begin
      Say ("usage: emailer SCHEDULER_URL [options]");
      Say ("");
      Say ("SCHEDULER_URL is the Scheduler Google Sheet. Its Schedules tab"
           & " lists the schedules to watch: a first row of headings"
           & " naming the columns Name, URL and Mode, then one row per"
           & " schedule. URL is the schedule's Google Sheet, Name starts"
           & " its log lines, and Mode is Dynamic (dates that slide"
           & " forward) or Static (a column per job, each done on its own"
           & " day of the week). Rows without a"
           & " URL are skipped.");
      Say ("");
      Say ("A schedule tab can have a second table below the people, for"
           & " special events. It starts with a row whose first column says"
           & " Special Events and which has the headings Description, Date,"
           & " Time and Person (or Name), a name from the tab. A row is"
           & " deleted once its last reminder has gone out, or once the"
           & " event is over.");
      Say ("");
      Say ("Settings are rows of an Options tab: column A the option name"
           & " and column B its value. Options with several values have the"
           & " others in columns C and D, shown here with commas. Column E and"
           & " later are for notes and are ignored. Names ignore case, and"
           & " a hyphen counts as an underscore (twilio-sid is TWILIO_SID)."
           & " A first row whose column A says Option is a heading, and rows"
           & " with a blank value are ignored. A row whose column A says End"
           & " Options ends the settings: nothing below it is read, so the"
           & " tab can keep a list of its own there.");
      Say ("");
      Say ("The Options tab of each schedule's own sheet:");
      Say ("  URL                the sheet the schedule's tabs are in"
           & " (default: the URL on the Schedules tab)");
      Say ("  NAME_COLUMN        column of recipient names, e.g. A or 1");
      Say ("  EMAIL_COLUMN       column of email addresses");
      Say ("  FIRST_DATE_COLUMN  first column of dates; later columns"
           & " count too");
      Say ("  FIRST_JOB_COLUMN   Static only, instead of FIRST_DATE_COLUMN:"
           & " first column of job checkboxes. Each is headed by a job name,"
           & " and the tab of that name has rows Description and Day, the"
           & " Day being a day of the week");
      Say ("  DAYS_BEFORE        days before each date to send the email"
           & " (Static: 0 to 6). Zero sends no reminder at this lead time");
      Say ("  HOURS_BEFORE       hours before the event itself to send"
           & " another, as well as the DAYS_BEFORE one. Zero sends none."
           & " Needs the event's time: the date cell carries it in a"
           & " Dynamic schedule, and the job tab's Time row in a Static"
           & " one. The two are recorded apart, so neither silences the"
           & " other");
      Say ("  RETURN_ADDRESS     Gmail address the email is sent from");
      Say ("  TEMPLATE_FILE      optional EMAIL_FILE or EMAIL_FILE, TEXT_FILE"
           & ": the templates for tabs that name none");
      Say ("  NUMBER_TABS        how many tabs to watch (Static: if omitted,"
           & " the tab called Schedule)");
      Say ("  TAB_1, TAB_2, ...  one row for each tab, numbered 1 to"
           & " NUMBER_TABS: NAME; NAME, EMAIL_FILE; or"
           & " NAME, EMAIL_FILE, TEXT_FILE");
      Say ("  PHONE_COLUMN       column of phone numbers (default C)");
      Say ("  CONSENT_COLUMN     column holding Yes once a volunteer ticks"
           & " the text consent box (default E)");
      Say ("  PREFER_COLUMN      column saying Email, Text or Both"
           & " (default D)");
      Say ("  RESPONSES          the form responses sheet; its Notification"
           & " Preference and Consent are copied into the schedule");
      Say ("  SIGNUP_URL         the public sign-up form, named to people"
           & " asked to redo it");
      Say ("  MANAGER_NAME       who runs this schedule, as the templates'"
           & " @_manager_name_@, for a message signed by them rather than by"
           & " the supervisor of one tab");
      Say ("  MESSAGE_FOLDER     the folder below FOLDER's dynamic or static"
           & " holding this schedule's own wording, such as grocery_cards."
           & " A file it does not hold is taken from the folder beside it,"
           & " which every schedule of that mode shares. Without this row"
           & " the schedule's Name cell on the Schedules tab is used as the"
           & " folder's name instead");
      Say ("  ALERT_EMAIL        email this address about failures, at most"
           & " one message a day");
      Say ("  ALERT_TEXT         also text this number about failures; needs"
           & " TWILIO_SID and TWILIO_FROM");
      Say ("  HEARTBEAT          also email ALERT_EMAIL every this many days"
           & " to say the program is still running");
      Say ("  NOTIFY_START       TRUE to email ALERT_EMAIL on every start");
      Say ("  STATUS_TAB         tab to record when each schedule tab was"
           & " last checked");
      Say ("  AGE_WEEKS          weeks of passed dates a Dynamic schedule"
           & " keeps, one column being one week. Once a day, after the"
           & " reminders are out, the older columns are dropped and as many"
           & " added at the end (default 2)");
      Say ("  UNASSIGNED_EMAIL   EMAIL_FILE, the"
           & " template for telling the alert recipients, or the first"
           & " person on the tab if neither alert is set, that nobody is"
           & " scheduled for a tab's next date. Static: tells everyone on"
           & " the tab that nobody is ticked for a job");
      Say ("  UNASSIGNED_TEXT    TEXT_FILE, the shorter template for the same"
           & " notice sent as a text (default: the UNASSIGNED_EMAIL body)");
      Say ("  UNASSIGNED_EARLY_EMAIL  EMAIL_FILE, the template for an"
           & " earlier warning to everyone on the tab about the same empty"
           & " date. A Static schedule uses it as well, as the wording"
           & " everyone is told when a job has no box ticked, at"
           & " DAYS_BEFORE and at most once a week per job; it falls back"
           & " to UNASSIGNED_EMAIL when this is not given");
      Say ("  UNASSIGNED_EARLY_TEXT   TEXT_FILE, its shorter template for"
           & " texts (default: the UNASSIGNED_EARLY_EMAIL body)");
      Say ("  UNASSIGNED_EARLY_DAYS   how many days ahead it is sent"
           & " (default 10). Dynamic schedules only: a Static schedule's"
           & " jobs recur weekly, so its notice goes out at DAYS_BEFORE");
      Say ("  SUBSTITUTE_EMAIL   Dynamic only: EMAIL_FILE, the template"
           & " asking the substitutes whether one of them can cover a date"
           & " nobody signed up for. It starts with the early warning,"
           & " UNASSIGNED_EARLY_DAYS ahead, and goes on until the date, to"
           & " the people on the schedule's"
           & " Substitutes tab, or on one named for the tab being checked,"
           & " such as Camera Substitutes. Needs SUBSTITUTE_COLUMN and"
           & " SUBSTITUTE_DATE");
      Say ("  SUBSTITUTE_TEXT    TEXT_FILE, its shorter template for texts"
           & " (default: the SUBSTITUTE_EMAIL body)");
      Say ("  SUBSTITUTE_COLUMN  the column of the Substitutes tab a"
           & " substitute ticks to say they will take the date they were"
           & " asked about");
      Say ("  SUBSTITUTE_DATE    the column of that tab whose first row the"
           & " program keeps the date in: the date being asked about while"
           & " nobody has signed up for it, and then the date a substitute"
           & " has taken. The tick beside it is the commitment: the date"
           & " counts as filled and they are sent the ordinary reminders for"
           & " it. Both are cleared once the event has been and gone");
      Say ("  SUPERVISOR-1, SUPERVISOR-2, ...  Dynamic only: who is told"
           & " that nobody is scheduled for that tab, and who its templates"
           & " name as @_supervisor.name_@, @_supervisor.email_@ and"
           & " @_supervisor.phone_@. Numbered to match the TAB-N rows, with"
           & " the person in column B, their email address in column C,"
           & " their phone number in column D and Email, Text or Both in"
           & " column E, saying how to write to them; only the address is"
           & " required. An empty column E is taken as email and reported"
           & " in the daily problem report until it is filled in, a row"
           & " meaning to say Text looking no different from one nobody"
           & " has got to yet. Text and Both need the number in column D,"
           & " and fall back to the email where TWILIO_SID and TWILIO_FROM"
           & " are not set. Without a row for a tab, ALERT_EMAIL and"
           & " ALERT_TEXT are told");
      Say ("  SUPERVISOR         Static only: the one person told that"
           & " nobody is scheduled, since a Static schedule reads one tab."
           & " The same four columns as SUPERVISOR-N, which the same code"
           & " reads. Without it, ALERT_EMAIL and ALERT_TEXT are told."
           & " Everyone on the schedule is told as well");
      Say ("");
      Say ("The Options tab of the Scheduler sheet, for the whole program:");
      Say ("  TWILIO_SID         Twilio account, with TWILIO_AUTH_TOKEN set");
      Say ("  TWILIO_FROM        Twilio messaging service or phone number");
      Say ("  FOLDER             folder holding the message files; those of a"
           & " Dynamic schedule are in its dynamic subfolder, those of a"
           & " Static one in static. A schedule's own wording goes in a"
           & " folder there named for it, as its Name cell on the Schedules"
           & " tab says, give or take the case and the underscores:"
           & " dynamic/grocery_cards serves a schedule named GroceryCards."
           & " A file that folder does not hold is taken from the one"
           & " beside it, which every schedule of that mode shares");
      Say ("  INTERVAL           minutes between checks (default 10)");
      Say ("  FAST               seconds between checks, instead of INTERVAL;"
           & " handy for testing");
      Say ("  LOG                record of sent email"
           & " (default ~/.emailer/sent.log)");
      Say ("  FROM               return address for --tell, instead of"
           & " RETURN_ADDRESS");
      Say ("  SYSTEM_EMAIL       one address for notes about the program"
           & " rather than any one schedule: that it started, naming the"
           & " host and the schedules watched; the still-running note every"
           & " HEARTBEAT days; the daily failure report; and the notice that"
           & " it stopped. Each is sent once for the program, not once per"
           & " schedule. Each schedule still tells its own ALERT_EMAIL"
           & " that the program started, if NOTIFY_START says so");
      Say ("  SHEET_NAME         what the templates call a schedule whose"
           & " Name cell on the Schedules tab is blank, its @_sheet_@"
           & " (default Scheduler). A schedule with a name uses that"
           & " instead");
      Say ("");
      Say ("Who to contact about a schedule comes from its SUPERVISOR rows,"
           & " not from any template file, as @_supervisor.name_@,"
           & " @_supervisor.email_@ and @_supervisor.phone_@. They are the"
           & " supervisor of the tab being sent for, so no phone number or"
           & " address is written into a template. MANAGER_NAME is the"
           & " same idea for the schedule as a whole, as"
           & " @_manager_name_@. A variable a template"
           & " names but nothing defines is an error, not literal text in"
           & " the message.");
      Say ("");
      Say ("options on the command line control how this run behaves:");
      Say ("  --dry-run          show each person's next email as it will be"
           & " sent, send nothing");
      Say ("  --due-now          with --dry-run, show only what is due at"
           & " the moment the run is for, instead of each person's next"
           & " reminder as it will read on the day it is sent. How"
           & " DAYS_BEFORE, HOURS_BEFORE and UNASSIGNED_EARLY_DAYS are"
           & " tried, with --date-offset to pick the moment");
      Say ("  --once             check the schedule once, then exit");
      Say ("  --test             say in the templates that this run is a"
           & " test, as @_test_@, which is ""true"" with this and empty"
           & " without it. Sends as usual: it changes nothing but what a"
           & " template can ask");
      Say ("  --log              keep a copy of every message sent: the"
           & " emails in " & Message_Log_File & ", a page to open in a"
           & " browser, with the time, the address, the subject and the"
           & " body as it was sent, links and all, and the texts in "
           & Text_Log_File & ", with the time, the number and the body."
           & " Both are added to, run after run. A message is written once"
           & " it has gone, so one the server refused is not there, and a"
           & " dry run writes nothing. This is not the Options tab's LOG"
           & " row, which places the log of what the program did");
      Say ("  --trace            say, as each message is about to go out,"
           & " where in the program it is being sent from and who it is"
           & " for. For following a run that sends nothing, or sends the"
           & " wrong thing: the lines go to standard output and nothing"
           & " about what is sent changes");
      Say ("  --date-offset=N    run as though it were N days from now, to"
           & " try a schedule out against dates that have not come. Negative"
           & " goes back. Everything the program does with a date or a time"
           & " follows, the log's own stamps and the sent log's with it");
      Say ("  --time-offset=H:MM as --date-offset, within the day: H, H:MM"
           & " or H:MM:SS, with a leading minus to go back. The two may be"
           & " given together");
      Say ("  --roll-only        roll each Dynamic schedule's dates on and"
           & " send nothing, then exit. Drops the columns more than"
           & " AGE_WEEKS weeks past and adds as many at the end, which a"
           & " run that sends also does once a day");
      Say ("  --roll-what        say which dates rolling would remove and"
           & " which it would add, and change nothing");
      Say ("  --tell             ask whether to send to all schedules, and if"
           & " not which ones, then read a subject line and message lines (up"
           & " to a blank line) from standard input, send it once to everyone"
           & " on the chosen schedules' tabs, then exit. The message is saved"
           & " in " & Tell_File);
      Say ("  --tell=NAME        as --tell, but tell only the schedule whose"
           & " Name on the Schedules tab is NAME, asking nothing. The name is"
           & " matched whatever its case, and must be the whole of it. Giving"
           & " a name no schedule carries is refused, with the names that are"
           & " there");
      Say ("  --tell-redo        as --tell, but send the message saved in "
           & Tell_File & " instead of reading one; not with --tell");
      Say ("  --tell-redo=NAME   as --tell=NAME, but send the message saved"
           & " in " & Tell_File & " instead of reading one");
      Say ("  --production       yes, this run means the real congregation."
           & " Only wanted by a run that is not the daemon, against a"
           & " Scheduler sheet whose Options tab says PRODUCTION; without it"
           & " such a run is refused rather than sending to real people");
      Say ("  -h, --help         show this help, then exit");
      Say ("");
      Say ("environment:");
      Say ("  EMAILER_OPTIONS                 options for a run given none"
           & " on the command line, separated by blanks, such as --log"
           & " --once. A daemon is started with no arguments, so this is"
           & " the only way to tell one anything. Any option typed on the"
           & " command line puts the whole of it aside; the Scheduler URL"
           & " does not, naming the sheet being no part of how the run"
           & " behaves");
      Say ("  GOOGLE_APPLICATION_CREDENTIALS  service account JSON key file");
      Say ("  GMAIL_APP_PASSWORD              app password for"
           & " RETURN_ADDRESS");
   end Usage;

   --  The name of the schedule being worked on, which starts each log line
   --  ("Camera crew: ..."). Empty before any schedule is loaded.
   Log_Prefix : Unbounded_String;

   procedure Log (Message : String) is
   begin
      Ada.Text_IO.Put_Line
        (Ada.Calendar.Formatting.Image
           (Schedule_Dates.Now,
            Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset)
         & "  "
         & (if Log_Prefix = Null_Unbounded_String then ""
            else To_String (Log_Prefix) & ": ")
         & Message);
      Ada.Text_IO.Flush;
   end Log;

   function Trim (S : String) return String is
     (Ada.Strings.Fixed.Trim (S, Ada.Strings.Both));

   function Looks_Like_Address (S : String) return Boolean is
     (Ada.Strings.Fixed.Index (S, "@") > S'First
      and then Ada.Strings.Fixed.Index (S, "@") < S'Last
      and then Ada.Strings.Fixed.Index (S, " ") = 0);

   --  The Unicode direction marks -- U+202A .. U+202E and U+2066 .. U+2069
   --  -- taken out, and nothing else. Copying a phone number out of Contacts
   --  on a Mac or an iPhone wraps it in a pair of them, and the paste carries
   --  them into the cell: the sheet shows (919) 564-6911 while the cell holds
   --  three bytes more at each end. Nothing on the screen says so, so a row
   --  that looks right is refused and the message naming the cell reads as
   --  though the number itself were wrong. Dropping them lets such a cell
   --  through; every other character still has to satisfy Looks_Like_Phone,
   --  so a cell with real rubbish in it is refused as before.
   function Without_Direction_Marks (S : String) return String is
      Kept : String (1 .. S'Length);
      Last : Natural := 0;
      I    : Natural := S'First;
   begin
      while I <= S'Last loop
         if I + 2 <= S'Last
           and then S (I) = Character'Val (16#E2#)
           and then ((S (I + 1) = Character'Val (16#80#)
                        and then S (I + 2) in Character'Val (16#AA#)
                                           .. Character'Val (16#AE#))
                     or else (S (I + 1) = Character'Val (16#81#)
                        and then S (I + 2) in Character'Val (16#A6#)
                                           .. Character'Val (16#A9#)))
         then
            I := I + 3;   --  one mark, three bytes of UTF-8
         else
            Last := Last + 1;
            Kept (Last) := S (I);
            I := I + 1;
         end if;
      end loop;
      return Kept (1 .. Last);
   end Without_Direction_Marks;

   --  What following a text's delivery cost, said after the text has gone.
   --  Twilio answers as soon as it has taken a message and says nothing then
   --  about whether it arrived, so the program asks again every couple of
   --  seconds until it is told or gives up. That waiting is most of the time
   --  a text takes: five retries is about ten seconds, and a run that seems
   --  slow on the texts is this rather than the sending. Said out loud so
   --  the cost is visible where it is paid, and so a number that is quietly
   --  never confirmed can be told from one that is.
   function Delivery_Note (Report : Twilio_Sms.Delivery_Report) return String
   is
      --  The first ask is not a retry: a text confirmed straight away cost
      --  none, and the retries are the asks that had to follow it.
      Retries : constant Natural :=
        (if Report.Checks = 0 then 0 else Report.Checks - 1);
      Count   : constant String :=
        Ada.Strings.Fixed.Trim (Natural'Image (Retries), Ada.Strings.Left)
        & (if Retries = 1 then " retry" else " retries");
   begin
      if Report.Checks = 0 then
         return " (Twilio returned no id, so delivery was not followed)";
      elsif Report.Confirmed and then Retries = 0 then
         return " (delivered, confirmed with no retries)";
      elsif Report.Confirmed then
         return " (delivered, confirmed after " & Count & ")";
      elsif Retries = 0 then
         return " (taken by Twilio, still unconfirmed, not retried)";
      else
         return " (taken by Twilio, still unconfirmed after " & Count & ")";
      end if;
   end Delivery_Note;

   --  Enough digits for a number, and nothing but the punctuation people
   --  write numbers with, so a name is never mistaken for one.
   function Looks_Like_Phone (S : String) return Boolean is
      Digits_Seen : Natural := 0;
   begin
      for C of S loop
         if C in '0' .. '9' then
            Digits_Seen := Digits_Seen + 1;
         elsif C not in ' ' | '-' | '(' | ')' | '+' | '.' then
            return False;
         end if;
      end loop;
      return Digits_Seen >= 10;
   end Looks_Like_Phone;

   ---------------------------------------------------------------------
   --  Settings from the command line
   ---------------------------------------------------------------------

   Url            : Unbounded_String;
   Name_Column    : Ada_Lib.Sheet.Column_Type := 1;
   Email_Column   : Ada_Lib.Sheet.Column_Type := 1;
   Date_Column    : Ada_Lib.Sheet.Column_Type := 1;
   --  Weeks of passed dates a Dynamic tab keeps before the program rolls
   --  them away, one column being one week. Two when the Options tab says
   --  nothing.
   Age_Weeks      : Positive := 2;
   Job_Column     : Natural := 0;   --  first job column (Static); 0: not given
   Days_Before    : Natural := 0;

   --  The second lead time: hours before the event itself, where
   --  DAYS_BEFORE counts days before its date. Each reminder is sent when
   --  its own option is above zero and neither is sent when it is not, so a
   --  schedule can give an advance notice, a nudge shortly before, or both.
   --  The hours reminder needs the event's time: the date cell carries it in
   --  a Dynamic schedule, and the job tab's Time row in a Static one.
   Hours_Before   : Natural := 0;
   Return_Address : Unbounded_String;
   --  The wording for one kind of message: what the email says, and what
   --  the text says when a separate, shorter template is given for it.
   type Message_Set is record
      Email_Text : Reminder_Text.Template;
      Text_Text  : Reminder_Text.Template;
      Has_Text   : Boolean := False;
   end record;

   type Tab_Setting is record
      Name       : Unbounded_String;
      --  The wording of the two reminders: Template is the one sent
      --  DAYS_BEFORE the date, Template_On_Day the one sent HOURS_BEFORE the
      --  event. They come from four files of fixed name in the schedule's
      --  own folder, so the tab's name is no longer part of a template file
      --  name and every tab of one schedule is worded alike.
      Template   : Message_Set;
      Template_On_Day : Message_Set;
      --  The SUPERVISOR_N row for this tab: who is told that nobody is
      --  scheduled for it, their name, address and phone number. An empty
      --  address falls back to the alert address, which is where these
      --  notices go when no supervisor is named. The three are also the
      --  @_supervisor.*_@ template variables, so a template can say who to
      --  contact without holding the number itself.
      Supervisor         : Unbounded_String;
      Supervisor_Name    : Unbounded_String;
      Supervisor_Phone   : Unbounded_String;
      --  Column E of that row: email, text or both, read by Wants as a
      --  volunteer's own preference is. Empty means email, as an empty
      --  preference does anywhere else.
      Supervisor_Prefers : Unbounded_String;
   end record;

   --  The SHEET_NAME row of the Scheduler sheet: what the templates call this
   --  spreadsheet when a schedule has no name of its own. Only a fallback now
   --  that the Schedules tab's Name column gives the prefix.
   Sheet_Name     : Unbounded_String := To_Unbounded_String ("Scheduler");

   --  The Name cell of this schedule's row on the Schedules tab, which the
   --  templates use as their @_sheet_@. Empty when the cell is blank, which
   --  is why it is kept apart from the Schedule's Name: that falls back to
   --  "Schedules row N" so the log always names the row, which would make a
   --  poor name for a schedule in a message.
   Schedule_Name  : Unbounded_String;

   --  What the templates call the schedule being sent for.
   function Template_Prefix return String is
     (if Schedule_Name /= Null_Unbounded_String then To_String (Schedule_Name)
      else To_String (Sheet_Name));

   --  The FOLDER row of the Scheduler sheet: where the message files are.
   Folder         : Unbounded_String;

   --  The part of Folder for the schedule being read, by its Mode: "dynamic"
   --  or "static". Set by Read_Schedules.
   Mode_Folder    : Unbounded_String;

   --  The MESSAGE_FOLDER row of a schedule's own Options tab: the folder
   --  below its mode holding the wording that is this schedule's own. Named
   --  here rather than taken from the Name cell on the Schedules tab, which
   --  is a label -- the log's prefix and the templates' @_sheet_@ -- and
   --  need not be the name of anything on the disk. Empty when the row is
   --  left out, and then the Name cell still serves, as it did before there
   --  was a row to say.
   Message_Folder : Unbounded_String;

   --  A name with its case, spaces, hyphens and underscores taken out, for
   --  comparing a folder's name with a schedule's. The two are written by
   --  different hands -- the Name cell on the Schedules tab and a folder on
   --  the disk -- and GroceryCards and grocery_cards plainly mean the same
   --  schedule, so they are not held to the same spelling.
   function Squashed (Name : String) return String is
      Result : String (Name'Range);
      Last   : Natural := Name'First - 1;
   begin
      for C of Name loop
         if C /= '_' and then C /= '-' and then C /= ' ' then
            Last := Last + 1;
            Result (Last) := Ada.Characters.Handling.To_Lower (C);
         end if;
      end loop;
      return Result (Name'First .. Last);
   end Squashed;

   --  A folder of Within whose name is the schedule's but for its case and
   --  its underscores, and which holds File. Empty when there is none.
   function Folder_Like
     (Within, Wanted, File : String) return String
   is
      Looking : constant String := Squashed (Wanted);
      Hunt    : Ada.Directories.Search_Type;
      Item    : Ada.Directories.Directory_Entry_Type;
      Found   : Unbounded_String;
   begin
      if not Ada.Directories.Exists (Within) then
         return "";
      end if;
      Ada.Directories.Start_Search
        (Hunt, Within, "",
         (Ada.Directories.Directory => True, others => False));
      while Found = Null_Unbounded_String
        and then Ada.Directories.More_Entries (Hunt)
      loop
         Ada.Directories.Get_Next_Entry (Hunt, Item);
         declare
            Base : constant String := Ada.Directories.Simple_Name (Item);
            Path : constant String := Within & "/" & Base & "/" & File;
         begin
            if Base /= "." and then Base /= ".."
              and then Squashed (Base) = Looking
              and then Ada.Directories.Exists (Path)
            then
               Found := To_Unbounded_String (Path);
            end if;
         end;
      end loop;
      Ada.Directories.End_Search (Hunt);
      return To_String (Found);
   end Folder_Like;

   --  The full path of a message file named in a schedule's options. Each
   --  schedule has its own folder, under its mode and named by its Name cell
   --  on the Schedules tab, and a file it does not hold falls back to the one
   --  beside that folder, which every schedule of the same mode shares:
   --  FOLDER/dynamic/Streaming/FILE, or FOLDER/dynamic/FILE when the first
   --  is not there. So a schedule carries only the wording that differs from
   --  the common one, and a blank Name cell has nothing but the common one.
   --
   --  The folder's name need only match the Name cell but for its case and
   --  its underscores, so grocery_cards serves a schedule named GroceryCards.
   --  The file's own name is not treated that way: the options tab names it
   --  letter for letter.
   function Message_Path (File : String) return String is
      Shared : constant String :=
        To_String (Folder) & "/" & To_String (Mode_Folder) & "/" & File;
   begin
      if Folder = Null_Unbounded_String then
         raise Usage_Error with
           "the Scheduler sheet's Options tab needs a FOLDER row saying"
           & " where message files such as " & File & " are";
      end if;
      --  A folder the schedule names itself is taken letter for letter, as
      --  the file is: one hand wrote both, on the same tab.
      if Message_Folder /= Null_Unbounded_String then
         declare
            Named : constant String :=
              To_String (Folder) & "/" & To_String (Mode_Folder) & "/"
              & To_String (Message_Folder) & "/" & File;
         begin
            if Ada.Directories.Exists (Named) then
               return Named;
            end if;
            return Shared;
         end;
      end if;
      if Schedule_Name /= Null_Unbounded_String then
         declare
            Mode_Dir : constant String :=
              To_String (Folder) & "/" & To_String (Mode_Folder);
            Own      : constant String :=
              Mode_Dir & "/" & To_String (Schedule_Name) & "/" & File;
         begin
            if Ada.Directories.Exists (Own) then
               return Own;
            end if;
            declare
               Like : constant String :=
                 Folder_Like (Mode_Dir, To_String (Schedule_Name), File);
            begin
               if Like /= "" then
                  return Like;
               end if;
            end;
         end;
      end if;
      return Shared;
   end Message_Path;

   --  The templates named by an option's fields: the email template alone,
   --  or an email template and a separate, shorter text template.
   function Messages_From
     (Email_File, Text_File : String) return Message_Set is
   begin
      if Text_File = "" then
         return (Email_Text => Reminder_Text.Load (Message_Path (Email_File)),
                 others => <>);
      end if;
      return (Email_Text => Reminder_Text.Load (Message_Path (Email_File)),
              Text_Text  => Reminder_Text.Load (Message_Path (Text_File)),
              Has_Text   => True);
   end Messages_From;

   Template       : Message_Set :=
     (Email_Text => Reminder_Text.Default_Template, others => <>);

   --  Each tab watched. A tab row names the tab and nothing else: its
   --  reminders come from the schedule's template folder.
   type Tab_Spec is record
      Number     : Positive;   --  the N of its TAB_N row
      Name       : Unbounded_String;
   end record;

   --  A SUPERVISOR_N row: who hears that nobody is scheduled for tab N.
   --  Column B names the person and column C gives their address, so the
   --  sheet stays readable and the sent log can say who was told. Column D
   --  is the number to text and column E says which of the two to use.
   type Supervisor_Spec is record
      Number  : Positive;   --  the N of its SUPERVISOR_N row
      Name    : Unbounded_String;
      Address : Unbounded_String;
      Phone   : Unbounded_String;
      Prefers : Unbounded_String;
   end record;

   package Spec_Vectors is new Ada.Containers.Vectors (Positive, Tab_Spec);
   package Supervisor_Vectors is new Ada.Containers.Vectors
     (Positive, Supervisor_Spec);
   package Tab_Vectors is new Ada.Containers.Vectors (Positive, Tab_Setting);

   Number_Tabs : Natural := 0;          --  NUMBER_TABS; 0 when not given
   Tab_Specs : Spec_Vectors.Vector;   --  from the TAB_N rows of the sheet
   Supervisor_Specs : Supervisor_Vectors.Vector;   --  the SUPERVISOR_N rows

   --  A schedule that watches one tab names it with a bare TAB row and its
   --  supervisor with a bare SUPERVISOR row, instead of numbering them.
   --  Both are stored as the first tab's, so the rest of the program needs
   --  no special case; these say the unnumbered row was the one given, so
   --  mixing the two spellings can be reported.
   Single_Tab        : Boolean := False;   --  a bare TAB row was given
   Single_Supervisor : Boolean := False;   --  a bare SUPERVISOR row was given
   Tabs      : Tab_Vectors.Vector;

   --  Message sent to the alert recipients -- or the first person on the tab
   --  when no alert is set -- when the next date on a tab has nobody scheduled
   --  for it. Off unless UNASSIGNED_EMAIL names a file.
   Unassigned     : Message_Set;
   Has_Unassigned : Boolean := False;

   --  An earlier warning about the same empty date, sent Early_Days ahead.
   Early          : Message_Set;
   Has_Early      : Boolean := False;
   Early_Days     : Natural := 10;

   --  The substitutes: the people on the schedule's Substitutes tab, who are
   --  not on the rota but can be asked to cover a date nobody signed up for.
   --  The ask starts with the early warning, so the people on the rota have
   --  had their own warning by then, and it goes on until the date. Off
   --  unless SUBSTITUTE_EMAIL names a file.
   --
   --  Substitute_Column is the box one ticks on that tab to say they will
   --  take the date; Substitute_Date is the column whose first row holds the
   --  date, the one cell of it the program reads or writes: the date being
   --  asked about, and then the date a substitute has taken. A ticked box
   --  beside it is the commitment: it fills the date, so the unassigned
   --  notices stop, and earns them the ordinary reminders for it. Both are
   --  cleared once the event has been and gone. Zero means the row was not
   --  given.
   Substitute        : Message_Set;
   Has_Substitute    : Boolean := False;
   Substitute_Column : Natural := 0;
   Substitute_Date   : Natural := 0;

   --  Tab holding one row per schedule tab: its name in column A and the
   --  date of the last email sent for it in column B. A Dynamic schedule
   --  gets the dates its last roll dropped as well, in columns D and E.
   --  Nothing outside this program reads it.
   Status_Tab : Unbounded_String;

   --  Where to report failures, at most once a day. Email is off unless
   --  --alert-email names an address; texting is off unless --alert-text
   --  names a phone number. Either, both or neither may be set.
   Alert_Address : Unbounded_String;
   Alert_Phone   : Unbounded_String;

   --  The SYSTEM_EMAIL row of the Scheduler sheet's Options tab: one
   --  address for a note about the program itself rather than about any one
   --  schedule. It is program-wide, so it is deliberately not part of the
   --  per-schedule settings that Save and Load carry.
   System_Address : Unbounded_String;

   --  Where a failure is reported: sends that fail, tabs that cannot be
   --  read, status-tab writes that fail, and the notice that the program
   --  stopped. SYSTEM_EMAIL takes them when the Scheduler sheet names one,
   --  since a failure is the program's business rather than one schedule's;
   --  without it they go to the schedule's own alert address, as before.
   function Failure_Address return Unbounded_String is
     (if System_Address /= Null_Unbounded_String then System_Address
      else Alert_Address);

   --  Where a schedule's own note that the program started goes: its
   --  ALERT_EMAIL, or SYSTEM_EMAIL when the schedule leaves that out. The
   --  order is deliberately the reverse of Failure_Address: a start note
   --  belongs to the schedule, so its own address wins, while a failure
   --  belongs to the program, so SYSTEM_EMAIL wins.
   function Start_Notice_Address return Unbounded_String is
     (if Alert_Address /= Null_Unbounded_String then Alert_Address
      else System_Address);

   --  The Gmail account every send signs in to, and the From the recipient
   --  sees. There is one app password, belonging to one account, so there
   --  is one account to sign in as, and SYSTEM_EMAIL is where the sheet
   --  names it: the program's own address, not any schedule's.
   --
   --  ALERT_EMAIL and RETURN_ADDRESS are not identities to sign in as.
   --  ALERT_EMAIL is somewhere notices are sent to, and RETURN_ADDRESS a
   --  mailbox belonging to whoever looks after the schedule, which may be
   --  another person altogether; that one goes in the Reply-To, which is
   --  how a reply reaches them. Signing in as either asks Gmail for an
   --  account whose password the program does not hold, which it answers
   --  with 535, and the schedule can send nothing at all.
   function Login_Account return String is (To_String (System_Address));

   --  The Supervisor of the tab being checked, from its SUPERVISOR_N row.
   --  Set by the loop that opens each tab, as Log_Prefix is, and read only
   --  while that tab is being checked.
   Tab_Supervisor         : Unbounded_String;
   Tab_Supervisor_Name    : Unbounded_String;
   Tab_Supervisor_Phone   : Unbounded_String;
   Tab_Supervisor_Prefers : Unbounded_String;

   --  Where a notice that nobody is scheduled goes: the tab's own supervisor
   --  when its SUPERVISOR_N row names one, otherwise the schedule's alert
   --  address, which is where these notices went before. Kept as a name of
   --  its own because the fallbacks differ -- a Dynamic schedule with
   --  neither tells the first person on the tab instead.
   function Unassigned_Address return Unbounded_String is
     (if Tab_Supervisor /= Null_Unbounded_String then Tab_Supervisor
      else Alert_Address);

   --  What to call whoever is told that nobody signed up: the supervisor's
   --  name, when the notice is going to them and their row gives one, and
   --  nothing when it falls back to ALERT_EMAIL, which is a mailbox rather
   --  than a person. Empty leaves the message greeting them by address, as
   --  it always has.
   function Unassigned_Name return Unbounded_String is
     (if Tab_Supervisor /= Null_Unbounded_String
      then Tab_Supervisor_Name else Null_Unbounded_String);

   --  The number the notice is texted to: the supervisor's own, from column
   --  D of the tab's SUPERVISOR_N row, when that row names one, and
   --  ALERT_TEXT when it does not. Before column E there was no way to ask
   --  for a text to the supervisor, so the text went to ALERT_TEXT even
   --  where the email went to a supervisor -- two people hearing one half
   --  each of the same notice.
   function Unassigned_Phone return Unbounded_String is
     (if Tab_Supervisor /= Null_Unbounded_String then Tab_Supervisor_Phone
      else Alert_Phone);

   --  Which of the two the notice goes by: column E of the tab's
   --  SUPERVISOR_N row. With no supervisor there is nobody whose preference
   --  it could be, and it goes to both the alert address and the alert
   --  number, which is what ALERT_TEXT is set for; both is how that is said
   --  to Wants. Empty is email, as it is in a volunteer's own cell.
   function Unassigned_Prefers return Unbounded_String is
     (if Tab_Supervisor /= Null_Unbounded_String then Tab_Supervisor_Prefers
      elsif Alert_Phone /= Null_Unbounded_String
      then To_Unbounded_String ("both")
      else Null_Unbounded_String);

   --  How often to say it is still running, in days. 0 means never.
   Heartbeat_Days : Natural := 0;

   --  Whether to email the alert address every time the program starts.
   Notify_Start   : Boolean := False;
   Started        : constant Ada.Calendar.Time := Ada.Calendar.Clock;

   --  The computer the program is running on, so every note that speaks of
   --  the machine says which one it was: the start notice, the weekly note,
   --  the daily problem report by email and by text, and the crash notice.
   --  Those four said "the Mac" outright until the daemon was moved to a
   --  Linux host and went on saying it. Ada_Lib.OS.Get_Host_Name is
   --  gethostname, the network name, e.g. MacBook-Pro.lan -- not the
   --  friendly name in System Settings. A machine with no name set must not
   --  stop the note from going out.
   function Host_Name return String is
   begin
      return Ada_Lib.OS.Get_Host_Name;
   exception
      when others =>
         return "a computer with no name";
   end Host_Name;

   --  When the last once-an-hour "still checking" line went to the log, so
   --  the log shows progress without an entry on every 10-minute cycle.
   Last_Hourly_Log : Ada.Calendar.Time := Started;

   --  Texting. Without --twilio-sid and --twilio-from nothing is texted,
   --  whatever the schedule's preference column says.
   Phone_Column   : Ada_Lib.Sheet.Column_Type := 3;   --  C
   Prefer_Column  : Ada_Lib.Sheet.Column_Type := 4;   --  D
   Consent_Column : Ada_Lib.Sheet.Column_Type := 5;   --  E
   Responses_Url  : Unbounded_String;   --  the form's responses sheet

   --  Where a message sends someone to sign up: the schedule's own sheet,
   --  which Url holds from the Schedules tab of the Scheduler. It was a
   --  SIGNUP_URL row on each schedule's Options tab, which said the same
   --  thing a second time and was left empty on every schedule but one, so
   --  a template naming it sent <a href=""> to the reader.
   --
   --  Without the ?gid= and #gid= the url carries. Those name whichever tab
   --  was open when somebody copied the url into the Schedules tab, which is
   --  as often Options or Emailer Status as the schedule itself, and the
   --  reader of a reminder has no business on either. Cut, the link opens
   --  the sheet's first tab. Only the link is cut: the program still opens
   --  the sheet by the url as written.
   function Signup_Url return String is
      Whole : constant String := To_String (Url);
      Last  : Natural := Whole'Last;
   begin
      for I in Whole'Range loop
         if Whole (I) = '?' or else Whole (I) = '#' then
            Last := I - 1;
            exit;
         end if;
      end loop;
      return Whole (Whole'First .. Last);
   end Signup_Url;

   --  The MANAGER_NAME row: who runs the schedule as a whole, as
   --  @_manager_name_@. The supervisor variables name whoever looks after one
   --  tab; this names the person behind the whole schedule, so a message that
   --  is the schedule's own can be signed without naming a tab's supervisor.
   Manager_Name   : Unbounded_String;
   --  the public form, given to people asked to redo it
   Twilio_Sid     : Unbounded_String;
   Twilio_Sender  : Unbounded_String;
   Twilio_Token   : Unbounded_String;

   type Channel_Kind is (By_Email, By_Text);

   --  The two reminders a person can be owed about a date they are down for:
   --  DAYS_BEFORE days before the date, and HOURS_BEFORE hours before the
   --  event itself. They are counted and recorded separately.
   type Reminder_Kind is (Days_Ahead, Hours_Ahead);

   --  The wording of one reminder, from files of fixed name:
   --  message_day_of.txt and text_day_of.txt for the days reminder,
   --  message_on_day.txt and text_on_day.txt for the hours one. Message_Path
   --  looks in the schedule's own folder first and falls back to the shared
   --  one, so a schedule carries only what differs. The tab's name is no
   --  longer part of these names, so a template says @_tab_@ or @_job_@
   --  where it used to spell the tab out. Without the files the built-in
   --  wording is used, as it was before any were given.
   function Reminder_Set
     (Kind : Reminder_Kind; Built_In : Message_Set) return Message_Set
   is
      Suffix : constant String :=
        (if Kind = Days_Ahead then "_day_of" else "_on_day");
      Email  : constant String := "message" & Suffix & ".txt";
      Text   : constant String := "text" & Suffix & ".txt";
   begin
      if not Ada.Directories.Exists (Message_Path (Email)) then
         return Built_In;
      elsif not Ada.Directories.Exists (Message_Path (Text)) then
         --  An email template with no text one: texts use its body, which is
         --  what Messages_From does for a tab that named only the one file.
         return (Email_Text => Reminder_Text.Load (Message_Path (Email)),
                 others     => <>);
      end if;
      return Messages_From (Email, Text);
   end Reminder_Set;

   --  The row with the headings of a schedule tab's special events, or 0 when
   --  it has none. The people are above it.
   function Events_Row (Data : Ada_Lib.Sheet.Grid_Type) return Natural is
   begin
      for Row in 1 .. Ada_Lib.Sheet.Row_Count (Data) loop
         if Ada.Characters.Handling.To_Lower
              (Trim (Ada_Lib.Sheet.Cell (Data, Row, 1))) = "special events"
         then
            return Row;
         end if;
      end loop;
      return 0;
   end Events_Row;

   --  The last row of a schedule tab before its special events.
   --  The row whose first column says Substitutes, or 0 when the tab has
   --  none. The rota is above it, and the rows below hold the people who can
   --  be asked to cover a date nobody signed up for.
   function Substitutes_Row (Data : Ada_Lib.Sheet.Grid_Type) return Natural is
   begin
      for Row in 1 .. Ada_Lib.Sheet.Row_Count (Data) loop
         if Ada.Characters.Handling.To_Lower
              (Trim (Ada_Lib.Sheet.Cell (Data, Row, 1))) = "substitutes"
         then
            return Row;
         end if;
      end loop;
      return 0;
   end Substitutes_Row;

   --  The last row of the rota: everything above the first marker the tab
   --  carries, there being two that can end it and either order allowed.
   function Last_Schedule_Row (Data : Ada_Lib.Sheet.Grid_Type) return Natural
   is
      Events : constant Natural := Events_Row (Data);
      Subs   : constant Natural := Substitutes_Row (Data);
      First  : constant Natural :=
        (if Events = 0 then Subs
         elsif Subs = 0 then Events
         else Natural'Min (Events, Subs));
   begin
      return (if First = 0 then Ada_Lib.Sheet.Row_Count (Data)
              else First - 1);
   end Last_Schedule_Row;
   Dry_Run        : Boolean := False;
   --  --due-now: a dry run keeps to the moment the run is for, instead of
   --  showing each reminder as it will read on the day it goes out. The
   --  showing is what a dry run is usually for -- the wording of a message
   --  weeks off -- but it answers "what will this say?" and never "when will
   --  it go?", so it cannot try DAYS_BEFORE, HOURS_BEFORE or
   --  UNASSIGNED_EARLY_DAYS at all. With this, and the clock moved by
   --  --date-offset and --time-offset, a dry run says what is due at that
   --  moment and nothing else, which is what those three settings decide.
   Due_Now        : Boolean := False;
   --  Whether this run is showing each message as it will read on the day it
   --  goes out, rather than saying what is due at the moment the run is for.
   --  It is the one question the dueness arithmetic in Reminder_Due is not
   --  asked: that answers honestly about the day and hour it is given, and
   --  this says whether the answer is what the run wants.
   function Previewing return Boolean is (Dry_Run and then not Due_Now);
   Once           : Boolean := False;
   --  --test: this run is a test rather than the real thing. The program
   --  does nothing differently for it; it is there for the templates, which
   --  read it as @_test_@ and can keep a line to a test run that way. Kept
   --  apart from --dry-run, which says not to send at all: a test run does
   --  send, to the people on the test schedules.
   Test_Run       : Boolean := False;
   --  The daemon's tell-message.txt for an ordinary run, shared with the
   --  daemon; a test keeps its own beside the program, as Where_To_Write
   --  puts every file a run by hand writes.
   function Tell_File return String is
     (if Test_Run then Where_To_Write (Emailer_Dir & "/tell-message.txt")
      else Emailer_Dir & "/tell-message.txt");
   --  --log: keep a copy of every message that goes out, the emails in
   --  message.html -- a page, because a reminder is HTML and a browser
   --  shows it as the reader saw it -- and the texts in text.log. It
   --  records what was sent, so a dry run, which sends nothing, writes
   --  nothing. --log=DIR puts the two in DIR instead. Not the Options
   --  tab's LOG row, which places the console log of what the program did.
   Log_Messages   : Boolean := False;
   --  --trace: say where in the program each message is being sent from as
   --  it goes out, and which step of a check it is in. It is passed to
   --  Ada_Lib.Trace.Log_Here as its Enable, so the calls stand in every
   --  build and say nothing until this is given. It lives in External_Tools
   --  and is renamed here: curl is where a run stops dead, and one flag
   --  that both this and External_Tools read cannot fall out of step.
   Trace          : Boolean renames External_Tools.Trace;
   --  --date-offset and --time-offset: what this run is to take the date and
   --  the time to be, as a number of days and a time within the day, either
   --  of them negative to go back. They are for trying a schedule out
   --  against dates that have not come: an ordinary run leaves them at zero
   --  and zero, which is the clock itself. Schedule_Dates is told once, at
   --  the end of the command line, and everything that asks the date or the
   --  time asks it.
   Date_Offset    : Integer := 0;
   Time_Offset    : Duration := 0.0;
   --  --tell: read a one-off message from standard input and email it to
   --  everyone on the tabs, once each, then exit. The message is saved in
   --  Tell_File, so --tell-redo can send it again without it being typed
   --  afresh; the two options do the same thing but for where the message
   --  comes from, so only one of them may be given.
   Tell           : Boolean := False;
   Tell_Redo      : Boolean := False;
   --  --tell=NAME and --tell-redo=NAME: the one schedule to tell, by its
   --  Name on the Schedules tab. Empty when either was given on its own,
   --  which asks instead. One field serves both, the two options differing
   --  in where the message comes from and not in who is told. The
   --  name cannot be checked while the command line is read, the schedules
   --  not having been fetched yet, so it is kept as it was written and
   --  looked up once they are known.
   Tell_Schedule  : Unbounded_String;
   --  PRODUCTION on the Scheduler sheet's Options tab: this sheet carries
   --  the real congregation, so a run by hand does not get to mail it
   --  without saying that it means to. The daemon is the run that mails it
   --  as a matter of course, and says so by its own environment.
   Production     : Boolean := False;
   --  --production: yes, this run means the real congregation. Only a run
   --  that is not the daemon needs it, and only against a sheet that says
   --  PRODUCTION.
   Production_Ok  : Boolean := False;
   --  --roll-only: move the dates on and send nothing at all, the command
   --  line's answer to the spreadsheet's own "Roll dates now".
   Roll_Only      : Boolean := False;
   --  --roll-what: the same, but only saying which dates would go and which
   --  would come, leaving the spreadsheet untouched.
   Roll_What      : Boolean := False;
   Interval       : Duration := 600.0;
   Interval_Set   : Boolean := False;   --  INTERVAL row was given
   Fast_Set       : Boolean := False;   --  FAST row was given

   --  How often the program checks, said in whichever unit is honest about
   --  the value. INTERVAL is given in minutes but FAST in seconds, and both
   --  end up here as seconds, so dividing by 60 regardless reported a
   --  20-second cycle as "0 minutes". Anything that is not a whole number of
   --  minutes is said in seconds.
   function Interval_Text return String is
      Seconds : constant Natural := Natural (Interval);
      Minutes : constant Natural := Seconds / 60;
   begin
      if Seconds >= 60 and then Seconds mod 60 = 0 then
         return Trim (Natural'Image (Minutes))
           & (if Minutes = 1 then " minute" else " minutes");
      else
         return Trim (Natural'Image (Seconds))
           & (if Seconds = 1 then " second" else " seconds");
      end if;
   end Interval_Text;
   Log_Path       : Unbounded_String :=
     To_Unbounded_String (Sent_Log.Default_Path);
   App_Password   : Unbounded_String;

   --  The FROM row: the return address for --tell, used instead of
   --  RETURN_ADDRESS. Empty unless the row has a value.
   From_Option    : Unbounded_String;

   --  An option name as written in the sheet, made comparable: capitals,
   --  with hyphens and spaces read as underscores, so "twilio-sid" and
   --  "hours before" are TWILIO_SID and HOURS_BEFORE. People write these
   --  rows by hand, and a space reads as a word break exactly as a hyphen
   --  does, so refusing one and taking the other only looked arbitrary.
   function Option_Key (Name : String) return String is
      Result : String := Ada.Characters.Handling.To_Upper (Name);
   begin
      for C of Result loop
         if C = '-' or else C = ' ' then
            C := '_';
         end if;
      end loop;
      return Result;
   end Option_Key;

   --  "~/x" is $HOME/x; any other path is returned as written.
   function Expand_Home (Path : String) return String is
     (if Path'Length >= 2 and then Path (Path'First .. Path'First + 1) = "~/"
      then Ada.Environment_Variables.Value ("HOME", ".")
           & Path (Path'First + 1 .. Path'Last)
      else Path);

   --  Options that apply to the whole program, and so belong on the
   --  Scheduler sheet's Options tab. Every other option describes one
   --  schedule and belongs on that schedule's own Options tab.
   function Is_Global_Option (Name : String) return Boolean is
     (Name = "INTERVAL" or else Name = "FAST" or else Name = "LOG"
      or else Name = "FROM" or else Name = "TWILIO_SID"
      or else Name = "TWILIO_FROM" or else Name = "FOLDER"
      or else Name = "SHEET_NAME" or else Name = "SYSTEM_EMAIL"
      or else Name = "PRODUCTION");

   --  The values of one option row, from columns B, C, D and E. Most
   --  options have only the first. Those not given are empty. Only the
   --  supervisor rows read column E, because an Options tab written before
   --  they did keeps its own Description column there rather than in F:
   --  widening this to take E in means every other row now has that
   --  description among its values, where nothing looks at it.
   subtype Option_Values is Ada_Lib.Sheet.Value_Array (1 .. 4);

   --  A supervisor row names the person in column B, their email address in
   --  column C, their phone number in column D and, in column E, whether to
   --  write to them by Email, by Text or Both. A Static schedule has one,
   --  the SUPERVISOR row, and a Dynamic schedule one per tab, SUPERVISOR-N;
   --  the columns mean the same in both, so both parse through here. Only the
   --  address is required: a template naming a variable the row leaves out
   --  expands it to nothing.
   procedure Split_Supervisor
     (Name    :     String;
      Values  :     Option_Values;
      Who     : out Unbounded_String;
      Address : out Unbounded_String;
      Phone   : out Unbounded_String;
      Prefers : out Unbounded_String)
   is
      Person : constant String := Trim (To_String (Values (1)));
      Mail   : constant String := Trim (To_String (Values (2)));
      --  The direction marks go before anything looks at the number, so
      --  the stored Phone is clean too: it reaches people as
      --  @_supervisor.phone_@, where an invisible pair would travel on
      --  into the text message.
      Number : constant String :=
        Trim (Without_Direction_Marks (To_String (Values (3))));
      --  Column E as written, for an error message, and folded to lower
      --  case, which is how Wants reads a preference: the sheet may say
      --  Text, text or TEXT.
      Written : constant String := Trim (To_String (Values (4)));
      Choice  : constant String :=
        Ada.Characters.Handling.To_Lower (Written);
      --  Whether Choice asks for a text at all, which takes a number to
      --  send it to. Sms is here because Wants reads it as Text does.
      Texting : constant Boolean :=
        Choice = "text" or else Choice = "sms" or else Choice = "both";
   begin
      if Mail = "" then
         raise Usage_Error with
           Name & " needs the person's name in column B, their email address"
           & " in column C and their phone number in column D; column C is"
           & " empty";
      elsif not Looks_Like_Address (Mail) then
         raise Usage_Error with
           Name & " needs an email address in column C, not """ & Mail & """";
      elsif Number /= "" and then not Looks_Like_Phone (Number) then
         raise Usage_Error with
           Name & " needs a phone number in column D, not """ & Number & """";
      elsif not (Choice = "" or else Choice = "email" or else Texting) then
         --  Checked here rather than left to Wants, which answers email to
         --  anything it does not know. That is the right answer for a
         --  volunteer's own cell, their row and their reminder, but this
         --  row is part of the Options tab, where every other misspelling
         --  is caught before the first message goes out. None is not
         --  offered: the row exists to have somebody told, and a schedule
         --  that wants nobody told leaves it out, which tells ALERT_EMAIL.
         raise Usage_Error with
           Name & " needs Email, Text or Both in column E, saying how to"
           & " write to them, not """ & Written & """. Leave it empty for"
           & " email";
      elsif Texting and then Number = "" then
         raise Usage_Error with
           Name & " says """ & Written & """ in column E, so it needs the"
           & " number to text in column D";
      end if;
      Who     := To_Unbounded_String (Person);
      Address := To_Unbounded_String (Mail);
      Phone   := To_Unbounded_String (Number);
      Prefers := To_Unbounded_String (Choice);
   end Split_Supervisor;

   --  Whether Name is TAB_ and a number, as in TAB_1.
   function Is_Tab_Option (Name : String) return Boolean is
     (Name'Length in 5 .. 8
      and then Name (Name'First .. Name'First + 3) = "TAB_"
      and then (for all C of Name (Name'First + 4 .. Name'Last) =>
                  C in '0' .. '9'));

   --  SUPERVISOR_1, SUPERVISOR_2 and so on, one per watched tab.
   function Is_Supervisor_Option (Name : String) return Boolean is
     (Name'Length in 12 .. 15
      and then Name (Name'First .. Name'First + 10) = "SUPERVISOR_"
      and then (for all C of Name (Name'First + 11 .. Name'Last) =>
                  C in '0' .. '9'));

   --  Every name an Options tab may use. Apply_Option tests this before it
   --  looks at the value, because a row with no value returns from there
   --  without the name being compared to anything: that is how
   --  substitue_column and subsitue_date sat in a sheet unread, which is
   --  what the Options loop says must not happen. Each name here must have
   --  a branch in Apply_Option, and each branch a name here; either on its
   --  own raises Usage_Error rather than going quiet.
   function Known_Option (Name : String) return Boolean is
     (Is_Tab_Option (Name) or else Is_Supervisor_Option (Name)
      or else Name = "AGE_WEEKS" or else Name = "ALERT_EMAIL"
      or else Name = "ALERT_TEXT" or else Name = "CONSENT_COLUMN"
      or else Name = "DAYS_BEFORE" or else Name = "EMAILER_COLUMN"
      or else Name = "EMAIL_COLUMN" or else Name = "FAST"
      or else Name = "FIRST_DATE_COLUMN" or else Name = "FIRST_JOB_COLUMN"
      or else Name = "FOLDER" or else Name = "FROM"
      or else Name = "HEARTBEAT" or else Name = "HOURS_BEFORE"
      or else Name = "INTERVAL" or else Name = "LOG"
      or else Name = "MANAGER_NAME" or else Name = "MESSAGE_FOLDER"
      or else Name = "NAME_COLUMN" or else Name = "NOTIFY_START"
      or else Name = "NUMBER_TABS" or else Name = "PHONE_COLUMN"
      or else Name = "PREFER_COLUMN" or else Name = "PRODUCTION"
      or else Name = "RESPONSES"
      or else Name = "RETURN_ADDRESS" or else Name = "SHEET_NAME"
      or else Name = "STATUS_TAB"
      or else Name = "SUBSTITUTE_COLUMN" or else Name = "SUBSTITUTE_DATE"
      or else Name = "SUBSTITUTE_EMAIL" or else Name = "SUBSTITUTE_TEXT"
      or else Name = "SUPERVISOR" or else Name = "SYSTEM_EMAIL"
      or else Name = "TAB" or else Name = "TEMPLATE_FILE"
      or else Name = "TWILIO_FROM" or else Name = "TWILIO_SID"
      or else Name = "UNASSIGNED" or else Name = "UNASSIGNED_EARLY"
      or else Name = "UNASSIGNED_EARLY_DAYS"
      or else Name = "UNASSIGNED_EARLY_EMAIL"
      or else Name = "UNASSIGNED_EARLY_TEXT" or else Name = "UNASSIGNED_EMAIL"
      or else Name = "UNASSIGNED_TEXT" or else Name = "URL");

   --  A tab row names the tab in column B and nothing else. Columns C and D
   --  once named template files for that tab alone; nothing has read them
   --  for some time, so a sheet that still fills them is asking for
   --  something the program does not do, and says so rather than going
   --  quiet about it. Column E is not tested: only the supervisor rows read
   --  it, and an Options tab written before they did keeps its Description
   --  column there rather than in F, so a tab row on one of those sheets
   --  has the row's own description sitting in E.
   procedure Reject_Tab_Files (Name : String; Values : Option_Values) is
   begin
      if Trim (To_String (Values (2))) /= ""
        or else Trim (To_String (Values (3))) /= ""
      then
         raise Usage_Error with
           Name & " names the tab and nothing else, so columns C and D must"
           & " be empty. A tab's reminders come from the schedule's template"
           & " folder, not from files named here";
      end if;
   end Reject_Tab_Files;

   --  Apply one option row from an Options tab: column A names the option
   --  (see Option_Key) and Values are the columns after it. A row with a
   --  blank first value is ignored. Global says whether the row is on the
   --  Scheduler sheet (true) or on a schedule's own sheet (false).
   --  The longest lead HOURS_BEFORE may ask for. A reminder counted in
   --  hours is the one sent before the event itself; anything further out is
   --  what DAYS_BEFORE is for, so a week is already past generous and no
   --  schedule here asks for more than four hours.
   --
   --  The ceiling is here to catch a number typed with extra digits.
   --  Natural'Value takes one happily, and Hours_Reminder_Due then
   --  multiplies it by 60: above Integer'Last / 60, that is 35_791_394, the
   --  multiplication raises Constraint_Error in the middle of a run, where
   --  the message names neither the row nor the sheet it came from. A bad
   --  option belongs where every other bad option is caught, at the start.
   Most_Hours_Before : constant := 7 * 24;

   procedure Apply_Option
     (Name : String; Values : Option_Values; Global : Boolean)
   is
      Value : constant String := Trim (To_String (Values (1)));
   begin
      --  A row with nothing in its first column is not an option at all:
      --  sheets are written by hand and a blank line between groups of
      --  rows is ordinary. Asked before the name is judged, or every such
      --  line would be an unknown option.
      if Name = "" then
         return;
      end if;

      --  The name before the value: an empty value returns just below
      --  without reaching any test of the name, so a misspelt row would
      --  otherwise pass unread for as long as nobody filled it in.
      if not Known_Option (Name) then
         raise Usage_Error with "unknown option in the Options tab: " & Name;
      end if;
      if Value = "" then
         return;
      elsif Name = "TEMPLATE_FILE"
        and then Ada.Strings.Fixed.Index (Value, ":") /= 0
      then
         raise Usage_Error with
           Name & " has its values in separate columns now, B, C and D, not"
           & " separated by colons as in """ & Value & """";
      elsif Global and then not Is_Global_Option (Name) then
         raise Usage_Error with
           Name & " belongs on each schedule's Options tab, not the"
           & " Scheduler sheet's";
      elsif not Global and then Is_Global_Option (Name) then
         raise Usage_Error with
           Name & " belongs on the Scheduler sheet's Options tab, not a"
           & " schedule's";
      elsif Name = "URL" then
         Url := To_Unbounded_String (Value);
      elsif Name = "NAME_COLUMN" then
         Name_Column := Sheet_Columns.To_Column (Value);
      elsif Name = "EMAIL_COLUMN" or else Name = "EMAILER_COLUMN" then
         Email_Column := Sheet_Columns.To_Column (Value);
      elsif Name = "FIRST_DATE_COLUMN" then
         Date_Column := Sheet_Columns.To_Column (Value);
      elsif Name = "FIRST_JOB_COLUMN" then
         Job_Column := Sheet_Columns.To_Column (Value);
      elsif Name = "DAYS_BEFORE" then
         begin
            Days_Before := Natural'Value (Value);
         exception
            when Constraint_Error =>
               raise Usage_Error with
                 "DAYS_BEFORE must be a whole number of days, not """
                 & Value & """";
         end;
      elsif Name = "HOURS_BEFORE" then
         begin
            Hours_Before := Natural'Value (Value);
         exception
            when Constraint_Error =>
               raise Usage_Error with
                 "HOURS_BEFORE must be a whole number of hours, not """
                 & Value & """";
         end;
         if Hours_Before > Most_Hours_Before then
            raise Usage_Error with
              "HOURS_BEFORE is" & Natural'Image (Hours_Before)
              & " hours, which is more than the"
              & Natural'Image (Most_Hours_Before)
              & " a reminder before the event is for. Days ahead of it is"
              & " what DAYS_BEFORE sends";
         end if;
      elsif Name = "RETURN_ADDRESS" then
         Return_Address := To_Unbounded_String (Value);
      elsif Name = "TEMPLATE_FILE" then
         Template := Messages_From (Value, Trim (To_String (Values (2))));
      elsif Name = "NUMBER_TABS" then
         begin
            Number_Tabs := Positive'Value (Value);
            if Single_Tab and then Number_Tabs /= 1 then
               raise Usage_Error with
                 "TAB names the only tab, so NUMBER-TABS cannot be"
                 & Number_Tabs'Image & "; number the tabs TAB-1, TAB-2 and"
                 & " so on instead";
            end if;
         exception
            when Constraint_Error =>
               raise Usage_Error with
                 "NUMBER_TABS needs a whole number of tabs, 1 or more, not """
                 & Value & """";
         end;
      elsif Name = "TAB" then
         --  The only tab, as SUPERVISOR names the only supervisor. Several
         --  tabs are numbered: TAB-1, TAB-2 and so on, with NUMBER-TABS
         --  saying how many.
         if Single_Tab then
            raise Usage_Error with "TAB is given more than once";
         elsif not Tab_Specs.Is_Empty then
            raise Usage_Error with
              "TAB names the only tab, so it cannot be mixed with TAB-1,"
              & " TAB-2 and so on";
         elsif Number_Tabs > 1 then
            raise Usage_Error with
              "TAB names the only tab, but NUMBER-TABS is" & Number_Tabs'Image
              & "; number the tabs TAB-1, TAB-2 and so on instead";
         end if;
         Reject_Tab_Files (Name, Values);
         Single_Tab := True;
         Number_Tabs := 1;
         Tab_Specs.Append
           (Tab_Spec'(Number => 1, Name => To_Unbounded_String (Value)));
      elsif Is_Supervisor_Option (Name) then
         if Mode_Folder = "static" then
            raise Usage_Error with
              Name & " is for a Dynamic schedule, which numbers its tabs. A"
              & " Static schedule reads one tab, so it has a single"
              & " SUPERVISOR row";
         elsif Single_Supervisor then
            raise Usage_Error with
              Name & " cannot be mixed with SUPERVISOR, which names the only"
              & " supervisor";
         end if;
         declare
            Number  : constant Natural :=
              Natural'Value (Name (Name'First + 11 .. Name'Last));
            Who     : Unbounded_String;
            Address : Unbounded_String;
            Phone   : Unbounded_String;
            Prefers : Unbounded_String;
         begin
            if Number = 0 then
               raise Usage_Error with "tabs are numbered from SUPERVISOR-1";
            elsif (for some Spec of Supervisor_Specs =>
                     Spec.Number = Number)
            then
               raise Usage_Error with Name & " is given more than once";
            end if;
            Split_Supervisor (Name, Values, Who, Address, Phone, Prefers);
            Supervisor_Specs.Append
              (Supervisor_Spec'(Number  => Number,
                                Name    => Who,
                                Address => Address,
                                Phone   => Phone,
                                Prefers => Prefers));
         end;
      elsif Is_Tab_Option (Name) then
         declare
            Number : constant Natural :=
              Natural'Value (Name (Name'First + 4 .. Name'Last));
         begin
            if Single_Tab then
               raise Usage_Error with
                 Name & " cannot be mixed with TAB, which names the only tab";
            elsif Number = 0 then
               raise Usage_Error with "tabs are numbered from TAB-1";
            elsif (for some Spec of Tab_Specs => Spec.Number = Number) then
               raise Usage_Error with Name & " is given more than once";
            end if;
            Reject_Tab_Files (Name, Values);
            Tab_Specs.Append
              (Tab_Spec'(Number => Number,
                         Name   => To_Unbounded_String (Value)));
         end;
      elsif Name = "PHONE_COLUMN" then
         Phone_Column := Sheet_Columns.To_Column (Value);
      elsif Name = "CONSENT_COLUMN" then
         Consent_Column := Sheet_Columns.To_Column (Value);
      elsif Name = "PREFER_COLUMN" then
         Prefer_Column := Sheet_Columns.To_Column (Value);
      elsif Name = "RESPONSES" then
         Responses_Url := To_Unbounded_String (Value);
      elsif Name = "MANAGER_NAME" then
         Manager_Name := To_Unbounded_String (Value);
      elsif Name = "MESSAGE_FOLDER" then
         --  Checked here rather than left to fall back quietly on the shared
         --  wording: a folder named and not found is a mistake in the sheet.
         if Folder /= Null_Unbounded_String
           and then not Ada.Directories.Exists
                          (To_String (Folder) & "/"
                           & To_String (Mode_Folder) & "/" & Value)
         then
            raise Usage_Error with
              "MESSAGE_FOLDER names " & To_String (Folder) & "/"
              & To_String (Mode_Folder) & "/" & Value
              & ", which is not there";
         end if;
         Message_Folder := To_Unbounded_String (Value);
      elsif Name = "TWILIO_SID" then
         Twilio_Sid := To_Unbounded_String (Value);
      elsif Name = "TWILIO_FROM" then
         Twilio_Sender := To_Unbounded_String (Value);
      elsif Name = "ALERT_EMAIL" then
         if not Looks_Like_Address (Value) then
            raise Usage_Error with
              "ALERT_EMAIL needs an email address, not """ & Value & """";
         end if;
         Alert_Address := To_Unbounded_String (Value);
      elsif Name = "ALERT_TEXT" then
         declare
            Number : constant String := Twilio_Sms.To_E164 (Value);
         begin
            if Number = "" then
               raise Usage_Error with
                 "ALERT_TEXT needs a phone number, not """ & Value & """";
            end if;
            Alert_Phone := To_Unbounded_String (Number);
         end;
      elsif Name = "SUPERVISOR" then
         --  The only supervisor, for a schedule that watches one tab: every
         --  Static schedule, and a Dynamic one whose Options tab names its
         --  single tab with a bare TAB row. A schedule that watches several
         --  tabs numbers them: SUPERVISOR-1, SUPERVISOR-2 and so on.
         declare
            Who     : Unbounded_String;
            Address : Unbounded_String;
            Phone   : Unbounded_String;
            Prefers : Unbounded_String;
         begin
            if Single_Supervisor then
               raise Usage_Error with "SUPERVISOR is given more than once";
            elsif not Supervisor_Specs.Is_Empty then
               raise Usage_Error with
                 "SUPERVISOR names the only supervisor, so it cannot be"
                 & " mixed with SUPERVISOR-1, SUPERVISOR-2 and so on";
            end if;
            Single_Supervisor := True;
            Split_Supervisor (Name, Values, Who, Address, Phone, Prefers);
            --  Stored as the first tab's, which is the only tab here, so
            --  the rest of the program needs no special case.
            Supervisor_Specs.Append
              (Supervisor_Spec'(Number  => 1,
                                Name    => Who,
                                Address => Address,
                                Phone   => Phone,
                                Prefers => Prefers));
         end;
      elsif Name = "STATUS_TAB" then
         Status_Tab := To_Unbounded_String (Value);
      elsif Name = "AGE_WEEKS" then
         --  How many weeks of passed dates a Dynamic tab keeps. The program
         --  drops the columns older than that once a day, after sending.
         declare
            Weeks : Integer;
         begin
            Weeks := Integer'Value (Value);
            if Weeks < 1 then
               raise Constraint_Error;
            end if;
            Age_Weeks := Weeks;
         exception
            when others =>
               raise Usage_Error with
                 "AGE_WEEKS, the weeks of passed dates a schedule keeps,"
                 & " needs a whole number of one or more, not """
                 & Value & """";
         end;
      elsif Name = "UNASSIGNED" then
         raise Usage_Error with
           "UNASSIGNED is now two rows: UNASSIGNED_EMAIL for the email file"
           & " and UNASSIGNED_TEXT for the text file";
      elsif Name = "UNASSIGNED_EMAIL" then
         Unassigned.Email_Text := Reminder_Text.Load (Message_Path (Value));
         Has_Unassigned := True;
      elsif Name = "UNASSIGNED_TEXT" then
         Unassigned.Text_Text := Reminder_Text.Load (Message_Path (Value));
         Unassigned.Has_Text := True;
      elsif Mode_Folder = "static"
        and then (Name = "UNASSIGNED_EARLY"
                  or else Name = "UNASSIGNED_EARLY_DAYS")
      then
         --  A Static schedule's jobs recur weekly and its notices go out at
         --  DAYS_BEFORE, so there is no separate lead time to set. The
         --  UNASSIGNED_EARLY_EMAIL and _TEXT templates are still used: they
         --  are what everyone on the schedule is told when a job has no box
         --  ticked. UNASSIGNED_EARLY_DAYS applies to Dynamic schedules only.
         null;
      elsif Name = "UNASSIGNED_EARLY" then
         raise Usage_Error with
           "UNASSIGNED_EARLY is now three rows: UNASSIGNED_EARLY_DAYS for the"
           & " number of days, UNASSIGNED_EARLY_EMAIL for the email file and"
           & " UNASSIGNED_EARLY_TEXT for the text file";
      elsif Name = "UNASSIGNED_EARLY_DAYS" then
         begin
            Early_Days := Natural'Value (Value);
         exception
            when Constraint_Error =>
               raise Usage_Error with
                 "UNASSIGNED_EARLY_DAYS needs a whole number of days, not """
                 & Value & """";
         end;
      elsif Mode_Folder = "static"
        and then (Name = "SUBSTITUTE_EMAIL" or else Name = "SUBSTITUTE_TEXT"
                  or else Name = "SUBSTITUTE_COLUMN"
                  or else Name = "SUBSTITUTE_DATE")
      then
         --  A Static schedule's jobs recur weekly and have no dates to
         --  cover, so there is nothing a substitute could be asked to take.
         raise Usage_Error with
           Name & " is for Dynamic schedules, which have dates nobody may"
           & " have signed up for; a Static schedule's jobs recur weekly";
      elsif Name = "SUBSTITUTE_EMAIL" then
         Substitute.Email_Text := Reminder_Text.Load (Message_Path (Value));
         Has_Substitute := True;
      elsif Name = "SUBSTITUTE_TEXT" then
         Substitute.Text_Text := Reminder_Text.Load (Message_Path (Value));
         Substitute.Has_Text := True;
      elsif Name = "SUBSTITUTE_COLUMN" then
         Substitute_Column := Natural (Sheet_Columns.To_Column (Value));
      elsif Name = "SUBSTITUTE_DATE" then
         Substitute_Date := Natural (Sheet_Columns.To_Column (Value));
      elsif Name = "UNASSIGNED_EARLY_EMAIL" then
         Early.Email_Text := Reminder_Text.Load (Message_Path (Value));
         Has_Early := True;
      elsif Name = "UNASSIGNED_EARLY_TEXT" then
         Early.Text_Text := Reminder_Text.Load (Message_Path (Value));
         Early.Has_Text := True;
      elsif Name = "HEARTBEAT" then
         begin
            Heartbeat_Days := Positive'Value (Value);
         exception
            when Constraint_Error =>
               raise Usage_Error with "HEARTBEAT needs a whole number of days";
         end;
      elsif Name = "PRODUCTION" then
         declare
            Said : constant String := Ada.Characters.Handling.To_Lower (Value);
         begin
            if Said = "true" or else Said = "yes" then
               Production := True;
            elsif Said = "false" or else Said = "no" then
               Production := False;
            else
               --  Not read as off, unlike the other yes/no rows: this one
               --  decides whether a hand run may mail the congregation, and
               --  a mistyped value that quietly left the guard down would be
               --  worse than a run that stops and says so.
               raise Usage_Error with
                 "PRODUCTION must be yes or no, not """ & Value & """";
            end if;
         end;
      elsif Name = "NOTIFY_START" then
         Notify_Start :=
           Ada.Characters.Handling.To_Lower (Value) = "true"
           or else Ada.Characters.Handling.To_Lower (Value) = "yes";
      elsif Name = "INTERVAL" then
         begin
            Interval := 60.0 * Duration (Positive'Value (Value));
            Interval_Set := True;
         exception
            when Constraint_Error =>
               raise Usage_Error with
                 "INTERVAL needs a whole number of minutes, not """
                 & Value & """";
         end;
      elsif Name = "FAST" then
         begin
            Interval := Duration (Positive'Value (Value));
            Fast_Set := True;
         exception
            when Constraint_Error =>
               raise Usage_Error with
                 "FAST needs a whole number of seconds, not """ & Value & """";
         end;
      elsif Name = "LOG" then
         Log_Path := To_Unbounded_String (Expand_Home (Value));
      elsif Name = "FOLDER" then
         Folder := To_Unbounded_String (Expand_Home (Value));
      elsif Name = "FROM" then
         From_Option := To_Unbounded_String (Value);
      elsif Name = "SHEET_NAME" then
         Sheet_Name := To_Unbounded_String (Value);
      elsif Name = "SYSTEM_EMAIL" then
         if not Looks_Like_Address (Value) then
            raise Usage_Error with
              "SYSTEM_EMAIL needs an email address, not """ & Value & """";
         end if;
         System_Address := To_Unbounded_String (Value);
      else
         --  Known_Option let it through, so the two have drifted apart.
         raise Usage_Error with
           Name & " is a known option that nothing here applies";
      end if;
   end Apply_Option;

   --  Apply every row of the Options tab of the spreadsheet at Sheet_Url.
   --  Its first row may be a heading whose column A says "Option".
   --
   --  The tab is an Ada_Lib.Sheet.Lookup table: the names are in column A
   --  and the values from column B, which is said once in Open rather than
   --  written into each read. Its Each_Row reads the whole tab in one
   --  request and hands the rows over in the order they appear, which is
   --  what this needs and what reading it a name at a time would not give:
   --  End Options has to stop the rest, and a name that is not an option
   --  has to be seen to be refused.
   procedure Read_Options (Sheet_Url : String; Global : Boolean) is
      use Ada_Lib.Sheet;

      Tab      : Handle_Type;
      Options  : Lookup.Table_Type;

      --  Set by the End Options row. Each_Row goes on calling One_Row to
      --  the end of the tab, so the rows below it are passed over here
      --  rather than by leaving the loop.
      Ended    : Boolean := False;

      procedure One_Row (Name : String; Values : Value_Array) is
         Key : constant String := Option_Key (Trim (Name));
      begin
         if Ended then
            return;
         end if;

         --  Nothing below a row whose first column says End Options is an
         --  option: a list the sheet keeps for a dropdown of its own, say.
         --  Above it every row must be one, so that a misspelled name is
         --  caught instead of quietly doing nothing.
         if Key = "END_OPTIONS" then
            Ended := True;
         elsif Key /= "OPTION" then
            Apply_Option (Name => Key, Values => Values, Global => Global);
         end if;
      end One_Row;

   begin
      Tab.Open (Sheet_Url, "Options");
      Options.Open (Tab, Name_Column => "A", Value_Column => 2);
      Options.Each_Row (One_Row'Access, Count => Option_Values'Length);
   end Read_Options;

   --  The Scheduler sheet named on the command line.
   Scheduler_Url : Unbounded_String;

   procedure Parse_Command_Line is
      Count : Natural := 0;

      --  Whether Argument is Name, alone or followed by =value.
      function Matches (Argument, Name : String) return Boolean is
        (Argument'Length >= Name'Length
         and then Argument (Argument'First .. Argument'First + Name'Length - 1)
                    = Name
         and then (Argument'Length = Name'Length
                   or else Argument (Argument'First + Name'Length) = '='));

      --  What follows the equals sign. The value is part of the one
      --  argument rather than the next one, which is worth saying plainly
      --  to anybody who writes it the other way.
      function Value_Of (Argument, Name : String) return String is
      begin
         if Argument'Length = Name'Length then
            raise Usage_Error with
              Name & " takes a value, written " & Name & "=...";
         end if;
         return Argument (Argument'First + Name'Length + 1 .. Argument'Last);
      end Value_Of;

      --  The schedule named by --tell=NAME or --tell-redo=NAME. Both are
      --  read the same way and into the same place: which schedule is told
      --  has nothing to do with where the message was read from.
      procedure Named_Schedule (Argument, Name : String) is
      begin
         Tell_Schedule :=
           To_Unbounded_String (Trim (Value_Of (Argument, Name)));
         if Tell_Schedule = Null_Unbounded_String then
            raise Usage_Error with
              Name & "= needs a schedule's name after it, or give " & Name
              & " on its own to be asked which schedules to tell";
         end if;
      end Named_Schedule;

      --  A whole number, with a sign of its own or without.
      function Whole (Name, Text : String) return Integer is
         Digits_From : constant Natural :=
           (if Text'Length > 0
              and then (Text (Text'First) = '-'
                        or else Text (Text'First) = '+')
            then Text'First + 1 else Text'First);
      begin
         if Digits_From > Text'Last then
            raise Usage_Error with Name & " needs a number of days";
         end if;
         for I in Digits_From .. Text'Last loop
            if Text (I) not in '0' .. '9' then
               raise Usage_Error with
                 Name & ": " & Text & " is not a number of days";
            end if;
         end loop;
         return Integer'Value (Text);
      exception
         when Constraint_Error =>
            raise Usage_Error with Name & ": " & Text & " is too large";
      end Whole;

      --  A time within the day, written H, H:MM or H:MM:SS, with a leading
      --  minus to go back. The first part is hours whichever way it is
      --  written, so --time-offset=4 is four hours on.
      function Span (Name, Text : String) return Duration is
         Scale    : constant array (1 .. 3) of Duration :=
           (3600.0, 60.0, 1.0);
         Negative : constant Boolean :=
           Text'Length > 0 and then Text (Text'First) = '-';
         Rest     : constant String :=
           (if Text'Length > 0
              and then (Negative or else Text (Text'First) = '+')
            then Text (Text'First + 1 .. Text'Last)
            else Text);
         Total    : Duration := 0.0;
         First    : Natural := Rest'First;
         Part     : Natural := 0;

         procedure Complain is
         begin
            raise Usage_Error with
              Name & ": " & Text & " is not a time; write H, H:MM or H:MM:SS";
         end Complain;

      begin
         if Rest'Length = 0 then
            Complain;
         end if;
         --  One past the end closes the last part, so each is taken the
         --  same way whether a colon or the end of the text ends it.
         for I in Rest'First .. Rest'Last + 1 loop
            if I > Rest'Last or else Rest (I) = ':' then
               Part := Part + 1;
               if Part > Scale'Last or else I = First then
                  Complain;
               end if;
               Total := Total
                 + Duration (Natural'Value (Rest (First .. I - 1)))
                   * Scale (Part);
               First := I + 1;
            elsif Rest (I) not in '0' .. '9' then
               Complain;
            end if;
         end loop;
         return (if Negative then -Total else Total);
      exception
         when Constraint_Error =>
            raise Usage_Error with Name & ": " & Text & " is too long a time";
      end Span;

      --  Everything to be read as an argument, the command line first.
      package Words is new
        Ada.Containers.Indefinite_Vectors (Positive, String);
      Arguments : Words.Vector;

      --  Where the environment's words start in that list, so that what
      --  goes wrong in one can be told from what goes wrong in the other.
      --  Zero when none were taken.
      From_Env  : Natural := 0;

      --  Whether the command line asked for anything itself. The Scheduler
      --  URL is not an option and does not count: naming the sheet is not
      --  saying how the run should behave.
      Asked     : Boolean := False;

   begin
      --  The command line carries only how this run behaves and the one
      --  argument naming the Scheduler sheet. The program-wide settings are
      --  read from that sheet's Options tab; the schedules it lists are
      --  read later, by Read_Schedules.
      for I in 1 .. Ada.Command_Line.Argument_Count loop
         declare
            A : constant String := Ada.Command_Line.Argument (I);
         begin
            Arguments.Append (A);
            if A'Length > 1 and then A (A'First) = '-' then
               Asked := True;
            end if;
         end;
      end loop;

      --  EMAILER_OPTIONS says what to do when nothing on the command line
      --  does: a daemon started by launchd is given no arguments at all, so
      --  this is the only way to tell that run anything. An option typed on
      --  the command line puts the whole of it aside rather than adding to
      --  it, so that what was typed is what happens and a setting left in
      --  the environment cannot quietly join in. The words are separated by
      --  blanks and nothing else: no quoting, and so no option whose value
      --  holds a blank.
      if not Asked then
         declare
            Setting : constant String :=
              Ada.Environment_Variables.Value ("EMAILER_OPTIONS", "");
            First   : Natural := 0;

            procedure Take_Word (Word : String) is
            begin
               if Word (Word'First) /= '-' then
                  raise Usage_Error with
                    "EMAILER_OPTIONS holds options only, not " & Word
                    & ": the Scheduler sheet is named on the command line";
               end if;
               if From_Env = 0 then
                  From_Env := Arguments.Last_Index + 1;
               end if;
               Arguments.Append (Word);
            end Take_Word;

         begin
            for I in Setting'First .. Setting'Last + 1 loop
               if I > Setting'Last
                 or else Setting (I) = ' '
                 or else Setting (I) = ASCII.HT
               then
                  if First /= 0 then
                     Take_Word (Setting (First .. I - 1));
                     First := 0;
                  end if;
               elsif First = 0 then
                  First := I;
               end if;
            end loop;
         end;
      end if;

      for I in Arguments.First_Index .. Arguments.Last_Index loop
         declare
            A : constant String := Arguments (I);
         begin
            if A = "--dry-run" then
               Dry_Run := True;
            elsif A = "--due-now" then
               Due_Now := True;
            elsif A = "--once" then
               Once := True;
            elsif A = "--test" then
               Test_Run := True;
            elsif A = "--trace" then
               Trace := True;
            elsif A = "--log" then
               Log_Messages := True;
            elsif Matches (A, "--log") then
               Log_Messages := True;
               Log_Dir := To_Unbounded_String
                            (Expand_Home (Value_Of (A, "--log")));
               if Log_Dir = Null_Unbounded_String then
                  raise Usage_Error with
                    "--log= needs a directory after it, or give --log on"
                    & " its own to write beside the other files";
               end if;
            elsif Matches (A, "--date-offset") then
               Date_Offset := Whole ("--date-offset",
                                     Value_Of (A, "--date-offset"));
            elsif Matches (A, "--time-offset") then
               Time_Offset := Span ("--time-offset",
                                    Value_Of (A, "--time-offset"));
            elsif A = "--roll-only" then
               Roll_Only := True;
               Once := True;
            elsif A = "--roll-what" then
               Roll_Only := True;
               Roll_What := True;
               Dry_Run := True;
               Once := True;
            elsif A = "--production" then
               Production_Ok := True;
            elsif A = "--tell" then
               Tell := True;
            elsif Matches (A, "--tell") then
               Tell := True;
               Named_Schedule (A, "--tell");
            elsif A = "--tell-redo" then
               Tell_Redo := True;
            elsif Matches (A, "--tell-redo") then
               Tell_Redo := True;
               Named_Schedule (A, "--tell-redo");
            elsif A = "-h" or else A = "--help" then
               raise Help_Wanted;
            elsif A'Length > 1 and then A (A'First) = '-' then
               raise Usage_Error with "unknown option " & A;
            elsif Count = 1 then
               raise Usage_Error with "too many arguments";
            else
               Count := Count + 1;
               Scheduler_Url := To_Unbounded_String (A);
            end if;
         exception
            when E : Usage_Error =>
               if From_Env /= 0 and then I >= From_Env then
                  raise Usage_Error with
                    "EMAILER_OPTIONS: " & Exception_Message (E);
               end if;
               raise;
         end;
      end loop;

      if From_Env /= 0 then
         --  Said out loud: a run behaving unlike the command line it was
         --  given should say where the rest of its instructions came from.
         Log ("took its options from EMAILER_OPTIONS: "
              & Ada.Environment_Variables.Value ("EMAILER_OPTIONS", ""));
      end if;

      --  --tell and --tell-redo are only ever run by hand, never by the
      --  daemon, so what they write belongs beside the program, not in the
      --  daemon's ~/.emailer: a hand run writing there could tell the daemon
      --  a reminder had gone out when it had not. The sent log and the saved
      --  message already follow that rule; a --log=DIR naming ~/.emailer, as
      --  run-emailer.sh passes for the daemon, is the one thing that could
      --  still put the sent copy there, so it is dropped and the copy kept
      --  beside the program like the rest.
      if (Tell or else Tell_Redo)
        and then Log_Dir /= Null_Unbounded_String
      then
         Log ("--tell writes beside the program, not into "
              & To_String (Log_Dir));
         Log_Dir := Null_Unbounded_String;
      end if;

      if Count < 1 then
         raise Usage_Error with "expected the Scheduler spreadsheet URL";
      end if;

      --  Before anything asks the date: from here on, what the program takes
      --  now to be is what these two say, and an ordinary run says nothing,
      --  having left them at zero and zero. A run that is pretending says so
      --  in the log, so that nobody reads its dates as the real ones.
      Schedule_Dates.Set_Now_Offset (Date_Offset, Time_Offset);
      if Date_Offset /= 0 or else Time_Offset /= 0.0 then
         Log ("running as though it were "
              & Ada.Calendar.Formatting.Image
                  (Schedule_Dates.Now,
                   Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset)
              & ", not the time now");
      end if;

      if Roll_Only and then (Tell or else Tell_Redo) then
         raise Usage_Error with
           (if Roll_What then "--roll-what" else "--roll-only")
           & " sends nothing, so it cannot be used with "
           & (if Tell then "--tell" else "--tell-redo");
      end if;
      if Tell and then Tell_Redo then
         raise Usage_Error with
           "--tell reads the message and --tell-redo sends the one already"
           & " in " & Tell_File & "; give one or the other";
      end if;

      Read_Options (To_String (Scheduler_Url), Global => True);

      if Interval_Set and then Fast_Set then
         raise Usage_Error with
           "the Options tab gives both INTERVAL and FAST; use one";
      end if;

      --  Every message signs in as this one account and is sent from it, so
      --  without it there is nothing to send as. Asked for here, while the
      --  Scheduler sheet is the thing being read, rather than at the first
      --  send, which is after the program has said it started.
      if System_Address = Null_Unbounded_String then
         raise Usage_Error with
           "the Scheduler sheet's Options tab needs a system-email row:"
           & " the address every message is sent from, and the account"
           & " GMAIL_APP_PASSWORD belongs to";
      end if;
   exception
      when E : Ada_Lib.Sheet.Sheet_Error =>
         raise Usage_Error with
           "Scheduler sheet: " & Exception_Message (E);
   end Parse_Command_Line;

   --  How a schedule is laid out. Dynamic: date columns that slide forward,
   --  rolled by Roll_Dates. Static: one column per job; the job's own
   --  tab gives its description and the day of the week it is done.
   type Schedule_Mode is (Dynamic, Static);

   --  Check the settings just read for one schedule, and turn its TAB_N
   --  rows into the tabs to watch.
   procedure Finish_Schedule_Settings (Mode : Schedule_Mode) is
      --  One pair of reminders for the whole schedule. The TAB-N rows' own
      --  template columns are no longer read: the files are found by name.
      Day_Of : constant Message_Set := Reminder_Set (Days_Ahead, Template);
      On_Day : constant Message_Set := Reminder_Set (Hours_Ahead, Template);
   begin
      --  FROM replaces the sheet's return address for one-off --tell runs.
      if Tell and then From_Option /= Null_Unbounded_String then
         Return_Address := From_Option;
      end if;

      if not Looks_Like_Address (To_String (Return_Address)) then
         raise Usage_Error with
           "RETURN_ADDRESS is not an email address: """
           & To_String (Return_Address) & """";
      end if;

      if Mode = Static then
         if Job_Column = 0 then
            raise Usage_Error with
              "a Static schedule's Options tab needs a FIRST_JOB_COLUMN row";
         elsif Days_Before > 6 then
            raise Usage_Error with
              "DAYS_BEFORE must be 0 to 6 in a Static schedule, whose jobs"
              & " repeat every week";
         end if;
      end if;

      if Days_Before = 0 and then Hours_Before = 0 then
         raise Usage_Error with
           "DAYS_BEFORE and HOURS_BEFORE are both zero, so no reminder would"
           & " ever be sent: give at least one of them";
      end if;

      if Mode = Static and then Number_Tabs = 0 and then Tab_Specs.Is_Empty
      then
         --  No tabs named: watch the one called Schedule.
         Tabs.Append (Tab_Setting'(Name       =>
                                     To_Unbounded_String ("Schedule"),
                                   Template   => Day_Of,
                                   Template_On_Day => On_Day,
                                   Supervisor => Null_Unbounded_String,
                                   Supervisor_Name =>
                                     Null_Unbounded_String,
                                   Supervisor_Phone =>
                                     Null_Unbounded_String,
                                   Supervisor_Prefers =>
                                     Null_Unbounded_String));
      elsif Number_Tabs = 0 then
         raise Usage_Error with
           "the Options tab needs a NUMBER-TABS row saying how many tabs to"
           & " watch";
      end if;
      for Spec of Tab_Specs loop
         if Spec.Number > Number_Tabs then
            raise Usage_Error with
              "there is a TAB-" & Trim (Spec.Number'Image)
              & " row but NUMBER-TABS is only" & Number_Tabs'Image;
         end if;
      end loop;

      --  Watch them in number order, whatever order the rows are in.
      for Number in 1 .. Number_Tabs loop
         declare
            Found : Boolean := False;
         begin
            for Spec of Tab_Specs loop
               if Spec.Number = Number then
                  Found := True;
                  Tabs.Append
                    (Tab_Setting'
                       (Name       => Spec.Name,
                        Template   => Day_Of,
                        Template_On_Day => On_Day,
                        Supervisor => Null_Unbounded_String,
                        Supervisor_Name => Null_Unbounded_String,
                        Supervisor_Phone => Null_Unbounded_String,
                        Supervisor_Prefers => Null_Unbounded_String));
               end if;
            end loop;
            if not Found then
               raise Usage_Error with
                 "NUMBER-TABS is" & Number_Tabs'Image
                 & " but there is no TAB-" & Trim (Number'Image)
                 & " row with a value";
            end if;
         end;
      end loop;

      for Spec of Supervisor_Specs loop
         if Spec.Number > Natural (Tabs.Length) then
            raise Usage_Error with
              "there is a SUPERVISOR-" & Trim (Spec.Number'Image)
              & " row but only" & Natural'Image (Natural (Tabs.Length))
              & " tabs are watched";
         end if;
         Tabs (Spec.Number).Supervisor := Spec.Address;
         Tabs (Spec.Number).Supervisor_Name := Spec.Name;
         Tabs (Spec.Number).Supervisor_Phone := Spec.Phone;
         Tabs (Spec.Number).Supervisor_Prefers := Spec.Prefers;
      end loop;

      if Unassigned.Has_Text and then not Has_Unassigned then
         raise Usage_Error with
           "UNASSIGNED_TEXT also needs UNASSIGNED_EMAIL, for people who are"
           & " emailed";
      end if;
      if Early.Has_Text and then not Has_Early then
         raise Usage_Error with
           "UNASSIGNED_EARLY_TEXT also needs UNASSIGNED_EARLY_EMAIL, for"
           & " people who are emailed";
      end if;
      if Substitute.Has_Text and then not Has_Substitute then
         raise Usage_Error with
           "SUBSTITUTE_TEXT also needs SUBSTITUTE_EMAIL, for people who are"
           & " emailed";
      end if;
      --  Asking a substitute to take a date is pointless without somewhere
      --  for them to answer and somewhere to say which date they are
      --  answering about, so the three rows are required together rather
      --  than half a feature left working.
      if Has_Substitute
        and then (Substitute_Column = 0 or else Substitute_Date = 0)
      then
         raise Usage_Error with
           "SUBSTITUTE_EMAIL also needs "
           & (if Substitute_Column = 0 and then Substitute_Date = 0
              then "SUBSTITUTE_COLUMN, the box a substitute ticks, and"
                   & " SUBSTITUTE_DATE, whose first row holds the date"
              elsif Substitute_Column = 0
              then "SUBSTITUTE_COLUMN, the box a substitute ticks"
              else "SUBSTITUTE_DATE, whose first row holds the date");
      end if;
      if not Has_Substitute
        and then (Substitute_Column /= 0 or else Substitute_Date /= 0)
      then
         raise Usage_Error with
           (if Substitute_Column /= 0 then "SUBSTITUTE_COLUMN"
            else "SUBSTITUTE_DATE")
           & " also needs SUBSTITUTE_EMAIL, the wording the substitutes are"
           & " asked with";
      end if;
      if Substitute_Column /= 0 and then Substitute_Column = Substitute_Date
      then
         raise Usage_Error with
           "SUBSTITUTE_COLUMN and SUBSTITUTE_DATE name the same column, and"
           & " the date would be written at the head of the boxes";
      end if;
      --  The substitutes have a tab to themselves, but it is read in the
      --  same columns as the rota, so these two must be clear of those.
      declare
         type Named_Column is record
            Name   : Unbounded_String;
            Column : Natural;
         end record;
         Others_Used : constant array (1 .. 5) of Named_Column :=
           ((To_Unbounded_String ("NAME_COLUMN"), Natural (Name_Column)),
            (To_Unbounded_String ("EMAIL_COLUMN"), Natural (Email_Column)),
            (To_Unbounded_String ("PHONE_COLUMN"), Natural (Phone_Column)),
            (To_Unbounded_String ("PREFER_COLUMN"), Natural (Prefer_Column)),
            (To_Unbounded_String ("CONSENT_COLUMN"),
             Natural (Consent_Column)));
      begin
         for Which in 1 .. 2 loop
            declare
               Name   : constant String :=
                 (if Which = 1 then "SUBSTITUTE_COLUMN"
                  else "SUBSTITUTE_DATE");
               Column : constant Natural :=
                 (if Which = 1 then Substitute_Column else Substitute_Date);
            begin
               if Column /= 0 then
                  for Used of Others_Used loop
                     if Column = Used.Column then
                        raise Usage_Error with
                          Name & " names the same column as "
                          & To_String (Used.Name) & ", and one cell cannot"
                          & " hold both";
                     end if;
                  end loop;
               end if;
            end;
         end loop;
      end;

      if Alert_Phone /= Null_Unbounded_String
        and then (Twilio_Sid = Null_Unbounded_String
                  or else Twilio_Sender = Null_Unbounded_String)
      then
         raise Usage_Error with
           "ALERT_TEXT needs TWILIO_SID and TWILIO_FROM on the Scheduler"
           & " sheet, so it can text";
      end if;
   end Finish_Schedule_Settings;

   ---------------------------------------------------------------------
   --  Checking the schedule
   ---------------------------------------------------------------------

   Sent    : Sent_Log.Log;

   --  Problems are held for one cycle before they are reported, so a
   --  hiccup that clears ten minutes later never reaches the inbox. Key is
   --  the message with digits removed, so timings and counts in the text do
   --  not stop this cycle's problem matching last cycle's.
   type Problem is record
      Key  : Unbounded_String;
      Text : Unbounded_String;
   end record;

   package Problem_Vectors is new Ada.Containers.Vectors (Positive, Problem);

   Seen_Now : Problem_Vectors.Vector;   --  noticed during this cycle
   Pending  : Problem_Vectors.Vector;   --  last cycle, not confirmed yet
   Problems : Problem_Vectors.Vector;   --  confirmed, waiting to be reported

   function Problem_Key (Message : String) return String is
      Result : Unbounded_String;
   begin
      for C of Message loop
         if C not in '0' .. '9' then
            Append (Result, C);
         end if;
      end loop;
      return To_String (Result);
   end Problem_Key;

   function Holds (List : Problem_Vectors.Vector; Key : String) return Boolean
   is
   begin
      for P of List loop
         if P.Key = Key then
            return True;
         end if;
      end loop;
      return False;
   end Holds;

   procedure Note_Problem (Message : String) is
      Key : constant String := Problem_Key (Message);
   begin
      if not Holds (Seen_Now, Key) then
         Seen_Now.Append (Problem'(Key  => To_Unbounded_String (Key),
                                   Text => To_Unbounded_String (Message)));
      end if;
   end Note_Problem;

   --  End of a cycle: anything seen both last cycle and this one is real
   --  and worth reporting; anything that has gone away is forgotten.
   procedure Settle_Problems is
   begin
      for P of Pending loop
         if Holds (Seen_Now, To_String (P.Key))
           and then not Holds (Problems, To_String (P.Key))
         then
            Problems.Append (P);
         end if;
      end loop;
      Pending := Seen_Now;
      Seen_Now.Clear;
   end Settle_Problems;
   Warned  : Text_Sets.Set;
   Summarized  : Text_Sets.Set;   --  tabs whose first summary was logged

   --  A person's next upcoming date (today or later) from the schedule.
   type Person is record
      Name    : Unbounded_String;
      Address : Unbounded_String;
      Phone   : Unbounded_String;
      Prefers : Unbounded_String;
      Consented : Boolean := False;   --  ticked the text consent box
      Row     : Positive;
      Date    : Schedule_Dates.Day_Number;
      Has_Date : Boolean := False;
      --  The time of day in the same cell as Date, for HOURS_BEFORE. A date
      --  written without one leaves Has_Time False, and then only the days
      --  reminder can be sent.
      Time     : Schedule_Dates.Minute_Number := 0;
      Has_Time : Boolean := False;
      --  Taken from the substitutes section rather than the rota, having
      --  agreed to cover Date. They are reminded about it like anybody
      --  else, but they are not told about the tab's other empty dates:
      --  being a substitute is answering when asked, not watching the rota.
      Is_Substitute : Boolean := False;
   end record;

   package Person_Vectors is new Ada.Containers.Vectors (Positive, Person);
   package Date_Sets is
     new Ada.Containers.Ordered_Sets (Schedule_Dates.Day_Number);

   --  What the preference column says for this person. An empty cell, or
   --  anything unrecognised, means email.
   function Wants (Who : Person; Channel : Channel_Kind) return Boolean is
      Choice   : constant String := Ada.Characters.Handling.To_Lower
        (Trim (To_String (Who.Prefers)));
      Texting  : constant Boolean :=
        Twilio_Sid /= Null_Unbounded_String
          and then Twilio_Sender /= Null_Unbounded_String;
      --  Texts go only to people who ticked the consent box, and only when
      --  texting is set up. Anyone else who asked for texts gets the email.
      May_Text : constant Boolean := Texting and then Who.Consented;
   begin
      if Choice = "none" or else Choice = "no" then
         return False;
      elsif Choice = "text" or else Choice = "sms" then
         return (if May_Text then Channel = By_Text else Channel = By_Email);
      elsif Choice = "both" then
         return Channel = By_Email
           or else (Channel = By_Text and then May_Text);
      else
         return Channel = By_Email;
      end if;
   end Wants;

   --  Record in the sent log that Who was sent the message Key on Channel.
   --  About describes it for people reading the log. An email's line is held
   --  until Sent.Write_Held, in case a text follows.
   procedure Record_Sent
     (Who        : Person;
      Channel    : Channel_Kind;
      Key, About : String)
   is
      Name : constant String :=
        (if Who.Name /= Null_Unbounded_String then To_String (Who.Name)
         elsif Tab_Supervisor /= Null_Unbounded_String
           and then Who.Address = Tab_Supervisor
         then (if Tab_Supervisor_Name /= Null_Unbounded_String
               then To_String (Tab_Supervisor_Name) else "supervisor")
         elsif Who.Address = Alert_Address then "alert recipient"
         else To_String (Who.Address));
   begin
      case Channel is
         when By_Email =>
            Sent.Add_Email (Key, Name, About);
         when By_Text =>
            Sent.Add_Text
              (Key, Twilio_Sms.To_E164 (To_String (Who.Phone)),
               Name, About);
      end case;
   end Record_Sent;

   --  Mail made ready during one check of a tab, and what is owed once it
   --  has gone.
   --
   --  An email is no longer sent where it stands. It is held, and all of a
   --  check's email goes out together over one connection, because every
   --  message asked for on its own costs a login and Gmail refuses a burst
   --  of those. Two things follow, and both are the reason this list
   --  exists.
   --
   --  Nothing may be written to the sent log until the mail has actually
   --  gone. A line written any earlier would stop the next run from sending
   --  a message this one never managed to send, which is a reminder nobody
   --  gets; a line written late only risks sending it twice, and the batch
   --  going out is the last thing that can fail.
   --
   --  And the lines must be written in the order the messages were made
   --  ready. An email and a text with the same key share one line in the
   --  log, which works only if the email is recorded first -- as it was
   --  when each message was sent where it stood. A text goes out where it
   --  stands still, Twilio being a different business from Gmail, and is
   --  listed here only to keep that order.
   type Posted_Kind is
     (Held_Email,   --  waiting for the batch; ask the ticket how it went
      Sent_Text,    --  already gone, and already spoken of in the log
      Pretended);   --  a dry run: counted, recorded nowhere

   type Posted_Mail is record
      Kind    : Posted_Kind := Pretended;
      Mail    : Gmail_Smtp.Ticket := Gmail_Smtp.No_Message;
      Who     : Person;
      Channel : Channel_Kind := By_Email;
      Key     : Unbounded_String;   --  "" records nothing
      About   : Unbounded_String;
      To_Name : Unbounded_String;
      Where   : Unbounded_String;   --  address or number, for the log line
      Tab     : Unbounded_String;
      Row     : Natural := 0;
   end record;

   package Posted_Lists is new Ada.Containers.Vectors (Positive, Posted_Mail);

   Posted : Posted_Lists.Vector;

   --  A note from the program about itself, held for the batch: the
   --  startup notes and the still-running note. It is nobody's turn on a
   --  schedule, so there is no Person and nothing to write in the sent log
   --  unless Key says so.
   type Posted_Note is record
      Mail  : Gmail_Smtp.Ticket := Gmail_Smtp.No_Message;
      Said  : Unbounded_String;   --  logged when it gets through
      Blame : Unbounded_String;   --  logged when it does not, before the why
      Mark  : Unbounded_String;   --  Notes_Sent key; "" marks nothing
      Key   : Unbounded_String;   --  sent log key; "" records nothing
      Who   : Unbounded_String;
      About : Unbounded_String;
   end record;

   package Note_Lists is new Ada.Containers.Vectors (Positive, Posted_Note);

   Notes : Note_Lists.Vector;

   --  The notes of this run that have gone out. A startup note is owed once
   --  per run and tried again every cycle until it gets through, and this
   --  is what says it no longer is.
   --
   --  Keyed by the schedule rather than kept in a variable of its own per
   --  schedule, because a note is now settled when the batch goes out, and
   --  by then the settings loaded may be another schedule's. A note put by
   --  under one schedule would clear another one's.
   Notes_Sent : Text_Sets.Set;

   --  Whether Key has already reached someone on Channel: written in the
   --  sent log by an earlier run or an earlier check, or made ready in this
   --  one and not yet written.
   --
   --  The sent log alone cannot answer it any more. Nothing is written
   --  there until the mail has gone, so between a message being made ready
   --  and the batch going out the log says no about a message that is about
   --  to go -- and a caller asking whether someone has been written to
   --  already, before writing to them again, would write twice.
   function Reached (Key : String; Channel : Channel_Kind) return Boolean is
     (Sent.Contains (Key & (if Channel = By_Text then "|text" else ""))
      or else (for some Item of Posted =>
                 Item.Key = Key and then Item.Channel = Channel));

   --  Send everything held and settle up: say what went, write the sent
   --  log, and report what did not, in the order the messages were made
   --  ready. Went and Failed are the caller's own tally for the tab.
   procedure Deliver_Posted (Went, Failed : in out Natural) is
   begin
      if Posted.Is_Empty and then Notes.Is_Empty then
         return;
      end if;
      Ada_Lib.Trace.Log_Here
        (Trace, (if Dry_Run then "tallying" else "sending")
         & Natural'Image (Natural (Posted.Length)) & " message(s) and"
         & Natural'Image (Natural (Notes.Length)) & " note(s)");
      Gmail_Smtp.Send_Held;
      Ada_Lib.Trace.Log_Here (Trace, "the batch came back");
      for Item of Posted loop
         declare
            Tab     : constant String := To_String (Item.Tab);
            To_Name : constant String := To_String (Item.To_Name);
            Went_To : constant String := To_String (Item.Where);
            Arrived : constant Boolean :=
              Item.Kind /= Held_Email or else Gmail_Smtp.Sent (Item.Mail);
         begin
            if Arrived then
               if Item.Kind = Held_Email then
                  Log (Tab & ": sent to " & To_Name & " <" & Went_To & ">");
               end if;
               if Item.Key /= Null_Unbounded_String then
                  Record_Sent (Item.Who, Item.Channel, To_String (Item.Key),
                               To_String (Item.About));
               end if;
               Went := Went + 1;
            else
               Failed := Failed + 1;
               declare
                  Why : constant String :=
                    Tab & ": could not reach " & Went_To
                    & (if Item.Row = 0 then ""
                       else " (row" & Natural'Image (Item.Row) & ")")
                    & ": " & Gmail_Smtp.Trouble (Item.Mail);
               begin
                  Log (Why);
                  Note_Problem (Why);
               end;
            end if;
         end;
      end loop;
      Posted.Clear;

      for Note of Notes loop
         if Gmail_Smtp.Sent (Note.Mail) then
            if Note.Mark /= Null_Unbounded_String then
               Notes_Sent.Include (To_String (Note.Mark));
            end if;
            if Note.Key /= Null_Unbounded_String then
               Sent.Add (To_String (Note.Key), To_String (Note.Who),
                         To_String (Note.About));
            end if;
            Log (To_String (Note.Said));
         else
            Log (To_String (Note.Blame) & Gmail_Smtp.Trouble (Note.Mail));
         end if;
      end loop;
      Notes.Clear;

      --  Everything recorded above is on the page now. Add_Email holds its
      --  line back in case a text to the same person follows, and only the
      --  next Add_Email writes it; the last line of a batch has no next one,
      --  so without this it stays held and is never written. The mail has
      --  gone, so a line left unwritten means the next run sends it again.
      Sent.Write_Held;

      --  The outcomes have been read, so the batch can go. Until this the
      --  tickets above still answer; after it none of them does, and the
      --  next check starts with an empty queue rather than sending this
      --  one's mail a second time.
      Gmail_Smtp.Forget_Held;
   end Deliver_Posted;

   --  Deliver anything still held where there is no tally to add it to:
   --  after a tab has failed part way through, and at the end of a pass.
   --  Mail made ready and not sent would otherwise sit in the queue, and
   --  for a reminder that means nobody hears.
   procedure Deliver_Stragglers is
      Went, Failed : Natural := 0;
   begin
      Deliver_Posted (Went, Failed);
   end Deliver_Stragglers;

   --  Send_Day is the day the email goes out: today for real sends, and
   --  for a dry run the day it will be sent, so the text reads as it will.
   procedure Send_Reminder
     (Tab           : String;
      Messages      : Message_Set;
      Who           : Person;
      Channel       : Channel_Kind;
      Date          : Schedule_Dates.Day_Number;
      Send_Day      : Schedule_Dates.Day_Number;
      Job           : String := "";
      Description   : String := "";
      Time          : String := "";
      --  What to write in the sent log once the message has gone, and
      --  nothing when Key is empty. Send_Reminder writes it rather than the
      --  caller because only it knows when the message actually went: the
      --  email is held for the batch and settled up by Deliver_Posted.
      Key           : String := "";
      About         : String := "")
   is
      Pattern   : constant Reminder_Text.Template :=
        (if Channel = By_Text and then Messages.Has_Text
         then Messages.Text_Text else Messages.Email_Text);
      Name      : constant String := To_String (Who.Name);
      Address   : constant String := To_String (Who.Address);
      Days      : constant Natural := Natural (Date - Send_Day);
      Date_Text : constant String := Schedule_Dates.Long_Image (Date);
      Short     : constant String := Schedule_Dates.Short_Image (Date);
      To_Name   : constant String := (if Name = "" then Address else Name);
      Subject   : constant String := Reminder_Text.Fill
        (To_String (Pattern.Subject), To_Name, Address, Date_Text, Days, Tab,
         Short, Job, Description, Time, Template_Prefix,
         To_String (Tab_Supervisor_Name), To_String (Tab_Supervisor),
         To_String (Tab_Supervisor_Phone), To_String (Manager_Name),
         Signup_Url, To_String (Pattern.Location),
         (if Test_Run then "true" else ""));
      Body_Text : constant String := Reminder_Text.Fill
        (To_String (Pattern.Body_Text), To_Name, Address, Date_Text, Days, Tab,
         Short, Job, Description, Time, Template_Prefix,
         To_String (Tab_Supervisor_Name), To_String (Tab_Supervisor),
         To_String (Tab_Supervisor_Phone), To_String (Manager_Name),
         Signup_Url, To_String (Pattern.Location),
         (if Test_Run then "true" else ""));

      --  Print the message for a dry run, indented under its log line.
      procedure Show_Body is
         First : Positive := Body_Text'First;
      begin
         for I in Body_Text'Range loop
            if Body_Text (I) = ASCII.LF or else I = Body_Text'Last then
               Ada.Text_IO.Put_Line
                 ("    " & Body_Text (First .. (if Body_Text (I) = ASCII.LF
                                                 then I - 1 else I)));
               First := I + 1;
            end if;
         end loop;
      end Show_Body;
   begin
      if Channel = By_Text then
         declare
            Number : constant String :=
              Twilio_Sms.To_E164 (To_String (Who.Phone));
         begin
            if Number = "" then
               raise Twilio_Sms.Sms_Error with
                 "no usable phone number (" & To_String (Who.Phone) & ")";
            end if;
            if Dry_Run then
               Log (Tab & ": would text on "
                    & Schedule_Dates.Long_Image (Send_Day) & " to " & To_Name
                    & " " & Number);
               Ada_Lib.Trace.Log_Here
                 (Trace, "would text " & To_Name & " " & Number & " for "
                  & Tab & " on " & Schedule_Dates.Long_Image (Date)
                  & (if Job = "" then "" else ", job " & Job)
                  & ", going out " & Schedule_Dates.Long_Image (Send_Day));
               Show_Body;   --  a text has no subject; this is all of it
            else
               Log (Tab & ": texting " & To_Name & " " & Number);
               Ada_Lib.Trace.Log_Here
                 (Trace, "text to " & To_Name & " " & Number & " for " & Tab
                  & " on " & Schedule_Dates.Long_Image (Date)
                  & (if Job = "" then "" else ", job " & Job));
               declare
                  Report : Twilio_Sms.Delivery_Report;
               begin
                  Twilio_Sms.Send
                    (Account_Sid => To_String (Twilio_Sid),
                     Auth_Token  => To_String (Twilio_Token),
                     Sender      => To_String (Twilio_Sender),
                     To_Number   => Number,
                     Message     => Body_Text,
                     Report      => Report);
                  Log (Tab & ": texted " & To_Name & " " & Number
                       & Delivery_Note (Report));
               end;
            end if;
            --  Listed whether it was sent or only described, so that the
            --  tally counts it and the sent log keeps the order in which
            --  the messages were made ready.
            Posted.Append
              ((Kind    => (if Dry_Run then Pretended else Sent_Text),
                Mail    => Gmail_Smtp.No_Message,
                Who     => Who,
                Channel => Channel,
                Key     => To_Unbounded_String (if Dry_Run then "" else Key),
                About   => To_Unbounded_String (About),
                To_Name => To_Unbounded_String (To_Name),
                Where   => To_Unbounded_String (Number),
                Tab     => To_Unbounded_String (Tab),
                Row     => Who.Row));
         end;
         return;
      end if;

      if Dry_Run then
         Log (Tab & ": would send on " & Schedule_Dates.Long_Image (Send_Day)
              & " to " & To_Name & " <" & Address & ">");
         Ada_Lib.Trace.Log_Here
           (Trace, "would email " & To_Name & " <" & Address & "> for "
            & Tab & " on " & Schedule_Dates.Long_Image (Date)
            & (if Job = "" then "" else ", job " & Job)
            & ", going out " & Schedule_Dates.Long_Image (Send_Day));
         Ada.Text_IO.Put_Line ("    Subject: " & Subject);
         Show_Body;
         Posted.Append
           ((Kind    => Pretended,
             Mail    => Gmail_Smtp.No_Message,
             Who     => Who,
             Channel => Channel,
             Key     => Null_Unbounded_String,
             About   => To_Unbounded_String (About),
             To_Name => To_Unbounded_String (To_Name),
             Where   => To_Unbounded_String (Address),
             Tab     => To_Unbounded_String (Tab),
             Row     => Who.Row));
      else
         Log (Tab & ": sending to " & To_Name & " <" & Address & ">: "
              & Subject);
         Ada_Lib.Trace.Log_Here
           (Trace, "email held for " & To_Name & " <" & Address & "> for "
            & Tab & " on " & Schedule_Dates.Long_Image (Date)
            & (if Job = "" then "" else ", job " & Job));
         --  Held, not sent: Deliver_Posted sends the lot over one
         --  connection and says then whether this one got through.
         Posted.Append
           ((Kind    => Held_Email,
             Mail    => Gmail_Smtp.Hold
                          (Login_Address => Login_Account,
                           From_Name     => To_String (Manager_Name),
                           Reply_To      => To_String (Return_Address),
                           App_Password  => To_String (App_Password),
                           To_Name       => Name,
                           To_Address    => Address,
                           Subject       => Subject,
                           Body_Text     => Body_Text),
             Who     => Who,
             Channel => Channel,
             Key     => To_Unbounded_String (Key),
             About   => To_Unbounded_String (About),
             To_Name => To_Unbounded_String (To_Name),
             Where   => To_Unbounded_String (Address),
             Tab     => To_Unbounded_String (Tab),
             Row     => Who.Row));
      end if;
   end Send_Reminder;

   --  Note in the status tab the date and time the program last checked Tab,
   --  and which build is running. Column B is updated every check so it shows
   --  the latest time, not just the day. The build note is rewritten after a
   --  rebuild.
   procedure Record_Send (Book : Ada_Lib.Sheet.Spreadsheet_Type;
                          Tab  : String)
   is
      use Ada_Lib.Sheet;
      Status       : constant Handle_Type :=
        Open (Book, To_String (Status_Tab));
      Data         : constant Grid_Type := Read_All (Status, Formatted);
      Row          : Natural := 0;
      Checked_Text : constant String :=
        Ada.Calendar.Formatting.Image
          (Schedule_Dates.Now,
           Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset);
      Note_Text    : constant String :=
        "written by the emailer program, built " & Build_Info.Built_At;
      New_Row      : Boolean;
   begin
      Ada_Lib.Trace.Log_Here
        (Trace, "read the " & To_String (Status_Tab) & " tab for " & Tab);
      for R in 1 .. Row_Count (Data) loop
         if Trim (Cell (Data, R, 1)) = Tab then
            Row := R;
            exit;
         end if;
      end loop;
      New_Row := Row = 0;
      if New_Row then
         Row := Row_Count (Data) + 1;
         Write (Status, Row, 1, Tab);
      end if;
      Write (Status, Row, 2, Checked_Text);
      if New_Row or else Trim (Cell (Data, Row, 3)) /= Note_Text then
         Write (Status, Row, 3, Note_Text);
      end if;
      Ada_Lib.Trace.Log_Here
        (Trace, "wrote the " & To_String (Status_Tab) & " tab for " & Tab);
   exception
      when E : others =>
         Log (Tab & ": could not update the """ & To_String (Status_Tab)
              & """ tab: " & Exception_Message (E));
         Note_Problem (Tab & ": could not update the """
                       & To_String (Status_Tab) & """ tab: "
                       & Exception_Message (E));
   end Record_Send;

   --  One report a day, listing what has gone wrong since the last one.
   --  The sent log remembers the day, so a restart cannot repeat it.
   procedure Report_Problems (Book : Ada_Lib.Sheet.Spreadsheet_Type) is
      use Ada_Lib.Sheet;
      Today      : constant String :=
        Schedule_Dates.Iso_Image (Schedule_Dates.Today);
      Id         : constant String := Spreadsheet_Id (Book);
      Email_Key  : constant String := Id & "|alert|" & Today;
      Text_Key   : constant String := Id & "|alert-text|" & Today;
      Have_Alert : constant Boolean :=
        Failure_Address /= Null_Unbounded_String
        or else Alert_Phone /= Null_Unbounded_String;
      Lines      : Unbounded_String;
      Count      : constant Natural := Natural (Problems.Length);
      Noun       : constant String :=
        (if Count = 1 then " problem" else " problems");
   begin
      if Count = 0 or else Dry_Run then
         return;
      end if;

      for Item of Problems loop
         Append (Lines, "  " & To_String (Item.Text) & ASCII.LF);
      end loop;

      declare
         Subject   : constant String :=
           "emailer:" & Natural'Image (Count) & Noun & " on " & Today;
         Body_Text : constant String :=
           "The schedule emailer ran into" & Natural'Image (Count) & Noun
           & " today:" & ASCII.LF & ASCII.LF & To_String (Lines) & ASCII.LF
           & "Each of these was still failing ten minutes after it first"
           & " appeared, so none of them is a passing hiccup." & ASCII.LF
           & "The program keeps trying every 10 minutes." & ASCII.LF
           & "The full log is ~/.emailer/emailer.out on " & Host_Name
           & "." & ASCII.LF;
         All_Sent  : Boolean := True;   --  every recipient reported this cycle

         --  Email the report to one address, once a day (Key remembers it).
         procedure Email_Report (To_Name, To_Address, Key : String) is
         begin
            if Sent.Contains (Key) then
               return;
            end if;
            Ada_Lib.Trace.Log_Here
              (Trace, "problem report by email to " & To_Address);
            Gmail_Smtp.Send
              (Login_Address => Login_Account,
               From_Name    => To_String (Manager_Name),
               Reply_To     => To_String (Return_Address),
               App_Password => To_String (App_Password),
               To_Name      => To_Name,
               To_Address   => To_Address,
               Subject      => Subject,
               Body_Text    => Body_Text);
            Sent.Add (Key, (if To_Name = "" then To_Address else To_Name),
                      "failure report, by email");
            Log ("reported" & Natural'Image (Count) & " problems to "
                 & To_Address);
         exception
            when E : others =>
               All_Sent := False;
               Log ("could not email the problem report to " & To_Address
                    & ": " & Exception_Message (E));
         end Email_Report;
      begin
         if Have_Alert then
            --  Email and text each carry their own day key, so a failure on
            --  one channel retries next cycle without re-sending the other.
            if Failure_Address /= Null_Unbounded_String then
               Email_Report ("", To_String (Failure_Address), Email_Key);
            end if;
            if Alert_Phone /= Null_Unbounded_String
              and then not Sent.Contains (Text_Key)
            then
               begin
                  Ada_Lib.Trace.Log_Here
                    (Trace, "problem report by text to "
                     & To_String (Alert_Phone));
                  Twilio_Sms.Send
                    (Account_Sid => To_String (Twilio_Sid),
                     Auth_Token  => To_String (Twilio_Token),
                     Sender      => To_String (Twilio_Sender),
                     To_Number   => To_String (Alert_Phone),
                     Message     =>
                       "emailer:" & Natural'Image (Count) & Noun & " on "
                       & Today & ":" & ASCII.LF & To_String (Lines)
                       & "Still failing after 10 minutes. See the log on "
                       & Host_Name & ".");
                  Sent.Add (Text_Key, "alert recipient",
                            "failure report, by text");
                  Log ("texted" & Natural'Image (Count) & " problems to "
                       & To_String (Alert_Phone));
               exception
                  when E : others =>
                     All_Sent := False;
                     Log ("could not text the problem report: "
                          & Exception_Message (E));
               end;
            end if;
         else
            --  No --alert-email or --alert-text: email the first person on
            --  each tab instead, so problems still reach someone.
            declare
               Told : Text_Sets.Set;
            begin
               for Setting of Tabs loop
                  declare
                     Wanted   : constant String := To_String (Setting.Name);
                     Schedule : constant Handle_Type := Open (Book, Wanted);
                     Data     : constant Grid_Type :=
                       Read_All (Schedule, Unformatted);
                  begin
                     for Row in 1 .. Last_Schedule_Row (Data) loop
                        declare
                           Address : constant String :=
                             Trim (Cell (Data, Row, Email_Column));
                           Lower   : constant String :=
                             Ada.Characters.Handling.To_Lower (Address);
                        begin
                           if Looks_Like_Address (Address) then
                              if not Told.Contains (Lower) then
                                 Told.Insert (Lower);
                                 Email_Report
                                   (Trim (Cell (Data, Row, Name_Column)),
                                    Address,
                                    Id & "|alert|" & Lower & "|" & Today);
                              end if;
                              exit;   --  only the first person on the tab
                           end if;
                        end;
                     end loop;
                  exception
                     when E : others =>
                        All_Sent := False;
                        Log ((if Wanted = "" then "" else Wanted & ": ")
                             & Exception_Message (E));
                  end;
               end loop;
            end;
         end if;

         --  Clear only once everyone has reported, so an unsent recipient
         --  keeps the problems to try again next cycle.
         if All_Sent then
            Problems.Clear;
         end if;
      end;
   end Report_Problems;

   --  What both the start notice and the weekly note say.
   function Status_Body return String is
      Tab_List : Unbounded_String;
   begin
      for Setting of Tabs loop
         Append (Tab_List, "  " & To_String (Setting.Name) & ASCII.LF);
      end loop;
      return
        "The schedule emailer is running on " & Host_Name
        & " and checking every " & Interval_Text & "." & ASCII.LF
        & ASCII.LF
        & "Started: "
        & Ada.Calendar.Formatting.Image
            (Started, Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset)
        & ASCII.LF
        & "Reminders go out"
        & (if Days_Before > 0
           then Natural'Image (Days_Before) & " days before each date"
           else "")
        & (if Days_Before > 0 and then Hours_Before > 0 then ", and" else "")
        & (if Hours_Before > 0
           then Natural'Image (Hours_Before) & " hours before the event"
           else "")
        & "." & ASCII.LF
        & "Texting: "
        & (if Twilio_Sid /= Null_Unbounded_String
             and then Twilio_Sender /= Null_Unbounded_String
           then "on" else "off, so everyone is emailed")
        & ASCII.LF & "Tabs watched:" & ASCII.LF & To_String (Tab_List)
        & ASCII.LF
        & "Problems are reported separately, at most one message a day."
        & ASCII.LF;
   end Status_Body;

   function Hold_Note (Subject, Extra, To_Address : String)
                      return Gmail_Smtp.Ticket is
     (Gmail_Smtp.Hold
        (Login_Address => Login_Account,
         From_Name     => To_String (Manager_Name),
         Reply_To      => To_String (Return_Address),
         App_Password  => To_String (App_Password),
         To_Name       => "",
         To_Address    => To_Address,
         Subject       => Subject,
         Body_Text     => Status_Body & Extra));

   --  Email the alert address when an exception is about to stop the
   --  program, so a daemon that dies unattended does not go unnoticed. A
   --  failure here only logs: it must not hide the error that is ending
   --  the run. Needs the password, so a usage error before it is read is
   --  silently skipped.
   procedure Send_Crash_Notice (Reason : String) is
   begin
      if Failure_Address = Null_Unbounded_String
        or else App_Password = Null_Unbounded_String
        or else Dry_Run
      then
         return;
      end if;
      Ada_Lib.Trace.Log_Here
        (Trace, "crash notice to " & To_String (Failure_Address));
      Gmail_Smtp.Send
        (Login_Address => Login_Account,
         From_Name    => To_String (Manager_Name),
         Reply_To     => To_String (Return_Address),
         App_Password => To_String (App_Password),
         To_Name      => "",
         To_Address   => To_String (Failure_Address),
         Subject      => "emailer stopped after an error",
         Body_Text    =>
           "The schedule emailer stopped because of an error:" & ASCII.LF
           & ASCII.LF & "  " & Reason & ASCII.LF & ASCII.LF
           & "It is no longer running and will send no reminders until it"
           & " is restarted." & ASCII.LF
           & "The full log is ~/.emailer/emailer.out on " & Host_Name
           & "." & ASCII.LF);
      Log ("sent a crash notice to " & To_String (Failure_Address));
   exception
      when E : others =>
         Log ("could not send the crash notice: " & Exception_Message (E));
   end Send_Crash_Notice;

   procedure Send_Start_Notice is
      Mark : constant String := To_String (Url) & "|start";
   begin
      if Notes_Sent.Contains (Mark)
        or else not Notify_Start
        or else Start_Notice_Address = Null_Unbounded_String
        or else Dry_Run
      then
         return;
      end if;
      Ada_Lib.Trace.Log_Here
        (Trace, "startup note to " & To_String (Start_Notice_Address));
      Notes.Append
        ((Mail  => Hold_Note
                     ("emailer started on " & Host_Name,
                      "It started on " & Host_Name & "." & ASCII.LF
                      & "This note goes out every time the program starts,"
                      & " which includes after a reboot or a power cut."
                      & ASCII.LF,
                      To_Address => To_String (Start_Notice_Address)),
          Said  => To_Unbounded_String
                     ("sent the startup note to "
                      & To_String (Start_Notice_Address)),
          Blame => To_Unbounded_String
                     ("could not send the startup note yet, will try again: "),
          Mark  => To_Unbounded_String (Mark),
          others => Null_Unbounded_String));
   exception
      when E : others =>
         Log ("could not send the startup note yet, will try again: "
              & Exception_Message (E));
   end Send_Start_Notice;

   --  Every Heartbeat_Days, a note saying the program is alive. The day
   --  bucket goes in the sent log, so restarts do not multiply the notes.
   procedure Send_Heartbeat (Book : Ada_Lib.Sheet.Spreadsheet_Type) is
      Bucket : constant String :=
        Ada.Strings.Fixed.Trim
          (Integer'Image (Integer (Schedule_Dates.Today)
                          / Integer'Max (Heartbeat_Days, 1)),
           Ada.Strings.Left);
      Key    : constant String :=
        Ada_Lib.Sheet.Spreadsheet_Id (Book) & "|heartbeat|" & Bucket;
   begin
      if Heartbeat_Days = 0
        or else Alert_Address = Null_Unbounded_String
        or else Dry_Run
        or else Sent.Contains (Key)
        --  SYSTEM_EMAIL takes the still-running note instead, once for the
        --  whole program rather than once per schedule.
        or else System_Address /= Null_Unbounded_String
      then
         return;
      end if;
      Ada_Lib.Trace.Log_Here
        (Trace, "still-running note to " & To_String (Alert_Address));
      Notes.Append
        ((Mail  => Hold_Note
                     ("emailer is running",
                      "This note repeats every"
                      & Natural'Image (Heartbeat_Days) & " days." & ASCII.LF,
                      To_Address => To_String (Alert_Address)),
          Said  => To_Unbounded_String
                     ("sent the still-running note to "
                      & To_String (Alert_Address)),
          Blame => To_Unbounded_String
                     ("could not send the still-running note: "),
          Mark  => Null_Unbounded_String,
          Key   => To_Unbounded_String (Key),
          Who   => To_Unbounded_String ("alert recipient"),
          About => To_Unbounded_String ("still-running note, by email")));
   exception
      when E : others =>
         Log ("could not send the still-running note: "
              & Exception_Message (E));
   end Send_Heartbeat;

   --  Ask a yes-or-no question on standard input, for --tell. A blank line
   --  takes Default, and so does the end of input, so a piped message that
   --  answers nothing behaves as it always did. Anything that is neither
   --  yes nor no is asked again.
   function Ask (Question : String; Default : Boolean) return Boolean is
   begin
      loop
         Ada.Text_IO.Put
           (Question & (if Default then " [yes] " else " [no] "));
         Ada.Text_IO.Flush;
         declare
            Answer : constant String :=
              Ada.Characters.Handling.To_Lower (Trim (Ada.Text_IO.Get_Line));
         begin
            if Answer = "" then
               return Default;
            elsif Answer = "y" or else Answer = "yes"
              or else Answer = "t" or else Answer = "true"
            then
               return True;
            elsif Answer = "n" or else Answer = "no"
              or else Answer = "f" or else Answer = "false"
            then
               return False;
            end if;
            Ada.Text_IO.Put_Line ("answer yes or no");
            Ada.Text_IO.Flush;
         end;
      end loop;
   exception
      when Ada.Text_IO.End_Error =>
         Ada.Text_IO.New_Line;
         return Default;   --  nothing left to read: take the default
   end Ask;

   --  Read a one-off message: one line for the subject, then body lines until
   --  a blank one, or the end of the input, ends the message. With Prompt,
   --  each is asked for as it is wanted -- the subject read before the body
   --  is asked for -- so what is typed answers the question above it.
   procedure Read_From (Input            : Ada.Text_IO.File_Type;
                        Prompt           : Boolean;
                        Subject, Message : out Unbounded_String) is
   begin
      Subject := Null_Unbounded_String;
      Message := Null_Unbounded_String;

      if Prompt then
         Ada.Text_IO.Put ("Subject: ");
         Ada.Text_IO.Flush;
      end if;
      Subject := To_Unbounded_String (Ada.Text_IO.Get_Line (Input));

      if Prompt then
         Ada.Text_IO.Put_Line ("Message (end with a blank line):");
         Ada.Text_IO.Flush;
      end if;
      loop
         declare
            Line : constant String := Ada.Text_IO.Get_Line (Input);
         begin
            exit when Line = "";
            Append (Message, Line & ASCII.LF);
         end;
      end loop;
   exception
      when Ada.Text_IO.End_Error =>
         null;   --  the input running out finishes the message as well
   end Read_From;

   --  The message --tell or --tell-redo is to send, read once for the whole
   --  run, before any schedule is visited: standard input would have nothing
   --  left for a second read, and an empty message would go out.
   --
   --  --tell reads what is typed (or piped) in and saves it in Tell_File, so
   --  --tell-redo can send the same message again without it being typed
   --  afresh. --tell-redo reads that file instead.
   --
   --  Either way the message is shown before anything is sent, and an empty
   --  one is refused rather than sent: nothing typed at all means the
   --  questions above were answered by the message, or the input had run out,
   --  and a blank email to everybody cannot be called back.
   procedure Read_Message (Subject, Message : out Unbounded_String) is
   begin
      if Tell_Redo then
         declare
            Input : Ada.Text_IO.File_Type;
         begin
            begin
               Ada.Text_IO.Open (Input, Ada.Text_IO.In_File, Tell_File);
            exception
               when Ada.Text_IO.Name_Error =>
                  raise Usage_Error with
                    "--tell-redo has no message to send: " & Tell_File
                    & " is not there, so send one with --tell first";
            end;
            Read_From (Input, Prompt => False,
                       Subject => Subject, Message => Message);
            Ada.Text_IO.Close (Input);
         end;
      else
         Read_From (Ada.Text_IO.Standard_Input, Prompt => True,
                    Subject => Subject, Message => Message);
      end if;

      if Subject = Null_Unbounded_String
        and then Message = Null_Unbounded_String
      then
         raise Usage_Error with
           (if Tell_Redo
            then "--tell-redo found nothing to send in " & Tell_File
            else "nothing was typed: a message needs a subject line, then its"
                 & " body, ending with a blank line");
      end if;

      --  Half a message still goes, but say which half is missing: a blank
      --  subject or a blank body is more often a line answered too soon than
      --  a choice.
      if Subject = Null_Unbounded_String then
         Log ("the message has no subject line");
      elsif Message = Null_Unbounded_String then
         Log ("the message has no body, so only its subject is sent");
      end if;

      if Tell then
         --  Keep it for --tell-redo. Failing to save is worth saying, but
         --  not worth refusing to send a message already given.
         declare
            Output : Ada.Text_IO.File_Type;
         begin
            Ada.Text_IO.Create (Output, Ada.Text_IO.Out_File, Tell_File);
            Ada.Text_IO.Put_Line (Output, To_String (Subject));
            Ada.Text_IO.Put (Output, To_String (Message));
            Ada.Text_IO.Close (Output);
         exception
            when E : others =>
               Log ("could not save the message in " & Tell_File & ": "
                    & Exception_Message (E));
         end;
      end if;

      --  What is about to go out, whether it was typed or read back.
      Ada.Text_IO.New_Line;
      Ada.Text_IO.Put_Line ("the message to send:");
      Ada.Text_IO.Put_Line ("Subject: " & To_String (Subject));
      Ada.Text_IO.Put (To_String (Message));
      Ada.Text_IO.New_Line;
      Ada.Text_IO.Flush;
   end Read_Message;

   --  Send the one-off message read by Read_Message to the people on the
   --  tabs, by email, text or both as each one's Notification Preference asks.
   --  A person on several tabs is reached on every channel any of their rows
   --  selects, but no channel twice: one email per address, one text per
   --  number.
   procedure Tell_Everyone (Book    : Ada_Lib.Sheet.Spreadsheet_Type;
                            Subject : Unbounded_String;
                            Message : Unbounded_String) is
      use Ada_Lib.Sheet;
      Texting_On : constant Boolean :=
        Twilio_Sid /= Null_Unbounded_String
        and then Twilio_Sender /= Null_Unbounded_String;
      Emailed    : Text_Sets.Set;   --  lowercased addresses already emailed
      Texted     : Text_Sets.Set;   --  phone numbers already texted
      Emails     : Natural := 0;
      Texts      : Natural := 0;
   begin
      for Setting of Tabs loop
         declare
            Wanted   : constant String := To_String (Setting.Name);
            Schedule : constant Handle_Type := Open (Book, Wanted);
            Data     : constant Grid_Type := Read_All (Schedule, Unformatted);
         begin
            for Row in 1 .. Last_Schedule_Row (Data) loop
               declare
                  Address  : constant String :=
                    Trim (Cell (Data, Row, Email_Column));
                  Name     : constant String :=
                    Trim (Cell (Data, Row, Name_Column));
                  Lower    : constant String :=
                    Ada.Characters.Handling.To_Lower (Address);
                  Prefers  : constant String :=
                    Ada.Characters.Handling.To_Lower
                      (Trim (Cell (Data, Row, Prefer_Column)));
                  Consent  : constant String :=
                    Ada.Characters.Handling.To_Lower
                      (Trim (Cell (Data, Row, Consent_Column)));
                  Number   : constant String :=
                    Twilio_Sms.To_E164 (Trim (Cell (Data, Row, Phone_Column)));
                  To_Name  : constant String :=
                    (if Name = "" then Address else Name);
                  --  The same consent and fall-back rules the reminders use.
                  May_Text : constant Boolean :=
                    Texting_On and then Number /= ""
                    and then (Consent = "true" or else Consent = "yes");
                  Do_Email : Boolean;
                  Do_Text  : Boolean;
               begin
                  if not Looks_Like_Address (Address) then
                     Do_Email := False;
                     Do_Text  := False;
                  elsif Prefers = "none" or else Prefers = "no" then
                     Do_Email := False;
                     Do_Text  := False;
                  elsif Prefers = "text" or else Prefers = "sms" then
                     Do_Text  := May_Text;
                     Do_Email := not May_Text;   --  email when it cannot text
                  elsif Prefers = "both" then
                     Do_Email := True;
                     Do_Text  := May_Text;
                  else   --  "email", blank or anything unrecognised
                     Do_Email := True;
                     Do_Text  := False;
                  end if;

                  if Do_Email and then not Emailed.Contains (Lower) then
                     Emailed.Insert (Lower);
                     if Dry_Run then
                        Log ("would email " & To_Name & " " & Address);
                        Ada_Lib.Trace.Log_Here
                          (Trace, "would tell " & To_Name & " " & Address
                           & " by email");
                        Emails := Emails + 1;
                     else
                        begin
                           Ada_Lib.Trace.Log_Here
                             (Trace, "told message by email to " & To_Name
                              & " " & Address);
                           Gmail_Smtp.Send
                             (Login_Address => Login_Account,
                              From_Name    => To_String (Manager_Name),
                              Reply_To     => To_String (Return_Address),
                              App_Password => To_String (App_Password),
                              To_Name      => Name,
                              To_Address   => Address,
                              Subject      => To_String (Subject),
                              Body_Text    => To_String (Message));
                           Log ("emailed " & To_Name & " " & Address);
                           Emails := Emails + 1;
                        exception
                           when E : Gmail_Smtp.Send_Error =>
                              Log ("could not email " & Address & ": "
                                   & Exception_Message (E));
                        end;
                     end if;
                  end if;

                  if Do_Text and then not Texted.Contains (Number) then
                     Texted.Insert (Number);
                     if Dry_Run then
                        Log ("would text " & To_Name & " " & Number);
                        Ada_Lib.Trace.Log_Here
                          (Trace, "would tell " & To_Name & " " & Number
                           & " by text");
                        Texts := Texts + 1;
                     else
                        declare
                           Report : Twilio_Sms.Delivery_Report;
                        begin
                           Ada_Lib.Trace.Log_Here
                             (Trace, "told message by text to " & To_Name
                              & " " & Number);
                           Twilio_Sms.Send
                             (Account_Sid => To_String (Twilio_Sid),
                              Auth_Token  => To_String (Twilio_Token),
                              Sender      => To_String (Twilio_Sender),
                              To_Number   => Number,
                              --  A text has no subject line, so lead the body
                              --  with it.
                              Message     => To_String (Subject) & ASCII.LF
                                             & To_String (Message),
                              Report      => Report);
                           Log ("texted " & To_Name & " " & Number
                                & Delivery_Note (Report));
                           Texts := Texts + 1;
                        exception
                           when E : Twilio_Sms.Sms_Error
                                  | Twilio_Sms.Sms_Unavailable =>
                              Log ("could not text " & Number & ": "
                                   & Exception_Message (E));
                        end;
                     end if;
                  end if;
               end;
            end loop;
         exception
            when E : others =>
               Log ((if Wanted = "" then "" else Wanted & ": ")
                    & Exception_Message (E));
         end;
      end loop;

      Log ((if Dry_Run then "would tell " else "told ")
           & Natural'Image (Emails) & " by email and"
           & Natural'Image (Texts) & " by text");
   end Tell_Everyone;

   --  One form answer. Answers are keyed by name, so only the last answer
   --  for each name is kept.
   type Answer is record
      Email      : Unbounded_String;
      Preference : Unbounded_String;
      Consented  : Boolean := False;
      Stamp      : Unbounded_String;
   end record;

   package Answer_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (Key_Type => String, Element_Type => Answer);

   Latest_Answers : Answer_Maps.Map;
   Schedule_Emails : Text_Sets.Set;   --  emails on the schedule this cycle
   Answers_Ready   : Boolean := False;  --  the form was read this cycle
   Tabs_Read       : Natural := 0;      --  tabs whose emails were collected

   --  Each volunteer's latest answer on the form's responses sheet sets the
   --  schedule's Notification Preference and Consent for them. A later row
   --  is a later answer, so it replaces an earlier one for the same email.
   type Response is record
      Preference : Unbounded_String;
      Consented  : Boolean := False;
   end record;

   package Response_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (Key_Type => String, Element_Type => Response);

   --  Writes only when the schedule has a Consent heading in row 2 of the
   --  consent column, so a schedule whose column has not been inserted yet
   --  is never overwritten (that would write over the first date).
   procedure Sync_From_Responses (Schedule : Ada_Lib.Sheet.Handle_Type) is
      use Ada_Lib.Sheet;
      Responses : Response_Maps.Map;
      Changes   : Natural := 0;
   begin
      if Responses_Url = Null_Unbounded_String then
         return;
      end if;
      declare
         Form_Book : constant Ada_Lib.Sheet.Spreadsheet_Type :=
           Ada_Lib.Sheet.Open (To_String (Responses_Url));
         Form      : constant Ada_Lib.Sheet.Handle_Type :=
           Ada_Lib.Sheet.Open (Form_Book);
         Answers   : constant Grid_Type := Read_All (Form, Formatted);
         Sched     : constant Grid_Type := Read_All (Schedule, Formatted);
         Email_At, Name_At, Pref_At, Consent_At, Stamp_At : Natural := 0;
      begin
         --  Every email on this tab, for the form-mismatch check.
         for Row in 3 .. Last_Schedule_Row (Sched) loop
            declare
               Address : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Cell (Sched, Row, Email_Column)));
            begin
               if Looks_Like_Address (Address) then
                  Schedule_Emails.Include (Address);
               end if;
            end;
         end loop;
         Tabs_Read := Tabs_Read + 1;

         for C in 1 .. Column_Count (Answers, 1) loop
            declare
               Heading : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Cell (Answers, 1, C)));
            begin
               if Email_At = 0
                 and then Ada.Strings.Fixed.Index (Heading, "email") > 0
               then
                  Email_At := C;
               elsif Name_At = 0 and then Heading = "name" then
                  Name_At := C;
               elsif Pref_At = 0
                 and then Ada.Strings.Fixed.Index (Heading, "notification") > 0
               then
                  Pref_At := C;
               elsif Consent_At = 0
                 and then Ada.Strings.Fixed.Index (Heading, "consent") > 0
               then
                  Consent_At := C;
               elsif Stamp_At = 0
                 and then Ada.Strings.Fixed.Index (Heading, "timestamp") > 0
               then
                  Stamp_At := C;
               end if;
            end;
         end loop;

         if Name_At = 0 or else Email_At = 0 or else Pref_At = 0
           or else Consent_At = 0
         then
            Note_Problem ("the responses sheet needs Name, Email, Notification"
                          & " Preference and Consent headings");
            return;
         end if;

         --  Only the last answer for each name counts: a volunteer who fills
         --  in the form again replaces their earlier answer.
         Latest_Answers.Clear;
         for R in 2 .. Row_Count (Answers) loop
            declare
               Who     : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Cell (Answers, R, Name_At)));
               Address : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Cell (Answers, R, Email_At)));
            begin
               if Who /= "" and then Looks_Like_Address (Address) then
                  Latest_Answers.Include
                    (Who,
                     Answer'
                       (Email      => To_Unbounded_String (Address),
                        Preference =>
                          To_Unbounded_String
                            (Trim (Cell (Answers, R, Pref_At))),
                        Consented  =>
                          Trim (Cell (Answers, R, Consent_At)) /= "",
                        Stamp      =>
                          To_Unbounded_String
                            ((if Stamp_At = 0 then Natural'Image (R)
                              else Trim (Cell (Answers, R, Stamp_At))))));
               end if;
            end;
         end loop;

         for Latest of Latest_Answers loop
            Responses.Include
              (To_String (Latest.Email),
               Response'(Preference => Latest.Preference,
                         Consented  => Latest.Consented));
         end loop;
         Answers_Ready := True;

         if Ada.Characters.Handling.To_Lower
              (Trim (Cell (Sched, 2, Consent_Column))) /= "consent"
         then
            if not Warned.Contains ("consent-heading") then
               Warned.Include ("consent-heading");
               Log ("not syncing from the form yet: type Consent in row 2,"
                    & " column " & To_Letters (Consent_Column)
                    & " of the schedule");
            end if;
            return;
         end if;

         for Row in 3 .. Last_Schedule_Row (Sched) loop
            declare
               Address : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Cell (Sched, Row, Email_Column)));
               Ticked  : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Cell (Sched, Row, Consent_Column)));
            begin
               --  Consent comes only from the form. A box ticked straight in
               --  the schedule, by someone with no form answer, is cleared.
               if Looks_Like_Address (Address)
                 and then not Responses.Contains (Address)
                 and then (Ticked = "true" or else Ticked = "yes")
               then
                  Changes := Changes + 1;
                  if Dry_Run then
                     Log ("would clear consent in row" & Positive'Image (Row)
                          & ": no form answer for it");
                  else
                     Write (Schedule, Row, Consent_Column, "FALSE");
                  end if;
               end if;

               if Responses.Contains (Address) then
                  declare
                     Answer     : constant Response := Responses (Address);
                     Want_Yes   : constant String :=
                       (if Answer.Consented then "TRUE" else "FALSE");
                     Want_Pref  : constant String :=
                       To_String (Answer.Preference);
                  begin
                     if Trim (Cell (Sched, Row, Consent_Column)) /= Want_Yes
                     then
                        Changes := Changes + 1;
                        if Dry_Run then
                           Log ("would set consent to " & Want_Yes
                                & " in row" & Positive'Image (Row));
                        else
                           Write (Schedule, Row, Consent_Column, Want_Yes);
                        end if;
                     end if;
                     if Want_Pref /= ""
                       and then Ada.Characters.Handling.To_Lower
                                  (Trim (Cell (Sched, Row, Prefer_Column)))
                                /= Ada.Characters.Handling.To_Lower (Want_Pref)
                     then
                        Changes := Changes + 1;
                        if Dry_Run then
                           Log ("would set preference to " & Want_Pref
                                & " in row" & Positive'Image (Row));
                        else
                           Write (Schedule, Row, Prefer_Column, Want_Pref);
                        end if;
                     end if;
                  end;
               end if;
            end;
         end loop;

         if Changes > 0 then
            Log ((if Dry_Run then "would update " else "updated ")
                 & Natural'Image (Changes)
                 & " cell(s) from the form responses");
         end if;
      end;
   exception
      when E : others =>
         Log ("could not sync from the form responses: "
              & Exception_Message (E));
         Note_Problem ("could not sync from the form responses: "
                       & Exception_Message (E));
   end Sync_From_Responses;

   --  Someone whose latest form answer uses an email address that is not on
   --  the schedule is asked to fill in the form again. One message per
   --  address per day, so a stuck entry does not send one every cycle.
   procedure Notify_Form_Mismatches (Book : Ada_Lib.Sheet.Spreadsheet_Type) is
      Today : constant String :=
        Schedule_Dates.Iso_Image (Schedule_Dates.Today);
      Link  : constant String := " " & Signup_Url;
   begin
      --  Only when every tab was read this cycle. A tab whose read failed
      --  has its volunteers missing from Schedule_Emails, and would be
      --  reported as not on the schedule.
      if not Answers_Ready or else Schedule_Emails.Is_Empty
        or else Tabs_Read /= Natural (Tabs.Length)
      then
         return;
      end if;
      for Latest of Latest_Answers loop
         declare
            Address : constant String := To_String (Latest.Email);
            Key     : constant String :=
              Ada_Lib.Sheet.Spreadsheet_Id (Book) & "|mismatch|" & Address
              & "|" & Today;
         begin
            if not Schedule_Emails.Contains (Address)
              and then not Sent.Contains (Key)
            then
               if Dry_Run then
                  Log ("would ask " & Address & " to fill in the form again");
                  Ada_Lib.Trace.Log_Here
                    (Trace, "would send the form-mismatch note to "
                     & Address);
               else
                  Ada_Lib.Trace.Log_Here
                    (Trace, "form-mismatch note to " & Address);
                  Gmail_Smtp.Send
                    (Login_Address => Login_Account,
                     From_Name    => To_String (Manager_Name),
                     Reply_To     => To_String (Return_Address),
                     App_Password => To_String (App_Password),
                     To_Name      => "",
                     To_Address   => Address,
                     Subject      => "Please fill in the volunteer form again",
                     Body_Text    =>
                       "Thank you for filling in the volunteer sign-up form"
                       & " for the Unitarian Congregation of West Chester."
                       & " The email address you gave is not on the"
                       & " volunteer schedule, so we could not match your"
                       & " answers to your place on it." & ASCII.LF
                       & ASCII.LF
                       & "Please fill in the form again, using the email"
                       & " address the volunteer coordinator has for you"
                       & " on the schedule." & Link
                       & ASCII.LF & ASCII.LF
                       & "If you are not sure which address is on the"
                       & " schedule, reply to this email." & ASCII.LF);
                  Sent.Add (Key, Address, "asked to redo the form, by email");
                  Log ("asked " & Address & " to fill in the form again");
               end if;
            end if;
         exception
            when E : Gmail_Smtp.Send_Error =>
               Log ("could not email " & Address & ": "
                    & Exception_Message (E));
         end;
      end loop;
   end Notify_Form_Mismatches;

   --  The special events of a schedule tab, in the rows below its Special
   --  Events row. That row has the headings Description, Date, Time and
   --  Person. Person is the name of somebody on the tab, whose own row says
   --  how to reach them. They are told DAYS_BEFORE days ahead, like for the
   --  other dates, but about every event and not just the next one. Events
   --  nobody is scheduled for are announced as the tab's empty dates are.
   --
   --  Data is the tab, People everyone on it. Once an event is over its
   --  description, date and time are erased from the sheet.
   procedure Check_Events
     (Book       : Ada_Lib.Sheet.Spreadsheet_Type;
      Schedule   : Ada_Lib.Sheet.Handle_Type;
      Data       : Ada_Lib.Sheet.Grid_Type;
      Mode       : Schedule_Mode;
      People     : Person_Vectors.Vector;
      --  Only what went wrong: what went out is counted where the batch is
      --  sent, which is after this returns.
      Failed     : in out Natural)
   is
      use Ada_Lib.Sheet;
      Tab      : constant String := Tab_Name (Schedule);
      Headings : constant Natural := Events_Row (Data);
      --  The events end where the substitutes begin, when that marker is
      --  below this one: the rows there are people, not events, and reading
      --  them as events would complain about every one of them.
      Subs     : constant Natural := Substitutes_Row (Data);
      Last_Row : constant Natural :=
        (if Subs > Headings then Subs - 1 else Ada_Lib.Sheet.Row_Count (Data));
      Today    : constant Schedule_Dates.Day_Number := Schedule_Dates.Today;
      Now      : constant Schedule_Dates.Minute_Number :=
        Schedule_Dates.Time_Now;

      --  A problem with what is in the sheet, logged once and included in the
      --  daily report until it is fixed.
      procedure Complain (Message : String) is
         Text : constant String := Tab & ": special events: " & Message;
      begin
         Note_Problem (Text);
         if not Warned.Contains (Text) then
            Warned.Include (Text);
            Failed := Failed + 1;
            Log (Text);
         end if;
      end Complain;

      procedure Fail (Message : String) is
      begin
         Failed := Failed + 1;
         Log (Tab & ": " & Message);
         Note_Problem (Tab & ": " & Message);
      end Fail;

      --  The column headed Heading, or Also where a sheet uses that name for
      --  it instead: the column naming who is scheduled has been headed both
      --  Person and Name, Name being what the people above it are headed by.
      function Heading_Column
        (Heading : String; Also : String := "") return Natural is
      begin
         for Column in 1 .. Column_Count (Data, Headings) loop
            declare
               Found : constant String := Ada.Characters.Handling.To_Lower
                 (Trim (Cell (Data, Headings, Column)));
            begin
               if Found = Heading
                 or else (Also /= "" and then Found = Also)
               then
                  return Column;
               end if;
            end;
         end loop;
         Complain ("there is no column headed " & Heading
                   & (if Also = "" then "" else " or " & Also)
                   & " in row" & Headings'Image);
         return 0;
      end Heading_Column;

      --  The person called Name. Rows are searched and not People, as in a
      --  Dynamic schedule that has only one person for each address.
      procedure Find_Person
        (Name : String; Found : out Boolean; Who : out Person)
      is
         function Lower (S : String) return String is
           (Ada.Characters.Handling.To_Lower (Trim (S)));
      begin
         Found := False;
         Who := (Row => 1, others => <>);
         for Row in 1 .. Headings - 1 loop
            if Lower (Cell (Data, Row, Name_Column)) = Lower (Name)
              and then Looks_Like_Address
                         (Trim (Cell (Data, Row, Email_Column)))
            then
               declare
                  function Text (Column : Column_Type) return Unbounded_String
                  is (To_Unbounded_String (Trim (Cell (Data, Row, Column))));
               begin
                  Who :=
                    (Name      => Text (Name_Column),
                     Address   => Text (Email_Column),
                     Phone     => Text (Phone_Column),
                     Prefers   => Text (Prefer_Column),
                     Consented =>
                       Lower (Cell (Data, Row, Consent_Column)) in
                         "true" | "yes",
                     Row       => Row,
                     others    => <>);
                  Found := True;
                  return;
               end;
            end if;
         end loop;
      end Find_Person;

      Description_At, Date_At, Time_At, Person_At : Natural;

      --  Rows that have left the schedule: an event that is over, or one
      --  whose last reminder has gone out. They are deleted after the pass
      --  and from the bottom up, because deleting a row renumbers the rows
      --  below it, while Data and the row numbers taken from it do not
      --  change.
      type Finished_Row is record
         Row    : Positive;
         Reason : Unbounded_String;
      end record;
      package Row_Vectors is new Ada.Containers.Vectors
        (Positive, Finished_Row);
      Finished_Rows : Row_Vectors.Vector;

      procedure Check_Event (Row : Positive; Date : Schedule_Dates.Day_Number)
      is
         Given       : constant String :=
           Trim (Cell (Data, Row, Description_At));
         Description : constant String :=
           (if Given = "" then "special event" else Given);
         Time_Cell   : constant String := Trim (Cell (Data, Row, Time_At));
         Has_Time    : Boolean;
         Time        : Schedule_Dates.Minute_Number;

         function Time_Text return String is
           (if Has_Time then Schedule_Dates.Time_Image (Time)
            elsif Time_Cell = "" then "a time to be announced"
            else Time_Cell);

         --  Without a time it can read, an event is over when its day is.
         function Is_Over return Boolean is
           (Reminder_Due.Is_Over (Date, Time, Has_Time, Today, Now));

         --  The two reminders this row is owed. Each is sent only when its
         --  own option is above zero, and the hours one also needs the Time
         --  cell: it is what the hours count back from.
         Owes_Days  : constant Boolean := Days_Before > 0;
         Owes_Hours : Boolean;   --  set once the Time cell has been read

         --  What has gone out for this row during this pass. A dry run
         --  records nothing, so these are how it knows the row is finished.
         Sent_Days, Sent_Hours : Boolean := False;

         --  The sent log entry for one of this row's messages. Kind keeps
         --  the row's messages apart from each other, so that sending one
         --  never silences another.
         function Event_Key (Who : Person; Kind : String) return String is
           (Spreadsheet_Id (Book) & "|" & Tab & "|"
            & Ada.Characters.Handling.To_Lower
                (To_String (Who.Address) & "|" & To_String (Who.Name))
            & "|" & Schedule_Dates.Iso_Image (Date) & "|" & Time_Text
            & "|" & Description & "|" & Kind);

         --  The row leaves the tab once this pass is over. The deleting is
         --  left until then because it renumbers the rows below, which the
         --  pass is still working through.
         procedure Finish (Reason : String) is
         begin
            Finished_Rows.Append
              (Finished_Row'(Row    => Row,
                             Reason => To_Unbounded_String (Reason)));
         end Finish;

         --  Send Who a message once the event is at most Ahead days away but
         --  still more than After days. Kind tells its entry in the sent log
         --  from those of the event's other messages.
         procedure Send
           (Who          : Person;
            Channel      : Channel_Kind;
            Messages     : Message_Set;
            Label        : String;
            Ahead, After : Integer;
            Kind, Note   : String;
            By_Hours     : Boolean := False)
         is
            Address  : constant String := To_String (Who.Address);
            --  A dry run shows each reminder as it will go out: the days one
            --  at its lead time, or today if that has passed, and the hours
            --  one on the day of the event itself. Not with --due-now, which
            --  asks what is due now and is answered by the day it is.
            Send_Day : constant Schedule_Dates.Day_Number :=
              (if not Dry_Run or else Due_Now then Today
               elsif By_Hours then Date
               else Schedule_Dates.Day_Number'Max
                      (Today, Date - Schedule_Dates.Day_Number (Ahead)));
            Key      : constant String := Event_Key (Who, Kind);

            procedure Deliver (Channel : Channel_Kind) is
            begin
               if Reached (Key, Channel) then
                  if Dry_Run then
                     Log (Tab & ": already sent to " & Address & " about "
                          & Description & " on "
                          & Schedule_Dates.Long_Image (Date)
                          & (if Channel = By_Text then " (text)" else ""));
                  end if;
                  return;
               end if;
               Send_Reminder
                 ((if Mode = Dynamic then Label else Tab), Messages, Who,
                  Channel, Date, Send_Day, Label, Description, Time_Text,
                  Key   => Key,
                  About => Tab & " for " & Description & " on "
                           & Schedule_Dates.Iso_Image (Date) & Note);
               if By_Hours then
                  Sent_Hours := True;
               else
                  Sent_Days := True;
               end if;
            end Deliver;
         begin
            if By_Hours then
               --  Sent once the event itself is within HOURS_BEFORE and has
               --  not started. A preview shows it whatever the hour, there
               --  being no point in one that waits for the evening; a date
               --  with no time has nothing to count back from either way.
               if not Has_Time
                 or else not (Previewing
                              or else Reminder_Due.Hours_Reminder_Due
                                        (Date, Time, Has_Time, Today, Now,
                                         Hours_Before))
               then
                  return;
               end if;
            elsif not Reminder_Due.Within_Days (Date, Send_Day, Ahead, After)
            then
               return;
            end if;
            Deliver (Channel);
         exception
            when E : Gmail_Smtp.Send_Error | Twilio_Sms.Sms_Unavailable =>
               Fail ("could not reach " & Address & " about " & Description
                     & ": " & Exception_Message (E));
            when E : Twilio_Sms.Sms_Error =>
               --  The number is no good, so email instead, unless the email
               --  has gone already.
               Fail ("could not text " & Address & " about " & Description
                     & ": " & Exception_Message (E));
               if Address /= "" and then not Reached (Key, By_Email) then
                  begin
                     Deliver (By_Email);
                  exception
                     when F : Gmail_Smtp.Send_Error =>
                        Fail ("the email to " & Address & " also failed: "
                              & Exception_Message (F));
                  end;
               end if;
         end Send;

         --  Send Who a message by the channels they want.
         procedure Tell
           (Who          : Person;
            Messages     : Message_Set;
            Label        : String;
            Ahead, After : Integer;
            Kind, Note   : String;
            By_Hours     : Boolean := False) is
         begin
            for Channel in Channel_Kind loop
               if Wants (Who, Channel) then
                  Send (Who, Channel, Messages, Label, Ahead, After, Kind,
                        Note, By_Hours);
               end if;
            end loop;
            Sent.Write_Held;
         end Tell;

         --  Whether every reminder this row is owed has reached Who. A real
         --  run asks Reached, which counts both what the sent log holds and
         --  what this check has made ready and not yet sent; a dry run
         --  records nothing, so it goes by what this pass produced.
         function All_Sent (Who : Person) return Boolean is
            Wanted : Boolean := False;
         begin
            for Channel in Channel_Kind loop
               if Wants (Who, Channel) then
                  Wanted := True;
                  if not Dry_Run then
                     if Owes_Days
                       and then not Reached
                                      (Event_Key (Who, "event"), Channel)
                     then
                        return False;
                     elsif Owes_Hours
                       and then not Reached
                                      (Event_Key (Who, "event-hours"), Channel)
                     then
                        return False;
                     end if;
                  end if;
               end if;
            end loop;
            --  Somebody who wants neither email nor text is never written
            --  to, and the row waits for the event to be over instead.
            if not Wanted then
               return False;
            end if;
            return (not Dry_Run)
              or else ((not Owes_Days or else Sent_Days)
                       and then (not Owes_Hours or else Sent_Hours));
         end All_Sent;

         --  Nobody is scheduled: tell the same people as for an empty date
         --  of a Dynamic schedule, or an empty job of a Static one.
         procedure Report_Empty is
            --  What nobody is scheduled for: the {tab} of the messages, or
            --  the {job} of those of a Static schedule.
            Label : constant String :=
              (if Mode = Dynamic
               then Tab & " (special event: " & Description & ", " & Time_Text
                 & ")"
               else "the special event " & Description & ", " & Time_Text
                 & ",");
            Note  : constant String := ", nobody signed up";
            --  Who is told when nobody signed up: the tab's supervisor,
            --  or the alert address and number when no SUPERVISOR row
            --  names one.
            To_Address : constant Unbounded_String := Unassigned_Address;
            To_Phone   : constant Unbounded_String := Unassigned_Phone;
            Alert : constant Person :=
              (Name => Unassigned_Name,
               Address => To_Address, Phone => To_Phone,
               Prefers => Unassigned_Prefers,
               Consented => True, Row => 1, others => <>);

            --  Whether that notice goes out on Channel: there is an address
            --  or a number to send it to, and column E of the SUPERVISOR
            --  row asked for that channel. A supervisor is always reached
            --  one way or the other -- their address is required, and Wants
            --  answers email where a text was asked for but texting is not
            --  set up -- so the fallback below to the first person on the
            --  tab still only happens when no alert is set at all.
            function Wanted_Here (Channel : Channel_Kind) return Boolean is
              ((if Channel = By_Email then To_Address else To_Phone)
                 /= Null_Unbounded_String
               and then Wants (Alert, Channel));
         begin
            if Mode = Dynamic and then Has_Early then
               for P of People loop
                  Tell (P, Early, Label, Early_Days, Days_Before,
                        "event-unassigned-early", Note & " (early warning)");
               end loop;
            end if;
            if not Has_Unassigned then
               null;
            elsif Mode = Static then
               for P of People loop
                  Tell (P, Unassigned, Label, Days_Before, -1,
                        "event-unassigned", Note);
               end loop;
               --  As for a static job: the supervisor hears as well, on the
               --  channel their row asked for, or the alert address and
               --  number when no SUPERVISOR row names one.
               if Wanted_Here (By_Email) then
                  Send (Alert, By_Email, Unassigned, Label, Days_Before, -1,
                        "event-alert", Note);
               end if;
               if Wanted_Here (By_Text) then
                  Send (Alert, By_Text, Unassigned, Label, Days_Before, -1,
                        "event-alert", Note);
               end if;
               if Wanted_Here (By_Email) or else Wanted_Here (By_Text) then
                  Sent.Write_Held;
               end if;
            elsif Wanted_Here (By_Email) or else Wanted_Here (By_Text) then
               if Wanted_Here (By_Email) then
                  Send (Alert, By_Email, Unassigned, Label, Days_Before, -1,
                        "event-unassigned", Note);
               end if;
               if Wanted_Here (By_Text) then
                  Send (Alert, By_Text, Unassigned, Label, Days_Before, -1,
                        "event-unassigned", Note);
               end if;
               Sent.Write_Held;
            elsif not People.Is_Empty then
               Tell (People.First_Element, Unassigned, Label, Days_Before, -1,
                     "event-unassigned", Note);
            end if;
         end Report_Empty;

         Name  : constant String := Trim (Cell (Data, Row, Person_At));
         Found : Boolean;
         Who   : Person;
      begin
         Schedule_Dates.Parse_Time (Time_Cell, Has_Time, Time);
         if Time_Cell /= "" and then not Has_Time then
            Complain ("row" & Row'Image & ": """ & Time_Cell
                      & """ is not a time");
         end if;
         Owes_Hours := Hours_Before > 0 and then Has_Time;

         --  Said once per event: the hours reminder is asked for, but this
         --  row has no time of day for it to count back from.
         if Hours_Before > 0 and then not Has_Time then
            declare
               Note : constant String :=
                 Tab & ": " & Description & " on "
                 & Schedule_Dates.Iso_Image (Date)
                 & " has no time of day, so only the reminder"
                 & Natural'Image (Days_Before) & " days ahead is sent";
            begin
               if not Warned.Contains (Note) then
                  Warned.Include (Note);
                  Log (Note);
               end if;
            end;
         end if;

         if Is_Over then
            Finish (Description & " on " & Schedule_Dates.Long_Image (Date)
                    & " at " & Time_Text & ", which is over");
         elsif Name = "" then
            Report_Empty;
         else
            Find_Person (Name, Found, Who);
            if Found then
               declare
                  Wording : constant Message_Set :=
                    (Email_Text => Reminder_Text.Default_Event_Template
                                     (With_Tab => Mode = Dynamic),
                     Text_Text  => Reminder_Text.Default_Event_Text
                                     (With_Tab => Mode = Dynamic),
                     Has_Text   => True);
               begin
                  if Owes_Days then
                     Tell (Who, Wording, Tab, Days_Before, -1, "event", "");
                  end if;
                  if Owes_Hours then
                     Tell (Who, Wording, Tab, Days_Before, -1, "event-hours",
                           ", hours before it", By_Hours => True);
                  end if;
                  --  The row goes once its last reminder has gone out, which
                  --  with both lead times is the hours one, so shortly before
                  --  the event itself rather than after it.
                  if All_Sent (Who) then
                     Finish (Description & " on "
                             & Schedule_Dates.Long_Image (Date) & " at "
                             & Time_Text & ", whose reminders have all gone");
                  end if;
               end;
            else
               Complain ("row" & Row'Image & ": nobody on the schedule is"
                         & " called """ & Name & """");
            end if;
         end if;
      exception
         when E : Sheet_Error =>
            Fail ("could not deal with " & Description & ": "
                  & Exception_Message (E));
      end Check_Event;

   begin
      if Headings = 0 then
         return;
      end if;
      Description_At := Heading_Column ("description");
      Date_At := Heading_Column ("date");
      Time_At := Heading_Column ("time");
      Person_At := Heading_Column ("person", "name");
      if Description_At = 0 or else Date_At = 0 or else Time_At = 0
        or else Person_At = 0
      then
         return;
      end if;

      for Row in Headings + 1 .. Last_Row loop
         declare
            Text  : constant String := Trim (Cell (Data, Row, Date_At));
            Valid : Boolean;
            Date  : Schedule_Dates.Day_Number;
         begin
            --  A row without a date is empty, or an event that was erased.
            if Text /= "" then
               Schedule_Dates.Parse (Text, Valid, Date);
               if Valid then
                  Check_Event (Row, Date);
               else
                  Complain ("row" & Row'Image & ": """ & Text
                            & """ is not a date");
               end if;
            end if;
         end;
      end loop;

      --  Bottom up, so that a row still to go keeps the number it was found
      --  at. A row somebody has changed since the tab was read is left
      --  alone: what is in it now is not what the reminders went out for.
      for Index in reverse 1 .. Finished_Rows.Last_Index loop
         declare
            Item  : constant Finished_Row := Finished_Rows (Index);
            Width : constant Positive :=
              Positive'Max (Positive'Max (Description_At, Date_At),
                            Positive'Max (Time_At, Person_At));
            Cells : constant Value_Array :=
              Read_Array (Schedule, Item.Row, 1, Width, Unformatted);
         begin
            if (for some Column in 1 .. Width =>
                  To_String (Cells (Column)) /= Cell (Data, Item.Row, Column))
            then
               Log (Tab & ": row" & Item.Row'Image & " has changed since it"
                    & " was read, so " & To_String (Item.Reason)
                    & " stays in the sheet");
            else
               if not Dry_Run then
                  Delete_Rows (Schedule, Item.Row);
               end if;
               Log (Tab
                    & (if Dry_Run then ": would delete " else ": deleted ")
                    & To_String (Item.Reason));
            end if;
         exception
            when E : Sheet_Error =>
               Fail ("could not delete " & To_String (Item.Reason) & ": "
                     & Exception_Message (E));
         end;
      end loop;
   end Check_Events;

   ---------------------------------------------------------------------
   --  Rolling a Dynamic schedule's dates
   ---------------------------------------------------------------------

   --  A cap on one run, so a tab whose dates stopped being looked after a
   --  year ago is not rewritten column by column in a single pass; the next
   --  day's run takes the next twelve.
   Max_Rolls : constant := 12;

   --  The two columns of the status tab, past the three Record_Send writes,
   --  that say what the last roll dropped. A schedule that was rolled by
   --  the retired Apps Script already has them, under the headings it
   --  wrote, which is why Record_Rolled writes headings only into cells
   --  that are empty.
   Dropped_First_Column : constant Ada_Lib.Sheet.Column_Type := 4;
   Dropped_Last_Column  : constant Ada_Lib.Sheet.Column_Type := 5;

   --  Note in the status tab which dates the roll just dropped.
   procedure Record_Rolled (Book        : Ada_Lib.Sheet.Spreadsheet_Type;
                            Tab         : String;
                            First, Last : Schedule_Dates.Day_Number)
   is
      use Ada_Lib.Sheet;
      Status : constant Handle_Type := Open (Book, To_String (Status_Tab));
      Data   : constant Grid_Type := Read_All (Status, Formatted);
      Row    : Natural := 0;
   begin
      for R in 1 .. Row_Count (Data) loop
         if Trim (Cell (Data, R, 1)) = Tab then
            Row := R;
            exit;
         end if;
      end loop;
      if Row = 0 then
         --  Record_Send makes the row; nothing to write to until it has.
         return;
      end if;
      --  Name the two columns, on a tab that has a heading row and nothing
      --  in them yet, so they do not read as two columns of bare dates.
      if Trim (Cell (Data, 1, 1)) = "Tab"
        and then Trim (Cell (Data, 1, Dropped_First_Column)) = ""
        and then Trim (Cell (Data, 1, Dropped_Last_Column)) = ""
      then
         Write (Status, 1, Dropped_First_Column, "1st date dropped");
         Write (Status, 1, Dropped_Last_Column, "last date dropped");
      end if;
      Write (Status, Row, Dropped_First_Column,
             Schedule_Dates.Iso_Image (First));
      Write (Status, Row, Dropped_Last_Column,
             Schedule_Dates.Iso_Image (Last));
   exception
      when E : others =>
         Log (Tab & ": could not record the rolled dates in """
              & To_String (Status_Tab) & """: " & Exception_Message (E));
   end Record_Rolled;

   --  Drop every date column more than AGE_WEEKS weeks past and add one at
   --  the end for each dropped, so the tab always shows the same span of
   --  weeks. This runs once a day, after the reminders have gone out, so a
   --  column is never taken away before the reminders that read it are sent.
   --
   --  Data is the tab as it was read before sending. Everything needed is
   --  taken out of it first, because it is stale the moment a column goes.
   procedure Roll_Dates (Book     : Ada_Lib.Sheet.Spreadsheet_Type;
                         Schedule : Ada_Lib.Sheet.Handle_Type;
                         Data     : Ada_Lib.Sheet.Grid_Type)
   is
      use Ada_Lib.Sheet;
--    use type Schedule_Dates.Day_Number;

      Tab      : constant String := Tab_Name (Schedule);
      Today    : constant Schedule_Dates.Day_Number := Schedule_Dates.Today;
      Cutoff   : constant Schedule_Dates.Day_Number :=
        Today - Schedule_Dates.Day_Number (Age_Weeks) * 7;
      --  One roll a day, however often the program looks at the schedule.
      Key      : constant String :=
        "roll " & To_String (Schedule_Name) & " " & Tab;
      Date_Row : Natural := 0;

   begin
      if Status_Tab = Null_Unbounded_String then
         --  Without the status tab there is nowhere to say what was
         --  dropped, and the schedule is not set up for rolling.
         if Roll_Only then
            Log (Tab & ": the Options tab names no STATUS_TAB, so there is"
                 & " nowhere to record a roll; not rolling");
         end if;
         return;
      end if;

      --  The date row is the first row whose cell in the date column reads
      --  as a date: row 1 in every schedule so far, found rather than
      --  assumed.
      for Row in 1 .. Natural'Min (5, Row_Count (Data)) loop
         declare
            Valid : Boolean;
            Date  : Schedule_Dates.Day_Number;
         begin
            Schedule_Dates.Parse
              (Trim (Cell (Data, Row, Date_Column)), Valid, Date);
            if Valid then
               Date_Row := Row;
               exit;
            end if;
         end;
      end loop;

      if Date_Row = 0 then
         Log (Tab & ": no dates in column " & To_Letters (Date_Column)
              & ", so not rolling");
         return;
      end if;

      declare
         --  The run of dates, and the serial number behind each. Room for
         --  the dates found and every one a single run could add.
         type Column_Date is record
            Date     : Schedule_Dates.Day_Number;
            Time     : Schedule_Dates.Minute_Number := 0;
            Has_Time : Boolean := False;
         end record;

         --  A date written back the way the sheet reads one, so the cell
         --  shows a date: 2026-12-06 09:30. The time matters, since
         --  HOURS_BEFORE reminders read it out of the same cell.
         function Date_Text (Item : Column_Date) return String is
            Hour   : constant Natural := Item.Time / 60;
            Minute : constant Natural := Item.Time mod 60;
            function Two (Value : Natural) return String is
              ((if Value < 10 then "0" else "")
               & Trim (Natural'Image (Value)));
         begin
            return Schedule_Dates.Iso_Image (Item.Date)
              & (if Item.Has_Time
                 then " " & Two (Hour) & ":" & Two (Minute) else "");
         end Date_Text;
         Dates  : array (1 .. Column_Count (Data, Date_Row)
                              + Max_Rolls + 1) of Column_Date;
         First  : Positive := 1;
         Last   : Natural := 0;
         Drop   : Natural := 0;
         --  The rows a checkbox belongs in, so the added column starts
         --  unticked in each of them, as the deleted one was.
         People : array (1 .. Row_Count (Data)) of Boolean :=
           (others => False);
      begin
         for Column in Date_Column .. Column_Type (Column_Count
                                                     (Data, Date_Row))
         loop
            declare
               Text  : constant String := Trim (Cell (Data, Date_Row, Column));
               Valid : Boolean;
               Date  : Schedule_Dates.Day_Number;
            begin
               Schedule_Dates.Parse (Text, Valid, Date);
               exit when not Valid;
               Last := Last + 1;
               Dates (Last).Date := Date;
               Schedule_Dates.Parse_Time
                 (Text, Dates (Last).Has_Time, Dates (Last).Time);
            end;
         end loop;

         if Last - First < 1 then
            Log (Tab & ": fewer than two dates in row"
                 & Natural'Image (Date_Row) & ", so not rolling");
            return;
         end if;

         while Drop < Max_Rolls
           and then Drop < Last - First
           and then Dates (First + Drop).Date < Cutoff
         loop
            Drop := Drop + 1;
         end loop;

         if Drop = 0 then
            if Roll_Only then
               --  Asked for a roll, so say why there is not one, as the
               --  spreadsheet's own menu does.
               Log (Tab & ": nothing to roll; the oldest date is "
                    & Schedule_Dates.Iso_Image (Dates (First).Date)
                    & " and dates are kept until "
                    & Schedule_Dates.Iso_Image (Cutoff));
            end if;
            return;
         end if;

         if not Dry_Run and then not Roll_Only
           and then Sent.Sent_Since (Key, Today)
         then
            --  Already rolled today. The program looks at a schedule every
            --  few minutes; the dates move once a day. --roll-only and
            --  --roll-what were asked for it, so they go ahead whatever the
            --  log says; rolling twice in a day drops nothing the first did
            --  not, since the cutoff has not moved.
            return;
         end if;

         --  Only the rota's own rows: a date checkbox below a Substitutes
         --  marker would be read by nobody, a substitute being asked with
         --  their own box instead, so adding one every week just invites a
         --  tick that does nothing.
         for Row in 1 .. Last_Schedule_Row (Data) loop
            People (Row) := Looks_Like_Address
              (Trim (Cell (Data, Row, Email_Column)));
         end loop;

         declare
            Dropped_First : constant Schedule_Dates.Day_Number :=
              Dates (First).Date;
            Dropped_Last  : Schedule_Dates.Day_Number := Dates (First).Date;
            --  Every date going and every one coming, for one line at the
            --  end that says what the roll comes to.
            Removed       : Unbounded_String;
            Added         : Unbounded_String;

            procedure Note (List : in out Unbounded_String;
                            Date : Schedule_Dates.Day_Number) is
            begin
               if List /= Null_Unbounded_String then
                  Append (List, ", ");
               end if;
               Append (List, Schedule_Dates.Iso_Image (Date));
            end Note;

         begin
            for Each in 1 .. Drop loop
               declare
                  Step     : Integer :=
                    Integer (Dates (Last).Date - Dates (Last - 1).Date);
                  New_Date : Schedule_Dates.Day_Number;
                  --  Where the dates end once the oldest column has gone.
                  Last_Col : Column_Type;
               begin
                  if Step < 1 then
                     Step := 7;
                  end if;
                  New_Date := Dates (Last).Date
                    + Schedule_Dates.Day_Number (Step);

                  if Dry_Run then
                     Log (Tab & ": would remove "
                          & Schedule_Dates.Iso_Image (Dates (First).Date)
                          & " from column " & To_Letters (Date_Column)
                          & " and add "
                          & Schedule_Dates.Iso_Image (New_Date)
                          & " at column "
                          & To_Letters (Date_Column
                                          + Column_Type (Last - First)));
                  else
                     --  The next column's date may be a formula counting
                     --  from the one about to go. Write what it comes to as
                     --  a plain value first, or deleting leaves it counting
                     --  from a cell that is not there.
                     Write (Schedule, Date_Row, Date_Column + 1,
                            Date_Text (Dates (First + 1)));

                     Delete_Columns (Schedule, Date_Column);
                     Last_Col := Date_Column
                       + Column_Type (Last - First) - 1;
                     Insert_Columns (Schedule, Last_Col + 1);
                     --  A formula counting from the date before it, so the
                     --  row stays in step if the first date is ever changed
                     --  by hand.
                     Write (Schedule, Date_Row, Last_Col + 1,
                            "=" & To_Letters (Last_Col)
                            & Trim (Natural'Image (Date_Row))
                            & "+" & Trim (Integer'Image (Step)));
                     --  The added column starts unticked, and with the
                     --  checkboxes themselves: an inserted column takes the
                     --  look of its neighbour but not its data validation,
                     --  and without that the ticks show as the words TRUE
                     --  and FALSE.
                     declare
                        First_Person : Natural := 0;
                        Last_Person  : Natural := 0;
                     begin
                        for Row in People'Range loop
                           if People (Row) then
                              if First_Person = 0 then
                                 First_Person := Row;
                              end if;
                              Last_Person := Row;
                              Write (Schedule, Row_Type (Row), Last_Col + 1,
                                     "FALSE");
                           end if;
                        end loop;
                        if First_Person > 0 then
                           Set_Checkboxes
                             (Schedule, Last_Col + 1,
                              Row_Type (First_Person), Row_Type (Last_Person));
                        end if;
                     end;

                     Log (Tab & ": removed "
                          & Schedule_Dates.Iso_Image (Dates (First).Date)
                          & ", added " & Schedule_Dates.Iso_Image (New_Date)
                          & " in column " & To_Letters (Last_Col + 1));
                  end if;

                  Note (Removed, Dates (First).Date);
                  Note (Added, New_Date);
                  Dropped_Last := Dates (First).Date;
                  Last := Last + 1;
                  Dates (Last) :=
                    (Date     => New_Date,
                     Time     => Dates (Last - 1).Time,
                     Has_Time => Dates (Last - 1).Has_Time);
                  First := First + 1;
               end;
            end loop;

            --  What the roll comes to, in one line: the program may be
            --  rolling several tabs, and the detail above is a line each.
            Log (Tab & (if Dry_Run then ": would remove " else ": removed ")
                 & To_String (Removed)
                 & (if Dry_Run then " and add " else " and added ")
                 & To_String (Added));

            if not Dry_Run then
               Sent.Add (Key, "-",
                         "rolled " & Schedule_Dates.Iso_Image (Dropped_First)
                         & " to " & Schedule_Dates.Iso_Image (Dropped_Last)
                         & " away");
               Record_Rolled (Book, Tab, Dropped_First, Dropped_Last);
            end if;
         end;
      end;
   exception
      when E : others =>
         Log (Tab & ": could not roll the dates: " & Exception_Message (E));
         Note_Problem (Tab & ": could not roll the dates: "
                       & Exception_Message (E));
   end Roll_Dates;

   procedure Check_Schedule (Book     : Ada_Lib.Sheet.Spreadsheet_Type;
                             Schedule : Ada_Lib.Sheet.Handle_Type;
                             Messages : Message_Set;
                             On_Day   : Message_Set)
   is
      use Ada_Lib.Sheet;
      Tab       : constant String := Tab_Name (Schedule);
      Data      : constant Grid_Type := Read_All (Schedule, Unformatted);
      Today     : constant Schedule_Dates.Day_Number := Schedule_Dates.Today;
      --  The time of day now, for HOURS_BEFORE: the hours reminder needs
      --  to know how long it is until the event, not just which day.
      Now       : constant Schedule_Dates.Minute_Number :=
        Schedule_Dates.Time_Now;
      People    : Person_Vectors.Vector;
      Taken     : Date_Sets.Set;   --  dates somebody is down for
      Lead      : constant Schedule_Dates.Day_Number :=
        Schedule_Dates.Day_Number (Days_Before);
      Sent_Count, Failed : Natural := 0;

      --  The Person for Address, added on first sight; one per address even
      --  if it appears on several rows.
      function Index_Of (Name, Address, Phone, Prefers : String;
                        Row : Positive) return Positive
      is
         Lower : constant String := Ada.Characters.Handling.To_Lower (Address);
      begin
         for I in 1 .. People.Last_Index loop
            if Ada.Characters.Handling.To_Lower
                 (To_String (People (I).Address)) = Lower
            then
               return I;
            end if;
         end loop;
         People.Append (Person'(Name    => To_Unbounded_String (Name),
                                Address => To_Unbounded_String (Address),
                                Phone   => To_Unbounded_String (Phone),
                                Prefers => To_Unbounded_String (Prefers),
                                Row     => Row,
                                others  => <>));
         return People.Last_Index;
      end Index_Of;

      --  The date row's entry for Wanted, or for the earliest date that has
      --  not passed when Wanted is zero; no date parses to zero, every date
      --  being 1990 or later. The dates are read from any row with no email
      --  address in it, and the time of day comes from the same cell, a
      --  Sheets date carrying it as the fraction of its serial number.
      type Tab_Date is record
         Date     : Schedule_Dates.Day_Number := 0;
         Time     : Schedule_Dates.Minute_Number := 0;
         Has_Time : Boolean := False;
         Found    : Boolean := False;
      end record;

      function Tab_Date_Of
        (Wanted : Schedule_Dates.Day_Number) return Tab_Date
      is
         Result : Tab_Date;
         Widest : Natural := 0;
      begin
         for Row in 1 .. Last_Schedule_Row (Data) loop
            Widest := Natural'Max (Widest, Column_Count (Data, Row));
         end loop;
         if Widest < Natural (Date_Column) then
            return Result;
         end if;
         for Row in 1 .. Last_Schedule_Row (Data) loop
            if not Looks_Like_Address (Trim (Cell (Data, Row, Email_Column)))
            then
               for Column in Date_Column .. Column_Type (Widest) loop
                  declare
                     Text  : constant String :=
                       Trim (Cell (Data, Row, Column));
                     Valid : Boolean;
                     Date  : Schedule_Dates.Day_Number;
                     Has_T : Boolean;
                     Time  : Schedule_Dates.Minute_Number;
                  begin
                     Schedule_Dates.Parse (Text, Valid, Date);
                     if Valid
                       and then (if Wanted = 0
                                 then Date >= Today
                                   and then (not Result.Found
                                             or else Date < Result.Date)
                                 else Date = Wanted and then not Result.Found)
                     then
                        Schedule_Dates.Parse_Time (Text, Has_T, Time);
                        Result := (Date     => Date,
                                   Time     => Time,
                                   Has_Time => Has_T,
                                   Found    => True);
                     end if;
                  end;
               end loop;
            end if;
         end loop;
         return Result;
      end Tab_Date_Of;

      --  The substitutes, when the schedule has a tab of them: people who are
      --  not on the rota but can be asked to cover a date nobody signed up
      --  for. The tab is the one named after this tab, so a schedule watching
      --  several can keep a list for each, or plainly Substitutes for the
      --  whole schedule. Its rows are read in the same columns as the rota's,
      --  name, email, phone, preference, consent, with two of its own:
      --  SUBSTITUTE_COLUMN, the box one ticks, and SUBSTITUTE_DATE, whose
      --  first row holds the date in question -- the one cell of that column
      --  the program reads or writes.
      --
      --  That cell names the date the substitutes are for: the one they are
      --  being asked about while it is nobody's, and then the one a
      --  substitute has taken, the first row to tick taking it. A ticked box
      --  beside it is the commitment: the date counts as filled and they join
      --  the people to be reminded about it. Once the event has been and
      --  gone the cell and the box are cleared, and the substitutes are free
      --  to be asked again.
      --
      --  Then, if the date is still nobody's and the early warning is due,
      --  every substitute who has not taken a date is asked.
      procedure Check_Substitutes is
         Named     : constant String := Tab & " Substitutes";
         Open_Date : constant Tab_Date := Tab_Date_Of (0);

         --  Whether the sheet has a tab of this name. Opening one that is not
         --  there raises rather than asking Google, the list of tabs having
         --  been read when the schedule itself was opened.
         function Has_Tab (Name : String) return Boolean is
         begin
            declare
               Probe : constant Handle_Type := Open (Book, Name);
            begin
               return Is_Open (Probe);
            end;
         exception
            when Sheet_Error =>
               return False;
         end Has_Tab;

         --  Everything that reads or writes the substitutes' own tab.
         procedure Use_Tab (Handle : Handle_Type; Rows : Grid_Type) is
            function Address_Of (Row : Positive) return String is
              (Trim (Cell (Rows, Row, Email_Column)));
            function Ticked (Row : Positive) return Boolean is
              (Trim (Cell (Rows, Row, Column_Type (Substitute_Column)))
                 = "TRUE");

            --  The substitute on Row, carrying the date they have taken.
            function Substitute_Person
              (Row : Positive; Date : Tab_Date) return Person
            is
               Consent : constant String := Ada.Characters.Handling.To_Lower
                 (Trim (Cell (Rows, Row, Consent_Column)));
            begin
               return
                 (Name      => To_Unbounded_String
                    (Trim (Cell (Rows, Row, Name_Column))),
                  Address   => To_Unbounded_String (Address_Of (Row)),
                  Phone     => To_Unbounded_String
                    (Trim (Cell (Rows, Row, Phone_Column))),
                  Prefers   => To_Unbounded_String
                    (Trim (Cell (Rows, Row, Prefer_Column))),
                  Consented => Consent = "true" or else Consent = "yes",
                  Row       => Row,
                  Date      => Date.Date,
                  Has_Date  => Date.Found,
                  Time      => Date.Time,
                  Has_Time  => Date.Has_Time,
                  Is_Substitute => True);
            end Substitute_Person;

            --  The date cell: the first row of the date column, and the only
            --  cell of that column the program reads or writes. It names the
            --  date the substitutes are for -- the tab's next date, today's
            --  own if the tab has one -- while nobody has signed up for it,
            --  and it goes on naming it once one of them has taken it: the
            --  ticked box says who, and this cell says what for. It is
            --  cleared when the event has been and gone, or when somebody on
            --  the rota signs up for the date after all.
            --
            --  The first row is a heading row, so the cell is left alone if
            --  it turns out to hold somebody's own row instead. There is
            --  then nowhere to say which date, and nothing is asked.
            Have_Cell  : constant Boolean :=
              Row_Count (Rows) >= 1
              and then not Looks_Like_Address (Address_Of (1));
            Cell_Text  : constant String :=
              (if Have_Cell
               then Trim (Cell (Rows, 1, Column_Type (Substitute_Date)))
               else "");

            --  What that cell holds. Anything there that is not a date, such
            --  as a heading, leaves Shown false and is written over only
            --  when there is a date to show.
            Shown      : Boolean := False;
            Shown_Date : Schedule_Dates.Day_Number := 0;

            --  Whether the open date wants a substitute: still nobody's on
            --  the rota, and its event not yet been and gone.
            Needed     : Boolean := False;

            --  The date a ticked box answers, and the first row to have
            --  ticked it; zero rows means nobody has answered.
            Cover_Date : Schedule_Dates.Day_Number := 0;
            Has_Cover  : Boolean := False;
            Covering   : Natural := 0;

            --  Whether the event on Date has been and gone: past its time on
            --  the day, past the day itself when the tab gives no time, or
            --  gone from the tab altogether. What the cell says is then done
            --  with, and so is the box beside it.
            function Is_Over (Date : Schedule_Dates.Day_Number) return Boolean
            is
               Event : constant Tab_Date := Tab_Date_Of (Date);
            begin
               return not Event.Found
                 or else Date < Today
                 or else (Date = Today and then Event.Has_Time
                          and then Now >= Event.Time);
            end Is_Over;

            --  Clears a row's box, a tick having nothing left to answer.
            procedure Untick (Row : Positive; Why : String) is
            begin
               Log (Tab & ": " & Address_Of (Row) & " " & Why
                    & (if Dry_Run then "" else "; clearing their box"));
               if not Dry_Run then
                  Write (Handle, Row, Column_Type (Substitute_Column),
                         "FALSE");
               end if;
            end Untick;

            --  Writes the date cell, and only when what it should say
            --  changes: the program checks every few seconds, and a write
            --  each time would be a request to Google each time. What is
            --  there already is compared as a date and not as text, the tab
            --  being read unformatted: Sheets gives a date cell back as the
            --  serial number it keeps it as, which never reads the same way
            --  as the date that was written into it.
            --
            --  Zero clears the cell, and is a date no sheet can hold, every
            --  date being 1990 or later. Clearing is left to a caller that
            --  has found a date there: anything else, such as a heading, is
            --  somebody's own writing and is left alone.
            procedure Say_Date (Date : Schedule_Dates.Day_Number;
                                Why  : String) is
            begin
               if not Have_Cell
                 or else (Date /= 0 and then Shown and then Shown_Date = Date)
               then
                  return;
               end if;
               Log (Tab & ": "
                    & (if Date = 0
                       then (if Dry_Run then "would clear" else "clearing")
                            & " the date the substitutes are for"
                       else (if Dry_Run then "would show" else "showing")
                            & " " & Schedule_Dates.Iso_Image (Date)
                            & " as the date the substitutes are for")
                    & ", " & Why);
               if not Dry_Run then
                  Write (Handle, 1, Column_Type (Substitute_Date),
                         (if Date = 0 then ""
                          else Schedule_Dates.Iso_Image (Date)));
               end if;
            end Say_Date;
         begin
            Schedule_Dates.Parse (Cell_Text, Shown, Shown_Date);

            --  Whether the open date wants a substitute at all, read before
            --  any answer is counted: it is to say what the rota has done,
            --  not what a substitute has since done about it.
            Needed := Open_Date.Found
              and then not Taken.Contains (Open_Date.Date)
              and then not Is_Over (Open_Date.Date);

            --  The date a ticked box answers: the one the cell names, or the
            --  one being asked about when the cell is empty, a box being
            --  tickable before the program has had the chance to write the
            --  date there.
            if Shown and then not Is_Over (Shown_Date)
              and then not Taken.Contains (Shown_Date)
            then
               Cover_Date := Shown_Date;
               Has_Cover  := True;
            elsif not Shown and then Needed then
               Cover_Date := Open_Date.Date;
               Has_Cover  := True;
            end if;

            --  Who has answered. The first row to have ticked takes the
            --  date; any other tick has nothing to answer, so the box is
            --  cleared rather than left to take a later date unasked.
            for Row in 1 .. Row_Count (Rows) loop
               if Looks_Like_Address (Address_Of (Row))
                 and then Ticked (Row)
               then
                  if Has_Cover and then Covering = 0 then
                     Covering := Row;
                  elsif Has_Cover then
                     Untick (Row, "answered after " & Address_Of (Covering)
                             & " had taken "
                             & Schedule_Dates.Iso_Image (Cover_Date));
                  elsif Shown and then Is_Over (Shown_Date) then
                     Untick (Row, "covered "
                             & Schedule_Dates.Iso_Image (Shown_Date)
                             & ", which has been and gone");
                  else
                     Untick (Row, "ticked the substitute box, but "
                             & (if Shown
                                then Schedule_Dates.Iso_Image (Shown_Date)
                                     & " is somebody else's now"
                                elsif not Open_Date.Found
                                then "the tab has no date to cover"
                                else Schedule_Dates.Iso_Image
                                       (Open_Date.Date)
                                     & " wants no substitute"));
                  end if;
               end if;
            end loop;

            --  A date a substitute holds counts as filled, which stops the
            --  notices about it, and earns them the reminders for it in this
            --  very check.
            if Covering /= 0 then
               Log (Tab & ": " & Address_Of (Covering) & " is covering "
                    & Schedule_Dates.Long_Image (Cover_Date));
               Taken.Include (Cover_Date);
               People.Append
                 (Substitute_Person (Covering, Tab_Date_Of (Cover_Date)));
            end if;

            --  What the cell should say now, with everybody's answer in: the
            --  date somebody is covering, or the date still being asked
            --  about, or nothing at all.
            if Covering /= 0 then
               Say_Date (Cover_Date,
                         Address_Of (Covering) & " is covering it");
            elsif Needed then
               Say_Date (Open_Date.Date, "nobody has signed up for it");
            elsif Shown then
               Say_Date (0,
                         (if Is_Over (Shown_Date)
                          then Schedule_Dates.Iso_Image (Shown_Date)
                               & " has been and gone"
                          else Schedule_Dates.Iso_Image (Shown_Date)
                               & " is signed up for"));
            end if;

            --  Still nobody for the date: ask the substitutes. The ask
            --  opens with the early warning, so the rota has had first
            --  refusal, and stays open right up to the event, the last few
            --  days being when a substitute is needed most; the sent log
            --  keeps anybody from being asked twice, and Needed closes the
            --  ask once the event has been and gone.
            if Needed and then not Taken.Contains (Open_Date.Date) then
               declare
                  Ahead      : constant Schedule_Dates.Day_Number :=
                    Schedule_Dates.Day_Number (Early_Days);
                  --  A dry run shows the ask as it will go out, at the early
                  --  lead day or today if that has passed; --due-now asks
                  --  instead whether it is due today.
                  Send_Day   : constant Schedule_Dates.Day_Number :=
                    (if Dry_Run and then not Due_Now
                     then Schedule_Dates.Day_Number'Max
                            (Today, Open_Date.Date - Ahead)
                     else Today);
               begin
                  if Reminder_Due.Within_Days
                       (Open_Date.Date, Send_Day, Integer (Ahead))
                  then
                     for Row in 1 .. Row_Count (Rows) loop
                        declare
                           Who     : constant Person :=
                             Substitute_Person (Row, Open_Date);
                           Address : constant String :=
                             To_String (Who.Address);
                           Base    : constant String :=
                             Spreadsheet_Id (Book) & "|" & Tab & "|"
                             & Ada.Characters.Handling.To_Lower (Address)
                             & "|" & Schedule_Dates.Iso_Image (Open_Date.Date)
                             & "|substitute";
                        begin
                           if Looks_Like_Address (Address)
                             and then not Ticked (Row)
                           then
                              for Channel in Channel_Kind loop
                                 begin
                                    if not Wants (Who, Channel) then
                                       null;
                                    elsif Reached (Base, Channel) then
                                       if Dry_Run and then Channel = By_Email
                                       then
                                          Log (Tab & ": already asked "
                                               & Address & " to cover "
                                               & Schedule_Dates.Long_Image
                                                   (Open_Date.Date));
                                       end if;
                                    else
                                       Send_Reminder
                                         (Tab, Substitute, Who, Channel,
                                          Open_Date.Date, Send_Day,
                                          Key   => Base,
                                          About => Tab & " for "
                                            & Schedule_Dates.Iso_Image
                                                (Open_Date.Date)
                                            & ", asking a substitute");
                                    end if;
                                 exception
                                    when E : Gmail_Smtp.Send_Error
                                           | Twilio_Sms.Sms_Error
                                           | Twilio_Sms.Sms_Unavailable =>
                                       Failed := Failed + 1;
                                       Log (Tab & ": could not ask " & Address
                                            & " to cover: "
                                            & Exception_Message (E));
                                       Note_Problem
                                         (Tab & ": could not ask " & Address
                                          & " to cover: "
                                          & Exception_Message (E));
                                 end;
                              end loop;
                              Sent.Write_Held;
                           end if;
                        end;
                     end loop;
                  end if;
               end;
            end if;
         end Use_Tab;
      begin
         if not Has_Substitute then
            return;
         end if;
         declare
            --  The plain name is the fallback, so one tab can serve a
            --  schedule that watches several.
            Name : constant String :=
              (if Has_Tab (Named) then Named else "Substitutes");
         begin
            declare
               Handle : constant Handle_Type := Open (Book, Name);
               Rows   : constant Grid_Type := Read_All (Handle, Unformatted);
            begin
               Use_Tab (Handle, Rows);
            end;
         exception
            --  A missing tab lands here too: SUBSTITUTE_EMAIL says to ask
            --  substitutes, so having nowhere to read them from is a problem
            --  to report, not something to pass over.
            when E : Sheet_Error =>
               declare
                  Trouble : constant String :=
                    Tab & ": could not use the " & Name & " tab: "
                    & Exception_Message (E);
               begin
                  Failed := Failed + 1;
                  Log (Trouble);
                  Note_Problem (Trouble);
               end;
         end;
      end Check_Substitutes;

   begin
      --  Find each person's earliest date that has not passed.
      for Row in 1 .. Last_Schedule_Row (Data) loop
         declare
            Address : constant String := Trim (Cell (Data, Row, Email_Column));
            Name    : constant String := Trim (Cell (Data, Row, Name_Column));
         begin
            if Looks_Like_Address (Address) then
               declare
                  Who : constant Positive := Index_Of
                    (Name, Address,
                     Trim (Cell (Data, Row, Phone_Column)),
                     Trim (Cell (Data, Row, Prefer_Column)), Row);
               begin
                  if Ada.Characters.Handling.To_Lower
                       (Trim (Cell (Data, Row, Consent_Column))) = "true"
                    or else Ada.Characters.Handling.To_Lower
                       (Trim (Cell (Data, Row, Consent_Column))) = "yes"
                  then
                     People (Who).Consented := True;
                  end if;
                  for Column in Date_Column .. Column_Count (Data, Row) loop
                     declare
                        Cell_Text : constant String :=
                          Trim (Cell (Data, Row, Column));
                        Valid     : Boolean;
                        Date      : Schedule_Dates.Day_Number;
                        --  The cell the date was read from, which for a
                        --  ticked checkbox is one further up the column.
                        Date_Cell : Unbounded_String;
                        Has_Time  : Boolean;
                        Time      : Schedule_Dates.Minute_Number;
                        Place     : constant String :=
                          To_Letters (Column)
                          & Trim (Positive'Image (Row));

                        procedure Warn (Message : String) is
                        begin
                           if not Warned.Contains (Tab & Place & Cell_Text)
                           then
                              Warned.Include (Tab & Place & Cell_Text);
                              Log (Tab & ": skipping cell " & Place & ": "
                                   & Message);
                           end if;
                        end Warn;
                     begin
                        if Cell_Text = "TRUE" then
                           --  A ticked checkbox: the date is the nearest one
                           --  above it in the same column.
                           Valid := False;
                           for Above in reverse 1 .. Row - 1 loop
                              Date_Cell := To_Unbounded_String
                                (Trim (Cell (Data, Above, Column)));
                              Schedule_Dates.Parse
                                (To_String (Date_Cell), Valid, Date);
                              exit when Valid;
                           end loop;
                           if not Valid then
                              Warn ("checked, but there is no date above it");
                           end if;
                        elsif Cell_Text = "FALSE" or else Cell_Text = "" then
                           Valid := False;
                        else
                           Date_Cell := To_Unbounded_String (Cell_Text);
                           Schedule_Dates.Parse (Cell_Text, Valid, Date);
                           if not Valid then
                              Warn ("""" & Cell_Text
                                    & """ is not a date or a checkbox");
                           end if;
                        end if;

                        if Valid then
                           Taken.Include (Date);
                           if Date >= Today
                             and then (not People (Who).Has_Date
                                       or else Date < People (Who).Date)
                           then
                              --  The same cell holds the time, when it was
                              --  written with one: a Sheets date carries it
                              --  as the fraction of its serial number.
                              Schedule_Dates.Parse_Time
                                (To_String (Date_Cell), Has_Time, Time);
                              People (Who).Date := Date;
                              People (Who).Has_Date := True;
                              People (Who).Time := Time;
                              People (Who).Has_Time := Has_Time;
                           end if;
                        end if;
                     end;
                  end loop;
               end;
            end if;
         end;
      end loop;

      --  The substitutes, before any reminder goes out: a date one of them
      --  has taken counts as filled, which stops the notices about it, and
      --  earns them the reminders for it in this very check.
      Check_Substitutes;

      --  Each reminder a person is owed about their next date: one
      --  DAYS_BEFORE days before the date, one HOURS_BEFORE hours before the
      --  event itself. Each is held under its own key, so the second is not
      --  taken for a repeat of the first. A dry run pretends both are owed,
      --  showing each as it will be sent.
      declare
         --  Minutes from now until Who's event, when its time is known.
         --  Whether this reminder is owed. The two questions are kept
         --  apart: Reminder_Due says whether the reminder is due on the day
         --  and at the hour it is given, and Previewing says whether this
         --  run is showing a message as it will read on its day rather than
         --  asking what is due. Send_Day carries the first for the days
         --  reminder, being the day the message would go out; the hours one
         --  has no day to stand in for an hour, so it says so outright.
         function Owed (Who      : Person;
                        Kind     : Reminder_Kind;
                        Send_Day : Schedule_Dates.Day_Number) return Boolean
         is
         begin
            if not Who.Has_Date then
               return False;
            end if;
            case Kind is
               when Days_Ahead =>
                  return Reminder_Due.Days_Reminder_Due
                           (Who.Date, Send_Day, Days_Before);
               when Hours_Ahead =>
                  return Hours_Before > 0 and then Who.Has_Time
                    and then (Previewing
                              or else Reminder_Due.Hours_Reminder_Due
                                        (Who.Date, Who.Time, Who.Has_Time,
                                         Today, Now, Hours_Before));
            end case;
         end Owed;

         procedure Remind (Who : Person; Kind : Reminder_Kind) is
            --  A dry run shows the days reminder as it will go out, at the
            --  lead time or today if that is later, and the hours reminder
            --  as it will go out, on the day of the event itself.
            Send_Day : constant Schedule_Dates.Day_Number :=
              (if not Dry_Run or else Due_Now then Today
               elsif Kind = Hours_Ahead then Who.Date
               else Schedule_Dates.Day_Number'Max (Today, Who.Date - Lead));
            --  Each reminder has its own wording: the day_of files for the
            --  one sent days before the date, the on_day files for the one
            --  sent hours before the event itself.
            Wording  : constant Message_Set :=
              (if Kind = Hours_Ahead then On_Day else Messages);
         begin
            --  Said once per person per date: HOURS_BEFORE is set, but this
            --  date was written without a time, so there is nothing to count
            --  back from. A Static schedule refuses to start in the same
            --  case, its times being one row per job rather than one cell
            --  per date; here it is a cell to fix, not a setup to reject.
            if Kind = Hours_Ahead and then Hours_Before > 0
              and then Who.Has_Date and then not Who.Has_Time
            then
               declare
                  Note : constant String :=
                    Tab & ": " & To_String (Who.Address) & ": "
                    & Schedule_Dates.Iso_Image (Who.Date)
                    & " has no time of day, so only the reminder"
                    & Natural'Image (Days_Before)
                    & " days ahead is sent";
               begin
                  if not Warned.Contains (Note) then
                     Warned.Include (Note);
                     Log (Note);
                  end if;
               end;
            end if;
            if not Owed (Who, Kind, Send_Day) then
               return;
            end if;
            for Channel in Channel_Kind loop
               declare
                  Address : constant String := To_String (Who.Address);
                  Base    : constant String :=
                    Spreadsheet_Id (Book) & "|" & Tab_Name (Schedule)
                    & "|" & Ada.Characters.Handling.To_Lower (Address)
                       & "|" & Schedule_Dates.Iso_Image (Who.Date)
                       & (if Kind = Hours_Ahead then "|hours" else "");
                  About   : constant String :=
                    Tab & " for " & Schedule_Dates.Iso_Image (Who.Date);
               begin
                  if not Wants (Who, Channel) then
                     null;
                  elsif Reached (Base, Channel) then
                     if Dry_Run and then Channel = By_Email then
                        Log (Tab & ": already sent to " & Address & " for "
                             & Schedule_Dates.Long_Image (Who.Date));
                     end if;
                  else
                     Send_Reminder (Tab, Wording, Who, Channel, Who.Date,
                                    Send_Day, Key => Base, About => About);
                  end if;
               exception
                  when E : Gmail_Smtp.Send_Error
                         | Twilio_Sms.Sms_Unavailable =>
                     Failed := Failed + 1;
                     Log (Tab & ": could not reach " & Address & " (row"
                          & Positive'Image (Who.Row) & "): "
                          & Exception_Message (E));
                     Note_Problem (Tab & ": could not reach " & Address
                                   & " (row" & Positive'Image (Who.Row)
                                   & "): " & Exception_Message (E));
                  when E : Twilio_Sms.Sms_Error =>
                     --  The number is no good. Report it, and if the person
                     --  was not already emailed, send this reminder by
                     --  email so they still hear about the date.
                     Failed := Failed + 1;
                     if Channel = By_Text
                       and then not Reached (Base, By_Email)
                     then
                        Log (Tab & ": could not text " & Address & " (row"
                             & Positive'Image (Who.Row)
                             & "), emailing instead: "
                             & Exception_Message (E));
                        Note_Problem (Tab & ": could not text " & Address
                                      & " (row" & Positive'Image (Who.Row)
                                      & "), emailed instead: "
                                      & Exception_Message (E));
                        begin
                           Send_Reminder (Tab, Wording, Who, By_Email,
                                          Who.Date, Send_Day,
                                          Key => Base, About => About);
                        exception
                           when F : Gmail_Smtp.Send_Error =>
                              Log (Tab & ": the email to " & Address
                                   & " also failed: "
                                   & Exception_Message (F));
                              Note_Problem (Tab & ": the email to "
                                            & Address & " also failed: "
                                            & Exception_Message (F));
                        end;
                     else
                        Log (Tab & ": could not text " & Address & " (row"
                             & Positive'Image (Who.Row) & "): "
                             & Exception_Message (E));
                        Note_Problem (Tab & ": could not text " & Address
                                      & " (row" & Positive'Image (Who.Row)
                                      & "): " & Exception_Message (E));
                     end if;
               end;
            end loop;
            Sent.Write_Held;
         end Remind;
      begin
         for Who of People loop
            for Kind in Reminder_Kind loop
               Remind (Who, Kind);
            end loop;
         end loop;
      end;

      --  Nobody signed up for the tab's next date: warn everyone on the tab
      --  early (UNASSIGNED_EARLY_EMAIL), and at the reminders' own lead time
      --  tell the alert recipients (UNASSIGNED_EMAIL).
      if (Has_Unassigned or else Has_Early) and then not People.Is_Empty then
         declare
            Widest    : Natural := 0;
            Next_Date : Schedule_Dates.Day_Number := 0;
            Found     : Boolean := False;
            --  Send Pattern to Who when the empty date is at most Days_Ahead
            --  away but still more than After days away, so the early warning
            --  and the final one never land on the same day.
            procedure Notify
              (Who        : Person;
               Announce   : Boolean;
               Messages   : Message_Set;
               Days_Ahead : Natural;
               After      : Integer;
               Marker     : String)
            is
               Address    : constant String := To_String (Who.Address);
               Ahead      : constant Schedule_Dates.Day_Number :=
                 Schedule_Dates.Day_Number (Days_Ahead);
               Send_Day   : constant Schedule_Dates.Day_Number :=
                 (if Dry_Run and then not Due_Now
                  then Schedule_Dates.Day_Number'Max (Today, Next_Date - Ahead)
                  else Today);
               Base       : constant String :=
                 Spreadsheet_Id (Book) & "|" & Tab & "|"
                 & Ada.Characters.Handling.To_Lower (Address) & "|"
                 & Schedule_Dates.Iso_Image (Next_Date) & "|" & Marker;
               About      : constant String :=
                 Tab & " for " & Schedule_Dates.Iso_Image (Next_Date)
                 & ", nobody signed up"
                 & (if Marker = "unassigned-early" then " (early warning)"
                    else "");
            begin
               if Reminder_Due.Within_Days
                    (Next_Date, Send_Day, Days_Ahead, After)
               then
                  for Channel in Channel_Kind loop
                     declare
                     begin
                        if not Wants (Who, Channel) then
                           null;
                        elsif Reached (Base, Channel) then
                           if Dry_Run and then Channel = By_Email then
                              Log (Tab
                                   & ": already said nobody is scheduled for "
                                   & Schedule_Dates.Long_Image (Next_Date)
                                   & " (" & Marker & ")");
                           end if;
                        else
                           if Announce and then Channel = By_Email then
                              Log (Tab & ": nobody is scheduled for "
                                   & Schedule_Dates.Long_Image (Next_Date));
                           end if;
                           Send_Reminder (Tab, Messages, Who, Channel,
                                          Next_Date, Send_Day,
                                          Key => Base, About => About);
                        end if;
                     exception
                        when E : Gmail_Smtp.Send_Error
                               | Twilio_Sms.Sms_Unavailable =>
                           Failed := Failed + 1;
                           Log (Tab & ": could not reach " & Address & ": "
                                & Exception_Message (E));
                           Note_Problem (Tab & ": could not reach " & Address
                                         & ": " & Exception_Message (E));
                        when E : Twilio_Sms.Sms_Error =>
                           --  Bad number. Report it, and if the email has not
                           --  already gone, send this notice by email instead.
                           Failed := Failed + 1;
                           if Channel = By_Text
                             and then not Reached (Base, By_Email)
                           then
                              Log (Tab & ": could not text " & Address
                                   & ", emailing instead: "
                                   & Exception_Message (E));
                              Note_Problem (Tab & ": could not text " & Address
                                            & ", emailed instead: "
                                            & Exception_Message (E));
                              begin
                                 Send_Reminder (Tab, Messages, Who, By_Email,
                                                Next_Date, Send_Day,
                                                Key => Base, About => About);
                              exception
                                 when F : Gmail_Smtp.Send_Error =>
                                    Log (Tab & ": the email to " & Address
                                         & " also failed: "
                                         & Exception_Message (F));
                                    Note_Problem (Tab & ": the email to "
                                                  & Address & " also failed: "
                                                  & Exception_Message (F));
                              end;
                           else
                              Log (Tab & ": could not text " & Address & ": "
                                   & Exception_Message (E));
                              Note_Problem (Tab & ": could not text " & Address
                                            & ": " & Exception_Message (E));
                           end if;
                     end;
                  end loop;
                  Sent.Write_Held;
               end if;
            end Notify;
         begin
            for Row in 1 .. Last_Schedule_Row (Data) loop
               Widest := Natural'Max (Widest, Column_Count (Data, Row));
            end loop;
            --  Dates come from the tab's own date row: any row that is not
            --  somebody's row, so it has no email address.
            for Row in 1 .. Last_Schedule_Row (Data) loop
               if not Looks_Like_Address
                        (Trim (Cell (Data, Row, Email_Column)))
               then
                  for Column in Date_Column .. Widest loop
                     declare
                        Valid : Boolean;
                        Date  : Schedule_Dates.Day_Number;
                     begin
                        Schedule_Dates.Parse
                          (Trim (Cell (Data, Row, Column)), Valid, Date);
                        if Valid and then Date >= Today
                          and then (not Found or else Date < Next_Date)
                        then
                           Next_Date := Date;
                           Found := True;
                        end if;
                     end;
                  end loop;
               end if;
            end loop;

            if Found and then not Taken.Contains (Next_Date) then
               --  The early warning goes to everyone on the tab, so anybody
               --  can take the date; the final notice goes to the alert
               --  recipients (--alert-email and --alert-text), or the first
               --  person on the tab when neither alert is set.
               if Has_Early then
                  for I in 1 .. People.Last_Index loop
                     if not People (I).Is_Substitute then
                        Notify (People (I), I = 1, Early, Early_Days,
                                Days_Before, "unassigned-early");
                     end if;
                  end loop;
               end if;
               if Has_Unassigned then
                  declare
                     --  Who is told when nobody signed up, and on which
                     --  of the two channels: the tab's supervisor by
                     --  column E of their row, or the alert address and
                     --  number when no SUPERVISOR row names one.
                     To_Address : constant Unbounded_String :=
                       Unassigned_Address;
                     To_Phone   : constant Unbounded_String :=
                       Unassigned_Phone;
                     Have_Alert : constant Boolean :=
                       To_Address /= Null_Unbounded_String
                       or else To_Phone /= Null_Unbounded_String;
                     Send_Day : constant Schedule_Dates.Day_Number :=
                       (if Dry_Run and then not Due_Now
                        then Schedule_Dates.Day_Number'Max
                               (Today, Next_Date - Lead)
                        else Today);
                     Days_Until : constant Schedule_Dates.Day_Number :=
                       Next_Date - Send_Day;
                     Base : constant String :=
                       Spreadsheet_Id (Book) & "|" & Tab & "|unassigned|"
                       & Schedule_Dates.Iso_Image (Next_Date);
                     About : constant String :=
                       Tab & " for " & Schedule_Dates.Iso_Image (Next_Date)
                       & ", nobody signed up";
                     Who  : constant Person :=
                       (Name      => Unassigned_Name,
                        Address   => To_Address,
                        Phone     => To_Phone,
                        Prefers   => Unassigned_Prefers,
                        Consented => True,
                        Row       => 1,
                        Date      => Next_Date,
                        Has_Date  => True,
                        --  Nobody is down for this date, so there is no
                        --  hours reminder to send about it; this notice
                        --  goes out at the days lead time only.
                        Time      => 0,
                        Has_Time  => False,
                        Is_Substitute => False);
                     --  Wants reads Who.Prefers, so a supervisor who asked
                     --  for one channel is not written to on the other. A
                     --  row asking to be texted always has a number, which
                     --  Split_Supervisor sees to, and texting that is not
                     --  set up falls back to the email rather than going
                     --  nowhere.
                     Need_Email : constant Boolean :=
                       To_Address /= Null_Unbounded_String
                       and then Wants (Who, By_Email)
                       and then not Reached (Base, By_Email);
                     Need_Text  : constant Boolean :=
                       To_Phone /= Null_Unbounded_String
                       and then Wants (Who, By_Text)
                       and then not Reached (Base, By_Text);
                  begin
                     if not Have_Alert then
                        --  No alert recipient: fall back to the first person
                        --  on the tab, by their own preference.
                        Notify (People.First_Element, True, Unassigned,
                                Days_Before, -1, "unassigned");
                     else
                        if Days_Until <= Lead
                          and then (Need_Email or Need_Text)
                        then
                           Log (Tab & ": nobody is scheduled for "
                                & Schedule_Dates.Long_Image (Next_Date));
                        end if;
                        if Days_Until <= Lead and then Need_Email then
                           begin
                              Send_Reminder (Tab, Unassigned, Who, By_Email,
                                             Next_Date, Send_Day,
                                             Key => Base, About => About);
                           exception
                              when E : Gmail_Smtp.Send_Error =>
                                 Failed := Failed + 1;
                                 Log (Tab & ": could not alert "
                                      & To_String (To_Address) & ": "
                                      & Exception_Message (E));
                                 Note_Problem (Tab & ": could not alert "
                                      & To_String (To_Address) & ": "
                                      & Exception_Message (E));
                           end;
                        end if;
                        if Days_Until <= Lead and then Need_Text then
                           begin
                              Send_Reminder (Tab, Unassigned, Who, By_Text,
                                             Next_Date, Send_Day,
                                             Key => Base, About => About);
                           exception
                              when E : Twilio_Sms.Sms_Error
                                     | Twilio_Sms.Sms_Unavailable =>
                                 Failed := Failed + 1;
                                 Log (Tab & ": could not alert "
                                      & To_String (To_Phone) & ": "
                                      & Exception_Message (E));
                                 Note_Problem (Tab & ": could not alert "
                                      & To_String (To_Phone) & ": "
                                      & Exception_Message (E));
                           end;
                        end if;
                        Sent.Write_Held;
                     end if;
                  end;
               end if;
            end if;
         end;
      end if;

      Check_Events (Book, Schedule, Data, Dynamic, People, Failed);

      --  Everything this tab made ready goes out now, over one connection,
      --  and the sent log is written for what got through. Nothing above
      --  has sent an email; the tally is only true once this has run.
      Deliver_Posted (Sent_Count, Failed);

      if not Summarized.Contains (Tab)
        or else Sent_Count > 0 or else Failed > 0
      then
         Log (Tab & ": checked" & Natural'Image (Natural (People.Length))
              & (if People.Last_Index = 1 then " person:" else " people:")
              & Natural'Image (Sent_Count)
              & (if Dry_Run then " would be sent" else " sent")
              & "," & Natural'Image (Failed) & " failed");
      end if;
      Summarized.Include (Tab);
      --  The status tab records that the program checked this tab today,
      --  whether or not anything needed sending, so the rolling script can
      --  tell a running program from a stopped one.
      if not Dry_Run and then Status_Tab /= Null_Unbounded_String then
         Record_Send (Book, Tab);
      end if;
      --  Last, once the reminders are out: the dates move only after
      --  everything that reads them has been read.
      Roll_Dates (Book, Schedule, Data);
      if Failed > 0 and then Once then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   end Check_Schedule;

   ---------------------------------------------------------------------
   --  Static schedules: a column of checkboxes for each job
   ---------------------------------------------------------------------

   --  Check one tab of a Static schedule. Each row with an email address is
   --  a person, and each column from Job_Column on is a job, named by the
   --  nearest text above the first person. The tab with the job's name gives
   --  its Description and, as Day, the day of the week it is done. Everyone
   --  ticked for a job hears about it once a week.
   --
   --  Unlike Check_Schedule, rows sharing an address are separate people.
   procedure Check_Jobs (Book     : Ada_Lib.Sheet.Spreadsheet_Type;
                         Schedule : Ada_Lib.Sheet.Handle_Type;
                         Messages : Message_Set;
                         On_Day   : Message_Set)
   is
      use Ada_Lib.Sheet;
      Tab    : constant String := Tab_Name (Schedule);
      Data   : constant Grid_Type := Read_All (Schedule, Unformatted);
      Today  : constant Schedule_Dates.Day_Number := Schedule_Dates.Today;
      --  The time of day now, for HOURS_BEFORE: a job's reminder needs to
      --  know how long it is until the job, not just which day it falls on.
      Now    : constant Schedule_Dates.Minute_Number :=
        Schedule_Dates.Time_Now;
      People : Person_Vectors.Vector;
      Widest : Natural := 0;
      --  Keys this check has already made a message ready for, shown or
      --  held. The sent log cannot stand in for it: nothing is written
      --  there until the batch has gone, so between making a message ready
      --  and sending it the log says nothing has gone to this key, and the
      --  email that follows a text with a bad number would be a second one.
      Shown  : Text_Sets.Set;
      Sent_Count, Failed : Natural := 0;

      --  The name of the job in Column, or "" when the column has none.
      function Job_Name (Column : Column_Type) return String is
      begin
         for Row in reverse 1 .. People.First_Element.Row - 1 loop
            declare
               Text : constant String := Trim (Cell (Data, Row, Column));
            begin
               if Text /= "" and then Text /= "TRUE" and then Text /= "FALSE"
               then
                  return Text;
               end if;
            end;
         end loop;
         return "";
      end Job_Name;

      --  Record a failure in the log, and for the daily report.
      procedure Fail (Message : String) is
      begin
         Failed := Failed + 1;
         Log (Tab & ": " & Message);
         Note_Problem (Tab & ": " & Message);
      end Fail;

      --  Send Who a message about Job on each channel they want, when Date is
      --  at most Ahead days away. Key identifies it in the sent log; a text's
      --  entry also has the number, as people can share an email address. Note
      --  is added to the description there.
      procedure Deliver
        (Who              : Person;
         Messages         : Message_Set;
         Job, Description : String;
         Date             : Schedule_Dates.Day_Number;
         Ahead            : Integer;
         Key              : String;
         Note             : String := "";
         --  The HOURS_BEFORE reminder rather than the DAYS_BEFORE one. The
         --  caller decides when that one is owed, having the job's time, so
         --  the day check below does not apply to it.
         Hours            : Boolean := False)
      is
         Send_Day : constant Schedule_Dates.Day_Number :=
           (if not Dry_Run or else Due_Now then Today
            elsif Hours then Date
            else Schedule_Dates.Day_Number'Max
                   (Today, Date - Schedule_Dates.Day_Number (Ahead)));
         Days     : constant Integer := Integer (Date - Send_Day);

         --  The same Key is used every week. A message sent since this day
         --  was about Date; one for the week before went out by Date - 7.
         Week_Start : constant Schedule_Dates.Day_Number := Date - 6;

         Target   : constant String :=
           To_String (Who.Address) & " about " & Job;

         procedure Send (Channel : Channel_Kind) is
            Full_Key : constant String :=
              Key & (if Channel = By_Text
                     then "|text|" & Twilio_Sms.To_E164 (To_String (Who.Phone))
                     else "");
         begin
            if Shown.Contains (Full_Key) then
               null;
            elsif Sent.Sent_Since (Full_Key, Week_Start) then
               if Dry_Run then
                  Log (Tab & ": already sent to " & Target & " for "
                       & Schedule_Dates.Long_Image (Date)
                       & (if Channel = By_Text then " (text)" else ""));
               end if;
            else
               Send_Reminder
                 (Tab, Messages, Who, Channel, Date, Send_Day, Job,
                  Description,
                  Key   => (if Dry_Run then "" else Key),
                  About => Job
                           & (if Description = "" then ""
                              else " (" & Description & ")")
                           & Note);
               Shown.Include (Full_Key);
            end if;
         end Send;
      begin
         if not Hours and then Days > Ahead then
            return;
         end if;
         for Channel in Channel_Kind loop
            begin
               if Wants (Who, Channel) then
                  Send (Channel);
               end if;
            exception
               when E : Gmail_Smtp.Send_Error | Twilio_Sms.Sms_Unavailable =>
                  Fail ("could not reach " & Target & ": "
                        & Exception_Message (E));
               when E : Twilio_Sms.Sms_Error =>
                  --  The number is no good, so email instead, unless the
                  --  email has gone already.
                  Fail ("could not text " & Target & ": "
                        & Exception_Message (E));
                  if not Sent.Sent_Since (Key, Week_Start)
                    and then not Shown.Contains (Key)
                  then
                     begin
                        Send (By_Email);
                     exception
                        when F : Gmail_Smtp.Send_Error =>
                           Fail ("the email to " & Target & " also failed: "
                                 & Exception_Message (F));
                     end;
                  end if;
            end;
         end loop;
         Sent.Write_Held;
      end Deliver;

      --  How the sent log's entries for Who begin. The name is included
      --  because people can share an email address.
      function Person_Key (Who : Person) return String is
        (Spreadsheet_Id (Book) & "|" & Tab & "|"
         & Ada.Characters.Handling.To_Lower
             (To_String (Who.Address) & "|" & To_String (Who.Name)));

      --  No box is ticked for Job. Everyone on the schedule is told, so
      --  anyone can take it, and the supervisor is told through the
      --  UNASSIGNED templates. Both go out at DAYS_BEFORE and, because the
      --  key holds no date and Deliver asks Sent_Since the start of the
      --  week, at most once a week per job.
      procedure Report_Empty
        (Job, Description : String;
         Date             : Schedule_Dates.Day_Number;
         Key_End          : String) is
         --  Everyone hears the UNASSIGNED_EARLY wording when the schedule
         --  sets it, and the UNASSIGNED wording when it does not, which is
         --  what they were told before there was a choice. The key follows
         --  the templates, so changing one does not silence the other for
         --  the week.
         Telling_All : constant Boolean := Has_Early or else Has_Unassigned;
         For_All     : constant Message_Set :=
           (if Has_Early then Early else Unassigned);
         All_Key     : constant String :=
           (if Has_Early then "|unassigned-early" else "|unassigned");
      begin
         if Telling_All then
            for P of People loop
               Deliver (P, For_All, Job, Description, Date,
                        Ahead => Days_Before,
                        Key   => Person_Key (P) & Key_End & All_Key,
                        Note  => ", nobody signed up");
            end loop;
         end if;

         if Has_Unassigned then
            --  Everyone on the schedule has been told, so anyone can take it.
            --  The tab's supervisor, or the alert address when it names none,
            --  hears too, by email or by text as column E of their row asks
            --  -- unless that address is on the schedule and so has had it
            --  already.
            if Unassigned_Address /= Null_Unbounded_String
              and then (for all P of People =>
                          Ada.Characters.Handling.To_Lower
                            (Trim (To_String (P.Address)))
                          /= Ada.Characters.Handling.To_Lower
                               (Trim (To_String (Unassigned_Address))))
            then
               declare
                  Boss : constant Person :=
                    (Name      => Unassigned_Name,
                     Address   => Unassigned_Address,
                     Phone     => Unassigned_Phone,
                     Prefers   => Unassigned_Prefers,
                     Consented => True,
                     Row       => 1,
                     others    => <>);
               begin
                  Deliver (Boss, Unassigned, Job, Description, Date,
                           Ahead => Days_Before,
                           Key   => Person_Key (Boss) & Key_End
                                    & "|unassigned",
                           Note  => ", nobody signed up");
               end;
            end if;
         end if;
      end Report_Empty;

      procedure Check_Job (Column : Column_Type; Job : String) is
         Job_Tab     : constant Handle_Type := Open (Book, Job);
         Details     : constant Grid_Type := Read_All (Job_Tab, Formatted);
         Description : Unbounded_String;
         Day_Text    : Unbounded_String;
         --  The Time row, for HOURS_BEFORE. A job tab without one can only
         --  have the days reminder, the hour of its job being unknown.
         Time_Text   : Unbounded_String;
         Has_Time    : Boolean;
         Time        : Schedule_Dates.Minute_Number;
         Valid       : Boolean;
         Day         : Schedule_Dates.Weekday_Number;
         Taken       : Boolean := False;
      begin
         for Row in 1 .. Row_Count (Details) loop
            declare
               Label : constant String := Ada.Characters.Handling.To_Lower
                 (Trim (Cell (Details, Row, 1)));
               Value : constant Unbounded_String :=
                 To_Unbounded_String (Trim (Cell (Details, Row, 2)));
            begin
               if Label = "description" then
                  Description := Value;
               elsif Label = "day" then
                  Day_Text := Value;
               elsif Label = "time" then
                  Time_Text := Value;
               end if;
            end;
         end loop;

         Schedule_Dates.Parse_Weekday (To_String (Day_Text), Valid, Day);
         if not Valid then
            Fail ("the """ & Job & """ tab needs a Day row with a day of the"
                  & " week, not """ & To_String (Day_Text) & """");
            return;
         end if;

         Schedule_Dates.Parse_Time (To_String (Time_Text), Has_Time, Time);
         if Time_Text /= Null_Unbounded_String and then not Has_Time then
            Fail ("the """ & Job & """ tab needs a time in its Time row, not"
                  & " """ & To_String (Time_Text) & """");
            return;
         elsif Hours_Before > 0 and then not Has_Time then
            Fail ("HOURS_BEFORE is set, so the """ & Job & """ tab needs a"
                  & " Time row saying when the job starts");
            return;
         end if;

         declare
            Date    : constant Schedule_Dates.Day_Number :=
              Schedule_Dates.Next_Weekday (Day, From => Today);
            Key_End : constant String := "|" & Job;
            --  Owed once the job itself is within HOURS_BEFORE and has not
            --  started. A preview shows it as it will be sent.
            Hours_Owed : constant Boolean :=
              Hours_Before > 0 and then Has_Time
              and then (Previewing
                        or else Reminder_Due.Hours_Reminder_Due
                                  (Date, Time, Has_Time, Today, Now,
                                   Hours_Before));
         begin
            for P of People loop
               if Trim (Cell (Data, P.Row, Column)) = "TRUE" then
                  Taken := True;
                  if Days_Before > 0 then
                     Deliver
                       (P, Messages, Job, To_String (Description), Date,
                        Ahead => Days_Before,
                        Key   => Person_Key (P) & Key_End);
                  end if;
                  if Hours_Owed then
                     Deliver
                       (P, On_Day, Job, To_String (Description), Date,
                        Ahead => Days_Before,
                        Key   => Person_Key (P) & Key_End & "|hours",
                        Hours => True);
                  end if;
               end if;
            end loop;
            if not Taken then
               Report_Empty (Job, To_String (Description), Date, Key_End);
            end if;
         end;
      end Check_Job;

   begin
      for Row in 1 .. Last_Schedule_Row (Data) loop
         Widest := Natural'Max (Widest, Column_Count (Data, Row));
         if Looks_Like_Address (Trim (Cell (Data, Row, Email_Column))) then
            declare
               function Text (Column : Column_Type) return Unbounded_String
               is (To_Unbounded_String (Trim (Cell (Data, Row, Column))));
               Consent : constant String := Ada.Characters.Handling.To_Lower
                 (To_String (Text (Consent_Column)));
            begin
               People.Append
                 (Person'(Name      => Text (Name_Column),
                          Address   => Text (Email_Column),
                          Phone     => Text (Phone_Column),
                          Prefers   => Text (Prefer_Column),
                          Consented => Consent = "true"
                                       or else Consent = "yes",
                          Row       => Row,
                          others    => <>));
            end;
         end if;
      end loop;

      if not People.Is_Empty then
         for Column in Job_Column .. Widest loop
            declare
               Job : constant String := Job_Name (Column);
            begin
               if Job /= "" then
                  Check_Job (Column, Job);
               end if;
            exception
               --  One job's missing tab must not stop the others.
               when E : Sheet_Error =>
                  Fail ("job """ & Job & """: " & Exception_Message (E));
            end;
         end loop;
      end if;

      Check_Events (Book, Schedule, Data, Static, People, Failed);

      --  Everything this tab made ready goes out now, over one connection,
      --  and the sent log is written for what got through. Nothing above
      --  has sent an email; the tally is only true once this has run.
      Deliver_Posted (Sent_Count, Failed);

      if not Summarized.Contains (Tab)
        or else Sent_Count > 0 or else Failed > 0
      then
         Log (Tab & ": checked" & Natural'Image (Natural (People.Length))
              & (if People.Last_Index = 1 then " person:" else " people:")
              & Natural'Image (Sent_Count)
              & (if Dry_Run then " would be sent" else " sent")
              & "," & Natural'Image (Failed) & " failed");
      end if;
      Summarized.Include (Tab);
      if not Dry_Run and then Status_Tab /= Null_Unbounded_String then
         Record_Send (Book, Tab);
      end if;
      if Failed > 0 and then Once then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   end Check_Jobs;

   ---------------------------------------------------------------------
   --  Schedules: one per row of the Scheduler sheet's Schedules tab
   ---------------------------------------------------------------------

   --  Everything that belongs to one schedule: its settings, from its own
   --  Options tab, and what the program remembers about it between cycles.
   --  The code above works on the variables of one schedule at a time;
   --  Load copies a schedule into them and Save copies them back.
   type Schedule is record
      Name            : Unbounded_String;
      Template_Name   : Unbounded_String;
      Mode            : Schedule_Mode := Dynamic;
      Url             : Unbounded_String;
      Name_Column     : Ada_Lib.Sheet.Column_Type;
      Email_Column    : Ada_Lib.Sheet.Column_Type;
      Date_Column     : Ada_Lib.Sheet.Column_Type;
      Age_Weeks       : Positive;
      Job_Column      : Natural;
      Days_Before     : Natural;
      Hours_Before    : Natural;
      Return_Address  : Unbounded_String;
      Template        : Message_Set;
      Number_Tabs     : Natural;
      Tab_Specs       : Spec_Vectors.Vector;
      Supervisor_Specs : Supervisor_Vectors.Vector;
      Single_Tab        : Boolean;
      Single_Supervisor : Boolean;
      Tabs            : Tab_Vectors.Vector;
      Unassigned      : Message_Set;
      Has_Unassigned  : Boolean;
      Early           : Message_Set;
      Has_Early       : Boolean;
      Early_Days      : Natural;
      Substitute        : Message_Set;
      Has_Substitute    : Boolean;
      Substitute_Column : Natural;
      Substitute_Date   : Natural;
      Status_Tab      : Unbounded_String;
      Alert_Address   : Unbounded_String;
      Alert_Phone     : Unbounded_String;
      Heartbeat_Days  : Natural;
      Notify_Start    : Boolean;
      Last_Hourly_Log : Ada.Calendar.Time;
      Phone_Column    : Ada_Lib.Sheet.Column_Type;
      Prefer_Column   : Ada_Lib.Sheet.Column_Type;
      Consent_Column  : Ada_Lib.Sheet.Column_Type;
      Responses_Url   : Unbounded_String;
      Manager_Name    : Unbounded_String;
      Message_Folder  : Unbounded_String;
      Seen_Now        : Problem_Vectors.Vector;
      Pending         : Problem_Vectors.Vector;
      Problems        : Problem_Vectors.Vector;
      Warned          : Text_Sets.Set;
      Summarized      : Text_Sets.Set;
      Latest_Answers  : Answer_Maps.Map;
      Schedule_Emails : Text_Sets.Set;
      Answers_Ready   : Boolean;
      Tabs_Read       : Natural;
   end record;

   package Schedule_Vectors is
     new Ada.Containers.Vectors (Positive, Schedule);

   Schedules : Schedule_Vectors.Vector;

   --  The settings as the Scheduler's own Options tab left them. Each row of
   --  the Schedules tab starts from these and its own Options tab is read
   --  over the top. The first read can take them from the globals as they
   --  stand, those being what Parse_Command_Line has just put there; a later
   --  one cannot, some schedule's settings having been loaded over them
   --  since, so they are kept here instead.
   Defaults      : Schedule;
   Have_Defaults : Boolean := False;

   procedure Save (Target : out Schedule) is
   begin
      Target.Template_Name := Schedule_Name;
      Target.Url := Url;
      Target.Name_Column := Name_Column;
      Target.Email_Column := Email_Column;
      Target.Date_Column := Date_Column;
      Target.Age_Weeks := Age_Weeks;
      Target.Job_Column := Job_Column;
      Target.Days_Before := Days_Before;
      Target.Hours_Before := Hours_Before;
      Target.Return_Address := Return_Address;
      Target.Template := Template;
      Target.Number_Tabs := Number_Tabs;
      Target.Tab_Specs := Tab_Specs;
      Target.Supervisor_Specs := Supervisor_Specs;
      Target.Single_Tab := Single_Tab;
      Target.Single_Supervisor := Single_Supervisor;
      Target.Tabs := Tabs;
      Target.Unassigned := Unassigned;
      Target.Has_Unassigned := Has_Unassigned;
      Target.Early := Early;
      Target.Has_Early := Has_Early;
      Target.Early_Days := Early_Days;
      Target.Substitute := Substitute;
      Target.Has_Substitute := Has_Substitute;
      Target.Substitute_Column := Substitute_Column;
      Target.Substitute_Date := Substitute_Date;
      Target.Status_Tab := Status_Tab;
      Target.Alert_Address := Alert_Address;
      Target.Alert_Phone := Alert_Phone;
      Target.Heartbeat_Days := Heartbeat_Days;
      Target.Notify_Start := Notify_Start;
      Target.Last_Hourly_Log := Last_Hourly_Log;
      Target.Phone_Column := Phone_Column;
      Target.Prefer_Column := Prefer_Column;
      Target.Consent_Column := Consent_Column;
      Target.Responses_Url := Responses_Url;
      Target.Manager_Name := Manager_Name;
      Target.Message_Folder := Message_Folder;
      Target.Seen_Now := Seen_Now;
      Target.Pending := Pending;
      Target.Problems := Problems;
      Target.Warned := Warned;
      Target.Summarized := Summarized;
      Target.Latest_Answers := Latest_Answers;
      Target.Schedule_Emails := Schedule_Emails;
      Target.Answers_Ready := Answers_Ready;
      Target.Tabs_Read := Tabs_Read;
   end Save;

   procedure Load (Source : Schedule) is
   begin
      Log_Prefix := Source.Name;
      Schedule_Name := Source.Template_Name;
      Url := Source.Url;
      Name_Column := Source.Name_Column;
      Email_Column := Source.Email_Column;
      Date_Column := Source.Date_Column;
      Age_Weeks := Source.Age_Weeks;
      Job_Column := Source.Job_Column;
      Days_Before := Source.Days_Before;
      Hours_Before := Source.Hours_Before;
      Return_Address := Source.Return_Address;
      Template := Source.Template;
      Number_Tabs := Source.Number_Tabs;
      Tab_Specs := Source.Tab_Specs;
      Supervisor_Specs := Source.Supervisor_Specs;
      Single_Tab := Source.Single_Tab;
      Single_Supervisor := Source.Single_Supervisor;
      Tabs := Source.Tabs;
      Unassigned := Source.Unassigned;
      Has_Unassigned := Source.Has_Unassigned;
      Early := Source.Early;
      Has_Early := Source.Has_Early;
      Early_Days := Source.Early_Days;
      Substitute := Source.Substitute;
      Has_Substitute := Source.Has_Substitute;
      Substitute_Column := Source.Substitute_Column;
      Substitute_Date := Source.Substitute_Date;
      Status_Tab := Source.Status_Tab;
      Alert_Address := Source.Alert_Address;
      Alert_Phone := Source.Alert_Phone;
      Heartbeat_Days := Source.Heartbeat_Days;
      Notify_Start := Source.Notify_Start;
      Last_Hourly_Log := Source.Last_Hourly_Log;
      Phone_Column := Source.Phone_Column;
      Prefer_Column := Source.Prefer_Column;
      Consent_Column := Source.Consent_Column;
      Responses_Url := Source.Responses_Url;
      Manager_Name := Source.Manager_Name;
      Message_Folder := Source.Message_Folder;
      Seen_Now := Source.Seen_Now;
      Pending := Source.Pending;
      Problems := Source.Problems;
      Warned := Source.Warned;
      Summarized := Source.Summarized;
      Latest_Answers := Source.Latest_Answers;
      Schedule_Emails := Source.Schedule_Emails;
      Answers_Ready := Source.Answers_Ready;
      Tabs_Read := Source.Tabs_Read;
   end Load;

   --  Where a note about the program itself is sent from. It belongs to no
   --  single schedule, so it is sent from the Scheduler's FROM when it has
   --  one, and otherwise from the first schedule's return address.
   function System_Sender return String is
     (if From_Option /= Null_Unbounded_String then To_String (From_Option)
      elsif not Schedules.Is_Empty
      then To_String (Schedules.First_Element.Return_Address)
      else "");

   --  The Gmail account such a note signs in to, which is not the address it
   --  is sent from. GMAIL_APP_PASSWORD belongs to an ALERT_EMAIL account, as
   --  Login_Account says: the one account the app password belongs to,
   --  which a note about the program has as much claim on as any schedule's
   --  mail does.
   --
   --  These notes used to sign in as System_Sender, a RETURN_ADDRESS, and
   --  then as whichever schedule happened to be first. Both are addresses
   --  the program holds no password for, so Gmail answered them with 535
   --  and the program could not report that it had started or that it was
   --  still running.
   function System_Login return String is (Login_Account);

   --  Sent once per run, to SYSTEM_EMAIL. That the program started is a fact
   --  about the program and not about any one schedule, so it goes to one
   --  address and names the host and every schedule, in place of the note
   --  each schedule used to send to its own alert address. It is tried again
   --  each cycle until it gets through, because at boot the network is often
   --  not up yet, and a reboot nobody saw must not go unreported.
   procedure Send_System_Start_Notice is
      Watched : Unbounded_String;
   begin
      if Notes_Sent.Contains ("system|start")
        or else System_Address = Null_Unbounded_String
        or else System_Sender = ""
        or else App_Password = Null_Unbounded_String
        or else Dry_Run
      then
         return;
      end if;

      for Each of Schedules loop
         Append (Watched, "  " & To_String (Each.Name)
                 & " (" & Each.Mode'Image & ")" & ASCII.LF);
      end loop;

      Ada_Lib.Trace.Log_Here
        (Trace, "system startup note to " & To_String (System_Address));
      Notes.Append
        ((Mail  => Gmail_Smtp.Hold
            (Login_Address => System_Login,
             From_Name    => "",
             Reply_To     => System_Sender,
             App_Password => To_String (App_Password),
             To_Name      => "",
             To_Address   => To_String (System_Address),
             Subject      => "emailer running on " & Host_Name & ":"
                             & Natural'Image (Natural (Schedules.Length))
                             & " schedules",
             Body_Text    =>
               "The schedule emailer started on " & Host_Name & "." & ASCII.LF
               & ASCII.LF
               & "This note is about the program, not about any one schedule."
               & " Failures are reported to this address too: sends that fail,"
               & " tabs that cannot be read, and the notice that the program"
               & " has stopped. Each schedule tells its own supervisor"
               & " separately." & ASCII.LF & ASCII.LF
               & "Started: "
               & Ada.Calendar.Formatting.Image
                   (Started,
                    Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset)
               & ASCII.LF
               & "Checking every " & Interval_Text
               & ASCII.LF & ASCII.LF
               & "Schedules watched:" & ASCII.LF & To_String (Watched)
               & ASCII.LF
               & "This note goes out every time the program starts, which"
               & " includes after a reboot or a power cut." & ASCII.LF),
          Said  => To_Unbounded_String
                     ("sent the startup note about the program to "
                      & To_String (System_Address)),
          Blame => To_Unbounded_String
                     ("could not send the startup note about the program yet,"
                      & " will try again: "),
          Mark  => To_Unbounded_String ("system|start"),
          others => Null_Unbounded_String));
   exception
      when E : others =>
         Log ("could not send the startup note about the program yet, will"
              & " try again: " & Exception_Message (E));
   end Send_System_Start_Notice;

   --  Every so often, a note to SYSTEM_EMAIL saying the program is alive, so
   --  silence means something is wrong and not merely that nothing failed.
   --  One note for the program, like the startup note. HEARTBEAT is a
   --  per-schedule row, so the period is the shortest any schedule asks for
   --  and a schedule that leaves it at 0 does not ask at all. The day bucket
   --  goes in the sent log, so restarts do not multiply the notes.
   procedure Send_System_Heartbeat is
      Days : Natural := 0;

      Watched : Unbounded_String;
   begin
      for Each of Schedules loop
         if Each.Heartbeat_Days > 0
           and then (Days = 0 or else Each.Heartbeat_Days < Days)
         then
            Days := Each.Heartbeat_Days;
         end if;
      end loop;

      if Days = 0
        or else System_Address = Null_Unbounded_String
        or else System_Sender = ""
        or else App_Password = Null_Unbounded_String
        or else Dry_Run
      then
         return;
      end if;

      declare
         Bucket : constant String :=
           Ada.Strings.Fixed.Trim
             (Integer'Image (Integer (Schedule_Dates.Today) / Days),
              Ada.Strings.Left);
         Key    : constant String := "system|heartbeat|" & Bucket;
      begin
         if Sent.Contains (Key) then
            return;
         end if;
         for Each of Schedules loop
            Append (Watched, "  " & To_String (Each.Name)
                    & " (" & Each.Mode'Image & ")" & ASCII.LF);
         end loop;
         Ada_Lib.Trace.Log_Here
           (Trace, "system still-running note to "
            & To_String (System_Address));
         Notes.Append
           ((Mail  => Gmail_Smtp.Hold
               (Login_Address => System_Login,
                From_Name    => "",
                Reply_To     => System_Sender,
                App_Password => To_String (App_Password),
                To_Name      => "",
                To_Address   => To_String (System_Address),
                Subject      => "emailer is running on " & Host_Name,
                Body_Text    =>
                  "The schedule emailer is still running on " & Host_Name & "."
                  & ASCII.LF & ASCII.LF
                  & "Started: "
                  & Ada.Calendar.Formatting.Image
                      (Started,
                       Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset)
                  & ASCII.LF
                  & "Schedules watched:" & ASCII.LF & To_String (Watched)
                  & ASCII.LF
                  & "This note repeats every" & Natural'Image (Days)
                  & " days. Silence means something is wrong, not that nothing"
                  & " failed." & ASCII.LF),
             Said  => To_Unbounded_String
                        ("sent the still-running note to "
                         & To_String (System_Address)),
             Blame => To_Unbounded_String
                        ("could not send the still-running note: "),
             Mark  => Null_Unbounded_String,
             Key   => To_Unbounded_String (Key),
             Who   => To_Unbounded_String ("system"),
             About => To_Unbounded_String
                        ("still-running note, by email")));
      end;
   exception
      when E : others =>
         Log ("could not send the still-running note: "
              & Exception_Message (E));
   end Send_System_Heartbeat;

   --  Read the Schedules tab of the Scheduler sheet: a heading row naming
   --  the columns Name, URL and Mode (in any order), then one row per
   --  schedule. Rows with no URL are skipped. Each schedule's settings come
   --  from the Options tab of the spreadsheet its URL names.
   procedure Read_Schedules is
      use Ada_Lib.Sheet;
      Book  : constant Spreadsheet_Type := Open (To_String (Scheduler_Url));
      Tab   : constant Handle_Type := Open (Book, "Schedules");
      Data  : constant Grid_Type := Read_All (Tab, Formatted);
      --  Filled in here and handed over whole at the end, so that a read
      --  which fails part way through leaves the schedules in hand as they
      --  were rather than half replaced.
      Found : Schedule_Vectors.Vector;

      Name_At, Url_At, Mode_At : Natural := 0;
   begin
      if not Have_Defaults then
         Save (Defaults);
         Have_Defaults := True;
      end if;

      for Column in 1 .. Column_Count (Data, 1) loop
         declare
            Heading : constant String := Ada.Characters.Handling.To_Lower
              (Trim (Cell (Data, 1, Column)));
         begin
            if Heading = "name" then
               Name_At := Column;
            elsif Heading = "url" then
               Url_At := Column;
            elsif Heading = "mode" then
               Mode_At := Column;
            end if;
         end;
      end loop;
      if Url_At = 0 then
         raise Usage_Error with
           "the Schedules tab needs a column headed URL in its first row";
      end if;

      for Row in 2 .. Row_Count (Data) loop
         declare
            Sheet_Url : constant String := Trim (Cell (Data, Row, Url_At));
            Name      : constant String :=
              (if Name_At = 0 then "" else Trim (Cell (Data, Row, Name_At)));
            Mode_Text : constant String :=
              (if Mode_At = 0 then ""
               else Ada.Characters.Handling.To_Lower
                      (Trim (Cell (Data, Row, Mode_At))));
            Label     : constant String :=
              (if Name = "" then "Schedules row" & Natural'Image (Row)
               else Name);
            Entry_For : Schedule;
         begin
            if Sheet_Url /= "" then
               Load (Defaults);
               Log_Prefix := To_Unbounded_String (Label);
               Schedule_Name := To_Unbounded_String (Name);
               Url := To_Unbounded_String (Sheet_Url);
               if Mode_Text = "" or else Mode_Text = "dynamic" then
                  Entry_For.Mode := Dynamic;
               elsif Mode_Text = "static" then
                  Entry_For.Mode := Static;
               else
                  raise Usage_Error with
                    Label & ": Mode must be Dynamic or Static, not """
                    & Trim (Cell (Data, Row, Mode_At)) & """";
               end if;
               if Entry_For.Mode = Static then
                  Template := (Email_Text =>
                                 Reminder_Text.Default_Job_Template,
                               others     => <>);
               end if;
               begin
                  Mode_Folder := To_Unbounded_String
                    (Ada.Characters.Handling.To_Lower (Entry_For.Mode'Image));
                  Read_Options (Sheet_Url, Global => False);
                  Finish_Schedule_Settings (Entry_For.Mode);
               exception
                  when E : Usage_Error | Sheet_Error =>
                     raise Usage_Error with
                       Label & ": " & Exception_Message (E);
               end;
               Save (Entry_For);
               Entry_For.Name := To_Unbounded_String (Label);
               Found.Append (Entry_For);
            end if;
         end;
      end loop;

      Log_Prefix := Null_Unbounded_String;
      if Found.Is_Empty then
         raise Usage_Error with "the Schedules tab lists no schedules";
      end if;

      --  A schedule still listed keeps what it has learnt: which problems
      --  are pending, what has been warned about, when the hourly line was
      --  last written. Settle_Problems reports a problem only when it has
      --  been seen in two checks running, so a list rebuilt from the sheet
      --  with these thrown away each time would never report one at all.
      --  Matched by URL: that is the schedule, where the name is only what
      --  it is called, and a row pointed at another spreadsheet is a new
      --  schedule whatever it is headed.
      for Each of Found loop
         for Old of Schedules loop
            if Old.Url = Each.Url then
               Each.Last_Hourly_Log := Old.Last_Hourly_Log;
               Each.Seen_Now        := Old.Seen_Now;
               Each.Pending         := Old.Pending;
               Each.Problems        := Old.Problems;
               Each.Warned          := Old.Warned;
               Each.Summarized      := Old.Summarized;
               Each.Latest_Answers  := Old.Latest_Answers;
               Each.Schedule_Emails := Old.Schedule_Emails;
               Each.Answers_Ready   := Old.Answers_Ready;
               Each.Tabs_Read       := Old.Tabs_Read;
               exit;
            end if;
         end loop;
      end loop;
      Schedules := Found;
   exception
      when E : Sheet_Error =>
         raise Usage_Error with "Scheduler sheet: " & Exception_Message (E);
   end Read_Schedules;

   --  Read the Schedules tab again between cycles, so that a schedule added
   --  to it, taken off it or pointed at another spreadsheet is picked up
   --  without the program being restarted, and so the sheet is the standing
   --  answer to which schedules are watched rather than a copy taken once.
   --  Each schedule's own Options tab is read again with it. The Scheduler
   --  sheet's own Options tab is read once, at startup, and deliberately not
   --  again: it settles how the run itself behaves -- INTERVAL, LOG and
   --  PRODUCTION among them -- and one of those is where the sent log
   --  lives, which is not a thing to move under a running program. Changing
   --  a row there takes a restart.
   --
   --  A failure here leaves the schedules exactly as they were. The
   --  Scheduler sheet being unreachable for a minute is the ordinary way
   --  for this to fail, and no reason to stop checking the schedules
   --  already in hand. It is logged rather than noted as a problem: the
   --  problem machinery belongs to a schedule, and this belongs to none.
   procedure Reread_Schedules is
      Was     : constant Schedule_Vectors.Vector := Schedules;
      Changed : Unbounded_String;

      function Listed (Among : Schedule_Vectors.Vector;
                       Which : Unbounded_String) return Boolean is
      begin
         for Each of Among loop
            if Each.Url = Which then
               return True;
            end if;
         end loop;
         return False;
      end Listed;

   begin
      Ada_Lib.Trace.Log_Here (Trace, "reading the Schedules tab again");
      Read_Schedules;
      for Each of Schedules loop
         if not Listed (Was, Each.Url) then
            Append (Changed, " added " & To_String (Each.Name) & ";");
         end if;
      end loop;
      for Old of Was loop
         if not Listed (Schedules, Old.Url) then
            Append (Changed, " dropped " & To_String (Old.Name) & ";");
         end if;
      end loop;
      if Changed /= Null_Unbounded_String then
         Log ("the Schedules tab has changed:" & To_String (Changed)
              & " now watching" & Natural'Image (Natural (Schedules.Length))
              & (if Natural (Schedules.Length) = 1 then " schedule"
                 else " schedules"));
      end if;
   exception
      when E : others =>
         Log_Prefix := Null_Unbounded_String;
         Log ("could not read the Schedules tab, so the schedules are"
              & " unchanged: " & Exception_Message (E));
   end Reread_Schedules;

   ---------------------------------------------------------------------
   --  Running a schedule, according to its Mode
   ---------------------------------------------------------------------

   --  A schedule, already loaded: send what is due on each of its tabs, then
   --  the notes and reports that follow a check.
   procedure Run_Schedule (Mode : Schedule_Mode) is
      --  Reads only the key file; problems here are fatal.
      Book : constant Ada_Lib.Sheet.Spreadsheet_Type :=
        Ada_Lib.Sheet.Open (To_String (Url));
   begin
      Ada_Lib.Trace.Log_Here (Trace, "opened " & To_String (Url));
      Schedule_Emails.Clear;
      Answers_Ready := False;
      Tabs_Read := 0;
      for Setting of Tabs loop
         declare
            Wanted : constant String := To_String (Setting.Name);
         begin
            Ada_Lib.Trace.Log_Here (Trace, "opening the tab " & Wanted);
            declare
               Schedule : constant Ada_Lib.Sheet.Handle_Type :=
                 Ada_Lib.Sheet.Open (Book, Wanted);
            begin
               Ada_Lib.Trace.Log_Here (Trace, "opened the tab " & Wanted);
               if Roll_Only then
                  --  Nothing is read from the form responses and nothing is
                  --  sent: a Static schedule's dates are not rolled at all,
                  --  so it is simply left alone.
                  case Mode is
                     when Dynamic =>
                        Roll_Dates
                          (Book, Schedule,
                           Ada_Lib.Sheet.Read_All
                             (Schedule, Ada_Lib.Sheet.Unformatted));
                     when Static =>
                        Log (Wanted & ": a Static schedule's dates are not"
                             & " rolled");
                  end case;
               else
                  Ada_Lib.Trace.Log_Here
                    (Trace, "reading the form responses for " & Wanted);
                  Sync_From_Responses (Schedule);
                  Ada_Lib.Trace.Log_Here
                    (Trace, "checking what " & Wanted & " has due");
                  Tab_Supervisor := Setting.Supervisor;
                  Tab_Supervisor_Name := Setting.Supervisor_Name;
                  Tab_Supervisor_Phone := Setting.Supervisor_Phone;
                  Tab_Supervisor_Prefers := Setting.Supervisor_Prefers;
                  --  A supervisor row with nothing in column E. The notice
                  --  still goes out, by email, so nobody is left untold,
                  --  but the sheet has not said which way it should go and
                  --  a row meaning to say Text is indistinguishable from
                  --  one nobody has filled in yet. Told the way any other
                  --  problem with what is in the sheet is: logged once and
                  --  put in the daily report until column E is filled in.
                  if Tab_Supervisor /= Null_Unbounded_String
                    and then Tab_Supervisor_Prefers = Null_Unbounded_String
                  then
                     declare
                        Trouble : constant String :=
                          Wanted & ": the supervisor row says nothing in"
                          & " column E, so "
                          & (if Tab_Supervisor_Name /= Null_Unbounded_String
                             then To_String (Tab_Supervisor_Name)
                             else To_String (Tab_Supervisor))
                          & " is only emailed when nobody is scheduled."
                          & " Put Email, Text or Both there to say which";
                     begin
                        Note_Problem (Trouble);
                        if not Warned.Contains (Trouble) then
                           Warned.Include (Trouble);
                           Log (Trouble);
                        end if;
                     end;
                  end if;
                  case Mode is
                     when Dynamic =>
                        Check_Schedule (Book, Schedule, Setting.Template,
                                        Setting.Template_On_Day);
                     when Static =>
                        Check_Jobs (Book, Schedule, Setting.Template,
                                    Setting.Template_On_Day);
                  end case;
                  Ada_Lib.Trace.Log_Here (Trace, "done with " & Wanted);
               end if;
            end;
         exception
            when E : others =>
               --  Whatever this tab had made ready before it went wrong
               --  still goes out: it is mail somebody is owed, and the
               --  error above it says nothing about those messages.
               Deliver_Stragglers;
               Sent.Write_Held;
               Log ((if Wanted = "" then "" else Wanted & ": ")
                    & Exception_Message (E));
               Note_Problem ((if Wanted = "" then "" else Wanted & ": ")
                             & Exception_Message (E));
               if Once then
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               end if;
         end;
      end loop;

      --  Nothing should be held by now, each tab having sent its own; this
      --  is in case some path out of a check leaves a message behind.
      Ada_Lib.Trace.Log_Here (Trace, "every tab is done");
      Deliver_Stragglers;

      --  Once an hour, note that the schedule is still being checked, so a
      --  glance at the log shows it is alive between the daily notes.
      declare
         use type Ada.Calendar.Time;
         Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      begin
         if Now - Last_Hourly_Log >= 3600.0 then
            Log ("still running; checked the schedule");
            Last_Hourly_Log := Now;
         end if;
      end;

      Settle_Problems;
      if not Roll_Only then
         Ada_Lib.Trace.Log_Here (Trace, "looking for form mismatches");
         Notify_Form_Mismatches (Book);
         Send_Start_Notice;
         Ada_Lib.Trace.Log_Here (Trace, "reporting any problems");
         Report_Problems (Book);
         Send_Heartbeat (Book);
      end if;
      Ada_Lib.Trace.Log_Here (Trace, "the schedule is checked");
   end Run_Schedule;

   --  One check of one schedule, done the way its Mode says.
   procedure Check (Each : in out Schedule) is
   begin
      Ada_Lib.Trace.Log_Here (Trace, "checking " & To_String (Each.Name));
      Load (Each);
      Run_Schedule (Each.Mode);
      Save (Each);
      Ada_Lib.Trace.Log_Here (Trace, "checked " & To_String (Each.Name));
   end Check;

begin
   Log ("emailer process started");

   Parse_Command_Line;

   --  Opened before anything is sent, so a file that cannot be written is
   --  found now and not halfway through a batch. A dry run sends nothing
   --  and so writes nothing, but the files are still opened: being told
   --  the path is wrong is worth more than being told nothing.
   if Log_Messages then
      Message_Log.Keep (Message_Log_File, Text_Log_File);
      Log ("keeping a copy of every message sent in " & Message_Log_File
           & " and " & Text_Log_File);
   end if;

   if not Dry_Run then
      declare
         Raw : constant String :=
           Ada.Environment_Variables.Value ("GMAIL_APP_PASSWORD", "");
      begin
         --  Google displays app passwords in groups of four; drop the spaces.
         for C of Raw loop
            if C /= ' ' then
               Append (App_Password, C);
            end if;
         end loop;
         if App_Password = Null_Unbounded_String then
            raise Usage_Error with "set GMAIL_APP_PASSWORD (or use --dry-run)";
         end if;
      end;
   end if;

   if Twilio_Sid /= Null_Unbounded_String
     and then Twilio_Sender /= Null_Unbounded_String
   then
      Twilio_Token := To_Unbounded_String
        (Trim (Ada.Environment_Variables.Value ("TWILIO_AUTH_TOKEN", "")));
      if Twilio_Token = Null_Unbounded_String and then not Dry_Run then
         raise Usage_Error with
           "set TWILIO_AUTH_TOKEN (or use --dry-run), since TWILIO_SID"
           & " asks for texting";
      end if;
   elsif Twilio_Sid /= Null_Unbounded_String
     or else Twilio_Sender /= Null_Unbounded_String
   then
      raise Usage_Error with
        "texting needs both TWILIO_SID and TWILIO_FROM";
   end if;

   --  The LOG row names the daemon's file; this run may not be the daemon.
   --  A --tell or --tell-redo run keeps the named file all the same, unless
   --  it is a test: telling the real congregation by hand belongs in the
   --  daemon's own log, ~/.emailer/production-log.txt, so what the people
   --  were told is recorded in the one place rather than in whatever
   --  directory the run happened to start from. A test keeps its copy beside
   --  itself, as every other file a test writes. Opening the named file only
   --  reads it, so a hand run cannot disturb the daemon's record.
   declare
      Named : constant String := To_String (Log_Path);
      Using : constant String :=
        (if (Tell or else Tell_Redo) and then not Test_Run
         then Named
         else Where_To_Write (Named));
   begin
      if Using /= Named then
         Log ("not the daemon, so sent reminders are recorded in " & Using
              & ", not " & Named);
      end if;
      Log_Path := To_Unbounded_String (Using);
   end;
   Sent.Open (To_String (Log_Path));
   Read_Schedules;

   --  The sheet says it carries the real congregation and this run is not
   --  the daemon, so it is a run by hand: those are for the test schedules,
   --  and one that reached the congregation would send mail nobody asked
   --  for and, writing its sent log beside itself rather than in ~/.emailer,
   --  leave the daemon none the wiser, so that the same reminders went
   --  again from there. A dry run is let through, having nothing to send,
   --  and so is rolling the dates, which sends nothing either.
   if Production and then not Is_Daemon and then not Production_Ok
     and then not Dry_Run and then not Roll_Only
   then
      raise Usage_Error with
        "the Options tab says this is the production Scheduler and this run"
        & " is not the daemon. Add --dry-run to see what it would send, or"
        & " --production to send it for real";
   end if;

   if Tell or else Tell_Redo then
      declare
         Subject : Unbounded_String;
         Message : Unbounded_String;
         --  Which schedules are to be told. All of them unless the first
         --  question is answered no, which asks about each one in turn.
         Chosen  : array (1 .. Natural (Schedules.Length)) of Boolean :=
           (others => True);
      begin
         if Tell_Schedule /= Null_Unbounded_String then
            --  Named on the command line, so nothing is asked: a run told
            --  which schedule to tell has said which, and asking again
            --  would stop a run that nobody is sitting at.
            declare
               Wanted : constant String :=
                 Ada.Characters.Handling.To_Lower (To_String (Tell_Schedule));
               Found  : Natural := 0;
               Listed : Unbounded_String;
            begin
               for I in Chosen'Range loop
                  Chosen (I) := Ada.Characters.Handling.To_Lower
                    (Trim (To_String (Schedules (I).Name))) = Wanted;
                  if Chosen (I) then
                     Found := Found + 1;
                  end if;
                  if Listed /= Null_Unbounded_String then
                     Append (Listed, ", ");
                  end if;
                  Append (Listed, Trim (To_String (Schedules (I).Name)));
               end loop;

               if Found = 0 then
                  raise Usage_Error with
                    "no schedule is named " & To_String (Tell_Schedule)
                    & ". The Scheduler sheet lists " & To_String (Listed);
               end if;

               --  More than one only when two rows of the Schedules tab
               --  carry the same Name, in which case every one of them is
               --  what the name asked for.
               Log ((if Tell_Redo then "--tell-redo=" else "--tell=")
                    & To_String (Tell_Schedule) & " tells"
                    & Natural'Image (Found)
                    & (if Found = 1 then " schedule" else " schedules"));
            end;
         elsif not Ask ("Send to all schedules?", Default => True) then
            for I in Chosen'Range loop
               Chosen (I) := Ask
                 ("Send to " & To_String (Schedules (I).Name) & "?",
                  Default => False);
            end loop;
         end if;

         Read_Message (Subject, Message);

         for I in Chosen'Range loop
            if Chosen (I) then
               Load (Schedules (I));
               declare
                  Book : constant Ada_Lib.Sheet.Spreadsheet_Type :=
                    Ada_Lib.Sheet.Open (To_String (Url));
               begin
                  Tell_Everyone (Book, Subject, Message);
               end;
               Save (Schedules (I));
            end if;
         end loop;
      end;
      return;
   end if;

   Log ("emailer started: watching"
        & Natural'Image (Natural (Schedules.Length))
        & " schedules, checking every " & Interval_Text
        & (if Dry_Run then " (dry run)" else ""));

   for Each of Schedules loop
      Load (Each);
      case Each.Mode is
         when Dynamic =>
            Log ("schedule " & To_String (Url) & " (Dynamic), sending"
                 & Natural'Image (Days_Before) & " days before each date");
         when Static =>
            Log ("schedule " & To_String (Url) & " (Static), sending"
                 & Natural'Image (Days_Before)
                 & " days before each job's day of the week");
      end case;
      --  Which wording it is reading, so a schedule quietly falling back on
      --  the shared folder is seen rather than guessed at.
      if Message_Folder /= Null_Unbounded_String then
         Log ("its own wording is in " & To_String (Folder) & "/"
              & To_String (Mode_Folder) & "/" & To_String (Message_Folder));
      end if;
      if not Roll_Only then
         Send_Start_Notice;
      end if;
      Save (Each);
   end loop;
   Log_Prefix := Null_Unbounded_String;
   if not Roll_Only then
      Send_System_Start_Notice;
   end if;

   Cycles :
   loop
      for Each of Schedules loop
         Check (Each);

         --  Whatever this schedule held back, written before the next one
         --  starts. Add_Email keeps its line back in case a text follows,
         --  so that both take one line; until Write_Held runs, that line
         --  is in memory and nowhere else, and a run that stops there has
         --  sent a reminder it has no record of sending. Each schedule
         --  settles its own account rather than leaving it to the end of
         --  the cycle. Nothing held is nothing written.
         Sent.Write_Held;
      end loop;
      Log_Prefix := Null_Unbounded_String;
      if not Roll_Only then
         Send_System_Start_Notice;
         Send_System_Heartbeat;
         --  The notes just made ready, and anything a check left behind.
         Deliver_Stragglers;
      end if;
      Ada_Lib.Trace.Log_Here (Trace, "the cycle is done");
      exit Cycles when Once;
      Ada_Lib.Trace.Log_Here (Trace, "waiting " & Interval_Text);
      delay Interval;
      Reread_Schedules;
      Log_Prefix := Null_Unbounded_String;
   end loop Cycles;

   --  Only --once reaches this: the daemon is killed where it stands. Each
   --  entry is flushed as it is written for that reason, so closing here
   --  tidies up rather than saves anything.
   Message_Log.Close;
   Ada_Lib.Trace.Log_Here (Trace, "the run is over");

exception
   when Help_Wanted =>
      Usage;
   when E : Usage_Error =>
      if Exception_Message (E) /= "" then
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error,
                               "emailer: " & Exception_Message (E));
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "");
      end if;
      Usage;
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   when E : Ada_Lib.Sheet.Sheet_Error | Reminder_Text.Template_Error =>
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error,
                            "emailer: " & Exception_Message (E));
      Send_Crash_Notice (Exception_Message (E));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   when E : others =>
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error,
                            "emailer: " & Exception_Information (E));
      Send_Crash_Notice
        ((if Exception_Message (E) = "" then Exception_Name (E)
          else Exception_Name (E) & ": " & Exception_Message (E)));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Emailer;
