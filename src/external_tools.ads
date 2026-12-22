--  Runs curl as a child process, so the program needs no HTTP or TLS
--  library of its own.
--
--  curl is always given its options as a config file on standard input,
--  never on the command line, so passwords and access tokens do not show
--  up in `ps`.

with Ada.Strings.Unbounded;

package External_Tools is

   Tool_Error : exception;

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

   --  Percent-encode everything except RFC 3986 unreserved characters.
   function Percent_Encode (Value : String) return String;

end External_Tools;
