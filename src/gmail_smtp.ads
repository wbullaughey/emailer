--  Send plain-text email through Gmail's SMTP server with curl.
--
--  Gmail requires an app password (Google Account > Security > 2-Step
--  Verification > App passwords), not the account's normal password.
--
--  The login is separate from the From. Login_Address is the account the
--  program signs in to, which owns App_Password; From_Address is what the
--  recipient sees in the From line. They are the same for an ordinary send,
--  but may differ so a message can be sent from an address the login account
--  has set up as a verified Gmail "send as" alias, without that address's own
--  app password.

package Gmail_Smtp is

   Send_Error : exception;

   procedure Send
     (Login_Address : String;
      From_Address  : String;
      App_Password  : String;
      To_Name       : String;
      To_Address    : String;
      Subject       : String;
      Body_Text     : String);

   --  The message as sent, with CRLF line endings. Exposed for testing.
   function Compose
     (From_Address : String;
      To_Name      : String;
      To_Address   : String;
      Subject      : String;
      Body_Text    : String) return String;

end Gmail_Smtp;
