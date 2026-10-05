--  Runs curl and openssl as child processes, so the program needs no
--  HTTP or TLS library of its own.
--
--  curl is always given its options as a config file on standard input,
--  never on the command line, so passwords and access tokens do not show
--  up in `ps`.

with Ada.Strings.Unbounded;
with GNAT.OS_Lib;

package External_Tools is

   Tool_Error : exception;

   --  Run Program (found on PATH) with Input on its standard input and
   --  return what it wrote to standard output. Merge_Errors also captures
   --  standard error.
   function Run
     (Program      : String;
      Arguments    : GNAT.OS_Lib.Argument_List;
      Input        : String;
      Status       : out Integer;
      Merge_Errors : Boolean := True) return String;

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
   --  Tool_Error with curl's message when it fails.
   procedure Curl_Transfer (Config : String);

   --  Percent-encode everything except RFC 3986 unreserved characters.
   function Percent_Encode (Value : String) return String;

   --  A new directory only this user can read (mode 0700).
   function Make_Private_Directory return String;

   --  Delete Path and its contents, ignoring errors.
   procedure Remove_Directory (Path : String);

   function Read_File (Path : String) return String;
   procedure Write_File (Path : String; Content : String);

end External_Tools;
