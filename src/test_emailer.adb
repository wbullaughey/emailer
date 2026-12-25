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
with Reminder_Due;
with Message_Log;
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

      --  The signup url, which a template puts behind a phrase now that mail
      --  goes out as HTML.
      Check_Equal
        (Reminder_Text.Fill
           ("sign up on <a href=""@_signup_url_@"">the schedule</a>",
            "Ann", "a@b.c", "Monday", 3,
            Signup_Url => "http://x.org/s"),
         "sign up on <a href=""http://x.org/s"">the schedule</a>",
         "fill signup url");

      --  Which file the wording was read from, directory and file name, so
      --  a message can say whether it came from the schedule's own folder
      --  or the shared one.
      Check_Equal
        (Reminder_Text.Fill
           ("from @_template_location_@", "", "", "", 0,
            Template_Location =>
              "/x/templates/dynamic/grocery_cards/message_day_of.txt"),
         "from /x/templates/dynamic/grocery_cards/message_day_of.txt",
         "fill template location");

      --  The built-in wording was read from no file, so it has none.
      Check_Equal (Reminder_Text.Fill ("[@_template_location_@]",
                                       "", "", "", 0),
                   "[]", "fill template location when built in");

      --  --test reaches a template as @_test_@, whose whole purpose is to
      --  be the condition of an @@IF@@: "true" on a test run and empty on
      --  a real one, which is what @@IF@@ reads as true and false.
      Check_Equal
        (Reminder_Text.Fill
           ("@@IF@@ @_test_@ [@_template_location_@]@@END_IF@@",
            "", "", "", 0, Template_Location => "/x/y.txt",
            Test_Run => "true"),
         " [/x/y.txt]", "test line kept on a test run");
      Check_Equal
        (Reminder_Text.Fill
           ("@@IF@@ @_test_@ [@_template_location_@]@@END_IF@@",
            "", "", "", 0, Template_Location => "/x/y.txt"),
         "", "test line dropped on a real run");

      --  A schedule with no SIGNUP_URL row leaves it empty rather than
      --  failing, as every other parameter that does not apply does.
      Check_Equal (Reminder_Text.Fill ("[@_signup_url_@]", "", "", "", 0),
                   "[]", "fill signup url when unset");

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
        ("Cyndy", "me@gmail.com", "cyndy@elsewhere.org",
         "Ann ""A"" Lee", "ann@example.com",
         "Reminder" & ASCII.LF & "Bcc: x@y.z", "Line 1" & ASCII.LF & "Line 2");
   begin
      Check (Contains (Message, "To: ""Ann \""A\"" Lee"" <ann@example.com>"
                                & ASCII.CR & ASCII.LF), "compose To");
      --  The From is the account signed in, named for whoever the mail is
      --  really from, because Gmail overwrites any other address. Replies
      --  go to the return address, which Gmail leaves alone.
      Check (Contains (Message, "From: ""Cyndy"" <me@gmail.com>"
                                & ASCII.CR & ASCII.LF), "compose From");
      Check (Contains (Message, "Reply-To: <cyndy@elsewhere.org>"
                                & ASCII.CR & ASCII.LF), "compose Reply-To");
      Check (Contains (Message, "Subject: Reminder Bcc: x@y.z" & ASCII.CR),
             "compose strips header injection");
      --  The body is HTML: a newline is a <br>, since HTML would otherwise
      --  run the lines together, and the newline itself is kept so that no
      --  line of the message grows without limit.
      Check (Contains (Message, ASCII.CR & ASCII.LF & ASCII.CR & ASCII.LF
                                & "Line 1<br>" & ASCII.CR & ASCII.LF
                                & "Line 2" & ASCII.CR & ASCII.LF),
             "compose body");
      Check (Contains (Message, "Content-Type: text/html; charset=UTF-8"),
             "compose sends HTML");
      --  A link is a phrase, not a bare URL, which is the point of HTML.
      Check (Contains (Gmail_Smtp.Compose
                         ("", "me@gmail.com", "me@gmail.com", "", "a@b.org",
                          "Hi",
                          "See <a href=""http://x.org/s"">the roster</a>"),
                       "<a href=""http://x.org/s"">the roster</a>"),
             "compose keeps a link intact");
      Check (Contains (Gmail_Smtp.Compose ("", "me@gmail.com", "me@gmail.com",
                                           "Jos"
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

   --  Who to contact about a tab. These come from the schedule
   --  spreadsheet's SUPERVISOR rows, so no template file holds a number, and
   --  a template that names one must still expand.
   Check_Equal
     (Reminder_Text.Fill
        ("text @_supervisor.name_@ at @_supervisor.phone_@",
         "", "", "", 0,
         Supervisor       => "Wayne",
         Supervisor_Phone => "484-678-7757"),
      "text Wayne at 484-678-7757", "supervisor name and phone");
   Check_Equal
     (Reminder_Text.Fill
        ("mail @_supervisor.email_@", "", "", "", 0,
         Supervisor_Email => "someone@example.org"),
      "mail someone@example.org", "supervisor email");

   --  An address in the text is not a variable, and a tab whose supervisor
   --  row names nobody expands to nothing rather than raising.
   Check_Equal
     (Reminder_Text.Fill ("write to someone@example.org", "", "", "", 0),
      "write to someone@example.org", "literal at sign");
   Check_Equal
     (Reminder_Text.Fill ("text @_supervisor.phone_@", "", "", "", 0),
      "text ", "supervisor not named");

   --  Ada_Lib.Template's operators are written like its variables, as
   --  @_and_@ and @_-_@, so the plain words a message is made of are text
   --  wherever they fall. This used to be the other way about: a standalone
   --  "and", "or" or "-" was taken for an operator and the message refused,
   --  which is a trap nobody wording a reminder should have to know about.
   Check_Equal (Reminder_Text.Fill ("cover it, or sign up", "", "", "", 0),
                "cover it, or sign up", "bare or is text");
   Check_Equal (Reminder_Text.Fill ("sound and camera", "", "", "", 0),
                "sound and camera", "bare and is text");
   Check_Equal (Reminder_Text.Fill ("Wayne - the camera", "", "", "", 0),
                "Wayne - the camera", "bare dash is text");
   Check_Equal
     (Reminder_Text.Fill ("place your order on the schedule", "", "", "", 0),
      "place your order on the schedule", "order is ordinary text");
   Check_Equal (Reminder_Text.Fill ("come to the sound-check", "", "", "", 0),
                "come to the sound-check",
                "hyphen inside a word is ordinary text");

   --  The operators still work, written as variables are: in the condition
   --  of an @@IF@@, and on their own, where the answer takes their place.
   Check_Equal
     (Reminder_Text.Fill ("@@IF@@ 1 @_and_@ 1 both@@END_IF@@",
                          "", "", "", 0),
      " both", "and in a condition");
   Check_Equal
     (Reminder_Text.Fill ("@@IF@@ 0 @_or_@ 1 either@@END_IF@@",
                          "", "", "", 0),
      " either", "or in a condition");
   Check_Equal
     (Reminder_Text.Fill ("@_+_@ 2 3", "", "", "", 0),
      "5", "an operator on its own");

   --  @@ELSE@@ and @@ELSIF@@. A condition is true when it is a non-empty
   --  string, so a variable the message does not set is the false case and
   --  one it sets is the true case. Written out because "0" is a string of
   --  one character and so is true: a number has to be compared, as the
   --  @_=_@ cases below do, and cannot be used as a condition on its own.
   Check_Equal
     (Reminder_Text.Fill ("@@IF@@ @_job_@ has@@ELSE@@ none@@END_IF@@",
                          "", "", "", 0),
      " none", "else taken when the condition is empty");
   Check_Equal
     (Reminder_Text.Fill ("@@IF@@ @_job_@ has@@ELSE@@ none@@END_IF@@",
                          "", "", "", 0, Job => "Camera"),
      " has", "else not taken when the condition is set");

   --  An @@ELSIF@@ chain: the first true branch wins, and the else answers
   --  for a chain in which none of them is.
   Check_Equal
     (Reminder_Text.Fill
        ("@@IF@@ @_job_@ a@@ELSIF@@ @_tab_@ b@@ELSE@@ c@@END_IF@@",
         "", "", "", 0, Tab => "Camera"),
      " b", "elsif taken when the if is empty");
   Check_Equal
     (Reminder_Text.Fill
        ("@@IF@@ @_job_@ a@@ELSIF@@ @_tab_@ b@@ELSE@@ c@@END_IF@@",
         "", "", "", 0, Job => "Camera", Tab => "Sound"),
      " a", "the if wins over a later elsif");
   Check_Equal
     (Reminder_Text.Fill
        ("@@IF@@ @_job_@ a@@ELSIF@@ @_tab_@ b@@ELSE@@ c@@END_IF@@",
         "", "", "", 0),
      " c", "else taken when no branch of the chain is true");

   --  A number is compared rather than used as a condition.
   Check_Equal
     (Reminder_Text.Fill
        ("@@IF@@ @_days_@ @_=_@ 3 three@@ELSE@@ other@@END_IF@@",
         "", "", "", 3),
      " three", "a comparison that holds");
   Check_Equal
     (Reminder_Text.Fill
        ("@@IF@@ @_days_@ @_=_@ 3 three@@ELSE@@ other@@END_IF@@",
         "", "", "", 1),
      " other", "a comparison that does not hold");

   Check (Ada.Directories.Exists (Dir), "private directory");
   Ada_Lib.Directory.Delete
     (Dir, Ada_Lib.Directory.Allow_Directories, Ignore_Errors => True);

   --  When a reminder is due: the three time settings, at every value worth
   --  trying and at both sides of each boundary. This is the arithmetic the
   --  program decides by, with no sheet and no clock in the way, so a case
   --  here is a sentence about the settings rather than a run of the
   --  program: ./test-times.sh is the run.
   declare
      --  A Tuesday, at half past nine in the morning, and the half hour
      --  before it. Any date would do; this is the one the grocery cards
      --  are sold on, so a failure reads as a day somebody would recognise.
      Event   : constant Schedule_Dates.Day_Number :=
        Schedule_Dates.From_Civil (2026, 12, 22);
      At_Half : constant Schedule_Dates.Minute_Number := 9 * 60 + 30;
      Midday  : constant Schedule_Dates.Minute_Number := 12 * 60;

      --  The days reminder, as the program asks for it: is it due on the
      --  day that is Away days before the event?
      function Days_Due (Away : Integer; Days_Before : Natural)
        return Boolean is
        (Reminder_Due.Days_Reminder_Due
           (Event, Event - Schedule_Dates.Day_Number (Away), Days_Before));

      --  The hours reminder: is it due Minutes minutes before the event,
      --  the event having a time of its own unless Timed says otherwise?
      function Hours_Due (Minutes      : Integer;
                          Hours_Before : Natural;
                          Timed        : Boolean := True) return Boolean
      is
         Ahead : constant Integer := Integer (At_Half) - Minutes;
         Days  : constant Integer :=
           (if Ahead >= 0 then 0 else (Ahead - 1439) / 1440);
      begin
         return Reminder_Due.Hours_Reminder_Due
           (Date     => Event,
            Time     => At_Half,
            Has_Time => Timed,
            Today    => Event + Schedule_Dates.Day_Number (Days),
            Now      => Schedule_Dates.Minute_Number (Ahead - Days * 1440),
            Hours_Before => Hours_Before);
      end Hours_Due;
   begin
      --  DAYS_BEFORE 3: the three days before the date, and the date, and
      --  nothing earlier.
      Check (not Days_Due (4, 3), "DAYS_BEFORE 3: four days off, not yet");
      Check (Days_Due (3, 3), "DAYS_BEFORE 3: three days off, due");
      Check (Days_Due (1, 3), "DAYS_BEFORE 3: the day before, due");
      Check (Days_Due (0, 3), "DAYS_BEFORE 3: the day itself, due");
      Check (not Days_Due (-1, 3), "DAYS_BEFORE 3: the day after, over");

      --  Zero sends none at all, and one sends on the two days running up.
      Check (not Days_Due (0, 0), "DAYS_BEFORE 0: never, not even on the day");
      Check (not Days_Due (3, 0), "DAYS_BEFORE 0: never, days off either");
      Check (not Days_Due (2, 1), "DAYS_BEFORE 1: two days off, not yet");
      Check (Days_Due (1, 1), "DAYS_BEFORE 1: the day before, due");
      Check (Days_Due (0, 1), "DAYS_BEFORE 1: the day itself, due");

      --  A lead longer than the gap between dates is not an error: it just
      --  opens early and stays open.
      Check (Days_Due (14, 14), "DAYS_BEFORE 14: a fortnight off, due");
      Check (not Days_Due (15, 14), "DAYS_BEFORE 14: a day earlier, not yet");

      --  HOURS_BEFORE 4: the four hours before the event, and not after it
      --  has started.
      Check (not Hours_Due (4 * 60 + 10, 4),
             "HOURS_BEFORE 4: 4h10 off, not yet");
      Check (Hours_Due (4 * 60, 4), "HOURS_BEFORE 4: four hours off, due");
      Check (Hours_Due (30, 4), "HOURS_BEFORE 4: half an hour off, due");
      Check (Hours_Due (0, 4), "HOURS_BEFORE 4: on the dot, due");
      Check (not Hours_Due (-1, 4), "HOURS_BEFORE 4: a minute late, over");
      Check (not Hours_Due (-60, 4), "HOURS_BEFORE 4: an hour late, over");

      --  Zero sends none, and a long lead reaches back into the day before.
      Check (not Hours_Due (60, 0), "HOURS_BEFORE 0: never, an hour off");
      Check (not Hours_Due (0, 0), "HOURS_BEFORE 0: never, on the dot");
      Check (Hours_Due (20 * 60, 24),
             "HOURS_BEFORE 24: the evening before, due");
      Check (not Hours_Due (25 * 60, 24),
             "HOURS_BEFORE 24: an hour earlier than that, not yet");

      --  HOURS_BEFORE 1: the smallest lead that sends anything, and the one
      --  most likely to be asked for.
      Check (not Hours_Due (61, 1),
             "HOURS_BEFORE 1: an hour and a minute off, not yet");
      Check (Hours_Due (60, 1), "HOURS_BEFORE 1: an hour off, due");
      Check (Hours_Due (1, 1), "HOURS_BEFORE 1: a minute off, due");
      Check (Hours_Due (0, 1), "HOURS_BEFORE 1: on the dot, due");
      Check (not Hours_Due (-1, 1), "HOURS_BEFORE 1: a minute late, over");

      --  The minute the window opens, which is where an off-by-one would
      --  hide: the checks above leave ten minutes of room around it.
      Check (not Hours_Due (4 * 60 + 1, 4),
             "HOURS_BEFORE 4: one minute before the window opens, not yet");
      Check (not Hours_Due (60 + 1, 1),
             "HOURS_BEFORE 1: one minute before it opens, not yet");
      Check (not Hours_Due (24 * 60 + 1, 24),
             "HOURS_BEFORE 24: one minute before it opens, not yet");

      --  Leads of more than a day, which count back over two midnights: the
      --  hour and the day both have to come out right, and only the day
      --  reaches the part of Minutes_Until that does the arithmetic.
      Check (Hours_Due (36 * 60, 36),
             "HOURS_BEFORE 36: a day and a half off, due");
      Check (not Hours_Due (36 * 60 + 1, 36),
             "HOURS_BEFORE 36: one minute earlier, not yet");
      Check (Hours_Due (30 * 60, 36),
             "HOURS_BEFORE 36: well inside it, due");
      Check (Hours_Due (48 * 60, 48), "HOURS_BEFORE 48: two days off, due");
      Check (not Hours_Due (48 * 60 + 1, 48),
             "HOURS_BEFORE 48: one minute earlier, not yet");
      Check (Hours_Due (47 * 60 + 59, 48),
             "HOURS_BEFORE 48: one minute inside it, due");
      Check (Hours_Due (0, 48), "HOURS_BEFORE 48: still due on the dot");
      Check (not Hours_Due (-1, 48),
             "HOURS_BEFORE 48: and over a minute after, like any other lead");

      --  A week, the most the Options tab may ask for, which is the lead
      --  the ceiling in Apply_Option allows and no more.
      Check (Hours_Due (7 * 24 * 60, 7 * 24),
             "HOURS_BEFORE 168: a week off, due");
      Check (not Hours_Due (7 * 24 * 60 + 1, 7 * 24),
             "HOURS_BEFORE 168: one minute earlier, not yet");

      --  A date written without a time has nothing to count back from, so
      --  it can have the days reminder and no other.
      Check (not Hours_Due (60, 4, Timed => False),
             "no time of day: the hours reminder cannot be due");
      Check (not Hours_Due (0, 4, Timed => False),
             "no time of day: not even at the hour it would start");

      --  The two leads are answered apart, which is what lets both go out
      --  for one date: the days one is still due on the day of the event,
      --  when the hours one is due as well.
      Check (Days_Due (0, 3) and then Hours_Due (4 * 60, 4),
             "both leads are due at once on the day");

      --  Whether the event has been and gone, which is what clears a
      --  substitute's cover and closes the asking.
      Check (not Reminder_Due.Is_Over (Event, At_Half, True, Event,
                                       At_Half - 1),
             "a minute before: not over");
      Check (Reminder_Due.Is_Over (Event, At_Half, True, Event, At_Half),
             "on the dot: over");
      Check (Reminder_Due.Is_Over (Event, At_Half, True, Event, Midday),
             "midday: over");
      Check (not Reminder_Due.Is_Over (Event, At_Half, True, Event - 1,
                                       Midday),
             "the day before: not over");
      Check (Reminder_Due.Is_Over (Event, At_Half, True, Event + 1, 0),
             "the day after: over");
      Check (not Reminder_Due.Is_Over (Event, 0, False, Event, Midday),
             "no time of day: not over until the day is");
      Check (Reminder_Due.Is_Over (Event, 0, False, Event + 1, 0),
             "no time of day: over once the day is");

      --  UNASSIGNED_EARLY_DAYS 10 with DAYS_BEFORE 3: the early warning
      --  runs from ten days off down to four, and stops where the notice at
      --  DAYS_BEFORE takes over, so one empty date is not announced twice.
      Check (not Reminder_Due.Within_Days (Event, Event - 11, 10, 3),
             "early warning: eleven days off, not yet");
      Check (Reminder_Due.Within_Days (Event, Event - 10, 10, 3),
             "early warning: ten days off, due");
      Check (Reminder_Due.Within_Days (Event, Event - 4, 10, 3),
             "early warning: four days off, still its own");
      Check (not Reminder_Due.Within_Days (Event, Event - 3, 10, 3),
             "early warning: three days off, the other notice has it");
      Check (not Reminder_Due.Within_Days (Event, Event, 10, 3),
             "early warning: the day itself, long since handed over");

      --  The two meet without a gap and without overlapping: every day from
      --  ten off to the day itself belongs to exactly one of them.
      for Away in reverse 0 .. 10 loop
         declare
            Day   : constant Schedule_Dates.Day_Number :=
              Event - Schedule_Dates.Day_Number (Away);
            Early : constant Boolean :=
              Reminder_Due.Within_Days (Event, Day, 10, 3);
            Late  : constant Boolean :=
              Reminder_Due.Within_Days (Event, Day, 3);
         begin
            Check (Early /= Late,
                   "one notice and not the other," & Away'Image
                   & " days off");
         end;
      end loop;

      --  An early lead shorter than DAYS_BEFORE leaves the early warning no
      --  days of its own, rather than sending it twice over.
      for Away in reverse 0 .. 5 loop
         Check (not Reminder_Due.Within_Days
                      (Event, Event - Schedule_Dates.Day_Number (Away), 2, 3),
                "early lead inside DAYS_BEFORE: never its own," & Away'Image
                & " days off");
      end loop;
   end;

   --  Holding mail for a batch. Nothing here reaches Gmail: Hold composes
   --  the message and puts it by, and only Send_Held would send it.
   declare
      use type Gmail_Smtp.Ticket;
      First  : Gmail_Smtp.Ticket;
      Second : Gmail_Smtp.Ticket;
   begin
      Check (Gmail_Smtp.Held_Count = 0, "nothing held to begin with");
      First := Gmail_Smtp.Hold
        (Login_Address => "sender@example.com",
         From_Name     => "Someone Else",
         Reply_To      => "elsewhere@example.com",
         App_Password  => "not a real password",
         To_Name       => "Someone",
         To_Address    => "someone@example.com",
         Subject       => "first",
         Body_Text     => "one" & ASCII.LF);
      Check (Gmail_Smtp.Held_Count = 1, "one held");
      Second := Gmail_Smtp.Hold
        (Login_Address => "sender@example.com",
         From_Name     => "Someone Else",
         Reply_To      => "elsewhere@example.com",
         App_Password  => "not a real password",
         To_Name       => "",
         To_Address    => "other@example.com",
         Subject       => "second",
         Body_Text     => "two" & ASCII.LF);
      Check (Gmail_Smtp.Held_Count = 2, "two held");
      Check (First /= Second, "each held message has its own ticket");

      --  Waiting is neither sent nor in trouble. A caller that took either
      --  for an answer would write a message into the sent log that has not
      --  gone anywhere, and the next run would not send it.
      Check (not Gmail_Smtp.Sent (First), "a held message is not sent yet");
      Check (not Gmail_Smtp.Sent (Second), "nor the second");
      Check_Equal (Gmail_Smtp.Trouble (First), "",
                   "and it is not in trouble either");

      --  A ticket for nothing answers for nothing, whatever is held.
      Check (not Gmail_Smtp.Sent (Gmail_Smtp.No_Message),
             "no message is never sent");
      Check_Equal (Gmail_Smtp.Trouble (Gmail_Smtp.No_Message), "",
                   "and has nothing to say");

      Gmail_Smtp.Forget_Held;
      Check (Gmail_Smtp.Held_Count = 0, "letting go empties the queue");
      Check (not Gmail_Smtp.Sent (First),
             "a spent ticket answers nothing");
   end;

   --  An address that cannot be sent to at all is refused where it is held,
   --  which costs no connection to find out.
   declare
      Refused : Boolean := False;
   begin
      begin
         declare
            Nowhere : constant Gmail_Smtp.Ticket := Gmail_Smtp.Hold
              (Login_Address => "sender@example.com",
               From_Name     => "Someone Else",
         Reply_To      => "elsewhere@example.com",
               App_Password  => "not a real password",
               To_Name       => "",
               To_Address    => "not an address",
               Subject       => "nowhere",
               Body_Text     => "");
         begin
            Check (not Gmail_Smtp.Sent (Nowhere), "unreachable");
         end;
      exception
         when Gmail_Smtp.Send_Error =>
            Refused := True;
      end;
      Check (Refused, "a bad address is refused where it is held");
      Check (Gmail_Smtp.Held_Count = 0, "and nothing is left held");
   end;

   --  What a failed transfer is allowed to say. curl is run verbose so that
   --  a refusal can be quoted, and its verbose output carries the login and
   --  the password on the lines curl sent; what comes out of here goes into
   --  a log file and into the email about the failure, so the first case is
   --  the one that matters.
   declare
      --  A login Gmail refused, as curl -v prints it. The AUTH line is the
      --  real shape: user and password, base64, on a line of its own.
      Denied : constant String :=
        "* Connected to smtp.gmail.com port 465" & ASCII.LF
        & "< 220 smtp.gmail.com ESMTP x12-20020a05 - gsmtp" & ASCII.LF
        & "> EHLO ucwc-pa.org" & ASCII.LF
        & "< 250-smtp.gmail.com at your service" & ASCII.LF
        & "< 250 SMTPUTF8" & ASCII.LF
        & "> AUTH PLAIN" & ASCII.LF
        --  The credentials arrive on a line of their own, with nothing on it
        --  to recognise them by: curl splits the AUTH exchange at the 334,
        --  so a filter that looked for the word AUTH would pass this
        --  straight through. The base64 is user, user and password.
        & "< 334 " & ASCII.LF
        & "> AHdheW5lLWJ1QHVjd2MtcGEub3JnAG5vdC10aGUtcmVhbC1wYXNzd29yZA=="
        & ASCII.LF
        & "< 535-5.7.8 Username and Password not accepted. For more" & ASCII.LF
        & "< 535 5.7.8  https://support.google.com/mail/?p=BadCredentials"
        & ASCII.LF
        & "* Closing connection" & ASCII.LF
        & "curl: (67) Login denied" & ASCII.LF;
      Said   : constant String := External_Tools.Server_Trouble (Denied);
   begin
      --  Nothing curl sent, whatever it was.
      Check (not Contains (Said, "AUTH"), "no AUTH line in what is reported");
      Check (not Contains (Said, "AHdheW5l"),
             "no base64 credentials in what is reported");
      Check (not Contains (Said, "> "), "nothing curl sent is reported");
      Check (not Contains (Said, "EHLO"), "no greeting in what is reported");
      Check (not Contains (Said, "AHdheW5l"),
             "no bare credentials line, which carries no AUTH to spot it by");
      Check (not Contains (Said, "334"),
             "the challenge the credentials answer is not reported");

      --  The arrow is what keeps the credentials out, and it has to be: a
      --  line is dropped because curl sent it, not because of what it looks
      --  like. Base64 can begin with any character of its alphabet, digits
      --  among them, so a credentials line can start with the same 4 or 5
      --  that marks a refusal.
      Check (not Contains
                   (External_Tools.Server_Trouble
                      ("> 5HdheW5lLWJ1QHVjd2MtcGEub3JnAHNlY3JldA==" & ASCII.LF
                       & "< 535 5.7.8 Username and Password not accepted"),
                    "5HdheW5l"),
             "credentials beginning with a digit are still not reported");
      Check (not Contains
                   (External_Tools.Server_Trouble
                      ("> 4096bytesofsecret=" & ASCII.LF & "curl: (67) oh"),
                    "4096bytesofsecret"),
             "nor credentials beginning with a four");

      --  What the server said about the refusal, and curl's verdict.
      Check (Contains (Said, "535-5.7.8 Username and Password not accepted"),
             "the refusal itself is reported");
      Check (Contains (Said, "curl: (67) Login denied"),
             "curl's verdict is reported");

      --  Not the chatter: a 220 greeting and a 250 are not what went wrong.
      Check (not Contains (Said, "220"), "the greeting is not reported");
      Check (not Contains (Said, "at your service"),
             "the capability list is not reported");
   end;

   declare
      --  The temporary refusal, which is the one that looks like a wrong
      --  password and is not. Same exit code from curl, different reply.
      Too_Many : constant String :=
        "< 220 smtp.gmail.com ESMTP - gsmtp" & ASCII.LF
        & "> AUTH PLAIN" & ASCII.LF
        & "< 334 " & ASCII.LF
        & "> AHNlY3JldA==" & ASCII.LF
        & "< 454 4.7.0 Too many login attempts, please try again later."
        & ASCII.LF
        & "curl: (67) Login denied" & ASCII.LF;
      Said     : constant String := External_Tools.Server_Trouble (Too_Many);
   begin
      Check (Contains (Said, "454 4.7.0 Too many login attempts"),
             "a temporary refusal is reported as itself");
      Check (not Contains (Said, "AHNlY3JldA"),
             "no base64 credentials in a temporary refusal either");
   end;

   --  A failure with nothing from the far end at all, such as a connection
   --  that never opened: curl's verdict alone, and no empty colon.
   Check_Equal (External_Tools.Server_Trouble
                  ("* Could not resolve host" & ASCII.LF
                   & "curl: (6) Could not resolve host: smtp.gmail.com"),
                "curl: (6) Could not resolve host: smtp.gmail.com",
                "a failure with no reply from the far end");
   Check_Equal (External_Tools.Server_Trouble (""), "",
                "nothing at all to report");

   --  Several replies are kept in the order they came, so a multi-line
   --  refusal reads as one.
   Check_Equal (External_Tools.Server_Trouble
                  ("< 550-first line" & ASCII.LF & "< 550 second line"),
                "550-first line; 550 second line",
                "a refusal of several lines");

   --  One batch, two messages, the second one refused. The text is curl's
   --  own, taken from a run against a server that refused one recipient, so
   --  the shape is the real one: the login happens once, the connection is
   --  reused, and curl writes its verdict on a transfer before the next
   --  transfer's MAIL FROM. The carriage returns are what SMTP leaves on
   --  the end of a reply and curl prints as it finds them.
   declare
      CR    : constant String := (1 => ASCII.CR);
      Batch : constant String :=
        "* Connected to smtp.gmail.com (142.251.16.109) port 465" & ASCII.LF
        & "< 220 smtp.gmail.com ESMTP - gsmtp" & CR & ASCII.LF
        & "> EHLO m1.eml" & CR & ASCII.LF
        & "> AUTH PLAIN" & CR & ASCII.LF
        & "< 334 " & CR & ASCII.LF
        & "> AHdheW5lLWJ1QHVjd2MtcGEub3JnAHNlY3JldA==" & CR & ASCII.LF
        & "< 235 2.7.0 Accepted" & CR & ASCII.LF
        & "> MAIL FROM:<wayne-bu@ucwc-pa.org>" & CR & ASCII.LF
        & "< 250 2.1.0 OK" & CR & ASCII.LF
        & "> RCPT TO:<good@example.com>" & CR & ASCII.LF
        & "< 250 2.1.5 OK" & CR & ASCII.LF
        & "> DATA" & CR & ASCII.LF
        & "< 354 Go ahead" & CR & ASCII.LF
        & "< 250 2.0.0 OK queued" & CR & ASCII.LF
        & "* Re-using existing connection with host smtp.gmail.com"
        & ASCII.LF
        & "> MAIL FROM:<wayne-bu@ucwc-pa.org>" & CR & ASCII.LF
        & "< 250 2.1.0 OK" & CR & ASCII.LF
        & "> RCPT TO:<gone@example.com>" & CR & ASCII.LF
        & "< 550 5.1.1 The email account that you tried to reach does not"
        & " exist" & CR & ASCII.LF
        & "* RCPT failed: 550" & ASCII.LF
        & "curl: (55) RCPT failed: 550" & ASCII.LF;
   begin
      Check_Equal (External_Tools.Transfer_Trouble (Batch, 1), "",
                   "the message that went carries no trouble");
      Check_Equal
        (External_Tools.Transfer_Trouble (Batch, 2),
         "550 5.1.1 The email account that you tried to reach does not"
         & " exist; curl: (55) RCPT failed: 550",
         "the message that was refused carries its own refusal");

      --  What this is all for: before, every failure was told everything
      --  the batch heard, so the one refused message was reported with the
      --  other's replies beside it, and a batch of two failures said the
      --  same two things twice.
      Check (Contains (External_Tools.Server_Trouble (Batch), "550 5.1.1"),
             "the whole batch's reading still finds the refusal");
      Check (not Contains (External_Tools.Transfer_Trouble (Batch, 1),
                           "550"),
             "and the message that went is not told about it");

      --  Nothing curl sent, here either: the credentials go over the same
      --  connection as the message that failed.
      Check (not Contains (External_Tools.Transfer_Trouble (Batch, 2),
                           "AHdheW5l"),
             "no credentials in one transfer's trouble");
      Check (not Contains (External_Tools.Transfer_Trouble (Batch, 2),
                           "RCPT TO"),
             "nothing curl sent in one transfer's trouble");
   end;

   --  A refused login is every message's reason: it happens before the
   --  first MAIL FROM, so no transfer owns it and all of them are told.
   declare
      Refused : constant String :=
        "< 220 smtp.gmail.com ESMTP - gsmtp" & ASCII.LF
        & "> AUTH PLAIN" & ASCII.LF
        & "< 535-5.7.8 Username and Password not accepted" & ASCII.LF
        & "curl: (67) Login denied" & ASCII.LF;
   begin
      for Which in 1 .. 3 loop
         Check_Equal
           (External_Tools.Transfer_Trouble (Refused, Which),
            "535-5.7.8 Username and Password not accepted;"
            & " curl: (67) Login denied",
            "a refused login is the reason message" & Natural'Image (Which)
            & " failed");
      end loop;
      Check_Equal (External_Tools.Transfer_Trouble (Refused, 0),
                   "535-5.7.8 Username and Password not accepted;"
                   & " curl: (67) Login denied",
                   "and nought gets the opening exchange too");
   end;

   --  The opening exchange goes with a transfer's own trouble, not instead
   --  of it: a temporary refusal of the login and then a refused recipient
   --  are both the reason, and reading only one of them misleads.
   Check_Equal
     (External_Tools.Transfer_Trouble
        ("< 454 4.7.0 Too many login attempts" & ASCII.LF
         & "> MAIL FROM:<a@b.c>" & ASCII.LF
         & "< 550 5.1.1 no such mailbox" & ASCII.LF, 1),
      "454 4.7.0 Too many login attempts; 550 5.1.1 no such mailbox",
      "the opening exchange and the transfer's own, in that order");

   Check_Equal (External_Tools.Transfer_Trouble ("", 1), "",
                "nothing at all to report, per transfer");

   --  --log writes what was sent. The emails go in a page, because that is
   --  what a reminder is: it carries <a href="..."> and is sent as
   --  text/html, so the file is worth nothing if a browser shows the markup
   --  instead of the link.
   declare
      Stamp : constant String := "2026-12-25 07:12:03";
      Email : constant String :=
        Message_Log.Email_Entry
          (Stamp, "wayne-bu@ucwc-pa.org", "Camera for Wednesday",
           "Hi B," & ASCII.LF & ASCII.LF
           & "Your <a href=""https://example.com/s"" target=""Schedule"">"
           & "Schedule</a>." & ASCII.LF);
   begin
      Check_Equal
        (Email,
         "<article>" & ASCII.LF
         & "<p class=""when"">2026-12-25 07:12:03</p>" & ASCII.LF
         & "<p class=""to"">To: wayne-bu@ucwc-pa.org</p>" & ASCII.LF
         & "<h2 class=""subject"">Camera for Wednesday</h2>" & ASCII.LF
         & "<div class=""body"">Hi B," & ASCII.LF & ASCII.LF
         & "Your <a href=""https://example.com/s"" target=""Schedule"">"
         & "Schedule</a>." & ASCII.LF & "</div>" & ASCII.LF
         & "</article>" & ASCII.LF & ASCII.LF,
         "an email entry: one article, with the body as it was sent");

      --  The link goes in whole. Escaping the body would show the markup
      --  and hide the link, which is the one thing this file is for.
      Check (Contains (Email, "<a href=""https://example.com/s"""),
             "the anchor in a body is left as markup");
      Check (not Contains (Email, "&lt;a href"),
             "the body is not escaped");

      --  The newlines a template wrote are the line breaks shown: the body
      --  block is styled white-space: pre-wrap, so nothing puts <br> in.
      Check (not Contains (Email, "<br>"),
             "no line breaks are written into the body");
      Check (Contains (Message_Log.Opening, "white-space: pre-wrap"),
             "the page says to keep the newlines");
   end;

   --  The address and the subject are words, not markup, so they are
   --  escaped: a subject with an ampersand or an angle bracket in it would
   --  otherwise close or open a tag of its own.
   Check_Equal
     (Message_Log.Email_Entry
        ("2026-12-25 07:12:03", "a<b>@c.d", "Cards & carts <at once>", ""),
      "<article>" & ASCII.LF
      & "<p class=""when"">2026-12-25 07:12:03</p>" & ASCII.LF
      & "<p class=""to"">To: a&lt;b&gt;@c.d</p>" & ASCII.LF
      & "<h2 class=""subject"">Cards &amp; carts &lt;at once&gt;</h2>"
      & ASCII.LF
      & "<div class=""body""></div>" & ASCII.LF
      & "</article>" & ASCII.LF & ASCII.LF,
      "the address and the subject are escaped, the body is not");

   --  The page opens once and is never closed off: HTML5 lets </body> and
   --  </html> be left out, and left out is what lets a later run add to it.
   Check (Message_Log.Opening (Message_Log.Opening'First .. 15)
            = "<!DOCTYPE html>",
          "the page opens with a doctype");
   Check (not Contains (Message_Log.Opening, "</body>"),
          "and is not closed off, so a run can add to it");

   --  A text is still a plain line, indented so that no line of a message
   --  can be read as the start of another entry.
   Check_Equal
     (Message_Log.Text_Entry
        ("2026-12-25 07:12:03", "+14846787757",
         "You are down for Camera on Wednesday." & ASCII.LF),
      "2026-12-25 07:12:03 to +14846787757" & ASCII.LF
      & "  You are down for Camera on Wednesday." & ASCII.LF & ASCII.LF,
      "a text entry: time, number and body");
   Check_Equal
     (Message_Log.Text_Entry ("2026-12-25 07:12:03", "+1",
                              "2026-12-25 07:12:03 to someone@else"),
      "2026-12-25 07:12:03 to +1" & ASCII.LF
      & "  2026-12-25 07:12:03 to someone@else" & ASCII.LF & ASCII.LF,
      "a text body that reads like an entry is still only a body");
   Check_Equal (Message_Log.Text_Entry ("2026-12-25 07:12:03", "+1",
                                        "one line"),
                Message_Log.Text_Entry ("2026-12-25 07:12:03", "+1",
                                        "one line" & ASCII.LF),
                "a closing newline makes no difference");

   --  The carriage return SMTP ends a reply with is not part of the reply.
   --  Trim takes off blanks alone, so it has to be named, and left on it
   --  splits the line it is written into.
   Check_Equal (External_Tools.Server_Trouble
                  ("< 550 no such mailbox" & ASCII.CR & ASCII.LF),
                "550 no such mailbox",
                "a reply keeps no carriage return");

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
