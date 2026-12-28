with Ada.Exceptions;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with External_Tools;
with Json_Lite;
with Message_Log;

package body Twilio_Sms is

   LF  : constant Character := ASCII.LF;
   Api : constant String := "https://api.twilio.com/2010-04-01/Accounts/";

   --  How long to watch a just-sent text for a delivery verdict. Twilio
   --  accepts a message (HTTP 2xx) long before the carrier says whether it
   --  arrived, so a bad-but-well-formed number looks fine until its status
   --  turns "undelivered". Poll the message a few times to catch that.
   Poll_Attempts : constant := 6;
   Poll_Delay    : constant Duration := 2.0;

   procedure To_E164 (Number : String; Valid : out Boolean;
                      Result : out String; Last : out Natural)
   is
      Digits_Only : String (1 .. Number'Length);
      Count       : Natural := 0;
      Plus        : Boolean := False;
   begin
      Valid := False;
      Last := Result'First - 1;
      for I in Number'Range loop
         case Number (I) is
            when '0' .. '9' =>
               Count := Count + 1;
               Digits_Only (Count) := Number (I);
            when '+' =>
               --  Only a leading plus means an international number.
               Plus := Plus or else Count = 0;
            when others =>
               null;   --  spaces, dashes, brackets, stray direction marks
         end case;
      end loop;

      declare
         Text : constant String :=
           (if Plus then "+" & Digits_Only (1 .. Count)
            elsif Count = 10 then "+1" & Digits_Only (1 .. Count)
            elsif Count = 11 and then Digits_Only (1) = '1'
              then "+" & Digits_Only (1 .. Count)
            else "");
      begin
         if Text = "" or else Text'Length > Result'Length then
            return;
         end if;
         Result (Result'First .. Result'First + Text'Length - 1) := Text;
         Last := Result'First + Text'Length - 1;
         Valid := True;
      end;
   end To_E164;

   function To_E164 (Number : String) return String is
      Buffer : String (1 .. 20);
      Last   : Natural;
      Valid  : Boolean;
   begin
      To_E164 (Number, Valid, Buffer, Last);
      return (if Valid then Buffer (1 .. Last) else "");
   end To_E164;

   --  Twilio reports problems as {"code":…,"message":"…"}.
   function Error_Text (Content : String) return String is
      Doc : constant Json_Lite.Document := Json_Lite.Parse (Content);
   begin
      return Doc.Member_Text (Doc.Root, "message", Content);
   exception
      when Json_Lite.Json_Error =>
         return Content;
   end Error_Text;

   --  Ask Twilio for the message's delivery status until it settles. A
   --  terminal failure ("undelivered"/"failed", for example error 30034 when
   --  the number is not registered) becomes an Sms_Error. "delivered" is a
   --  success; a message still "queued"/"sending"/"sent" after the last poll
   --  is left alone, since many carriers never send a delivery receipt.
   procedure Check_Delivery
     (Account_Sid : String; Auth_Token : String; Message_Sid : String;
      Report      : out Delivery_Report)
   is
      use External_Tools;
      Url : constant String :=
        Api & Account_Sid & "/Messages/" & Message_Sid & ".json";
   begin
      Report := (Checks => 0, Confirmed => False);
      for Attempt in 1 .. Poll_Attempts loop
         --  Counted before the asking, so a reply that cannot be read or
         --  never comes still says how long was spent waiting for it.
         Report.Checks := Attempt;
         declare
            Reply : Http_Response;
         begin
            Reply := Curl_Http
              ("url = " & Config_Quote (Url) & LF
               & "user = " & Config_Quote (Account_Sid & ":" & Auth_Token)
               & LF);
            exit when Reply.Status not in 200 .. 299;   --  cannot check now
            declare
               Doc    : constant Json_Lite.Document :=
                 Json_Lite.Parse (To_String (Reply.Content));
               Status : constant String :=
                 Doc.Member_Text (Doc.Root, "status", "");
            begin
               if Status = "delivered" then
                  Report.Confirmed := True;
                  return;
               elsif Status = "undelivered" or else Status = "failed" then
                  declare
                     Code : constant String :=
                       Doc.Member_Text (Doc.Root, "error_code", "");
                     Note : constant String :=
                       Doc.Member_Text (Doc.Root, "error_message", "");
                  begin
                     raise Sms_Error with
                       "Twilio could not deliver the text (" & Status
                       & (if Code /= "" then ", error " & Code else "")
                       & (if Note /= "" then ": " & Note else "") & ")";
                  end;
               end if;
               --  queued, accepted, sending or sent: not settled yet.
            exception
               when Json_Lite.Json_Error =>
                  return;   --  unreadable reply; do not invent a failure
            end;
         exception
            when External_Tools.Tool_Error =>
               return;   --  cannot reach Twilio to check; it was accepted
         end;
         exit when Attempt = Poll_Attempts;
         delay Poll_Delay;
      end loop;
   end Check_Delivery;

   procedure Send
     (Account_Sid : String;
      Auth_Token  : String;
      Sender      : String;
      To_Number   : String;
      Message     : String;
      Report      : out Delivery_Report)
   is
      use External_Tools;

      --  "MG…" is a Messaging Service, anything else a plain From number.
      From_Field : constant String :=
        (if Sender'Length > 2
           and then Sender (Sender'First .. Sender'First + 1) = "MG"
         then "MessagingServiceSid=" else "From=");

      Reply : constant Http_Response := Curl_Http
        ("url = " & Config_Quote (Api & Account_Sid & "/Messages.json") & LF
         & "user = " & Config_Quote (Account_Sid & ":" & Auth_Token) & LF
         & "data-urlencode = " & Config_Quote (From_Field & Sender) & LF
         & "data-urlencode = " & Config_Quote ("To=" & To_Number) & LF
         & "data-urlencode = " & Config_Quote ("Body=" & Message) & LF);
   begin
      --  Set before anything can raise, so a caller that reports the waiting
      --  after a failure reports nought rather than whatever was there.
      Report := (Checks => 0, Confirmed => False);
      if Reply.Status in 500 .. 599 then
         raise Sms_Unavailable with
           "Twilio is unavailable (HTTP" & Natural'Image (Reply.Status)
           & "): " & Error_Text (To_String (Reply.Content));
      elsif Reply.Status not in 200 .. 299 then
         raise Sms_Error with
           "Twilio refused the text (HTTP" & Natural'Image (Reply.Status)
           & "): " & Error_Text (To_String (Reply.Content));
      end if;

      --  Accepted; now follow its status to see if it was really delivered.
      declare
         Doc : constant Json_Lite.Document :=
           Json_Lite.Parse (To_String (Reply.Content));
         Sid : constant String := Doc.Member_Text (Doc.Root, "sid", "");
      begin
         if Sid /= "" then
            Check_Delivery (Account_Sid, Auth_Token, Sid, Report);
         end if;
      exception
         when Json_Lite.Json_Error =>
            null;   --  no sid to follow; take Twilio's word that it was sent
      end;

      --  Twilio took it and, where there was a sid to follow, said it was
      --  delivered: anything less has raised by now, so this is the text
      --  having gone.
      Message_Log.Note_Text (To_Number, Message);
   exception
      when E : External_Tools.Tool_Error =>
         raise Sms_Unavailable with Ada.Exceptions.Exception_Message (E);
   end Send;

   procedure Send
     (Account_Sid : String;
      Auth_Token  : String;
      Sender      : String;
      To_Number   : String;
      Message     : String)
   is
      Ignored : Delivery_Report;
   begin
      Send (Account_Sid, Auth_Token, Sender, To_Number, Message, Ignored);
   end Send;

end Twilio_Sms;
