--  The subject and body of reminder emails.
--
--  A template file starts with a "Subject:" line; everything after the
--  next line is the body. These placeholders are replaced in both:
--
--     {name}   the person's name from the schedule
--     {email}  their email address
--     {date}   the scheduled date, e.g. "Sunday, September 20, 2026"
--     {when}   "today", "tomorrow" or "in 3 days"
--     {days}   days until the scheduled date, e.g. "3"
--     {tab}    the tab the schedule came from, e.g. "Camera"
--     {short}  the date in brief, e.g. "Sun Oct 4", handy in a text
--     {job}    the job, in a Static schedule
--     {description}  the job's description, in a Static schedule, or a
--              special event's
--     {time}   the time of a special event, e.g. "7:00 PM"
--
--  A file with no "Subject:" first line is all body, which suits the text
--  templates, where there is no subject to send.

with Ada.Strings.Unbounded;

package Reminder_Text is

   Template_Error : exception;

   type Template is record
      Subject   : Ada.Strings.Unbounded.Unbounded_String;
      Body_Text : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   function Default_Template return Template;

   --  The default for a Static schedule, which names the job.
   function Default_Job_Template return Template;

   --  For somebody scheduled for a special event, as an email and as a text.
   --  With_Tab says which tab they are scheduled on.
   function Default_Event_Template (With_Tab : Boolean) return Template;
   function Default_Event_Text (With_Tab : Boolean) return Template;

   function Load (Path : String) return Template;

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
      Time        : String := "") return String;

end Reminder_Text;
