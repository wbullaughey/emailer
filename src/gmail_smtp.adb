with Ada.Calendar;
with Ada.Containers.Vectors;
with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones; use type Ada.Calendar.Time_Zones.Time_Offset;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada_Lib.Directory;
with Base64_Codec;
with External_Tools;
with Message_Log;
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
     (From_Name    : String;
      From_Address : String;
      Reply_To     : String;
      To_Name      : String;
      To_Address   : String;
      Subject      : String;
      Body_Text    : String) return String
   is
      --  From_Address is the account that signed in, so Gmail has nothing to
      --  rewrite, and From_Name puts the right person's name on it. Replies
      --  go where the schedule asked, which is a mailbox Gmail knows nothing
      --  about: see the note in the spec for why it cannot be the From.
      Result : Unbounded_String := To_Unbounded_String
        ("From: " & Mailbox (From_Name, From_Address) & CRLF
         & "Reply-To: " & Mailbox ("", Reply_To) & CRLF
         & "To: " & Mailbox (To_Name, To_Address) & CRLF
         & "Subject: " & Header_Text (Subject) & CRLF
         & "Date: " & Date_Header & CRLF
         & "MIME-Version: 1.0" & CRLF
         & "Content-Type: text/html; charset=UTF-8" & CRLF
         & "Content-Transfer-Encoding: 8bit" & CRLF
         & CRLF);
   begin
      --  The body is HTML, so a phrase can carry a link that hides its URL:
      --  <a href="...">the schedule</a>. HTML pays no attention to where
      --  the lines end, so each newline is sent as a <br> to keep a
      --  template looking the way it reads, and the newline is kept as well
      --  so no line of the message grows without limit.
      --
      --  Nothing here is escaped, because a template that may hold markup
      --  cannot also be quoted. A template author writes &amp; &lt; &gt;
      --  where those characters are meant literally, and that holds for
      --  anything a template puts in from the sheet.
      for I in Body_Text'Range loop
         if Body_Text (I) = LF then
            Append (Result, "<br>" & CRLF);
         elsif Body_Text (I) /= ASCII.CR then
            Append (Result, Body_Text (I));
         end if;
      end loop;
      if Body_Text'Length > 0 and then Body_Text (Body_Text'Last) /= LF then
         Append (Result, CRLF);
      end if;
      return To_String (Result);
   end Compose;

   --  A message composed and waiting for Send_Held.
   type Waiting is record
      Login    : Unbounded_String;
      Password : Unbounded_String;
      To       : Unbounded_String;
      Who      : Unbounded_String;   --  for the failure message
      File     : Unbounded_String;   --  the composed message on disk

      --  What --log writes once the message has gone. Kept whole rather
      --  than read back out of File, which holds the composed message with
      --  its headers and its CRLFs, not the wording that went into it.
      Subject   : Unbounded_String;
      Body_Text : Unbounded_String;
      Tried    : Boolean := False;   --  given to curl once already
      Went     : Boolean := False;
      Why_Not  : Unbounded_String;
   end record;

   package Waiting_Lists is new Ada.Containers.Vectors (Positive, Waiting);

   Queue : Waiting_Lists.Vector;
   Place : Unbounded_String;   --  the directory the messages are written in

   procedure Check_Addresses
     (Login_Address, Reply_To, To_Address : String) is
   begin
      if not Valid_Address (Login_Address) then
         raise Send_Error with
           "invalid login address """ & Login_Address & """";
      elsif not Valid_Address (Reply_To) then
         raise Send_Error with
           "invalid return address """ & Reply_To & """";
      elsif not Valid_Address (To_Address) then
         raise Send_Error with "invalid address """ & To_Address & """";
      end if;
   end Check_Addresses;

   --  Errors are ignored: once the mail is sent, not being able to clean up
   --  must not make it look as if it was not.
   procedure Forget_Place is
   begin
      if Place /= Null_Unbounded_String then
         Ada_Lib.Directory.Delete
           (To_String (Place), Ada_Lib.Directory.Allow_Directories,
            Ignore_Errors => True);
         Place := Null_Unbounded_String;
      end if;
   end Forget_Place;

   function Hold
     (Login_Address : String;
      From_Name     : String;
      Reply_To      : String;
      App_Password  : String;
      To_Name       : String;
      To_Address    : String;
      Subject       : String;
      Body_Text     : String) return Ticket
   is
      File : Unbounded_String;
   begin
      Check_Addresses (Login_Address, Reply_To, To_Address);
      if Place = Null_Unbounded_String then
         Place := To_Unbounded_String
                    (Ada_Lib.Directory.Make_Private_Directory);
      end if;
      File := Place & "/message"
              & Ada.Strings.Fixed.Trim
                  (Natural'Image (Natural (Queue.Length) + 1),
                   Ada.Strings.Both)
              & ".eml";
      Ada_Lib.Directory.Write_File
        (To_String (File), Compose (From_Name, Login_Address,
                                    Reply_To, To_Name, To_Address,
                                    Subject, Body_Text));
      Queue.Append ((Login    => To_Unbounded_String (Login_Address),
                     Password => To_Unbounded_String (App_Password),
                     To       => To_Unbounded_String (To_Address),
                     Who      => To_Unbounded_String
                                   (if To_Name = "" then To_Address
                                    else To_Name),
                     File     => File,
                     Subject   => To_Unbounded_String (Subject),
                     Body_Text => To_Unbounded_String (Body_Text),
                     Tried    => False,
                     Went     => False,
                     Why_Not  => Null_Unbounded_String));
      return Ticket (Queue.Last_Index);
   end Hold;

   function Held_Count return Natural is (Natural (Queue.Length));

   --  Past anything the queue can hold, so Sent says no and Trouble says
   --  nothing, which is the truth about a message that was never held.
   function No_Message return Ticket is (Ticket'Last);

   procedure Forget_Held is
   begin
      Queue.Clear;
      Forget_Place;
   end Forget_Held;

   function Sent (What : Ticket) return Boolean is
     (Positive (What) <= Queue.Last_Index
      and then Queue (Positive (What)).Went);

   function Trouble (What : Ticket) return String is
     (if Positive (What) <= Queue.Last_Index
      then To_String (Queue (Positive (What)).Why_Not) else "");

   --  The marker curl writes for each transfer, which carries the number of
   --  the message it is about, so the answers are read by name and not by
   --  the order they come out in. curl writes them to standard output and
   --  the verbose trace to standard error, and the two arrive mixed.
   Mark : constant String := "[[emailer ";

   --  One message as curl options. Numbered 0 asks for no marker, for a
   --  lone message whose fate is the whole run's exit code.
   --
   --  The URL path is the name curl greets the server with. The login and
   --  the envelope sender are the account that signed in; the From_Address
   --  the recipient sees is in the message itself, put there by Compose, so
   --  it may be a "send as" alias of the login account.
   function One_Transfer
     (Login, Password, To_Address, Message : String;
      Numbered : Natural) return String
   is
      use External_Tools;
   begin
      return "url = " & Config_Quote
               ("smtps://smtp.gmail.com:465/"
                & Login (Ada.Strings.Fixed.Index (Login, "@") + 1
                         .. Login'Last)) & LF
        & "ssl-reqd" & LF
        & "user = " & Config_Quote (Login & ":" & Password) & LF
        & "mail-from = " & Config_Quote (Login) & LF
        & "mail-rcpt = " & Config_Quote (To_Address) & LF
        & "upload-file = " & Config_Quote (Message) & LF
        & (if Numbered = 0 then ""
           else "write-out = " & Config_Quote
                  (Mark & Ada.Strings.Fixed.Trim (Natural'Image (Numbered),
                                                  Ada.Strings.Both)
                   & " %{exitcode} %{response_code} %{errormsg}]]") & LF);
   end One_Transfer;

   procedure Send_Held is
      use External_Tools;
      Config : Unbounded_String;

      --  Which transfer of this batch each message is, counting from one in
      --  the order they go into the config, which is the order curl runs
      --  them in. Nought for a message that is not in this batch at all,
      --  because an earlier call has already tried it. Curl's verbose
      --  output is the only place that says which reply belongs to which
      --  message, and it says it by position, so the position is what has
      --  to be kept.
      Mine   : array (Queue.First_Index .. Queue.Last_Index) of Natural :=
        (others => 0);
      Theirs : Natural := 0;   --  how many are in the config so far
   begin
      if Queue.Is_Empty then
         return;
      end if;

      for I in Queue.First_Index .. Queue.Last_Index loop
         declare
            This : Waiting renames Queue (I);
            Host : constant String := To_String (This.Login);
         begin
            if This.Tried then
               --  Sent, or tried and refused, by an earlier call. Asking
               --  curl again would send it twice.
               goto Continue;
            end if;
            This.Tried := True;
            Theirs := Theirs + 1;
            Mine (I) := Theirs;
            if Config /= Null_Unbounded_String then
               --  Starts another transfer, and only once there is one to
               --  follow: leading with this would describe a transfer with
               --  nothing in it. curl sends what follows over the connection
               --  it is already logged in on, when the host and the login
               --  are the same; a message from another account opens its
               --  own, which is curl's affair and not this program's.
               Append (Config, "next" & LF);
            end if;
            Append (Config,
                    One_Transfer (Host, To_String (This.Password),
                                  To_String (This.To), To_String (This.File),
                                  Numbered => I));
         end;
         <<Continue>>
      end loop;

      declare
         Report : constant String := Curl_Several (To_String (Config));

         --  What curl said about message I, between its marker and the "]]"
         --  that closes it: the exit code, the last reply from the server,
         --  and curl's own words for the exit code.
         function Answer (I : Positive) return String is
            Opens : constant String :=
              Mark & Ada.Strings.Fixed.Trim (Positive'Image (I),
                                             Ada.Strings.Both) & " ";
            From  : constant Natural :=
              Ada.Strings.Fixed.Index (Report, Opens);
            Shut  : Natural;
         begin
            if From = 0 then
               return "";
            end if;
            Shut := Ada.Strings.Fixed.Index (Report, "]]", From);
            if Shut = 0 then
               Shut := Report'Last + 1;
            end if;
            return Report (From + Opens'Length .. Shut - 1);
         end Answer;

      begin
         for I in Queue.First_Index .. Queue.Last_Index loop
            declare
               This : Waiting renames Queue (I);
               Told : constant String := Answer (I);

               --  What the far end said about this message, and not about
               --  the others that went over the same connection. Said the
               --  whole batch's troubles once, which told whoever read the
               --  failure that their message was refused for a reason that
               --  was somebody else's.
               Said : constant String := Transfer_Trouble (Report, Mine (I));
            begin
               if This.Went
                 or else This.Why_Not /= Null_Unbounded_String
               then
                  --  Settled by an earlier call, and not sent again by this
                  --  one: what curl has just said is about other messages.
                  goto Next;
               end if;
               if Told'Length >= 2 and then Told (Told'First .. Told'First + 1)
                                            = "0 "
               then
                  --  Exit code nought, from curl, about this message.
                  This.Went := True;
                  Message_Log.Note_Email
                    (To_String (This.To), To_String (This.Subject),
                     To_String (This.Body_Text));
               elsif Told = "" then
                  --  curl never got to this one, or never said. Not sent is
                  --  the only safe reading.
                  This.Why_Not := To_Unbounded_String
                    ("curl said nothing about this message"
                     & (if Said = "" then "" else ": " & Said));
               else
                  This.Why_Not := To_Unbounded_String
                    ("curl exit " & Told
                     & (if Said = "" then "" else "; " & Said));
               end if;
            end;
            <<Next>>
         end loop;
      end;
      Forget_Place;
   exception
      when E : others =>
         --  Nothing was heard about any of them, so none of them went.
         declare
            Why : constant String := Ada.Exceptions.Exception_Message (E);
         begin
            for I in Queue.First_Index .. Queue.Last_Index loop
               if not Queue (I).Went then
                  Queue (I).Why_Not := To_Unbounded_String (Why);
               end if;
            end loop;
         end;
         Forget_Place;
   end Send_Held;

   procedure Send
     (Login_Address : String;
      From_Name     : String;
      Reply_To      : String;
      App_Password  : String;
      To_Name       : String;
      To_Address    : String;
      Subject       : String;
      Body_Text     : String)
   is
      --  On a connection of its own, and without touching the queue. A
      --  caller that wants the answer now is usually one that cannot wait
      --  for it -- the notice sent as the program dies -- and mail held for
      --  the batch must still be there afterwards for whoever holds it.
      Dir     : constant String := Ada_Lib.Directory.Make_Private_Directory;
      Message : constant String := Dir & "/message.eml";

      --  Errors are ignored: once the email is sent, not being able to
      --  clean up must not make it look as if it was not.
      procedure Delete_Directory is
      begin
         Ada_Lib.Directory.Delete
           (Dir, Ada_Lib.Directory.Allow_Directories, Ignore_Errors => True);
      end Delete_Directory;

   begin
      Check_Addresses (Login_Address, Reply_To, To_Address);
      Ada_Lib.Directory.Write_File
        (Message, Compose (From_Name, Login_Address, Reply_To,
                           To_Name, To_Address, Subject,
                           Body_Text));
      External_Tools.Curl_Transfer
        (One_Transfer (Login_Address, App_Password, To_Address, Message,
                       Numbered => 0));
      --  Curl_Transfer raises for a transfer that failed, so reaching here
      --  is the message having gone.
      Message_Log.Note_Email (To_Address, Subject, Body_Text);
      Delete_Directory;
   exception
      when E : others =>
         Delete_Directory;
         raise Send_Error with Ada.Exceptions.Exception_Message (E);
   end Send;

end Gmail_Smtp;
