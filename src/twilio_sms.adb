with Ada.Exceptions;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with External_Tools;
with Json_Lite;

package body Twilio_Sms is

   LF  : constant Character := ASCII.LF;
   Api : constant String := "https://api.twilio.com/2010-04-01/Accounts/";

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

   procedure Send
     (Account_Sid : String;
      Auth_Token  : String;
      Sender      : String;
      To_Number   : String;
      Message     : String)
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
      if Reply.Status not in 200 .. 299 then
         raise Sms_Error with
           "Twilio refused the text (HTTP" & Natural'Image (Reply.Status)
           & "): " & Error_Text (To_String (Reply.Content));
      end if;
   exception
      when Sms_Error =>
         raise;
      when E : External_Tools.Tool_Error =>
         raise Sms_Error with Ada.Exceptions.Exception_Message (E);
   end Send;

end Twilio_Sms;
