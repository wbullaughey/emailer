--  Offline checks for the pieces that do not need Google or Gmail.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada_Lib.Directory;
with Ada_Lib.Sheet;
with Base64_Codec;
with Build_Info;
with External_Tools;
with Gmail_Smtp;
with Json_Lite;
with Reminder_Text;
with Schedule_Dates;         use type Schedule_Dates.Day_Number;
with Sent_Log;
with Sheet_Columns;
with Twilio_Sms;

procedure Test_Emailer is

   type Texts is
     array (Positive range <>) of Ada.Strings.Unbounded.Unbounded_String;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; What : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Ada.Text_IO.Put_Line ("FAIL: " & What);
      end if;
   end Check;

   procedure Check_Equal (Actual, Expected, What : String) is
   begin
      Check (Actual = Expected,
             What & ": got """ & Actual & """, expected """ & Expected & """");
   end Check_Equal;

   function Contains (Text, Part : String) return Boolean is
     (Ada.Strings.Fixed.Index (Text, Part) > 0);

   Dir : constant String := Ada_Lib.Directory.Make_Private_Directory;

begin
   --  Base64 (RFC 4648 test vectors)
   Check_Equal (Base64_Codec.Encode (""), "", "base64 empty");
   Check_Equal (Base64_Codec.Encode ("f"), "Zg==", "base64 f");
   Check_Equal (Base64_Codec.Encode ("fo"), "Zm8=", "base64 fo");
   Check_Equal (Base64_Codec.Encode ("foo"), "Zm9v", "base64 foo");
   Check_Equal (Base64_Codec.Encode ("foobar"), "Zm9vYmFy", "base64 foobar");
   Check_Equal (Base64_Codec.Encode_Url ((Character'Val (16#FB#),
                                          Character'Val (16#FF#))),
                "-_8", "base64url");

   --  JSON
   declare
      use Json_Lite;
      Doc : constant Document := Parse
        ("{ ""range"": ""'Sheet 1'!A1:C3"", ""values"": [[""Ann"", 46285,"
         & " true], [], [""caf\u00e9 \""q\"" \ud83d\ude00"", null]],"
         & " ""nested"": {""x"": -1.5e3} }");
      Values : constant Node := Doc.Member (Doc.Root, "values");
   begin
      Check_Equal (Doc.Member_Text (Doc.Root, "range"), "'Sheet 1'!A1:C3",
                   "json string");
      Check (Doc.Length (Values) = 3, "json array length");
      Check_Equal (Doc.Text (Doc.Element (Doc.Element (Values, 1), 2)),
                   "46285", "json number");
      Check (Doc.Kind (Doc.Element (Doc.Element (Values, 1), 3))
             = Boolean_Value, "json boolean");
      Check (Doc.Length (Doc.Element (Values, 2)) = 0, "json empty array");
      Check_Equal (Doc.Text (Doc.Element (Doc.Element (Values, 3), 1)),
                   "caf" & Character'Val (16#C3#) & Character'Val (16#A9#)
                   & " ""q"" "
                   & Character'Val (16#F0#) & Character'Val (16#9F#)
                   & Character'Val (16#98#) & Character'Val (16#80#),
                   "json escapes");
      Check_Equal (Doc.Member_Text (Doc.Member (Doc.Root, "nested"), "x"),
                   "-1.5e3", "json nested");
      Check (not Doc.Has_Member (Doc.Root, "missing"), "json missing member");
      Check_Equal (Quote ("a""b\c" & ASCII.LF & ASCII.SOH),
                   """a\""b\\c\n\u0001""", "json quote");
   end;

   begin
      declare
         Doc : constant Json_Lite.Document := Json_Lite.Parse ("[1, 2");
         pragma Unreferenced (Doc);
      begin
         Check (False, "json truncated input rejected");
      end;
   exception
      when Json_Lite.Json_Error => null;
   end;

   --  Columns
   Check (Sheet_Columns.To_Column ("A") = 1, "column A");
   Check (Sheet_Columns.To_Column ("z") = 26, "column z");
   Check (Sheet_Columns.To_Column ("AA") = 27, "column AA");
   Check (Sheet_Columns.To_Column (" 12 ") = 12, "column 12");
   Check_Equal (Ada_Lib.Sheet.To_Letters (27), "AA", "letters 27");
   Check_Equal (Ada_Lib.Sheet.To_Letters (702), "ZZ", "letters 702");
   Check_Equal (Ada_Lib.Sheet.To_Letters (703), "AAA", "letters 703");
   for N in 1 .. 2000 loop
      Check (Sheet_Columns.To_Column (Ada_Lib.Sheet.To_Letters (N))
             = N, "column round trip" & N'Image);
   end loop;
   for Bad of Texts'
     (Ada.Strings.Unbounded.To_Unbounded_String (""),
      Ada.Strings.Unbounded.To_Unbounded_String ("0"),
      Ada.Strings.Unbounded.To_Unbounded_String ("A1"),
      Ada.Strings.Unbounded.To_Unbounded_String ("18279"))
   loop
      begin
         declare
            Col : constant Ada_Lib.Sheet.Column_Type :=
              Sheet_Columns.To_Column
                (Ada.Strings.Unbounded.To_String (Bad));
         begin
            Check (False, "bad column rejected (got" & Col'Image & ")");
         end;
      exception
         when Ada_Lib.Sheet.Sheet_Error => null;
      end;
   end loop;

   --  Dates
   declare
      use Schedule_Dates;
      Valid : Boolean;
      Date  : Day_Number;
      Expected : constant Day_Number := From_Civil (2026, 9, 20);
   begin
      Check (From_Civil (1970, 1, 1) = 0, "epoch");
      Check_Equal (Iso_Image (Expected), "2026-09-20", "iso image");
      Check_Equal (Long_Image (Expected), "Sunday, September 20, 2026",
                   "long image");
      Check_Equal (Long_Image (From_Civil (2024, 2, 29)),
                   "Thursday, February 29, 2024", "leap day");
      for Text of Texts'
        (Ada.Strings.Unbounded.To_Unbounded_String ("46285"),
         Ada.Strings.Unbounded.To_Unbounded_String ("46285.75"),
         Ada.Strings.Unbounded.To_Unbounded_String ("2026-09-20"),
         Ada.Strings.Unbounded.To_Unbounded_String (" 2026-09-20 10:00 "),
         Ada.Strings.Unbounded.To_Unbounded_String ("9/20/2026"),
         Ada.Strings.Unbounded.To_Unbounded_String ("09/20/26"))
      loop
         Parse (Ada.Strings.Unbounded.To_String (Text), Valid, Date);
         Check (Valid and then Date = Expected,
                "parse " & Ada.Strings.Unbounded.To_String (Text));
      end loop;
      for Text of Texts'
        (Ada.Strings.Unbounded.To_Unbounded_String (""),
         Ada.Strings.Unbounded.To_Unbounded_String ("Dates"),
         Ada.Strings.Unbounded.To_Unbounded_String ("5"),
         Ada.Strings.Unbounded.To_Unbounded_String ("2026-02-30"),
         Ada.Strings.Unbounded.To_Unbounded_String ("13/1/2026"),
         Ada.Strings.Unbounded.To_Unbounded_String ("2026-09"))
      loop
         Parse (Ada.Strings.Unbounded.To_String (Text), Valid, Date);
         Check (not Valid, "reject " & Ada.Strings.Unbounded.To_String (Text));
      end loop;
      for D in From_Civil (1999, 1, 1) .. From_Civil (2101, 1, 1) loop
         declare
            Y, M, Dd : Integer;
         begin
            To_Civil (D, Y, M, Dd);
            Check (From_Civil (Y, M, Dd) = D, "civil round trip");
         end;
      end loop;
   end;

   --  Templates
   declare
      use Ada.Strings.Unbounded;
      Path : constant String := Dir & "/template.txt";
      T    : Reminder_Text.Template;
   begin
      Check_Equal
        (Reminder_Text.Fill
           ("@_name_@ @_email_@ @_date_@ @_when_@ @_days_@ @_tab_@",
            "Ann", "a@b.c", "Monday", 3, Tab => "Camera"),
         "Ann a@b.c Monday in 3 days 3 Camera", "fill");
      Check_Equal (Reminder_Text.Fill ("@_when_@", "", "", "", 1), "tomorrow",
                   "fill tomorrow");

      --  A name nothing defines is an error now, where a curly-brace
      --  placeholder used to reach the recipient as literal text.
      declare
         function Raises_On_Undefined return Boolean is
         begin
            declare
               Ignored : constant String :=
                 Reminder_Text.Fill ("@_nobody_@", "", "", "", 0);
               pragma Unreferenced (Ignored);
            begin
               return False;      --  it expanded instead of raising
            end;
         exception
            when Reminder_Text.Template_Error => return True;
            when others => return False;
         end Raises_On_Undefined;
      begin
         Check (Raises_On_Undefined, "undefined variable raises");
      end;

      --  Loading is unchanged: the subject line is split off, not expanded.
      Ada_Lib.Directory.Write_File
        (Path, "Subject: Ushering on @_date_@" & ASCII.LF & ASCII.LF
               & "Hi @_name_@" & ASCII.LF);
      T := Reminder_Text.Load (Path);
      Check_Equal (To_String (T.Subject), "Ushering on @_date_@",
                   "template subject");
      Check_Equal (To_String (T.Body_Text), "Hi @_name_@" & ASCII.LF,
                   "template body");
   end;

   --  Message composition
   declare
      Message : constant String := Gmail_Smtp.Compose
        ("me@gmail.com", "Ann ""A"" Lee", "ann@example.com",
         "Reminder" & ASCII.LF & "Bcc: x@y.z", "Line 1" & ASCII.LF & "Line 2");
   begin
      Check (Contains (Message, "To: ""Ann \""A\"" Lee"" <ann@example.com>"
                                & ASCII.CR & ASCII.LF), "compose To");
      Check (Contains (Message, "Subject: Reminder Bcc: x@y.z" & ASCII.CR),
             "compose strips header injection");
      Check (Contains (Message, ASCII.CR & ASCII.LF & ASCII.CR & ASCII.LF
                                & "Line 1" & ASCII.CR & ASCII.LF & "Line 2"
                                & ASCII.CR & ASCII.LF), "compose body");
      Check (Contains (Gmail_Smtp.Compose ("me@gmail.com", "Jos"
                                           & Character'Val (16#C3#)
                                           & Character'Val (16#A9#),
                                           "j@x.org", "Hi", "x"),
                       "To: =?UTF-8?B?Sm9zw6k=?= <j@x.org>"),
             "compose encoded name");
   end;

   --  Phone numbers for Twilio
   Check_Equal (Twilio_Sms.To_E164 ("484-678-7757"), "+14846787757",
                "phone dashes");
   Check_Equal (Twilio_Sms.To_E164 ("203 984-3499"), "+12039843499",
                "phone spaces");
   Check_Equal
     (Twilio_Sms.To_E164 (Character'Val (16#E2#) & Character'Val (16#80#)
                          & Character'Val (16#AD#) & "(302) 540-2696"),
      "+13025402696", "phone with stray marks");
   Check_Equal (Twilio_Sms.To_E164 ("1 (610) 563-8800"), "+16105638800",
                "phone with 1");
   Check_Equal (Twilio_Sms.To_E164 ("+44 20 7946 0958"), "+442079460958",
                "phone abroad");
   Check_Equal (Twilio_Sms.To_E164 (""), "", "phone empty");
   Check_Equal (Twilio_Sms.To_E164 ("ask Wayne"), "", "phone not a number");
   Check_Equal (Twilio_Sms.To_E164 ("555-1234"), "", "phone too short");

   --  curl helpers
   Check_Equal (External_Tools.Config_Quote ("a""b\c" & ASCII.LF),
                """a\""b\\c\n""", "config quote");
   Check_Equal (External_Tools.Percent_Encode ("'Tab 1'!A1"),
                "%27Tab%201%27%21A1", "percent encode");

   --  Spreadsheet URL handling (no network)
   declare
      Key : constant String := Dir & "/key.json";
   begin
      Ada_Lib.Directory.Write_File
        (Key, "{""type"": ""service_account"", ""client_email"":"
              & " ""x@y.iam.gserviceaccount.com"", ""private_key"": ""k""}");
      declare
         Book : constant Ada_Lib.Sheet.Spreadsheet_Type := Ada_Lib.Sheet.Open
           ("https://docs.google.com/spreadsheets/d/1AbC-d_E/edit"
            & "?gid=42#gid=42",
            Key);
      begin
         Check_Equal (Ada_Lib.Sheet.Spreadsheet_Id (Book), "1AbC-d_E",
                      "url id");
      end;
      declare
         Book : constant Ada_Lib.Sheet.Spreadsheet_Type :=
           Ada_Lib.Sheet.Open ("1AbC-d_E", Key);
      begin
         Check_Equal (Ada_Lib.Sheet.Spreadsheet_Id (Book), "1AbC-d_E",
                      "bare id");
      end;
   end;

   --  Sent log survives reopening
   declare
      Path : constant String := Dir & "/state/sent.log";
   begin
      declare
         L : Sent_Log.Log;
      begin
         L.Open (Path);
         Check (not L.Contains ("k1"), "log starts empty");
         L.Add ("k1");
      end;
      declare
         L : Sent_Log.Log;
      begin
         L.Open (Path);
         Check (L.Contains ("k1") and then not L.Contains ("k2"),
                "log reload");
      end;
      --  Lines from earlier versions, a name, and a line break in both.
      Ada_Lib.Directory.Write_File
        (Path, "id|a@x.org|2026-12-13" & ASCII.HT & "sent 2026-12-10 00:05:54"
         & ASCII.LF & "bare" & ASCII.LF);
      declare
         L : Sent_Log.Log;
      begin
         L.Open (Path);
         Check (L.Contains ("id|a@x.org|2026-12-13")
                and then L.Contains ("bare"), "log lines of old versions");
         L.Add ("id|ann" & ASCII.LF & "lee|Job 1", "Ann" & ASCII.LF & "Lee",
                "Job 1" & ASCII.HT & "for today");
      end;
      declare
         L    : Sent_Log.Log;
         Text : constant String := Ada_Lib.Directory.Read_File (Path);
      begin
         L.Open (Path);
         Check (L.Contains ("id|ann" & ASCII.LF & "lee|Job 1")
                and then L.Contains ("id|a@x.org|2026-12-13")
                and then not L.Contains ("Ann Lee"), "log with names");
         Check (Contains (Text, ASCII.HT & "Ann Lee" & ASCII.HT
                          & "Job 1 for today" & ASCII.HT
                          & "id|ann lee|Job 1"), "log line layout");
      end;
   end;

   --  A message sent by both email and text takes one line; the keys of
   --  both are known again after a restart.
   declare
      Path : constant String := Dir & "/state/both.log";
   begin
      declare
         L : Sent_Log.Log;
      begin
         L.Open (Path);
         L.Add_Email ("s1", "Ann", "J1");
         Check (L.Contains ("s1"), "held email counts as sent");
         L.Add_Text ("s1", "+1", "Ann", "J1");
         L.Write_Held;
         L.Add_Email ("s2", "Ann", "J2");      --  its text failed
         L.Write_Held;
         --  This one's email failed.
         L.Add_Text ("s3", "+1", "Ann", "J3");
         L.Write_Held;
      end;
      declare
         L     : Sent_Log.Log;
         Text  : constant String := Ada_Lib.Directory.Read_File (Path);
         Lines : Natural := 0;
      begin
         for C of Text loop
            if C = ASCII.LF then
               Lines := Lines + 1;
            end if;
         end loop;
         Check (Lines = 3, "one line each");
         Check (Contains (Text, "J1" & ASCII.HT & "s1|email+text|+1")
                and then Contains (Text, "J2" & ASCII.HT & "s2" & ASCII.LF)
                and then Contains (Text, "J3" & ASCII.HT & "s3|text|+1"),
                "how each was sent");
         L.Open (Path);
         Check (L.Contains ("s1") and then L.Contains ("s1|text|+1")
                and then L.Contains ("s1|text"), "both known");
         Check (L.Contains ("s2") and then not L.Contains ("s2|text|+1")
                and then not L.Contains ("s2|text"),
                "email only");
         Check (L.Contains ("s3|text|+1") and then L.Contains ("s3|text")
                and then not L.Contains ("s3"),
                "text only");
      end;
   end;

   --  The day a key was last sent, from lines new and old.
   declare
      use Schedule_Dates;
      Path : constant String := Dir & "/state/days.log";
      HT   : constant Character := ASCII.HT;
      LF   : constant Character := ASCII.LF;
      L    : Sent_Log.Log;
      Sat  : constant Day_Number := From_Civil (2026, 12, 12);
   begin
      Ada_Lib.Directory.Write_File
        (Path,
         "2026-12-05 23:59:59" & HT & "B" & HT & "J" & HT & "k1" & LF
         & "2026-12-12 00:00:05" & HT & "B" & HT & "J" & HT
         & "k2|email+text|+1" & LF
         & "k3" & HT & "sent 2026-12-12 10:00:00" & LF & "k4" & LF);
      L.Open (Path);
      Check (L.Sent_Since ("k1", Sat - 7)
             and then not L.Sent_Since ("k1", Sat - 6), "last week's");
      Check (L.Sent_Since ("k2", Sat) and then L.Sent_Since ("k2|text|+1", Sat)
             and then not L.Sent_Since ("k2", Sat + 1), "this week's");
      Check (L.Sent_Since ("k3", Sat), "day on an old line");
      Check (L.Contains ("k4") and then not L.Sent_Since ("k4", Sat - 99),
             "line without a day");
      L.Add ("k1");
      Check (L.Sent_Since ("k1", Today), "sent again");
   end;

   --  Days of the week. 2026-12-12 is a Saturday.
   declare
      use Schedule_Dates;
      Saturday : constant Day_Number := From_Civil (2026, 12, 12);
      Valid    : Boolean;
      Day      : Weekday_Number;

      procedure Expect (Text : String; Number : Weekday_Number) is
      begin
         Parse_Weekday (Text, Valid, Day);
         Check (Valid and then Day = Number, "weekday " & Text);
      end Expect;

      procedure Reject (Text : String) is
      begin
         Parse_Weekday (Text, Valid, Day);
         Check (not Valid, "not a weekday: " & Text);
      end Reject;
   begin
      Expect ("Sunday", 0);
      Expect (" saturday ", 6);
      Expect ("Tues", 2);
      Expect ("THU", 4);
      Reject ("");
      Reject ("S");
      Reject ("day");
      Reject ("Saturdays");
      Reject ("12/12/2026");
      Check (Next_Weekday (6, Saturday) = Saturday, "same day");
      Check (Next_Weekday (0, Saturday) = Saturday + 1, "next day");
      Check (Next_Weekday (5, Saturday) = Saturday + 6, "six days on");
   end;

   --  Times of day, as Sheets gives them and as people type them.
   declare
      use Schedule_Dates;
      Valid : Boolean;
      Time  : Minute_Number;

      procedure Expect (Text, Image : String) is
      begin
         Parse_Time (Text, Valid, Time);
         Check (Valid, "time " & Text);
         Check_Equal (Time_Image (Time), Image, "time image " & Text);
      end Expect;

      procedure Reject (Text : String) is
      begin
         Parse_Time (Text, Valid, Time);
         Check (not Valid, "not a time: " & Text);
      end Reject;
   begin
      Expect ("0.791666666666667", "7:00 PM");
      Expect ("46285.5", "12:00 PM");
      Expect ("6.94444444444444E-4", "12:01 AM");
      Expect ("0.99999", "12:00 AM");
      Expect ("19:05", "7:05 PM");
      Expect (" 7:30 pm ", "7:30 PM");
      Expect ("7 PM", "7:00 PM");
      Expect ("5:00:00 PM", "5:00 PM");
      Expect ("7:30 p.m.", "7:30 PM");
      Expect ("12 AM", "12:00 AM");
      Expect ("12:15 PM", "12:15 PM");
      Reject ("");
      Reject ("7");
      Reject ("25:00");
      Reject ("13 PM");
      Reject ("7:5 PM");
      Reject ("7:60");
      Reject ("7:00:");
      Reject ("pm");
      Reject ("evening");
   end;

   Check_Equal
     (Reminder_Text.Fill ("@_description_@ at @_time_@", "", "", "", 0,
                          Description => "Concert", Time => "7:00 PM"),
      "Concert at 7:00 PM", "event placeholders");

   Check_Equal
     (Reminder_Text.Fill ("@_job_@: @_description_@", "", "", "", 0,
                          Job => "Job 1", Description => "Sweep"),
      "Job 1: Sweep", "job placeholders");

   --  The contact variables. The prefix is the schedule's name from the
   --  Schedules tab, so it can hold a hyphen, as Test-2 does, as well as a tab
   --  name holding spaces; and an address whose "@" must not be taken for a
   --  variable.
   declare
      Raised : Boolean;
   begin
      Reminder_Text.Set_Contacts
        ("Test-2.Camera.phone=484-678-7757; "
         & "Test-2.In House Sound.phone = 419-602-7236;"
         & "Test-2.Camera.email=someone@example.org;");
      Check_Equal (Natural'Image (Reminder_Text.Contact_Count), " 3",
                   "contact count");
      Check_Equal
        (Reminder_Text.Fill ("text @_Test-2.Camera.phone_@", "", "", "", 0),
         "text 484-678-7757", "contact phone");
      Check_Equal
        (Reminder_Text.Fill
           ("text @_Test-2.In House Sound.phone_@", "", "", "", 0),
         "text 419-602-7236", "contact phone with spaces");
      Check_Equal
        (Reminder_Text.Fill ("mail @_Test-2.Camera.email_@", "", "", "", 0),
         "mail someone@example.org", "contact email");
      Check_Equal
        (Reminder_Text.Fill ("write to someone@example.org", "", "", "", 0),
         "write to someone@example.org", "literal at sign");

      --  What the schedule's own name buys: two schedules whose tabs share a
      --  name, as Test-2 and Streaming both have a Camera, keep separate
      --  contacts. One SHEET_NAME for the program could not say this.
      Reminder_Text.Set_Contacts
        ("Test-2.Camera.phone=484-678-7757;"
         & "Streaming.Camera.phone=419-602-7236");
      Check_Equal
        (Reminder_Text.Fill ("text @_Test-2.Camera.phone_@", "", "", "", 0),
         "text 484-678-7757", "same tab, first schedule");
      Check_Equal
        (Reminder_Text.Fill ("text @_Streaming.Camera.phone_@", "", "", "", 0),
         "text 419-602-7236", "same tab, second schedule");

      --  An entry with no "=" is the operator's mistake and must be told.
      Raised := False;
      begin
         Reminder_Text.Set_Contacts ("Test-2.Camera.phone");
      exception
         when Reminder_Text.Template_Error => Raised := True;
      end;
      Check (Raised, "contacts without =");

      Raised := False;
      begin
         Reminder_Text.Set_Contacts ("=484-678-7757");
      exception
         when Reminder_Text.Template_Error => Raised := True;
      end;
      Check (Raised, "contacts without a name");

      --  A trailing or doubled semicolon is allowed, and an empty setting
      --  defines nothing.
      Reminder_Text.Set_Contacts ("a=1;;b=2;");
      Check_Equal (Natural'Image (Reminder_Text.Contact_Count), " 2",
                   "contacts skipping empties");
      Reminder_Text.Set_Contacts ("");
      Check_Equal (Natural'Image (Reminder_Text.Contact_Count), " 0",
                   "no contacts");
   end;

   --  Ada_Lib.Template reserves its operators even in ordinary text, so a
   --  standalone "or", "and" or "-" in a message is refused. Only whole
   --  words count: "order" is text. This is a trap when wording a template,
   --  so it is pinned down here.
   declare
      function Refuses (Text : String) return Boolean is
      begin
         declare
            Ignored : constant String :=
              Reminder_Text.Fill (Text, "", "", "", 0);
            pragma Unreferenced (Ignored);
         begin
            return False;
         end;
      exception
         when Reminder_Text.Template_Error => return True;
         when others => return False;
      end Refuses;
   begin
      Check (Refuses ("cover it, or sign up"), "bare or refused");
      Check (Refuses ("sound and camera"), "bare and refused");
      Check (Refuses ("Wayne - the camera"), "bare dash refused");
      Check (not Refuses ("place your order on the schedule"),
             "order is ordinary text");
      Check (not Refuses ("come to the sound-check"),
             "hyphen inside a word is ordinary text");
   end;

   Check (Ada.Directories.Exists (Dir), "private directory");
   Ada_Lib.Directory.Delete
     (Dir, Ada_Lib.Directory.Allow_Directories, Ignore_Errors => True);

   --  build.sh writes the build time as "YYYY-MM-DD HH:MM zone".
   Check (Ada.Strings.Fixed.Index (Build_Info.Built_At, "-") = 5
          and then Ada.Strings.Fixed.Index (Build_Info.Built_At, ":") > 0,
          "build time looks like a date");

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("all tests passed");
   else
      Ada.Text_IO.Put_Line (Failures'Image & " failures");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
exception
   when E : others =>
      Ada.Text_IO.Put_Line ("test crashed: "
                            & Ada.Exceptions.Exception_Information (E));
      Ada_Lib.Directory.Delete
        (Dir, Ada_Lib.Directory.Allow_Directories, Ignore_Errors => True);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Test_Emailer;
