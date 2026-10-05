with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with GNAT.Expect;
with Interfaces.C.Strings;

package body External_Tools is

   use type GNAT.OS_Lib.String_Access;

   LF : constant Character := ASCII.LF;

   function Run
     (Program      : String;
      Arguments    : GNAT.OS_Lib.Argument_List;
      Input        : String;
      Status       : out Integer;
      Merge_Errors : Boolean := True) return String
   is
      Exe  : GNAT.OS_Lib.String_Access :=
        GNAT.OS_Lib.Locate_Exec_On_Path (Program);
      Code : aliased Integer := 0;
   begin
      if Exe = null then
         raise Tool_Error with Program & " was not found on PATH";
      end if;
      declare
         Output : constant String :=
           GNAT.Expect.Get_Command_Output
             (Exe.all, Arguments, Input, Code'Access,
              Err_To_Out => Merge_Errors);
      begin
         GNAT.OS_Lib.Free (Exe);
         Status := Code;
         return Output;
      end;
   exception
      when Tool_Error =>
         raise;
      when others =>
         GNAT.OS_Lib.Free (Exe);
         raise;
   end Run;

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
        Run ("curl", Args, Config & Common_Options, Status)
      do
         for A of Args loop
            GNAT.OS_Lib.Free (A);
         end loop;
      end return;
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

   procedure Curl_Transfer (Config : String) is
      Status : Integer;
      Output : constant String := Run_Curl (Config, Status);
   begin
      if Status /= 0 then
         raise Tool_Error with
           "curl failed (exit" & Integer'Image (Status) & "): " & Output;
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

   function Make_Private_Directory return String is
      use Interfaces.C.Strings;

      function mkdtemp (Template : chars_ptr) return chars_ptr
        with Import, Convention => C, External_Name => "mkdtemp";

      Base     : constant String :=
        Ada.Environment_Variables.Value ("TMPDIR", "/tmp");
      Template : chars_ptr :=
        New_String (Ada.Strings.Fixed.Trim (Base, Ada.Strings.Right)
                    & (if Base'Length > 0 and then Base (Base'Last) = '/'
                       then "" else "/")
                    & "emailer.XXXXXX");
   begin
      if mkdtemp (Template) = Null_Ptr then
         Free (Template);
         raise Tool_Error with "could not create a temporary directory";
      end if;
      return Path : constant String := Value (Template) do
         Free (Template);
      end return;
   end Make_Private_Directory;

   procedure Remove_Directory (Path : String) is
   begin
      if Ada.Directories.Exists (Path) then
         Ada.Directories.Delete_Tree (Path);
      end if;
   exception
      when others =>
         null;
   end Remove_Directory;

   function Read_File (Path : String) return String is
      use Ada.Streams.Stream_IO;
      File : File_Type;
   begin
      Open (File, In_File, Path);
      declare
         Content : String (1 .. Natural (Size (File)));
      begin
         String'Read (Stream (File), Content);
         Close (File);
         return Content;
      end;
   exception
      when Name_Error | Use_Error =>
         raise Tool_Error with "cannot read " & Path;
   end Read_File;

   procedure Write_File (Path : String; Content : String) is
      use Ada.Streams.Stream_IO;
      File : File_Type;
   begin
      Create (File, Out_File, Path);
      String'Write (Stream (File), Content);
      Close (File);
   end Write_File;

end External_Tools;
