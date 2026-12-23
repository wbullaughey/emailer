--  The subject and body of reminder emails.
--
--  A template file starts with a "Subject:" line; everything after the
--  next line is the body. A file with no "Subject:" first line is all body,
--  which suits the text templates, where there is no subject to send.
--
--  Both are expanded by Ada_Lib.Template.Compile, so a template may use its
--  commands -- @@IF@@ ... @@ELSE@@ ... @@END_IF@@, @@TABLE@@, @@EVAL@@ --
--  as well as these variables, each written @_name_@:
--
--     @_name_@   the person's name from the schedule
--     @_email_@  their email address
--     @_date_@   the scheduled date, e.g. "Sunday, September 20, 2026"
--     @_when_@   "today", "tomorrow" or "in 3 days"
--     @_days_@   days until the scheduled date, e.g. "3"
--     @_tab_@    the tab the schedule came from, e.g. "Camera"
--     @_sheet_@  the spreadsheet, as the SHEET_NAME option names it
--     @_short_@  the date in brief, e.g. "Sun Oct 4", handy in a text
--     @_job_@    the job, in a Static schedule
--     @_description_@  the job's description, in a Static schedule, or a
--                special event's
--     @_time_@   the time of a special event, e.g. "7:00 PM"
--
--     @_supervisor.name_@   the person responsible for this tab
--     @_supervisor.email_@  their email address
--     @_supervisor.phone_@  their phone number
--     @_manager_name_@  who the schedule's MANAGER_NAME row names, for a
--                message signed by whoever runs the schedule rather than by
--                the supervisor of one of its tabs
--
--  Who to contact about a schedule is not written into the templates. The
--  three supervisor variables come from the schedule spreadsheet's Options
--  tab, from the SUPERVISOR row of a Static schedule or the SUPERVISOR-N row
--  of the tab being sent for, so a template says
--
--     can't make it? text @_supervisor.name_@ at @_supervisor.phone_@
--
--  and no template file holds a phone number or an address. The templates
--  are in the repository; the spreadsheets are not.
--
--  A variable a template names but nothing defines raises Template_Error
--  rather than reaching the recipient as literal text, which is what the
--  curly-brace placeholders this replaced used to do.

with Ada.Strings.Unbounded;

package Reminder_Text is

   Template_Error : exception;

   type Template is record
      Subject   : Ada.Strings.Unbounded.Unbounded_String;
      Body_Text : Ada.Strings.Unbounded.Unbounded_String;

      --  The whole path of the file the template was read from, directory
      --  and file name, which a template names as @_template_location_@.
      --  Empty for the built-in wording, which was read from no file. Load
      --  fills it in; a schedule that falls back to the shared folder gets
      --  that file here, not one in its own, so the message says which file
      --  was really used.
      Location  : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   function Default_Template return Template;

   --  The default for a Static schedule, which names the job.
   function Default_Job_Template return Template;

   --  For somebody scheduled for a special event, as an email and as a text.
   --  With_Tab says which tab they are scheduled on.
   function Default_Event_Template (With_Tab : Boolean) return Template;
   function Default_Event_Text (With_Tab : Boolean) return Template;

   function Load (Path : String) return Template;

   --  Expand Pattern. Raises Template_Error for a variable nothing defines
   --  and for a template the compiler rejects.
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
      Test_Run          : String := "") return String;

end Reminder_Text;
