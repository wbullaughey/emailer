with Ada.Calendar;            use type Ada.Calendar.Time;
with Ada.Calendar.Formatting;
with Ada.Characters.Handling;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Unchecked_Deallocation;
with GNAT.OS_Lib;
with Base64_Codec;
with External_Tools;
with Json_Lite;              use type Json_Lite.Value_Kind;

package body Google_Sheets is

   use External_Tools;

   LF        : constant Character := ASCII.LF;
   Api       : constant String :=
     "https://sheets.googleapis.com/v4/spreadsheets/";
   Api_Scope : constant String :=
     "https://www.googleapis.com/auth/spreadsheets";

   package Tab_Vectors is
     new Ada.Containers.Vectors (Positive, Unbounded_String);
   package Id_Vectors is new Ada.Containers.Vectors (Positive, Integer);

   type Session is record
      References    : Natural := 1;
      Id            : Unbounded_String;
      Url_Gid       : Integer := -1;
      Client_Email  : Unbounded_String;
      Private_Key   : Unbounded_String;
      Token_Uri     : Unbounded_String;
      Token         : Unbounded_String;
      Token_Expires : Ada.Calendar.Time;
      Tabs_Loaded   : Boolean := False;
      Tab_Titles    : Tab_Vectors.Vector;
      Tab_Ids       : Id_Vectors.Vector;
   end record;

   procedure Free is new Ada.Unchecked_Deallocation (Session, Session_Access);

   procedure Release (State : in out Session_Access) is
   begin
      if State /= null then
         State.References := State.References - 1;
         if State.References = 0 then
            Free (State);
         end if;
         State := null;
      end if;
   end Release;

   function Image (N : Long_Long_Integer) return String is
     (Ada.Strings.Fixed.Trim (Long_Long_Integer'Image (N), Ada.Strings.Left));

   ---------------------------------------------------------------------
   --  Columns
   ---------------------------------------------------------------------

   function To_Column_Number (Designation : String) return Column_Number is
      use Ada.Characters.Handling;
      Trimmed : constant String :=
        Ada.Strings.Fixed.Trim (Designation, Ada.Strings.Both);
      Result  : Natural := 0;
   begin
      if Trimmed'Length in 1 .. 5
        and then (for all C of Trimmed => C in '0' .. '9')
      then
         Result := Natural'Value (Trimmed);
      elsif Trimmed'Length in 1 .. 3
        and then (for all C of Trimmed => C in 'A' .. 'Z' | 'a' .. 'z')
      then
         for C of Trimmed loop
            Result := Result * 26
              + Character'Pos (To_Upper (C)) - Character'Pos ('A') + 1;
         end loop;
      end if;
      if Result = 0 then
         raise Sheets_Error with
           "invalid column """ & Designation & """ (use a letter or number)";
      end if;
      return Result;
   end To_Column_Number;

   function Column_Letters (Column : Column_Number) return String is
      N      : Natural := Column;
      Result : Unbounded_String;
   begin
      while N > 0 loop
         Result := Character'Val (Character'Pos ('A') + (N - 1) mod 26)
           & Result;
         N := (N - 1) / 26;
      end loop;
      return To_String (Result);
   end Column_Letters;

   ---------------------------------------------------------------------
   --  Authentication (service account JWT exchanged for an access token)
   ---------------------------------------------------------------------

   function Unix_Seconds return Long_Long_Integer is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0);
   begin
      return Long_Long_Integer (Ada.Calendar.Clock - Epoch);
   end Unix_Seconds;

   function Sign_Rs256 (Message : String; Private_Key : String) return String
   is
      Dir       : constant String := Make_Private_Directory;
      Data_File : constant String := Dir & "/jwt";
      Status    : Integer;
      --  The key goes in on standard input so it never touches the disk.
      Args      : GNAT.OS_Lib.Argument_List :=
        (new String'("dgst"), new String'("-sha256"), new String'("-binary"),
         new String'("-sign"), new String'("/dev/stdin"),
         new String'(Data_File));
   begin
      Write_File (Data_File, Message);
      declare
         Signature : constant String :=
           Run ("openssl", Args, Private_Key, Status, Merge_Errors => False);
      begin
         for A of Args loop
            GNAT.OS_Lib.Free (A);
         end loop;
         Remove_Directory (Dir);
         if Status /= 0 or else Signature'Length = 0 then
            raise Sheets_Error with
              "openssl could not sign with the service account private key";
         end if;
         return Signature;
      end;
   exception
      when others =>
         Remove_Directory (Dir);
         raise;
   end Sign_Rs256;

   function Error_Text (Content : String) return String is
   begin
      declare
         Doc : constant Json_Lite.Document := Json_Lite.Parse (Content);
         Top : constant Json_Lite.Node := Doc.Root;
      begin
         if Doc.Has_Member (Top, "error") then
            declare
               Err : constant Json_Lite.Node := Doc.Member (Top, "error");
            begin
               if Doc.Kind (Err) = Json_Lite.Object_Value then
                  return Doc.Member_Text (Err, "message", "unknown error");
               end if;
               return Doc.Text (Err) & " "
                 & Doc.Member_Text (Top, "error_description");
            end;
         end if;
      end;
      return Content (Content'First .. Integer'Min (Content'Last,
                                                    Content'First + 300));
   exception
      when Json_Lite.Json_Error =>
         return Content (Content'First .. Integer'Min (Content'Last,
                                                       Content'First + 300));
   end Error_Text;

   function Access_Token (State : Session_Access) return String is
      use Json_Lite;

      --  Signs a fresh JWT and posts it to the token endpoint.
      function Exchange return Http_Response is
         Now      : constant Long_Long_Integer := Unix_Seconds;
         Header   : constant String :=
           Base64_Codec.Encode_Url ("{""alg"":""RS256"",""typ"":""JWT""}");
         Claims   : constant String := Base64_Codec.Encode_Url
           ("{""iss"":" & Quote (To_String (State.Client_Email))
            & ",""scope"":" & Quote (Api_Scope)
            & ",""aud"":" & Quote (To_String (State.Token_Uri))
            & ",""iat"":" & Image (Now)
            & ",""exp"":" & Image (Now + 3600) & "}");
         Unsigned : constant String := Header & "." & Claims;
         Jwt      : constant String := Unsigned & "."
           & Base64_Codec.Encode_Url
               (Sign_Rs256 (Unsigned, To_String (State.Private_Key)));
      begin
         return Curl_Http
           ("url = " & Config_Quote (To_String (State.Token_Uri)) & LF
            & "data-raw = " & Config_Quote
                ("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type"
                 & "%3Ajwt-bearer&assertion=" & Jwt) & LF);
      end Exchange;
   begin
      if Length (State.Token) > 0
        and then Ada.Calendar.Clock < State.Token_Expires
      then
         return To_String (State.Token);
      end if;

      declare
         Reply : Http_Response := Exchange;
      begin
         if Reply.Status /= 200 then
            --  Google has rejected a signature that looked right, and
            --  this has happened now and then. Try once more with a new
            --  timestamp, after a pause so the JWT differs.
            delay 2.0;
            Reply := Exchange;
         end if;
         if Reply.Status /= 200 then
            raise Sheets_Error with
              "Google sign-in failed (HTTP" & Natural'Image (Reply.Status)
              & "): " & Error_Text (To_String (Reply.Content));
         end if;
         declare
            Doc     : constant Document := Parse (To_String (Reply.Content));
            Seconds : constant Integer :=
              Integer'Value (Doc.Member_Text (Doc.Root, "expires_in", "3600"));
         begin
            State.Token := To_Unbounded_String
              (Doc.Text (Doc.Member (Doc.Root, "access_token")));
            --  Renew five minutes early.
            State.Token_Expires :=
              Ada.Calendar.Clock + Duration (Integer'Max (Seconds - 300, 60));
            return To_String (State.Token);
         end;
      end;
   end Access_Token;

   ---------------------------------------------------------------------
   --  API calls
   ---------------------------------------------------------------------

   function Call_Api
     (State     : Session_Access;
      Method    : String;
      Url       : String;
      Json_Body : String := "") return Json_Lite.Document
   is
      function Attempt return Http_Response is
         Config : Unbounded_String := To_Unbounded_String
           ("url = " & Config_Quote (Url) & LF
            & "header = " & Config_Quote
                ("Authorization: Bearer " & Access_Token (State)) & LF);
      begin
         if Method /= "GET" then
            Append (Config,
                    "request = " & Config_Quote (Method) & LF
                    & "header = ""Content-Type: application/json""" & LF
                    & "data-raw = " & Config_Quote (Json_Body) & LF);
         end if;
         return Curl_Http (To_String (Config));
      end Attempt;

      Reply : Http_Response := Attempt;
   begin
      if Reply.Status = 401 then
         --  The token was revoked or expired early; get a new one once.
         State.Token := Null_Unbounded_String;
         Reply := Attempt;
      end if;
      if Reply.Status not in 200 .. 299 then
         raise Sheets_Error with
           "Google Sheets request failed (HTTP" & Natural'Image (Reply.Status)
           & "): " & Error_Text (To_String (Reply.Content));
      end if;
      return Json_Lite.Parse (To_String (Reply.Content));
   exception
      when E : Tool_Error | Json_Lite.Json_Error =>
         raise Sheets_Error with Ada.Exceptions.Exception_Message (E);
   end Call_Api;

   procedure Load_Tabs (State : Session_Access) is
      use Json_Lite;
   begin
      if State.Tabs_Loaded then
         return;
      end if;
      declare
         Doc : constant Document := Call_Api
           (State, "GET",
            Api & To_String (State.Id)
            & "?fields="
            & Percent_Encode ("sheets.properties(sheetId,title)"));
      begin
         State.Tab_Titles.Clear;
         State.Tab_Ids.Clear;
         if Doc.Has_Member (Doc.Root, "sheets") then
            declare
               List : constant Node := Doc.Member (Doc.Root, "sheets");
            begin
               for I in 1 .. Doc.Length (List) loop
                  declare
                     Props : constant Node :=
                       Doc.Member (Doc.Element (List, I), "properties");
                  begin
                     State.Tab_Titles.Append (To_Unbounded_String
                       (Doc.Member_Text (Props, "title")));
                     State.Tab_Ids.Append (Integer'Value
                       (Doc.Member_Text (Props, "sheetId", "0")));
                  end;
               end loop;
            end;
         end if;
         State.Tabs_Loaded := True;
      end;
   end Load_Tabs;

   function Check (State : Session_Access) return Session_Access is
   begin
      if State = null then
         raise Sheets_Error with "spreadsheet is not open";
      end if;
      return State;
   end Check;

   ---------------------------------------------------------------------
   --  Spreadsheet
   ---------------------------------------------------------------------

   procedure Parse_Url
     (Url : String; Id : out Unbounded_String; Gid : out Integer)
   is
      use Ada.Strings.Fixed;
      Text  : constant String := Trim (Url, Ada.Strings.Both);
      Mark  : constant Natural := Index (Text, "/d/");
      G     : constant Natural := Index (Text, "gid=");
      First : Positive;
      Last  : Natural;
   begin
      if Mark = 0 then
         if Text'Length = 0
           or else not
             (for all C of Text =>
                C in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_')
         then
            raise Sheets_Error with
              "not a Google Sheets URL: """ & Url & """";
         end if;
         Id := To_Unbounded_String (Text);
      else
         First := Mark + 3;
         Last := First - 1;
         while Last < Text'Last and then Text (Last + 1) not in '/' | '?' | '#'
         loop
            Last := Last + 1;
         end loop;
         if Last < First then
            raise Sheets_Error with "no spreadsheet ID in URL """ & Url & """";
         end if;
         Id := To_Unbounded_String (Text (First .. Last));
      end if;

      Gid := -1;
      if G /= 0 then
         Last := G + 3;
         while Last < Text'Last and then Text (Last + 1) in '0' .. '9' loop
            Last := Last + 1;
         end loop;
         if Last > G + 3 then
            Gid := Integer'Value (Text (G + 4 .. Last));
         end if;
      end if;
   end Parse_Url;

   function Open
     (Url : String; Credentials_File : String := "") return Spreadsheet
   is
      use Json_Lite;
      Key_Path : constant String :=
        (if Credentials_File /= "" then Credentials_File
         else Ada.Environment_Variables.Value
                ("GOOGLE_APPLICATION_CREDENTIALS", ""));
      State    : Session_Access := new Session;
   begin
      Parse_Url (Url, State.Id, State.Url_Gid);
      if Key_Path = "" then
         raise Sheets_Error with
           "no service account key: set GOOGLE_APPLICATION_CREDENTIALS";
      end if;
      declare
         Doc : constant Document := Parse (Read_File (Key_Path));
      begin
         if Doc.Member_Text (Doc.Root, "type") /= "service_account" then
            raise Sheets_Error with
              Key_Path & " is not a service account key file";
         end if;
         State.Client_Email := To_Unbounded_String
           (Doc.Member_Text (Doc.Root, "client_email"));
         State.Private_Key := To_Unbounded_String
           (Doc.Member_Text (Doc.Root, "private_key"));
         State.Token_Uri := To_Unbounded_String
           (Doc.Member_Text (Doc.Root, "token_uri",
                             "https://oauth2.googleapis.com/token"));
      end;
      return Book : Spreadsheet do
         Book.State := State;
      end return;
   exception
      when E : Tool_Error | Json_Error =>
         Free (State);
         raise Sheets_Error with
           "cannot load " & Key_Path & ": "
           & Ada.Exceptions.Exception_Message (E);
      when others =>
         Free (State);
         raise;
   end Open;

   overriding procedure Finalize (Book : in out Spreadsheet) is
   begin
      Release (Book.State);
   end Finalize;

   function Spreadsheet_Id (Book : Spreadsheet) return String is
     (To_String (Check (Book.State).Id));

   function Tab_Count (Book : Spreadsheet) return Natural is
   begin
      Load_Tabs (Check (Book.State));
      return Natural (Book.State.Tab_Titles.Length);
   end Tab_Count;

   function Tab_Name (Book : Spreadsheet; Index : Positive) return String is
   begin
      if Index > Tab_Count (Book) then
         raise Sheets_Error with "tab index out of range";
      end if;
      return To_String (Book.State.Tab_Titles (Index));
   end Tab_Name;

   function Url_Tab_Name (Book : Spreadsheet) return String is
   begin
      if Tab_Count (Book) = 0 then
         raise Sheets_Error with "spreadsheet has no tabs";
      end if;
      for I in 1 .. Tab_Count (Book) loop
         if Book.State.Tab_Ids (I) = Book.State.Url_Gid then
            return Tab_Name (Book, I);
         end if;
      end loop;
      return Tab_Name (Book, 1);
   end Url_Tab_Name;

   ---------------------------------------------------------------------
   --  Sheet
   ---------------------------------------------------------------------

   function Open (Book : Spreadsheet'Class; Tab : String) return Sheet is
      State : constant Session_Access := Check (Book.State);
   begin
      Load_Tabs (State);
      if not State.Tab_Titles.Contains (To_Unbounded_String (Tab)) then
         raise Sheets_Error with
           "spreadsheet has no tab named """ & Tab & """";
      end if;
      return Result : Sheet do
         State.References := State.References + 1;
         Result.State := State;
         Result.Tab := To_Unbounded_String (Tab);
      end return;
   end Open;

   overriding procedure Finalize (Target : in out Sheet) is
   begin
      Release (Target.State);
   end Finalize;

   function Tab_Name (Target : Sheet) return String is
     (To_String (Target.Tab));

   --  'Tab Name' with embedded quotes doubled, as A1 notation requires.
   function Quoted_Tab (Target : Sheet) return String is
      Result : Unbounded_String := To_Unbounded_String ("'");
   begin
      for C of To_String (Target.Tab) loop
         if C = ''' then
            Append (Result, "''");
         else
            Append (Result, C);
         end if;
      end loop;
      return To_String (Result) & "'";
   end Quoted_Tab;

   function Values_Url (Target : Sheet; A1_Range : String) return String is
     (Api & To_String (Check (Target.State).Id) & "/values/"
      & Percent_Encode (A1_Range));

   function Cell_Range
     (Target : Sheet; Row : Row_Number; Column : Column_Number) return String
   is
     (Quoted_Tab (Target) & "!" & Column_Letters (Column)
      & Image (Long_Long_Integer (Row)));

   function Render_Query (Render : Value_Render) return String is
     (case Render is
         when Formatted   => "valueRenderOption=FORMATTED_VALUE",
         when Unformatted => "valueRenderOption=UNFORMATTED_VALUE"
                             & "&dateTimeRenderOption=SERIAL_NUMBER",
         when Formula     => "valueRenderOption=FORMULA");

   function Cell_Text
     (Doc : Json_Lite.Document; Item : Json_Lite.Node) return String is
   begin
      case Doc.Kind (Item) is
         when Json_Lite.Boolean_Value =>
            return (if Doc.Text (Item) = "true" then "TRUE" else "FALSE");
         when others =>
            return Doc.Text (Item);
      end case;
   end Cell_Text;

   function Read
     (Target : Sheet;
      Row    : Row_Number;
      Column : Column_Number;
      Render : Value_Render := Formatted) return String
   is
      use Json_Lite;
      Doc : constant Document := Call_Api
        (Check (Target.State), "GET",
         Values_Url (Target, Cell_Range (Target, Row, Column))
         & "?" & Render_Query (Render));
   begin
      if Doc.Has_Member (Doc.Root, "values") then
         declare
            Values : constant Node := Doc.Member (Doc.Root, "values");
         begin
            if Doc.Length (Values) > 0
              and then Doc.Length (Doc.Element (Values, 1)) > 0
            then
               return Cell_Text
                 (Doc, Doc.Element (Doc.Element (Values, 1), 1));
            end if;
         end;
      end if;
      return "";
   end Read;

   function Read
     (Target : Sheet;
      Row    : Row_Number;
      Column : String;
      Render : Value_Render := Formatted) return String is
     (Read (Target, Row, To_Column_Number (Column), Render));

   procedure Write
     (Target : Sheet;
      Row    : Row_Number;
      Column : Column_Number;
      Value  : String)
   is
      Doc : constant Json_Lite.Document := Call_Api
        (Check (Target.State), "PUT",
         Values_Url (Target, Cell_Range (Target, Row, Column))
         & "?valueInputOption=USER_ENTERED",
         "{""values"":[[" & Json_Lite.Quote (Value) & "]]}");
      pragma Unreferenced (Doc);
   begin
      null;
   end Write;

   procedure Write
     (Target : Sheet;
      Row    : Row_Number;
      Column : String;
      Value  : String) is
   begin
      Write (Target, Row, To_Column_Number (Column), Value);
   end Write;

   ---------------------------------------------------------------------
   --  Grid
   ---------------------------------------------------------------------

   function Read_All
     (Target : Sheet'Class; Render : Value_Render := Formatted) return Grid
   is
      use Json_Lite;
      Doc    : constant Document := Call_Api
        (Check (Target.State), "GET",
         Values_Url (Sheet (Target), Quoted_Tab (Sheet (Target)))
         & "?majorDimension=ROWS&" & Render_Query (Render));
      Result : Grid;
   begin
      if Doc.Has_Member (Doc.Root, "values") then
         declare
            Values : constant Node := Doc.Member (Doc.Root, "values");
         begin
            for R in 1 .. Doc.Length (Values) loop
               declare
                  Row_Node : constant Node := Doc.Element (Values, R);
                  Cells    : Cell_Vectors.Vector;
               begin
                  for C in 1 .. Doc.Length (Row_Node) loop
                     Cells.Append (To_Unbounded_String
                       (Cell_Text (Doc, Doc.Element (Row_Node, C))));
                  end loop;
                  Result.Rows.Append (Cells);
               end;
            end loop;
         end;
      end if;
      return Result;
   end Read_All;

   function Row_Count (Data : Grid) return Natural is
     (Natural (Data.Rows.Length));

   function Column_Count (Data : Grid; Row : Row_Number) return Natural is
     (if Row > Row_Count (Data) then 0
      else Natural (Data.Rows (Row).Length));

   function Cell
     (Data : Grid; Row : Row_Number; Column : Column_Number) return String is
     (if Column > Column_Count (Data, Row) then ""
      else To_String (Data.Rows (Row) (Column)));

end Google_Sheets;
