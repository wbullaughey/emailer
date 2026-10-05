--  Read and write Google Sheets through the Sheets API (v4).
--
--     Book  : constant Spreadsheet := Open ("https://docs.google.com/...");
--     Tab   : constant Sheet       := Open (Book, "Schedule");
--     Name  : constant String      := Read (Tab, Row => 2, Column => "B");
--     Write (Tab, Row => 2, Column => 5, Value => "sent");
--
--  Writes go straight to Google, so there is no save step. Both object
--  types close themselves when they go out of scope; a Sheet keeps the
--  connection alive even if its Spreadsheet goes out of scope first.
--
--  Authentication uses a Google Cloud service account. Its JSON key file
--  is named by the Credentials_File argument to Open, or else by the
--  GOOGLE_APPLICATION_CREDENTIALS environment variable. The spreadsheet
--  must be shared with the service account's email address (Editor to
--  write, Viewer to only read).
--
--  Requires curl and openssl on PATH. Not task-safe: use the objects from
--  one task at a time.
--
--  Rows and columns are numbered from 1. Columns can be given as numbers
--  (3) or letters ("C"). Every Read and Write is one request to Google,
--  and Google limits requests per minute, so use Read_All to scan a sheet.

with Ada.Finalization;
private with Ada.Containers.Vectors;
private with Ada.Strings.Unbounded;

package Google_Sheets is

   Sheets_Error : exception;

   subtype Row_Number is Positive;
   subtype Column_Number is Positive;

   --  "C" => 3, "aa" => 27, "7" => 7. Raises Sheets_Error if invalid.
   function To_Column_Number (Designation : String) return Column_Number;

   --  3 => "C", 27 => "AA".
   function Column_Letters (Column : Column_Number) return String;

   --  Formatted:   the text as displayed in the sheet ("9/20/2026").
   --  Unformatted: the underlying value; dates and times come back as
   --               serial day numbers ("46285"), days since 1899-12-30.
   --  Formula:     the formula text for formula cells.
   type Value_Render is (Formatted, Unformatted, Formula);

   ---------------------------------------------------------------------
   --  Spreadsheet: the whole Google Sheets document
   ---------------------------------------------------------------------

   type Spreadsheet is
     new Ada.Finalization.Limited_Controlled with private;

   --  Url is the address of the sheet as shown in the browser, or just
   --  the spreadsheet ID. No request is made until a tab is needed.
   function Open
     (Url : String; Credentials_File : String := "") return Spreadsheet;

   function Spreadsheet_Id (Book : Spreadsheet) return String;

   function Tab_Count (Book : Spreadsheet) return Natural;
   function Tab_Name (Book : Spreadsheet; Index : Positive) return String;

   --  The tab the URL pointed at (its "gid=" part), or the first tab.
   function Url_Tab_Name (Book : Spreadsheet) return String;

   ---------------------------------------------------------------------
   --  Sheet: one tab of a spreadsheet
   ---------------------------------------------------------------------

   type Sheet is new Ada.Finalization.Limited_Controlled with private;

   --  Raises Sheets_Error if the spreadsheet has no tab called Tab.
   function Open (Book : Spreadsheet'Class; Tab : String) return Sheet;

   function Tab_Name (Target : Sheet) return String;

   --  A cell's value, "" when empty.
   function Read
     (Target : Sheet;
      Row    : Row_Number;
      Column : Column_Number;
      Render : Value_Render := Formatted) return String;

   function Read
     (Target : Sheet;
      Row    : Row_Number;
      Column : String;
      Render : Value_Render := Formatted) return String;

   --  Set a cell as if typed into the sheet, so "12" becomes a number,
   --  "9/20/2026" a date and "=A1*2" a formula.
   procedure Write
     (Target : Sheet;
      Row    : Row_Number;
      Column : Column_Number;
      Value  : String);

   procedure Write
     (Target : Sheet;
      Row    : Row_Number;
      Column : String;
      Value  : String);

   ---------------------------------------------------------------------
   --  Grid: a snapshot of every used cell of a tab, fetched at once
   ---------------------------------------------------------------------

   type Grid is tagged private;

   function Read_All
     (Target : Sheet'Class; Render : Value_Render := Formatted) return Grid;

   --  Rows up to the last one holding data.
   function Row_Count (Data : Grid) return Natural;

   --  Columns in Row up to its last one holding data.
   function Column_Count (Data : Grid; Row : Row_Number) return Natural;

   --  "" for empty cells, including ones beyond the counts.
   function Cell
     (Data : Grid; Row : Row_Number; Column : Column_Number) return String;

private

   use Ada.Strings.Unbounded;

   type Session;
   type Session_Access is access Session;

   type Spreadsheet is new Ada.Finalization.Limited_Controlled with record
      State : Session_Access;
   end record;

   overriding procedure Finalize (Book : in out Spreadsheet);

   type Sheet is new Ada.Finalization.Limited_Controlled with record
      State : Session_Access;
      Tab   : Unbounded_String;
   end record;

   overriding procedure Finalize (Target : in out Sheet);

   package Cell_Vectors is
     new Ada.Containers.Vectors (Positive, Unbounded_String);
   package Row_Vectors is
     new Ada.Containers.Vectors
       (Positive, Cell_Vectors.Vector, Cell_Vectors."=");

   type Grid is tagged record
      Rows : Row_Vectors.Vector;
   end record;

end Google_Sheets;
