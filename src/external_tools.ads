--  Runs curl as a child process, so the program needs no HTTP or TLS
--  library of its own.
--
--  curl is always given its options as a config file on standard input,
--  never on the command line, so passwords and access tokens do not show
--  up in `ps`.

with Ada.Strings.Unbounded;

package External_Tools is

   Tool_Error : exception;

   --  --trace: say when curl is started and when it comes back. A transfer
   --  that never answers is where a run stops dead, and the program cannot
   --  say so from the far side of the call, so it says it from this side.
   --  What is never said is the config: it carries the app password and the
   --  Twilio token, which is why curl is given it on standard input in the
   --  first place. Emailer's --trace flag renames this, so there is one
   --  flag and not two to keep in step.
   Trace : Boolean := False;

   --  Value as a quoted string for a curl config file.
   function Config_Quote (Value : String) return String;

   type Http_Response is record
      Status  : Natural := 0;
      Content : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   --  Run curl with Config (one option per line) and return the HTTP
   --  status and body. Raises Tool_Error when curl itself fails (no
   --  network, DNS, timeout); HTTP error statuses are returned, not raised.
   function Curl_Http (Config : String) return Http_Response;

   --  Run curl with Config for a non-HTTP transfer such as SMTP. Raises
   --  Tool_Error when it fails, saying what the far end said as well as
   --  what curl made of it: a refused login and a wrong password are one
   --  exit code to curl, and only the server distinguishes them.
   procedure Curl_Transfer (Config : String);

   --  Run curl with Config for several transfers at once, and give back
   --  everything it printed. Each transfer's outcome is in there, written
   --  by curl for the caller to read, so a transfer that was refused is not
   --  an error here and does not raise: only curl not running at all does.
   function Curl_Several (Config : String) return String;

   --  What went wrong, read out of curl's verbose output: the replies the
   --  far end sent that carry a 4xx or 5xx code, and curl's own verdict.
   --
   --  Nothing curl sent is ever kept. Those lines begin with "> " and
   --  include the AUTH exchange, which carries the login and the password,
   --  base64 or not; what this returns goes into a log file and into the
   --  email about the failure. Exposed for the tests, which hold it to
   --  that.
   function Server_Trouble (Curl_Output : String) return String;

   --  The same, for one transfer of a batch: what the far end said about
   --  that message alone, instead of everything the whole batch heard.
   --
   --  Curl_Several asks curl for a verdict on each transfer, but curl writes
   --  those to its standard output, which is a pipe and so held back in a
   --  block, while the verbose output goes to its standard error unbuffered.
   --  The verdicts therefore all arrive at the end, in a heap, and say
   --  nothing about where in the verbose output each transfer's replies are.
   --  What does say it is curl's own "> MAIL FROM:", which opens each
   --  transfer: Transfer 1 is the first of them, 2 the second, and so on in
   --  the order the transfers were given to curl.
   --
   --  The opening exchange, before the first MAIL FROM, belongs to no one
   --  transfer and is returned with every one of them: connecting and
   --  logging in are what the whole batch depends on, so a refused password
   --  is the reason every message in it failed. Transfer 0, or a number the
   --  output does not reach -- the login failed, so the transfer never got
   --  as far as MAIL FROM -- returns that opening alone.
   function Transfer_Trouble (Curl_Output : String;
                              Transfer    : Natural) return String;

   --  Percent-encode everything except RFC 3986 unreserved characters.
   function Percent_Encode (Value : String) return String;

end External_Tools;
