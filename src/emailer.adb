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

with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones;
with Ada.Characters.Handling;
with Ada.Command_Line;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Ordered_Sets;
with Ada.Containers.Vectors;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Build_Info;
with GNAT.Sockets;
with Google_Sheets;
with Gmail_Smtp;
with Twilio_Sms;
with Reminder_Text;
with Schedule_Dates;         use type Schedule_Dates.Day_Number;
with Sent_Log;

procedure Emailer is

   use Ada.Strings.Unbounded;
   use Ada.Exceptions;

   package Text_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);

   Usage_Error : exception;

   procedure Usage is
      procedure Say (Line : String) is
      begin
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Line);
      end Say;
   begin
      Say ("usage: emailer URL NAME_COLUMN EMAIL_COLUMN FIRST_DATE_COLUMN"
           & " DAYS_BEFORE RETURN_ADDRESS [TEMPLATE_FILE] [options]");
      Say ("");
      Say ("  URL                the Google Sheet (its gid= picks the tab)");
      Say ("  NAME_COLUMN        column of recipient names, e.g. A or 1");
      Say ("  EMAIL_COLUMN       column of email addresses");
      Say ("  FIRST_DATE_COLUMN  first column of dates; later columns"
           & " count too");
      Say ("  DAYS_BEFORE        days before each date to send the email");
      Say ("  RETURN_ADDRESS     Gmail address the email is sent from");
      Say ("  TEMPLATE_FILE      optional subject and body template");
      Say ("");
      Say ("  --tab=NAME         a tab to watch; repeat for several tabs"
           & " (default: the tab in the URL)");
      Say ("  --tab=NAME:FILE    the same, with its own template file");
      Say ("  --phone-column=COL  column of phone numbers (default C)");
      Say ("  --consent-column=COL column holding Yes once a volunteer has"
           & " ticked the text consent box (default E)");
      Say ("  --responses=URL    the form responses sheet; its Notification"
           & " Preference and Consent are copied into the schedule");
      Say ("  --prefer-column=COL column saying Email, Text or Both"
           & " (default D)");
      Say ("  --twilio-sid=AC...  Twilio account, with TWILIO_AUTH_TOKEN set");
      Say ("  --twilio-from=MG... Twilio messaging service or phone number");
      Say ("  --alert-email=ADDR email this address about failures, at most"
           & " one message a day");
      Say ("  --alert-text=PHONE also text this number about failures; needs"
           & " --twilio-sid and --twilio-from");
      Say ("  --heartbeat=DAYS   also email it every DAYS days to say the"
           & " program is still running");
      Say ("  --notify-start     email it every time the program starts");
      Say ("  --status-tab=NAME  tab to record the date of the last email"
           & " sent for each schedule tab");
      Say ("  --unassigned=FILE  template for telling the alert recipients"
           & " (--alert-email and --alert-text), or the first person on the"
           & " tab if neither is set, that nobody is scheduled for a tab's"
           & " next date");
      Say ("  --unassigned-early=DAYS:FILE");
      Say ("                     an earlier warning about the same empty"
           & " date, DAYS ahead");
      Say ("  --dry-run          show each person's next email as it will be"
           & " sent, send nothing");
      Say ("  --once             check the schedule once, then exit");
      Say ("  --tell             read a subject line then message lines (up to"
           & " a blank line) from standard input, send it once to everyone"
           & " on the tabs, then exit; needs only the URL and a return"
           & " address");
      Say ("  --from=ADDRESS     return address for --tell, instead of the"
           & " positional one");
      Say ("  --interval=MIN     minutes between checks (default 10)");
      Say ("  --fast=SECONDS     seconds between checks, instead of --interval"
           & "; handy for testing");
      Say ("  --log=FILE         record of sent email"
           & " (default ~/.emailer/sent.log)");
      Say ("");
      Say ("environment:");
      Say ("  GOOGLE_APPLICATION_CREDENTIALS  service account JSON key file");
      Say ("  GMAIL_APP_PASSWORD              app password for"
           & " RETURN_ADDRESS");
   end Usage;

   procedure Log (Message : String) is
   begin
      Ada.Text_IO.Put_Line
        (Ada.Calendar.Formatting.Image
           (Ada.Calendar.Clock,
            Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset)
         & "  " & Message);
      Ada.Text_IO.Flush;
   end Log;

   function Trim (S : String) return String is
     (Ada.Strings.Fixed.Trim (S, Ada.Strings.Both));

   function Looks_Like_Address (S : String) return Boolean is
     (Ada.Strings.Fixed.Index (S, "@") > S'First
      and then Ada.Strings.Fixed.Index (S, "@") < S'Last
      and then Ada.Strings.Fixed.Index (S, " ") = 0);

   function Has_Prefix (S, Prefix : String) return Boolean is
     (S'Length > Prefix'Length
      and then S (S'First .. S'First + Prefix'Length - 1) = Prefix);

   function After_Prefix (S, Prefix : String) return String is
     (S (S'First + Prefix'Length .. S'Last));

   ---------------------------------------------------------------------
   --  Settings from the command line
   ---------------------------------------------------------------------

   Url            : Unbounded_String;
   Name_Column    : Google_Sheets.Column_Number := 1;
   Email_Column   : Google_Sheets.Column_Number := 1;
   Date_Column    : Google_Sheets.Column_Number := 1;
   Days_Before    : Natural := 0;
   Return_Address : Unbounded_String;
   --  The wording for one kind of message: what the email says, and what
   --  the text says when a separate, shorter template is given for it.
   type Message_Set is record
      Email_Text : Reminder_Text.Template;
      Text_Text  : Reminder_Text.Template;
      Has_Text   : Boolean := False;
   end record;

   type Tab_Setting is record
      Name     : Unbounded_String;
      Template : Message_Set;
   end record;

   --  "email.txt" or "email.txt:text.txt".
   function Load_Messages (Spec : String) return Message_Set is
      Colon : constant Natural := Ada.Strings.Fixed.Index (Spec, ":");
   begin
      if Colon = 0 then
         return (Email_Text => Reminder_Text.Load (Spec), others => <>);
      end if;
      return (Email_Text =>
                Reminder_Text.Load (Spec (Spec'First .. Colon - 1)),
              Text_Text  => Reminder_Text.Load (Spec (Colon + 1 .. Spec'Last)),
              Has_Text   => True);
   end Load_Messages;

   Template       : Message_Set :=
     (Email_Text => Reminder_Text.Default_Template, others => <>);

   --  Each tab watched, with the template its reminders use. An empty Name
   --  means the tab the URL points at.

   package Text_Vectors is
     new Ada.Containers.Vectors (Positive, Unbounded_String);
   package Tab_Vectors is new Ada.Containers.Vectors (Positive, Tab_Setting);

   Tab_Specs : Text_Vectors.Vector;   --  as typed on the command line
   Tabs      : Tab_Vectors.Vector;

   --  Message sent to the alert recipients -- or the first person on the tab
   --  when no alert is set -- when the next date on a tab has nobody scheduled
   --  for it. Off unless --unassigned names a file.
   Unassigned     : Message_Set;
   Has_Unassigned : Boolean := False;

   --  An earlier warning about the same empty date, sent Early_Days ahead.
   Early          : Message_Set;
   Has_Early      : Boolean := False;
   Early_Days     : Natural := 10;

   --  Tab holding one row per schedule tab: its name in column A and the
   --  date of the last email sent for it in column B. The Apps Script that
   --  rolls the dates reads this and stops rolling when it goes stale.
   Status_Tab : Unbounded_String;

   --  Where to report failures, at most once a day. Email is off unless
   --  --alert-email names an address; texting is off unless --alert-text
   --  names a phone number. Either, both or neither may be set.
   Alert_Address : Unbounded_String;
   Alert_Phone   : Unbounded_String;

   --  How often to say it is still running, in days. 0 means never.
   Heartbeat_Days : Natural := 0;

   --  Whether to email the alert address every time the program starts.
   Notify_Start   : Boolean := False;
   Started        : constant Ada.Calendar.Time := Ada.Calendar.Clock;

   --  The computer the program is running on, so the startup note says
   --  which machine came up. This is gethostname, the network name, e.g.
   --  MacBook-Pro.lan -- not the friendly name in System Settings. A
   --  machine with no name set must not stop the note from going out.
   function Host_Name return String is
   begin
      return GNAT.Sockets.Host_Name;
   exception
      when others =>
         return "a computer with no name";
   end Host_Name;

   --  When the last once-an-hour "still checking" line went to the log, so
   --  the log shows progress without an entry on every 10-minute cycle.
   Last_Hourly_Log : Ada.Calendar.Time := Started;

   --  Texting. Without --twilio-sid and --twilio-from nothing is texted,
   --  whatever the schedule's preference column says.
   Phone_Column   : Google_Sheets.Column_Number := 3;   --  C
   Prefer_Column  : Google_Sheets.Column_Number := 4;   --  D
   Consent_Column : Google_Sheets.Column_Number := 5;   --  E
   Responses_Url  : Unbounded_String;   --  the form's responses sheet
   Signup_Url     : Unbounded_String;
   --  the public form, given to people asked to redo it
   Twilio_Sid     : Unbounded_String;
   Twilio_Sender  : Unbounded_String;
   Twilio_Token   : Unbounded_String;

   type Channel_Kind is (By_Email, By_Text);
   Dry_Run        : Boolean := False;
   Once           : Boolean := False;
   --  --tell: read a one-off message from standard input and email it to
   --  everyone on the tabs, once each, then exit.
   Tell           : Boolean := False;
   Interval       : Duration := 600.0;
   Interval_Set   : Boolean := False;   --  --interval was given
   Fast_Set       : Boolean := False;   --  --fast was given
   Log_Path       : Unbounded_String :=
     To_Unbounded_String (Sent_Log.Default_Path);
   App_Password   : Unbounded_String;

   --  --from gives the return address without the positional arguments, for
   --  --tell. Empty unless the option was used.
   From_Option    : Unbounded_String;

   procedure Parse_Command_Line is
      Positional : array (1 .. 7) of Unbounded_String;
      Count      : Natural := 0;

      function Arg (N : Positive) return String is
        (To_String (Positional (N)));
   begin
      for I in 1 .. Ada.Command_Line.Argument_Count loop
         declare
            A : constant String := Ada.Command_Line.Argument (I);
         begin
            if A = "--dry-run" then
               Dry_Run := True;
            elsif A = "--once" then
               Once := True;
            elsif A = "--tell" then
               Tell := True;
            elsif Has_Prefix (A, "--interval=") then
               if Fast_Set then
                  raise Usage_Error with
                    "use either --interval or --fast, not both";
               end if;
               begin
                  Interval :=
                    60.0 * Duration
                      (Positive'Value (After_Prefix (A, "--interval=")));
                  Interval_Set := True;
               exception
                  when Constraint_Error =>
                     raise Usage_Error with
                       "--interval needs a whole number of minutes";
               end;
            elsif Has_Prefix (A, "--fast=") then
               if Interval_Set then
                  raise Usage_Error with
                    "use either --interval or --fast, not both";
               end if;
               begin
                  Interval :=
                    Duration (Positive'Value (After_Prefix (A, "--fast=")));
                  Fast_Set := True;
               exception
                  when Constraint_Error =>
                     raise Usage_Error with
                       "--fast needs a whole number of seconds";
               end;
            elsif Has_Prefix (A, "--tab=") then
               Tab_Specs.Append
                 (To_Unbounded_String (After_Prefix (A, "--tab=")));
            elsif Has_Prefix (A, "--phone-column=") then
               Phone_Column := Google_Sheets.To_Column_Number
                 (After_Prefix (A, "--phone-column="));
            elsif Has_Prefix (A, "--consent-column=") then
               Consent_Column := Google_Sheets.To_Column_Number
                 (After_Prefix (A, "--consent-column="));
            elsif Has_Prefix (A, "--signup-url=") then
               Signup_Url :=
                 To_Unbounded_String (After_Prefix (A, "--signup-url="));
            elsif Has_Prefix (A, "--responses=") then
               Responses_Url :=
                 To_Unbounded_String (After_Prefix (A, "--responses="));
            elsif Has_Prefix (A, "--prefer-column=") then
               Prefer_Column := Google_Sheets.To_Column_Number
                 (After_Prefix (A, "--prefer-column="));
            elsif Has_Prefix (A, "--twilio-sid=") then
               Twilio_Sid :=
                 To_Unbounded_String (After_Prefix (A, "--twilio-sid="));
            elsif Has_Prefix (A, "--twilio-from=") then
               Twilio_Sender :=
                 To_Unbounded_String (After_Prefix (A, "--twilio-from="));
            elsif A = "--notify-start" then
               Notify_Start := True;
            elsif Has_Prefix (A, "--heartbeat=") then
               begin
                  Heartbeat_Days :=
                    Positive'Value (After_Prefix (A, "--heartbeat="));
               exception
                  when Constraint_Error =>
                     raise Usage_Error with
                       "--heartbeat needs a whole number of days";
               end;
            elsif Has_Prefix (A, "--alert-email=") then
               Alert_Address :=
                 To_Unbounded_String (After_Prefix (A, "--alert-email="));
               if not Looks_Like_Address (To_String (Alert_Address)) then
                  raise Usage_Error with
                    "--alert-email needs an email address, not """
                    & To_String (Alert_Address) & """";
               end if;
            elsif Has_Prefix (A, "--alert-text=") then
               declare
                  Raw    : constant String :=
                    After_Prefix (A, "--alert-text=");
                  Number : constant String := Twilio_Sms.To_E164 (Raw);
               begin
                  if Number = "" then
                     raise Usage_Error with
                       "--alert-text needs a phone number, not """
                       & Raw & """";
                  end if;
                  Alert_Phone := To_Unbounded_String (Number);
               end;
            elsif Has_Prefix (A, "--status-tab=") then
               Status_Tab :=
                 To_Unbounded_String (After_Prefix (A, "--status-tab="));
            elsif Has_Prefix (A, "--unassigned-early=") then
               declare
                  Text  : constant String :=
                    After_Prefix (A, "--unassigned-early=");
                  Colon : constant Natural :=
                    Ada.Strings.Fixed.Index (Text, ":");
               begin
                  if Colon = 0 then
                     raise Usage_Error with
                       "--unassigned-early needs DAYS:FILE, "
                       & "as in 10:notice.txt";
                  end if;
                  begin
                     Early_Days :=
                       Natural'Value (Text (Text'First .. Colon - 1));
                  exception
                     when Constraint_Error =>
                        raise Usage_Error with
                          "--unassigned-early needs a whole number of days";
                  end;
                  Early := Load_Messages (Text (Colon + 1 .. Text'Last));
                  Has_Early := True;
               end;
            elsif Has_Prefix (A, "--unassigned=") then
               Unassigned := Load_Messages (After_Prefix (A, "--unassigned="));
               Has_Unassigned := True;
            elsif Has_Prefix (A, "--log=") then
               Log_Path := To_Unbounded_String (After_Prefix (A, "--log="));
            elsif Has_Prefix (A, "--from=") then
               From_Option :=
                 To_Unbounded_String (After_Prefix (A, "--from="));
            elsif A = "-h" or else A = "--help" then
               raise Usage_Error;
            elsif A'Length > 1 and then A (A'First) = '-' then
               raise Usage_Error with "unknown option " & A;
            elsif Count = Positional'Last then
               raise Usage_Error with "too many arguments";
            else
               Count := Count + 1;
               Positional (Count) := To_Unbounded_String (A);
            end if;
         end;
      end loop;

      if Count < 1 then
         raise Usage_Error with "expected the spreadsheet URL";
      end if;
      Url := Positional (1);

      if Tell then
         --  --tell needs only the URL and a return address. The columns take
         --  their defaults (name A, email B, phone C, preference D, consent E,
         --  the last three still settable with their options); the date column
         --  and days-before are not used. The return address, needed as the
         --  Gmail login, comes from --from or the one argument after the URL.
         Email_Column := Google_Sheets.To_Column_Number ("B");
         if From_Option /= Null_Unbounded_String then
            Return_Address := From_Option;
         elsif Count >= 2 then
            Return_Address := Positional (2);
         else
            raise Usage_Error with
              "--tell needs a return address, as --from=ADDRESS or the one"
              & " argument after the URL";
         end if;
         if not Looks_Like_Address (To_String (Return_Address)) then
            raise Usage_Error with
              "RETURN_ADDRESS is not an email address: """
              & To_String (Return_Address) & """";
         end if;
      else
         if Count < 6 then
            raise Usage_Error with "expected at least 6 arguments";
         end if;
         Name_Column := Google_Sheets.To_Column_Number (Arg (2));
         Email_Column := Google_Sheets.To_Column_Number (Arg (3));
         Date_Column := Google_Sheets.To_Column_Number (Arg (4));
         begin
            Days_Before := Natural'Value (Arg (5));
         exception
            when Constraint_Error =>
               raise Usage_Error with
                 "DAYS_BEFORE must be a whole number of days, not """
                 & Arg (5) & """";
         end;
         Return_Address := Positional (6);
         if not Looks_Like_Address (Arg (6)) then
            raise Usage_Error with
              "RETURN_ADDRESS is not an email address: """ & Arg (6) & """";
         end if;
         if Count = 7 then
            Template := Load_Messages (Arg (7));
         end if;
      end if;

      if Tab_Specs.Is_Empty then
         --  No --tab given: the tab the URL points at, as before.
         Tabs.Append (Tab_Setting'(Name     => Null_Unbounded_String,
                                   Template => Template));
      else
         for Spec of Tab_Specs loop
            declare
               Text  : constant String := To_String (Spec);
               Colon : constant Natural :=
                 Ada.Strings.Fixed.Index (Text, ":");
               Name  : constant String :=
                 (if Colon = 0 then Text else Text (Text'First .. Colon - 1));
            begin
               if Name = "" then
                  raise Usage_Error with "--tab= needs a tab name";
               end if;
               Tabs.Append
                 (Tab_Setting'
                    (Name     => To_Unbounded_String (Name),
                     Template =>
                       (if Colon = 0 then Template
                        else Load_Messages (Text (Colon + 1 .. Text'Last)))));
            end;
         end loop;
      end if;
   exception
      when E : Google_Sheets.Sheets_Error =>
         raise Usage_Error with Exception_Message (E);
   end Parse_Command_Line;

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

   --  Send_Day is the day the email goes out: today for real sends, and
   --  for a dry run the day it will be sent, so the text reads as it will.
   procedure Send_Reminder
     (Tab           : String;
      Messages      : Message_Set;
      Who           : Person;
      Channel       : Channel_Kind;
      Date          : Schedule_Dates.Day_Number;
      Send_Day      : Schedule_Dates.Day_Number)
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
         Short);
      Body_Text : constant String := Reminder_Text.Fill
        (To_String (Pattern.Body_Text), To_Name, Address, Date_Text, Days, Tab,
         Short);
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
               Ada.Text_IO.Put_Line ("    " & Subject);
            else
               Log (Tab & ": texting " & To_Name & " " & Number);
               Twilio_Sms.Send
                 (Account_Sid => To_String (Twilio_Sid),
                  Auth_Token  => To_String (Twilio_Token),
                  Sender      => To_String (Twilio_Sender),
                  To_Number   => Number,
                  Message     => Body_Text);
               Log (Tab & ": texted " & To_Name & " " & Number);
            end if;
         end;
         return;
      end if;

      if Dry_Run then
         Log (Tab & ": would send on " & Schedule_Dates.Long_Image (Send_Day)
              & " to " & To_Name & " <" & Address & ">");
         Ada.Text_IO.Put_Line ("    Subject: " & Subject);
         declare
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
         end;
      else
         Log (Tab & ": sending to " & To_Name & " <" & Address & ">: "
              & Subject);
         Gmail_Smtp.Send (To_String (Return_Address), To_String (App_Password),
                          Name, Address, Subject, Body_Text);
         --  Only reached when Gmail accepted the message.
         Log (Tab & ": sent to " & To_Name & " <" & Address & ">");
      end if;
   end Send_Reminder;

   --  Note in the status tab the date and time the program last checked Tab,
   --  and which build is running. Column B is updated every check so it shows
   --  the latest time, not just the day. The build note is rewritten after a
   --  rebuild.
   procedure Record_Send (Book : Google_Sheets.Spreadsheet; Tab : String) is
      use Google_Sheets;
      Status       : constant Sheet := Open (Book, To_String (Status_Tab));
      Data         : constant Grid := Read_All (Status, Formatted);
      Row          : Natural := 0;
      Checked_Text : constant String :=
        Ada.Calendar.Formatting.Image
          (Ada.Calendar.Clock,
           Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset);
      Note_Text    : constant String :=
        "written by the emailer program, built " & Build_Info.Built_At;
      New_Row      : Boolean;
   begin
      for R in 1 .. Data.Row_Count loop
         if Trim (Data.Cell (R, 1)) = Tab then
            Row := R;
            exit;
         end if;
      end loop;
      New_Row := Row = 0;
      if New_Row then
         Row := Data.Row_Count + 1;
         Write (Status, Row, 1, Tab);
      end if;
      Write (Status, Row, 2, Checked_Text);
      if New_Row or else Trim (Data.Cell (Row, 3)) /= Note_Text then
         Write (Status, Row, 3, Note_Text);
      end if;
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
   procedure Report_Problems (Book : Google_Sheets.Spreadsheet) is
      use Google_Sheets;
      Today      : constant String :=
        Schedule_Dates.Iso_Image (Schedule_Dates.Today);
      Id         : constant String := Spreadsheet_Id (Book);
      Email_Key  : constant String := Id & "|alert|" & Today;
      Text_Key   : constant String := Id & "|alert-text|" & Today;
      Have_Alert : constant Boolean :=
        Alert_Address /= Null_Unbounded_String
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
           & "The full log is ~/.emailer/emailer.out on the Mac." & ASCII.LF;
         All_Sent  : Boolean := True;   --  every recipient reported this cycle

         --  Email the report to one address, once a day (Key remembers it).
         procedure Email_Report (To_Name, To_Address, Key : String) is
         begin
            if Sent.Contains (Key) then
               return;
            end if;
            Gmail_Smtp.Send
              (From_Address => To_String (Return_Address),
               App_Password => To_String (App_Password),
               To_Name      => To_Name,
               To_Address   => To_Address,
               Subject      => Subject,
               Body_Text    => Body_Text);
            Sent.Add (Key);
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
            if Alert_Address /= Null_Unbounded_String then
               Email_Report ("", To_String (Alert_Address), Email_Key);
            end if;
            if Alert_Phone /= Null_Unbounded_String
              and then not Sent.Contains (Text_Key)
            then
               begin
                  Twilio_Sms.Send
                    (Account_Sid => To_String (Twilio_Sid),
                     Auth_Token  => To_String (Twilio_Token),
                     Sender      => To_String (Twilio_Sender),
                     To_Number   => To_String (Alert_Phone),
                     Message     =>
                       "emailer:" & Natural'Image (Count) & Noun & " on "
                       & Today & ":" & ASCII.LF & To_String (Lines)
                       & "Still failing after 10 minutes. See the log on"
                       & " the Mac.");
                  Sent.Add (Text_Key);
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
                     Schedule : constant Sheet :=
                       Open (Book, (if Wanted = "" then Url_Tab_Name (Book)
                                    else Wanted));
                     Data     : constant Grid :=
                       Read_All (Schedule, Unformatted);
                  begin
                     for Row in 1 .. Data.Row_Count loop
                        declare
                           Address : constant String :=
                             Trim (Data.Cell (Row, Email_Column));
                           Lower   : constant String :=
                             Ada.Characters.Handling.To_Lower (Address);
                        begin
                           if Looks_Like_Address (Address) then
                              if not Told.Contains (Lower) then
                                 Told.Insert (Lower);
                                 Email_Report
                                   (Trim (Data.Cell (Row, Name_Column)),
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
        "The schedule emailer is running on the Mac and checking every"
        & Integer'Image (Integer (Interval / 60.0)) & " minutes." & ASCII.LF
        & ASCII.LF
        & "Started: "
        & Ada.Calendar.Formatting.Image
            (Started, Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset)
        & ASCII.LF
        & "Reminders go out" & Natural'Image (Days_Before)
        & " days before each date." & ASCII.LF
        & "Texting: "
        & (if Twilio_Sid /= Null_Unbounded_String
             and then Twilio_Sender /= Null_Unbounded_String
           then "on" else "off, so everyone is emailed")
        & ASCII.LF & "Tabs watched:" & ASCII.LF & To_String (Tab_List)
        & ASCII.LF
        & "Problems are reported separately, at most one message a day."
        & ASCII.LF;
   end Status_Body;

   procedure Send_Note (Subject, Extra : String) is
   begin
      Gmail_Smtp.Send
        (From_Address => To_String (Return_Address),
         App_Password => To_String (App_Password),
         To_Name      => "",
         To_Address   => To_String (Alert_Address),
         Subject      => Subject,
         Body_Text    => Status_Body & Extra);
   end Send_Note;

   --  Email the alert address when an exception is about to stop the
   --  program, so a daemon that dies unattended does not go unnoticed. A
   --  failure here only logs: it must not hide the error that is ending
   --  the run. Needs the password, so a usage error before it is read is
   --  silently skipped.
   procedure Send_Crash_Notice (Reason : String) is
   begin
      if Alert_Address = Null_Unbounded_String
        or else App_Password = Null_Unbounded_String
        or else Dry_Run
      then
         return;
      end if;
      Gmail_Smtp.Send
        (From_Address => To_String (Return_Address),
         App_Password => To_String (App_Password),
         To_Name      => "",
         To_Address   => To_String (Alert_Address),
         Subject      => "emailer stopped after an error",
         Body_Text    =>
           "The schedule emailer stopped because of an error:" & ASCII.LF
           & ASCII.LF & "  " & Reason & ASCII.LF & ASCII.LF
           & "It is no longer running and will send no reminders until it"
           & " is restarted." & ASCII.LF
           & "The full log is ~/.emailer/emailer.out on the Mac." & ASCII.LF);
      Log ("sent a crash notice to " & To_String (Alert_Address));
   exception
      when E : others =>
         Log ("could not send the crash notice: " & Exception_Message (E));
   end Send_Crash_Notice;

   --  Sent once per run, as soon as the program is up. At boot the network
   --  is often not ready yet, so this is tried again each cycle until it
   --  gets through -- otherwise the reboot nobody saw goes unreported.
   Start_Notice_Owed : Boolean := True;

   procedure Send_Start_Notice is
   begin
      if not Start_Notice_Owed
        or else not Notify_Start
        or else Alert_Address = Null_Unbounded_String
        or else Dry_Run
      then
         return;
      end if;
      Send_Note ("emailer started on " & Host_Name,
                 "It started on " & Host_Name & "." & ASCII.LF
                 & "This note goes out every time the program starts, which"
                 & " includes after a reboot or a power cut." & ASCII.LF);
      Start_Notice_Owed := False;
      Log ("sent the startup note to " & To_String (Alert_Address));

      --  Follow the email with a text, so a restart is noticed even by
      --  someone not watching email. The email has already gone, so a
      --  texting failure only logs rather than re-sending the note.
      if Alert_Phone /= Null_Unbounded_String
        and then Twilio_Sid /= Null_Unbounded_String
        and then Twilio_Sender /= Null_Unbounded_String
      then
         begin
            Twilio_Sms.Send
              (Account_Sid => To_String (Twilio_Sid),
               Auth_Token  => To_String (Twilio_Token),
               Sender      => To_String (Twilio_Sender),
               To_Number   => To_String (Alert_Phone),
               Message     =>
                 "The schedule emailer started on " & Host_Name
                 & ". This text goes out every time it starts, including"
                 & " after a reboot or power cut.");
            Log ("texted the startup note to " & To_String (Alert_Phone));
         exception
            when E : others =>
               Log ("could not text the startup note: "
                    & Exception_Message (E));
         end;
      end if;
   exception
      when E : others =>
         Log ("could not send the startup note yet, will try again: "
              & Exception_Message (E));
   end Send_Start_Notice;

   --  Every Heartbeat_Days, a note saying the program is alive. The day
   --  bucket goes in the sent log, so restarts do not multiply the notes.
   procedure Send_Heartbeat (Book : Google_Sheets.Spreadsheet) is
      Bucket : constant String :=
        Ada.Strings.Fixed.Trim
          (Integer'Image (Integer (Schedule_Dates.Today)
                          / Integer'Max (Heartbeat_Days, 1)),
           Ada.Strings.Left);
      Key    : constant String :=
        Google_Sheets.Spreadsheet_Id (Book) & "|heartbeat|" & Bucket;
   begin
      if Heartbeat_Days = 0
        or else Alert_Address = Null_Unbounded_String
        or else Dry_Run
        or else Sent.Contains (Key)
      then
         return;
      end if;
      Send_Note ("emailer is running",
                 "This note repeats every" & Natural'Image (Heartbeat_Days)
                 & " days." & ASCII.LF);
      Sent.Add (Key);
      Log ("sent the still-running note to " & To_String (Alert_Address));
   exception
      when E : others =>
         Log ("could not send the still-running note: "
              & Exception_Message (E));
   end Send_Heartbeat;

   --  Send a one-off message, typed on standard input, to the people on the
   --  tabs, by email, text or both as each one's Notification Preference asks.
   --  A person on several tabs is reached on every channel any of their rows
   --  selects, but no channel twice: one email per address, one text per
   --  number.
   procedure Tell_Everyone (Book : Google_Sheets.Spreadsheet) is
      use Google_Sheets;
      Texting_On : constant Boolean :=
        Twilio_Sid /= Null_Unbounded_String
        and then Twilio_Sender /= Null_Unbounded_String;
      Subject    : Unbounded_String;
      Message    : Unbounded_String;
      Emailed    : Text_Sets.Set;   --  lowercased addresses already emailed
      Texted     : Text_Sets.Set;   --  phone numbers already texted
      Emails     : Natural := 0;
      Texts      : Natural := 0;
   begin
      Ada.Text_IO.Put ("Subject: ");
      Ada.Text_IO.Flush;
      Ada.Text_IO.Put_Line ("Message (end with a blank line):");
      Ada.Text_IO.Flush;
      begin
         Subject := To_Unbounded_String (Ada.Text_IO.Get_Line);
         loop
            declare
               Line : constant String := Ada.Text_IO.Get_Line;
            begin
               exit when Line = "";
               Append (Message, Line & ASCII.LF);
            end;
         end loop;
      exception
         when Ada.Text_IO.End_Error =>
            null;   --  end of input finishes the message, blank line or not
      end;

      for Setting of Tabs loop
         declare
            Wanted   : constant String := To_String (Setting.Name);
            Schedule : constant Sheet :=
              Open (Book,
                    (if Wanted = "" then Url_Tab_Name (Book) else Wanted));
            Data     : constant Grid := Read_All (Schedule, Unformatted);
         begin
            for Row in 1 .. Data.Row_Count loop
               declare
                  Address  : constant String :=
                    Trim (Data.Cell (Row, Email_Column));
                  Name     : constant String :=
                    Trim (Data.Cell (Row, Name_Column));
                  Lower    : constant String :=
                    Ada.Characters.Handling.To_Lower (Address);
                  Prefers  : constant String :=
                    Ada.Characters.Handling.To_Lower
                      (Trim (Data.Cell (Row, Prefer_Column)));
                  Consent  : constant String :=
                    Ada.Characters.Handling.To_Lower
                      (Trim (Data.Cell (Row, Consent_Column)));
                  Number   : constant String :=
                    Twilio_Sms.To_E164 (Trim (Data.Cell (Row, Phone_Column)));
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
                        Emails := Emails + 1;
                     else
                        begin
                           Gmail_Smtp.Send
                             (From_Address => To_String (Return_Address),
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
                        Texts := Texts + 1;
                     else
                        begin
                           Twilio_Sms.Send
                             (Account_Sid => To_String (Twilio_Sid),
                              Auth_Token  => To_String (Twilio_Token),
                              Sender      => To_String (Twilio_Sender),
                              To_Number   => Number,
                              --  A text has no subject line, so lead the body
                              --  with it.
                              Message     => To_String (Subject) & ASCII.LF
                                             & To_String (Message));
                           Log ("texted " & To_Name & " " & Number);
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
   procedure Sync_From_Responses (Schedule : Google_Sheets.Sheet) is
      use Google_Sheets;
      Responses : Response_Maps.Map;
      Changes   : Natural := 0;
   begin
      if Responses_Url = Null_Unbounded_String then
         return;
      end if;
      declare
         Form_Book : constant Google_Sheets.Spreadsheet :=
           Google_Sheets.Open (To_String (Responses_Url));
         Form      : constant Google_Sheets.Sheet :=
           Google_Sheets.Open
             (Form_Book, Google_Sheets.Url_Tab_Name (Form_Book));
         Answers   : constant Grid := Read_All (Form, Formatted);
         Sched     : constant Grid := Read_All (Schedule, Formatted);
         Email_At, Name_At, Pref_At, Consent_At, Stamp_At : Natural := 0;
      begin
         --  Every email on this tab, for the form-mismatch check.
         for Row in 3 .. Sched.Row_Count loop
            declare
               Address : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Sched.Cell (Row, Email_Column)));
            begin
               if Looks_Like_Address (Address) then
                  Schedule_Emails.Include (Address);
               end if;
            end;
         end loop;
         Tabs_Read := Tabs_Read + 1;

         for C in 1 .. Answers.Column_Count (1) loop
            declare
               Heading : constant String :=
                 Ada.Characters.Handling.To_Lower (Trim (Answers.Cell (1, C)));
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
         for R in 2 .. Answers.Row_Count loop
            declare
               Who     : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Answers.Cell (R, Name_At)));
               Address : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Answers.Cell (R, Email_At)));
            begin
               if Who /= "" and then Looks_Like_Address (Address) then
                  Latest_Answers.Include
                    (Who,
                     Answer'
                       (Email      => To_Unbounded_String (Address),
                        Preference =>
                          To_Unbounded_String
                            (Trim (Answers.Cell (R, Pref_At))),
                        Consented  =>
                          Trim (Answers.Cell (R, Consent_At)) /= "",
                        Stamp      =>
                          To_Unbounded_String
                            ((if Stamp_At = 0 then Natural'Image (R)
                              else Trim (Answers.Cell (R, Stamp_At))))));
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
              (Trim (Sched.Cell (2, Consent_Column))) /= "consent"
         then
            if not Warned.Contains ("consent-heading") then
               Warned.Include ("consent-heading");
               Log ("not syncing from the form yet: type Consent in row 2,"
                    & " column " & Column_Letters (Consent_Column)
                    & " of the schedule");
            end if;
            return;
         end if;

         for Row in 3 .. Sched.Row_Count loop
            declare
               Address : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Sched.Cell (Row, Email_Column)));
               Ticked  : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Trim (Sched.Cell (Row, Consent_Column)));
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
                     if Trim (Sched.Cell (Row, Consent_Column)) /= Want_Yes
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
                                  (Trim (Sched.Cell (Row, Prefer_Column)))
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
   procedure Notify_Form_Mismatches (Book : Google_Sheets.Spreadsheet) is
      Today : constant String :=
        Schedule_Dates.Iso_Image (Schedule_Dates.Today);
      Link  : constant String :=
        (if Signup_Url = Null_Unbounded_String then ""
         else " " & To_String (Signup_Url));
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
              Google_Sheets.Spreadsheet_Id (Book) & "|mismatch|" & Address
              & "|" & Today;
         begin
            if not Schedule_Emails.Contains (Address)
              and then not Sent.Contains (Key)
            then
               if Dry_Run then
                  Log ("would ask " & Address & " to fill in the form again");
               else
                  Gmail_Smtp.Send
                    (From_Address => To_String (Return_Address),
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
                  Sent.Add (Key);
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

   procedure Check_Schedule (Book     : Google_Sheets.Spreadsheet;
                             Schedule : Google_Sheets.Sheet;
                             Messages : Message_Set)
   is
      use Google_Sheets;
      Tab       : constant String := Tab_Name (Schedule);
      Data      : constant Grid := Read_All (Schedule, Unformatted);
      Today     : constant Schedule_Dates.Day_Number := Schedule_Dates.Today;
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
   begin
      --  Find each person's earliest date that has not passed.
      for Row in 1 .. Data.Row_Count loop
         declare
            Address : constant String := Trim (Data.Cell (Row, Email_Column));
            Name    : constant String := Trim (Data.Cell (Row, Name_Column));
         begin
            if Looks_Like_Address (Address) then
               declare
                  Who : constant Positive := Index_Of
                    (Name, Address,
                     Trim (Data.Cell (Row, Phone_Column)),
                     Trim (Data.Cell (Row, Prefer_Column)), Row);
               begin
                  if Ada.Characters.Handling.To_Lower
                       (Trim (Data.Cell (Row, Consent_Column))) = "true"
                    or else Ada.Characters.Handling.To_Lower
                       (Trim (Data.Cell (Row, Consent_Column))) = "yes"
                  then
                     People (Who).Consented := True;
                  end if;
                  for Column in Date_Column .. Data.Column_Count (Row) loop
                     declare
                        Cell_Text : constant String :=
                          Trim (Data.Cell (Row, Column));
                        Valid     : Boolean;
                        Date      : Schedule_Dates.Day_Number;
                        Place     : constant String :=
                          Column_Letters (Column)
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
                              Schedule_Dates.Parse
                                (Trim (Data.Cell (Above, Column)),
                                 Valid, Date);
                              exit when Valid;
                           end loop;
                           if not Valid then
                              Warn ("checked, but there is no date above it");
                           end if;
                        elsif Cell_Text = "FALSE" or else Cell_Text = "" then
                           Valid := False;
                        else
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
                              People (Who).Date := Date;
                              People (Who).Has_Date := True;
                           end if;
                        end if;
                     end;
                  end loop;
               end;
            end if;
         end;
      end loop;

      --  One email per person, about that date, once it is close enough.
      --  A dry run pretends each date is close enough, showing the email as
      --  it will be sent DAYS_BEFORE days ahead (or today, if that is later).
      for P of People loop
         declare
            Send_Day : constant Schedule_Dates.Day_Number :=
              (if Dry_Run
               then Schedule_Dates.Day_Number'Max (Today, P.Date - Lead)
               else Today);
         begin
            if P.Has_Date and then P.Date - Send_Day <= Lead then
               for Channel in Channel_Kind loop
                  declare
                     Address : constant String := To_String (P.Address);
                     Base    : constant String :=
                       Spreadsheet_Id (Book) & "|" & Tab_Name (Schedule)
                       & "|" & Ada.Characters.Handling.To_Lower (Address)
                       & "|" & Schedule_Dates.Iso_Image (P.Date);
                     Key     : constant String :=
                       Base & (if Channel = By_Text then "|text" else "");
                  begin
                     if not Wants (P, Channel) then
                        null;
                     elsif Sent.Contains (Key) then
                        if Dry_Run and then Channel = By_Email then
                           Log (Tab & ": already sent to " & Address & " for "
                                & Schedule_Dates.Long_Image (P.Date));
                        end if;
                     else
                        Send_Reminder (Tab, Messages, P, Channel, P.Date,
                                       Send_Day);
                        if not Dry_Run then
                           Sent.Add (Key);
                        end if;
                        Sent_Count := Sent_Count + 1;
                     end if;
                  exception
                     when E : Gmail_Smtp.Send_Error
                            | Twilio_Sms.Sms_Unavailable =>
                        Failed := Failed + 1;
                        Log (Tab & ": could not reach " & Address & " (row"
                             & Positive'Image (P.Row) & "): "
                             & Exception_Message (E));
                        Note_Problem (Tab & ": could not reach " & Address
                                      & " (row" & Positive'Image (P.Row)
                                      & "): " & Exception_Message (E));
                     when E : Twilio_Sms.Sms_Error =>
                        --  The number is no good. Report it, and if the person
                        --  was not already emailed, send this reminder by
                        --  email so they still hear about the date.
                        Failed := Failed + 1;
                        if Channel = By_Text
                          and then not Sent.Contains (Base)
                        then
                           Log (Tab & ": could not text " & Address & " (row"
                                & Positive'Image (P.Row)
                                & "), emailing instead: "
                                & Exception_Message (E));
                           Note_Problem (Tab & ": could not text " & Address
                                         & " (row" & Positive'Image (P.Row)
                                         & "), emailed instead: "
                                         & Exception_Message (E));
                           begin
                              Send_Reminder (Tab, Messages, P, By_Email,
                                             P.Date, Send_Day);
                              if not Dry_Run then
                                 Sent.Add (Base);
                              end if;
                              Sent_Count := Sent_Count + 1;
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
                                & Positive'Image (P.Row) & "): "
                                & Exception_Message (E));
                           Note_Problem (Tab & ": could not text " & Address
                                         & " (row" & Positive'Image (P.Row)
                                         & "): " & Exception_Message (E));
                        end if;
                  end;
               end loop;
            end if;
         end;
      end loop;

      --  Nobody signed up for the tab's next date: warn everyone on the tab
      --  early (--unassigned-early), and at the reminders' own lead time tell
      --  the alert recipients (--unassigned).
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
                 (if Dry_Run
                  then Schedule_Dates.Day_Number'Max (Today, Next_Date - Ahead)
                  else Today);
               Days_Until : constant Schedule_Dates.Day_Number :=
                 Next_Date - Send_Day;
               Base       : constant String :=
                 Spreadsheet_Id (Book) & "|" & Tab & "|"
                 & Ada.Characters.Handling.To_Lower (Address) & "|"
                 & Schedule_Dates.Iso_Image (Next_Date) & "|" & Marker;
            begin
               if Days_Until <= Ahead
                 and then Days_Until > Schedule_Dates.Day_Number (After)
               then
                  for Channel in Channel_Kind loop
                     declare
                        Key : constant String :=
                          Base & (if Channel = By_Text then "|text" else "");
                     begin
                        if not Wants (Who, Channel) then
                           null;
                        elsif Sent.Contains (Key) then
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
                                          Next_Date, Send_Day);
                           if not Dry_Run then
                              Sent.Add (Key);
                           end if;
                           Sent_Count := Sent_Count + 1;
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
                             and then not Sent.Contains (Base)
                           then
                              Log (Tab & ": could not text " & Address
                                   & ", emailing instead: "
                                   & Exception_Message (E));
                              Note_Problem (Tab & ": could not text " & Address
                                            & ", emailed instead: "
                                            & Exception_Message (E));
                              begin
                                 Send_Reminder (Tab, Messages, Who, By_Email,
                                                Next_Date, Send_Day);
                                 if not Dry_Run then
                                    Sent.Add (Base);
                                 end if;
                                 Sent_Count := Sent_Count + 1;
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
               end if;
            end Notify;
         begin
            for Row in 1 .. Data.Row_Count loop
               Widest := Natural'Max (Widest, Data.Column_Count (Row));
            end loop;
            --  Dates come from the tab's own date row: any row that is not
            --  somebody's row, so it has no email address.
            for Row in 1 .. Data.Row_Count loop
               if not Looks_Like_Address (Trim (Data.Cell (Row, Email_Column)))
               then
                  for Column in Date_Column .. Widest loop
                     declare
                        Valid : Boolean;
                        Date  : Schedule_Dates.Day_Number;
                     begin
                        Schedule_Dates.Parse
                          (Trim (Data.Cell (Row, Column)), Valid, Date);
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
                     Notify (People (I), I = 1, Early, Early_Days, Days_Before,
                             "unassigned-early");
                  end loop;
               end if;
               if Has_Unassigned then
                  declare
                     Have_Alert : constant Boolean :=
                       Alert_Address /= Null_Unbounded_String
                       or else Alert_Phone /= Null_Unbounded_String;
                     Send_Day : constant Schedule_Dates.Day_Number :=
                       (if Dry_Run
                        then Schedule_Dates.Day_Number'Max
                               (Today, Next_Date - Lead)
                        else Today);
                     Days_Until : constant Schedule_Dates.Day_Number :=
                       Next_Date - Send_Day;
                     Base : constant String :=
                       Spreadsheet_Id (Book) & "|" & Tab & "|unassigned|"
                       & Schedule_Dates.Iso_Image (Next_Date);
                     Who  : constant Person :=
                       (Name      => Null_Unbounded_String,
                        Address   => Alert_Address,
                        Phone     => Alert_Phone,
                        Prefers   => Null_Unbounded_String,
                        Consented => True,
                        Row       => 1,
                        Date      => Next_Date,
                        Has_Date  => True);
                     Need_Email : constant Boolean :=
                       Alert_Address /= Null_Unbounded_String
                       and then not Sent.Contains (Base);
                     Need_Text  : constant Boolean :=
                       Alert_Phone /= Null_Unbounded_String
                       and then not Sent.Contains (Base & "|text");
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
                                             Next_Date, Send_Day);
                              if not Dry_Run then
                                 Sent.Add (Base);
                              end if;
                              Sent_Count := Sent_Count + 1;
                           exception
                              when E : Gmail_Smtp.Send_Error =>
                                 Failed := Failed + 1;
                                 Log (Tab & ": could not alert "
                                      & To_String (Alert_Address) & ": "
                                      & Exception_Message (E));
                                 Note_Problem (Tab & ": could not alert "
                                      & To_String (Alert_Address) & ": "
                                      & Exception_Message (E));
                           end;
                        end if;
                        if Days_Until <= Lead and then Need_Text then
                           begin
                              Send_Reminder (Tab, Unassigned, Who, By_Text,
                                             Next_Date, Send_Day);
                              if not Dry_Run then
                                 Sent.Add (Base & "|text");
                              end if;
                              Sent_Count := Sent_Count + 1;
                           exception
                              when E : Twilio_Sms.Sms_Error
                                     | Twilio_Sms.Sms_Unavailable =>
                                 Failed := Failed + 1;
                                 Log (Tab & ": could not alert "
                                      & To_String (Alert_Phone) & ": "
                                      & Exception_Message (E));
                                 Note_Problem (Tab & ": could not alert "
                                      & To_String (Alert_Phone) & ": "
                                      & Exception_Message (E));
                           end;
                        end if;
                     end if;
                  end;
               end if;
            end if;
         end;
      end if;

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
      if Failed > 0 and then Once then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   end Check_Schedule;

begin
   Log ("emailer process started");

   Parse_Command_Line;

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
           "set TWILIO_AUTH_TOKEN (or use --dry-run), since --twilio-sid"
           & " asks for texting";
      end if;
   elsif Twilio_Sid /= Null_Unbounded_String
     or else Twilio_Sender /= Null_Unbounded_String
   then
      raise Usage_Error with
        "texting needs both --twilio-sid and --twilio-from";
   end if;

   if Alert_Phone /= Null_Unbounded_String
     and then (Twilio_Sid = Null_Unbounded_String
               or else Twilio_Sender = Null_Unbounded_String)
   then
      raise Usage_Error with
        "--alert-text needs --twilio-sid and --twilio-from, so it can text";
   end if;

   Sent.Open (To_String (Log_Path));

   declare
      --  Reads only the key file; problems here are fatal.
      Book : constant Google_Sheets.Spreadsheet :=
        Google_Sheets.Open (To_String (Url));
   begin
      if Tell then
         Tell_Everyone (Book);
         return;
      end if;

      Log ("emailer started: sending" & Natural'Image (Days_Before)
           & " days before each date, checking every"
           & Integer'Image (Integer (Interval / 60.0)) & " minutes"
           & (if Dry_Run then " (dry run)" else ""));

      Send_Start_Notice;

      Cycles :
      loop
         Schedule_Emails.Clear;
         Answers_Ready := False;
         Tabs_Read := 0;
         for Setting of Tabs loop
            declare
               Wanted : constant String := To_String (Setting.Name);
            begin
               declare
                  Schedule : constant Google_Sheets.Sheet :=
                    Google_Sheets.Open
                      (Book,
                       (if Wanted = "" then Google_Sheets.Url_Tab_Name (Book)
                        else Wanted));
               begin
                  Sync_From_Responses (Schedule);
                  Check_Schedule (Book, Schedule, Setting.Template);
               end;
            exception
               when E : others =>
                  Log ((if Wanted = "" then "" else Wanted & ": ")
                       & Exception_Message (E));
                  Note_Problem ((if Wanted = "" then "" else Wanted & ": ")
                                & Exception_Message (E));
                  if Once then
                     Ada.Command_Line.Set_Exit_Status
                       (Ada.Command_Line.Failure);
                  end if;
            end;
         end loop;

         --  Once an hour, note that the schedule is still being checked, so
         --  a glance at the log shows it is alive between the daily notes.
         declare
            use type Ada.Calendar.Time;
            Now : constant Ada.Calendar.Time := Ada.Calendar.Clock;
         begin
            if Now - Last_Hourly_Log >= 3600.0 then
               Log ("still running; checked the schedule");
               Last_Hourly_Log := Now;
            end if;
         end;

         Notify_Form_Mismatches (Book);
         Settle_Problems;
         Send_Start_Notice;
         Report_Problems (Book);
         Send_Heartbeat (Book);
         exit Cycles when Once;
         delay Interval;
      end loop Cycles;
   end;

exception
   when E : Usage_Error =>
      if Exception_Message (E) /= "" then
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error,
                               "emailer: " & Exception_Message (E));
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "");
      end if;
      Usage;
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   when E : Google_Sheets.Sheets_Error | Reminder_Text.Template_Error =>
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
