--  Send text messages through Twilio's REST API with curl.
--
--  The Account SID identifies the account; the Auth Token is its password
--  and is passed to curl on standard input, so it never appears in `ps`.
--  Sender is either a Messaging Service SID (starts with "MG", which is
--  what A2P 10DLC registration gives you) or a Twilio phone number.

package Twilio_Sms is

   --  A problem with the message itself: an unusable number, a number Twilio
   --  rejects, or one it accepts but cannot deliver. Worth acting on.
   Sms_Error : exception;

   --  Twilio or the network was momentarily unreachable. The same text may
   --  well succeed on a later try, so the caller should not treat it as a
   --  permanent problem with the number.
   Sms_Unavailable : exception;

   --  A phone number as Twilio wants it: +1 and ten digits for US numbers.
   --  Copes with "484-678-7757", "(302) 540-2696", "203 984-3499" and the
   --  stray formatting characters spreadsheets pick up. Valid is False when
   --  the text holds no usable number.
   procedure To_E164 (Number : String; Valid : out Boolean;
                      Result : out String; Last : out Natural);

   --  Convenience wrapper: "" when the number cannot be read.
   function To_E164 (Number : String) return String;

   procedure Send
     (Account_Sid : String;
      Auth_Token  : String;
      Sender      : String;   --  MG… messaging service, or +1… number
      To_Number   : String;   --  +1…
      Message     : String);

end Twilio_Sms;
