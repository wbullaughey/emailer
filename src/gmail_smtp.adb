with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones; use type Ada.Calendar.Time_Zones.Time_Offset;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada_Lib.Directory;
with Base64_Codec;
with External_Tools;
with Schedule_Dates;

package body Gmail_Smtp is

   CRLF : constant String := ASCII.CR & ASCII.LF;
   LF   : constant Character := ASCII.LF;

   --  Header text with line breaks removed so it cannot inject headers.
   function Single_Line (Text : String) return String is
      Result : String := Text;
   begin
      for C of Result loop
         if C in ASCII.CR | ASCII.LF then
            C := ' ';
         end if;
      end loop;
      return Result;
   end Single_Line;

   --  RFC 2047 encoding when the text is not plain ASCII.
   function Header_Text (Text : String) return String is
     (if (for all C of Text => Character'Pos (C) < 128) then Single_Line (Text)
      else "=?UTF-8?B?" & Base64_Codec.Encode (Single_Line (Text)) & "?=");

   function Mailbox (Name, Address : String) return String is
      Quoted : Unbounded_String;
   begin
      if Name = "" then
         return "<" & Address & ">";
      elsif (for some C of Name => Character'Pos (C) >= 128) then
         return Header_Text (Name) & " <" & Address & ">";
      end if;
      for C of Single_Line (Name) loop
         if C in '"' | '\' then
            Append (Quoted, '\');
         end if;
         Append (Quoted, C);
      end loop;
      return """" & To_String (Quoted) & """ <" & Address & ">";
   end Mailbox;

   function Valid_Address (Address : String) return Boolean is
     (Address'Length >= 3
      and then (for some C of Address => C = '@')
      and then (for all C of Address =>
                  C > ' ' and then C not in '<' | '>' | '"' | ','
                  and then Character'Pos (C) < 127));

   function Date_Header return String is
      use Ada.Calendar;
      Offset  : constant Time_Zones.Time_Offset := Time_Zones.UTC_Time_Offset;
      Now     : constant Time := Clock;
      Days    : constant array (Formatting.Day_Name) of String (1 .. 3) :=
        ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun");
      Months  : constant array (Month_Number) of String (1 .. 3) :=
        ("Jan", "Feb", "Mar", "Apr", "May", "Jun",
         "Jul", "Aug", "Sep", "Oct", "Nov", "Dec");
      Year    : Year_Number;
      Month   : Month_Number;
      Day     : Day_Number;
      Hour    : Formatting.Hour_Number;
      Minute  : Formatting.Minute_Number;
      Second  : Formatting.Second_Number;
      Sub     : Formatting.Second_Duration;
      Minutes : constant Natural := abs Integer (Offset);

      function Two (N : Natural) return String is
        ((1 => Character'Val (Character'Pos ('0') + N / 10 mod 10),
          2 => Character'Val (Character'Pos ('0') + N mod 10)));
   begin
      Formatting.Split (Now, Year, Month, Day, Hour, Minute, Second, Sub,
                        Time_Zone => Offset);
      --  Weekday from the local date; 1970-01-01 was a Thursday.
      return Days (Formatting.Day_Name'Val
                     ((Integer (Schedule_Dates.From_Civil (Year, Month, Day))
                       + 3) mod 7)) & ", "
        & Two (Day) & " " & Months (Month) & Integer'Image (Year) & " "
        & Two (Hour) & ":" & Two (Minute) & ":" & Two (Second) & " "
        & (if Offset < 0 then "-" else "+")
        & Two (Minutes / 60) & Two (Minutes mod 60);
   end Date_Header;

   function Compose
     (From_Address : String;
      To_Name      : String;
      To_Address   : String;
      Subject      : String;
      Body_Text    : String) return String
   is
      Result : Unbounded_String := To_Unbounded_String
        ("From: " & Mailbox ("", From_Address) & CRLF
         & "To: " & Mailbox (To_Name, To_Address) & CRLF
         & "Subject: " & Header_Text (Subject) & CRLF
         & "Date: " & Date_Header & CRLF
         & "MIME-Version: 1.0" & CRLF
         & "Content-Type: text/plain; charset=UTF-8" & CRLF
         & "Content-Transfer-Encoding: 8bit" & CRLF
         & CRLF);
   begin
      for I in Body_Text'Range loop
         if Body_Text (I) = LF then
            Append (Result, CRLF);
         elsif Body_Text (I) /= ASCII.CR then
            Append (Result, Body_Text (I));
         end if;
      end loop;
      if Body_Text'Length > 0 and then Body_Text (Body_Text'Last) /= LF then
         Append (Result, CRLF);
      end if;
      return To_String (Result);
   end Compose;

   procedure Send
     (Login_Address : String;
      From_Address  : String;
      App_Password  : String;
      To_Name       : String;
      To_Address    : String;
      Subject       : String;
      Body_Text     : String)
   is
      use External_Tools;
   begin
      if not Valid_Address (Login_Address) then
         raise Send_Error with "invalid login address """ & Login_Address & """";
      elsif not Valid_Address (From_Address) then
         raise Send_Error with "invalid return address """ & From_Address & """";
      elsif not Valid_Address (To_Address) then
         raise Send_Error with "invalid address """ & To_Address & """";
      end if;

      declare
         Dir     : constant String :=
           Ada_Lib.Directory.Make_Private_Directory;
         Message : constant String := Dir & "/message.eml";

         --  Errors are ignored: once the email is sent, not being able to
         --  clean up must not make it look as if it was not.
         procedure Delete_Directory is
         begin
            Ada_Lib.Directory.Delete
              (Dir, Ada_Lib.Directory.Allow_Directories,
               Ignore_Errors => True);
         end Delete_Directory;
      begin
         Ada_Lib.Directory.Write_File
           (Message, Compose (From_Address, To_Name, To_Address,
                              Subject, Body_Text));
         --  The URL path is the name curl greets the server with. The login
         --  and the envelope sender are the account that signed in; the
         --  From_Address the recipient sees is set in the message itself, by
         --  Compose, so it may be a "send as" alias of the login account.
         Curl_Transfer
           ("url = " & Config_Quote
              ("smtps://smtp.gmail.com:465/"
               & Login_Address (Ada.Strings.Fixed.Index (Login_Address, "@") + 1
                                .. Login_Address'Last)) & LF
            & "ssl-reqd" & LF
            & "user = " & Config_Quote (Login_Address & ":" & App_Password) & LF
            & "mail-from = " & Config_Quote (Login_Address) & LF
            & "mail-rcpt = " & Config_Quote (To_Address) & LF
            & "upload-file = " & Config_Quote (Message) & LF);
         Delete_Directory;
      exception
         when E : others =>
            Delete_Directory;
            raise Send_Error with Ada.Exceptions.Exception_Message (E);
      end;
   end Send;

end Gmail_Smtp;
