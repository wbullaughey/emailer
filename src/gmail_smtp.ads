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

   --  Send one message, on a connection of its own. Raises Send_Error.
   procedure Send
     (Login_Address : String;
      From_Address  : String;
      App_Password  : String;
      To_Name       : String;
      To_Address    : String;
      Subject       : String;
      Body_Text     : String);

   --  Sending several messages over one connection.
   --
   --  Every message asked for on its own costs a login, and Gmail answers a
   --  burst of logins by refusing one, in words that read exactly like a
   --  wrong password. Hold puts a message by and Send_Held gives curl all of
   --  them at once, a transfer each; curl authenticates once and sends the
   --  rest over the same connection.
   --
   --  Nothing goes anywhere until Send_Held, and a message held and never
   --  sent is simply not sent. So a caller must write a message into the
   --  sent log only after Sent says it went: dying between the hold and the
   --  send loses mail that the next run will send again, while recording it
   --  any earlier loses it for good.

   type Ticket is private;

   --  Compose the message and keep it. Raises Send_Error for an address
   --  that cannot be sent to at all, which costs no connection to find out.
   function Hold
     (Login_Address : String;
      From_Address  : String;
      App_Password  : String;
      To_Name       : String;
      To_Address    : String;
      Subject       : String;
      Body_Text     : String) return Ticket;

   --  A ticket for no message at all, for a caller keeping a place in a
   --  list of its own for something it did not hold. Never sent.
   function No_Message return Ticket;

   --  How many messages are waiting.
   function Held_Count return Natural;

   --  Send everything held, in the order it was held. Does not raise for a
   --  message that is refused: ask each ticket. A message already sent is
   --  not sent again, whatever calls this.
   procedure Send_Held;

   --  What became of a held message. Both say what they say only once
   --  Send_Held has run; before that a message is neither sent nor in
   --  trouble, it is waiting.
   function Sent (What : Ticket) return Boolean;
   function Trouble (What : Ticket) return String;

   --  Let go of everything held, once the caller has read the outcomes.
   --  Until this is called the tickets still answer, which is why Send_Held
   --  does not do it: the answers are the point of sending. Every ticket
   --  given out before it is spent afterwards, and answers nothing.
   procedure Forget_Held;

   --  The message as sent, with CRLF line endings. Exposed for testing.
   function Compose
     (From_Address : String;
      To_Name      : String;
      To_Address   : String;
      Subject      : String;
      Body_Text    : String) return String;

private

   --  Which message, in the order they were held. The queue is emptied by
   --  Send_Held, so a ticket is only good until the next one of those.
   type Ticket is new Positive;

end Gmail_Smtp;
