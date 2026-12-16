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
--  Who to contact about a schedule is not written into the templates. It
--  comes from the environment, through Set_Contacts, as variables named
--  <sheet>.<tab>.phone and <sheet>.<tab>.email, so a template says
--
--     can't make it? text @_Scheduler.Camera.phone_@
--
--  and the number lives in one place for every template that needs it.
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
   end record;

   --  The contact variables, as EMAILER_CONTACTS gives them: pairs of
   --  <name>=<value> separated by semicolons, for example
   --
   --     Scheduler.Camera.phone=484-678-7757;Scheduler.Camera.email=a@b.org
   --
   --  Names and values are trimmed, so spaces may surround either, and a
   --  name may hold spaces, as a tab like "In House Sound" does. Empty
   --  entries are skipped, so a trailing semicolon is allowed, and an empty
   --  Spec defines nothing. Call it once, before any Fill.
   --  Raises Template_Error for an entry with no "=" or an empty name.
   procedure Set_Contacts (Spec : String);

   --  How many contact variables Set_Contacts defined, for the log.
   function Contact_Count return Natural;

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
      Sheet       : String := "") return String;

end Reminder_Text;
