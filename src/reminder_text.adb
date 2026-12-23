with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada_Lib.Directory;
with Ada_Lib.Template.Compile;
with Ada_Lib.Template.Parameters;

package body Reminder_Text is

   use Ada.Strings.Unbounded;

   package Template_Parameters renames Ada_Lib.Template.Parameters;

   LF : constant Character := ASCII.LF;

   --  A variable the templates can name. Each is allocated once and given a
   --  new value for every message, so a run that lasts for months does not
   --  leak a parameter per reminder.
   function New_Parameter
     (Name : String) return Template_Parameters.String_Parameter_Access
   is
      Result : constant Template_Parameters.String_Parameter_Access :=
        new Template_Parameters.String_Parameter_Type;
   begin
      Ada_Lib.Template.Initialize
        (Ada_Lib.Template.Named_Parameter_Type (Result.all), Name);
      Template_Parameters.Set (Result.all, 1, "");
      return Result;
   end New_Parameter;

   --  The variables that come from the schedule, one per message.
   Name_Parameter        : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("name");
   Email_Parameter       : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("email");
   Date_Parameter        : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("date");
   When_Parameter        : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("when");
   Days_Parameter        : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("days");
   Tab_Parameter         : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("tab");
   Sheet_Parameter       : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("sheet");
   Short_Parameter       : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("short");
   Job_Parameter         : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("job");
   Description_Parameter : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("description");
   Time_Parameter        : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("time");

   --  Who is responsible for the tab being sent for, from the schedule
   --  spreadsheet's Options tab rather than from any template file.
   Supervisor_Parameter  : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("supervisor.name");
   Supervisor_Email_Parameter :
     constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("supervisor.email");
   Supervisor_Phone_Parameter :
     constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("supervisor.phone");

   --  Who runs the schedule as a whole, from its MANAGER_NAME row: the name
   --  a message is signed with when it is the schedule's own and not one
   --  tab's.
   Manager_Parameter     : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("manager_name");

   --  Where someone can put themselves on the schedule, from the SIGNUP_URL
   --  row of the schedule's Options tab. Empty when that row is absent, so
   --  a template that names it on a schedule without one expands to
   --  nothing rather than failing.
   Signup_Parameter      : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("signup_url");

   --  "true" when the program was given --test, and empty otherwise, so a
   --  template can keep a line to a test run:
   --
   --    @@IF@@ @_test_@ Template="@_template_location_@"@@END_IF@@
   --
   --  Empty is what an @@IF@@ reads as false, and any non-empty string as
   --  true, so this is a word rather than a flag of its own.

   --  The file the template being expanded was read from, so a message can
   --  say which one it came from: the schedule's own, or the shared one it
   --  falls back to.
   Test_Parameter        : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("test");

   Location_Parameter    : constant Template_Parameters.String_Parameter_Access
     := New_Parameter ("template_location");

   function Schedule_Parameters return Template_Parameters.Parameter_Array is
     (Ada_Lib.Template.Named_Parameter_Class_Access (Name_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Email_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Date_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (When_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Days_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Tab_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Sheet_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Short_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Job_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Description_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Time_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Supervisor_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access
        (Supervisor_Email_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access
        (Supervisor_Phone_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Manager_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Signup_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Location_Parameter),
      Ada_Lib.Template.Named_Parameter_Class_Access (Test_Parameter));

   function Default_Template return Template is
     ((Subject   => To_Unbounded_String ("Reminder: @_date_@"),
       Body_Text => To_Unbounded_String
         ("Hello @_name_@," & LF & LF
          & "This is a reminder that you are scheduled for @_date_@"
          & " (@_when_@)." & LF),
       Location  => Null_Unbounded_String));

   function Default_Job_Template return Template is
     ((Subject   => To_Unbounded_String ("Reminder: @_job_@ on @_date_@"),
       Body_Text => To_Unbounded_String
         ("Hello @_name_@," & LF & LF
          & "This is a reminder that you are scheduled for @_job_@ on"
          & " @_date_@ (@_when_@)." & LF & LF & "@_description_@" & LF),
       Location  => Null_Unbounded_String));

   function Default_Event_Template (With_Tab : Boolean) return Template is
     ((Subject   => To_Unbounded_String
         ("Reminder: @_description_@ on @_date_@ at @_time_@"),
       Body_Text => To_Unbounded_String
         ("Hello @_name_@," & LF & LF
          & "This is a reminder that you are scheduled for "
          & (if With_Tab then "@_tab_@ at " else "")
          & "a special event (@_when_@)." & LF & LF
          & "@_description_@" & LF & "@_date_@ at @_time_@" & LF),
       Location  => Null_Unbounded_String));

   function Default_Event_Text (With_Tab : Boolean) return Template is
     ((Subject   => Null_Unbounded_String,
       Body_Text => To_Unbounded_String
         ("You are scheduled for " & (if With_Tab then "@_tab_@ at " else "")
          & "a special event: @_description_@,"
          & " @_short_@ at @_time_@. Reply STOP to stop texts."),
       Location  => Null_Unbounded_String));

   --  Read_File is called here, not in a declaration, so that a missing
   --  file reaches the handler below instead of escaping as IO_Failed.
   function Read_Template_File (Path : String) return String is
   begin
      return Ada_Lib.Directory.Read_File (Path);
   exception
      when Ada_Lib.Directory.IO_Failed =>
         raise Template_Error with "cannot read template " & Path;
   end Read_Template_File;

   function Load (Path : String) return Template is
      Content : constant String := Read_Template_File (Path);
      Full    : constant String := Ada.Directories.Full_Name (Path);
      --  The directory and the file name, joined by a slash: the whole path
      --  of the file this wording was read from, so a template can make a
      --  file:// link that opens the template itself. Full, not the relative
      --  path the program was given, so it still means something when the
      --  message is read somewhere else.
      Where   : constant String :=
        Ada.Directories.Containing_Directory (Full) & "/"
        & Ada.Directories.Simple_Name (Full);
      Prefix  : constant String := "Subject:";
      Eol     : Natural := Ada.Strings.Fixed.Index (Content, (1 => LF));
      Result  : Template;
   begin
      if Eol = 0 then
         Eol := Content'Last + 1;
      end if;
      declare
         First : constant String := Content (Content'First .. Eol - 1);
      begin
         if First'Length < Prefix'Length
           or else First (First'First .. First'First + Prefix'Length - 1)
                   /= Prefix
         then
            --  No subject line: the whole file is the message body.
            return (Subject   => Null_Unbounded_String,
                    Body_Text => To_Unbounded_String (Content),
                    Location  => To_Unbounded_String (Where));
         end if;
         Result.Subject := To_Unbounded_String
           (Ada.Strings.Fixed.Trim
              (First (First'First + Prefix'Length .. First'Last),
               Ada.Strings.Both));
      end;
      --  Skip one blank line between the subject and the body.
      if Eol + 1 <= Content'Last and then Content (Eol + 1) = LF then
         Eol := Eol + 1;
      end if;
      Result.Body_Text := To_Unbounded_String
        (Content (Integer'Min (Eol + 1, Content'Last + 1) .. Content'Last));
      Result.Location := To_Unbounded_String (Where);
      return Result;
   end Load;

   function Fill
     (Pattern    : String;
      Name       : String;
      Email      : String;
      Date_Text  : String;
      Days_Until : Natural;
      Tab        : String := "";
      Short_Date : String := "";
      Job         : String := "";
      Description : String := "";
      Time        : String := "";
      Sheet       : String := "";
      Supervisor       : String := "";
      Supervisor_Email : String := "";
      Supervisor_Phone : String := "";
      Manager_Name     : String := "";
      Signup_Url       : String := "";
      Template_Location : String := "";
      Test_Run          : String := "") return String
   is
      Days_Image : constant String :=
        Ada.Strings.Fixed.Trim (Natural'Image (Days_Until), Ada.Strings.Left);
      When_Text  : constant String :=
        (case Days_Until is
            when 0 => "today",
            when 1 => "tomorrow",
            when others => "in " & Days_Image & " days");

      Compiled : Ada_Lib.Template.Compile.Template_Type;
   begin
      Template_Parameters.Set (Name_Parameter.all, 1, Name);
      Template_Parameters.Set (Email_Parameter.all, 1, Email);
      Template_Parameters.Set (Date_Parameter.all, 1, Date_Text);
      Template_Parameters.Set (When_Parameter.all, 1, When_Text);
      Template_Parameters.Set (Days_Parameter.all, 1, Days_Image);
      Template_Parameters.Set (Tab_Parameter.all, 1, Tab);
      Template_Parameters.Set (Sheet_Parameter.all, 1, Sheet);
      Template_Parameters.Set (Short_Parameter.all, 1, Short_Date);
      Template_Parameters.Set (Job_Parameter.all, 1, Job);
      Template_Parameters.Set (Description_Parameter.all, 1, Description);
      Template_Parameters.Set (Time_Parameter.all, 1, Time);
      Template_Parameters.Set (Supervisor_Parameter.all, 1, Supervisor);
      Template_Parameters.Set
        (Supervisor_Email_Parameter.all, 1, Supervisor_Email);
      Template_Parameters.Set
        (Supervisor_Phone_Parameter.all, 1, Supervisor_Phone);
      Template_Parameters.Set (Manager_Parameter.all, 1, Manager_Name);
      Template_Parameters.Set (Signup_Parameter.all, 1, Signup_Url);
      Template_Parameters.Set
        (Location_Parameter.all, 1, Template_Location);
      Template_Parameters.Set (Test_Parameter.all, 1, Test_Run);

      return Ada_Lib.Template.Compile.Compile
        (Compiled, Pattern, Schedule_Parameters);
   exception
      --  A name no variable defines, or a template the compiler rejects.
      --  Reported against the message rather than killing the run.
      when E : Ada_Lib.Template.No_Parameter
             | Ada_Lib.Template.Not_Found =>
         raise Template_Error with
           "the template names a variable nothing defines: "
           & Ada.Exceptions.Exception_Message (E);
      when E : Ada_Lib.Template.Syntax_Error
             | Ada_Lib.Template.Compile.Syntax_Error
             | Ada_Lib.Template.Bad_Parameter
             | Ada_Lib.Template.Failed =>
         raise Template_Error with
           "the template could not be expanded: "
           & Ada.Exceptions.Exception_Message (E);
   end Fill;

end Reminder_Text;
