--  Send plain-text email through Gmail's SMTP server with curl.
--
--  Gmail requires an app password (Google Account > Security > 2-Step
--  Verification > App passwords), not the account's normal password.

package Gmail_Smtp is

   Send_Error : exception;

   procedure Send
     (From_Address : String;
      App_Password : String;
      To_Name      : String;
      To_Address   : String;
      Subject      : String;
      Body_Text    : String);

   --  The message as sent, with CRLF line endings. Exposed for testing.
   function Compose
     (From_Address : String;
      To_Name      : String;
      To_Address   : String;
      Subject      : String;
      Body_Text    : String) return String;

end Gmail_Smtp;
