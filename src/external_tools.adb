with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada_Lib.OS.Run;
with GNAT.OS_Lib;

package body External_Tools is

   LF : constant Character := ASCII.LF;

   function Config_Quote (Value : String) return String is
      Result : Unbounded_String := To_Unbounded_String ("""");
   begin
      for C of Value loop
         case C is
            when '"' => Append (Result, "\""");
            when '\' => Append (Result, "\\");
            when ASCII.LF => Append (Result, "\n");
            when ASCII.CR => Append (Result, "\r");
            when ASCII.HT => Append (Result, "\t");
            when others => Append (Result, C);
         end case;
      end loop;
      Append (Result, '"');
      return To_String (Result);
   end Config_Quote;

   Common_Options : constant String :=
     "silent" & LF & "show-error" & LF & "globoff" & LF &
     "connect-timeout = 30" & LF & "max-time = 120" & LF;

   function Run_Curl (Config : String; Status : out Integer) return String is
      Args : GNAT.OS_Lib.Argument_List :=
        (1 => new String'("--config"), 2 => new String'("-"));
   begin
      return Output : constant String :=
        Ada_Lib.OS.Run.Spawn ("curl", Args, Config & Common_Options, Status)
      do
         for A of Args loop
            GNAT.OS_Lib.Free (A);
         end loop;
      end return;
   exception
      when E : Ada_Lib.OS.Run.Failed =>
         for A of Args loop
            GNAT.OS_Lib.Free (A);
         end loop;
         raise Tool_Error with Ada.Exceptions.Exception_Message (E);
   end Run_Curl;

   function Curl_Http (Config : String) return Http_Response is
      Status : Integer;
      Output : constant String :=
        Run_Curl (Config & "write-out = ""\n%{http_code}""" & LF, Status);
      Split  : constant Natural :=
        Ada.Strings.Fixed.Index (Output, (1 => LF), Ada.Strings.Backward);
   begin
      if Status /= 0 then
         raise Tool_Error with
           "curl failed (exit" & Integer'Image (Status) & "): " & Output;
      end if;
      if Split = 0 then
         raise Tool_Error with "curl returned no HTTP status";
      end if;
      return (Status  => Natural'Value (Output (Split + 1 .. Output'Last)),
              Content => To_Unbounded_String
                           (Output (Output'First .. Split - 1)));
   exception
      when Constraint_Error =>
         raise Tool_Error with "curl returned an unreadable HTTP status";
   end Curl_Http;

   function Curl_Several (Config : String) return String is
      Status : Integer;
   begin
      --  The status is curl's verdict on the last transfer that went wrong,
      --  which says nothing about which ones did; the caller reads that out
      --  of the output, transfer by transfer.
      return Run_Curl (Config & "verbose" & LF, Status);
   end Curl_Several;

   function Server_Trouble (Curl_Output : String) return String is
      Result : Unbounded_String;
      First  : Positive := Curl_Output'First;

      procedure Keep (Line : String) is
      begin
         if Result /= Null_Unbounded_String then
            Append (Result, "; ");
         end if;
         Append (Result, Line);
      end Keep;

      --  One past the end closes the last line, so a line that the output
      --  does not end with a newline is read like any other.
   begin
      for I in Curl_Output'First .. Curl_Output'Last + 1 loop
         if I > Curl_Output'Last or else Curl_Output (I) = LF then
            declare
               Line : constant String :=
                 Ada.Strings.Fixed.Trim (Curl_Output (First .. I - 1),
                                         Ada.Strings.Both);
            begin
               if Line'Length >= 5
                 and then Line (Line'First .. Line'First + 1) = "< "
                 and then Line (Line'First + 2) in '4' .. '5'
               then
                  --  A reply the far end sent, and a refusal: "< 535-5.7.8
                  --  Username and Password not accepted", or the 454 that
                  --  means no more logins for the moment. The arrow goes.
                  Keep (Line (Line'First + 2 .. Line'Last));
               elsif Line'Length >= 5
                 and then Line (Line'First .. Line'First + 4) = "curl:"
               then
                  Keep (Line);
               end if;
            end;
            First := I + 1;
         end if;
      end loop;
      return To_String (Result);
   end Server_Trouble;

   procedure Curl_Transfer (Config : String) is
      Status : Integer;
      --  Verbose, so that a failure can say what the far end said. It goes
      --  to standard error, which Spawn hands back with the rest; there is
      --  no standard output to muddle, an SMTP upload producing none. Only
      --  Curl_Transfer asks for it: Curl_Http reads the body it gets back,
      --  and a protocol trace mixed into that would be read as the body.
      Output : constant String := Run_Curl (Config & "verbose" & LF, Status);
   begin
      if Status /= 0 then
         declare
            Said : constant String := Server_Trouble (Output);
         begin
            raise Tool_Error with
              "curl failed (exit" & Integer'Image (Status) & ")"
              & (if Said = "" then "" else ": " & Said);
         end;
      end if;
   end Curl_Transfer;

   function Percent_Encode (Value : String) return String is
      Hex    : constant String := "0123456789ABCDEF";
      Result : Unbounded_String;
   begin
      for C of Value loop
         if C in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | '~'
         then
            Append (Result, C);
         else
            Append (Result, '%');
            Append (Result, Hex (Character'Pos (C) / 16 + 1));
            Append (Result, Hex (Character'Pos (C) mod 16 + 1));
         end if;
      end loop;
      return To_String (Result);
   end Percent_Encode;

end External_Tools;
