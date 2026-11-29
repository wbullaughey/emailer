--  Offline checks for the pieces that do not need Google or Gmail.

with Ada.Command_Line;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Base64_Codec;
with Build_Info;
with External_Tools;
with Gmail_Smtp;
with Google_Sheets;
with Json_Lite;
with Reminder_Text;
with Schedule_Dates;         use type Schedule_Dates.Day_Number;
with Sent_Log;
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

   Dir : constant String := External_Tools.Make_Private_Directory;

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
   Check (Google_Sheets.To_Column_Number ("A") = 1, "column A");
   Check (Google_Sheets.To_Column_Number ("z") = 26, "column z");
   Check (Google_Sheets.To_Column_Number ("AA") = 27, "column AA");
   Check (Google_Sheets.To_Column_Number (" 12 ") = 12, "column 12");
   Check_Equal (Google_Sheets.Column_Letters (27), "AA", "letters 27");
   Check_Equal (Google_Sheets.Column_Letters (702), "ZZ", "letters 702");
   Check_Equal (Google_Sheets.Column_Letters (703), "AAA", "letters 703");
   for N in 1 .. 2000 loop
      Check (Google_Sheets.To_Column_Number (Google_Sheets.Column_Letters (N))
             = N, "column round trip" & N'Image);
   end loop;
   for Bad of Texts'
     (Ada.Strings.Unbounded.To_Unbounded_String (""),
      Ada.Strings.Unbounded.To_Unbounded_String ("0"),
      Ada.Strings.Unbounded.To_Unbounded_String ("A1"))
   loop
      begin
         declare
            Col : constant Google_Sheets.Column_Number :=
              Google_Sheets.To_Column_Number
                (Ada.Strings.Unbounded.To_String (Bad));
         begin
            Check (False, "bad column rejected (got" & Col'Image & ")");
         end;
      exception
         when Google_Sheets.Sheets_Error => null;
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
        (Reminder_Text.Fill ("{name} {email} {date} {when} {days} {x}",
                             "Ann", "a@b.c", "Monday", 3),
         "Ann a@b.c Monday in 3 days 3 {x}", "fill");
      Check_Equal (Reminder_Text.Fill ("{when}", "", "", "", 1), "tomorrow",
                   "fill tomorrow");
      External_Tools.Write_File
        (Path, "Subject: Ushering on {date}" & ASCII.LF & ASCII.LF
               & "Hi {name}" & ASCII.LF);
      T := Reminder_Text.Load (Path);
      Check_Equal (To_String (T.Subject), "Ushering on {date}",
                   "template subject");
      Check_Equal (To_String (T.Body_Text), "Hi {name}" & ASCII.LF,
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
      External_Tools.Write_File
        (Key, "{""type"": ""service_account"", ""client_email"":"
              & " ""x@y.iam.gserviceaccount.com"", ""private_key"": ""k""}");
      declare
         Book : constant Google_Sheets.Spreadsheet := Google_Sheets.Open
           ("https://docs.google.com/spreadsheets/d/1AbC-d_E/edit"
            & "?gid=42#gid=42",
            Key);
      begin
         Check_Equal (Google_Sheets.Spreadsheet_Id (Book), "1AbC-d_E",
                      "url id");
      end;
      declare
         Book : constant Google_Sheets.Spreadsheet :=
           Google_Sheets.Open ("1AbC-d_E", Key);
      begin
         Check_Equal (Google_Sheets.Spreadsheet_Id (Book), "1AbC-d_E",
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
   end;

   Check (Ada.Directories.Exists (Dir), "private directory");
   External_Tools.Remove_Directory (Dir);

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
      External_Tools.Remove_Directory (Dir);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Test_Emailer;
