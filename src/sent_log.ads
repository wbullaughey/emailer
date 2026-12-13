--  Remembers which reminders have gone out, so a restart or the next
--  check of the schedule does not send them again. One line per reminder,
--  appended as soon as it is sent: the date and time, the person's name,
--  a description and the key, separated by tabs. Lines written by earlier
--  versions, the key first and then "sent" and the time, are still
--  understood.

private with Ada.Containers.Indefinite_Ordered_Maps;
private with Ada.Strings.Unbounded;
with Schedule_Dates;         use type Schedule_Dates.Day_Number;

package Sent_Log is

   type Log is tagged limited private;

   --  $HOME/.emailer/sent.log
   function Default_Path return String;

   --  Load Path, creating its directory if needed.
   procedure Open (Target : in out Log; Path : String);

   function Contains (Target : Log; Key : String) return Boolean;

   --  Whether Key was last sent on Day or later, going by the time on its
   --  line. For a Key used again every week.
   function Sent_Since
     (Target : Log; Key : String; Day : Schedule_Dates.Day_Number)
      return Boolean;

   --  Name is who it went to and About what it was, such as "Job 4 for
   --  2026-12-15". They are for people reading the file, and shown
   --  as "-" when empty; only Key says whether a reminder has been sent.
   procedure Add
     (Target : in out Log; Key : String; Name, About : String := "");

   --  For a message sent both by email and by text, so that it takes one
   --  line and not two. Add_Email records the email but holds back its line.
   --  Add_Text then writes a single line for both, "Key|email+text|PHONE",
   --  if the email with the same Key is held, or else "Key|text|PHONE". Call
   --  Write_Held once the text has been tried: it writes the email's own
   --  line if that is still held, because no text was sent.
   --
   --  Contains then finds an email as Key, and a text as both "Key|text" and
   --  "Key|text|PHONE".
   procedure Add_Email (Target : in out Log; Key, Name, About : String);
   procedure Add_Text
     (Target : in out Log; Key, Phone, Name, About : String);
   procedure Write_Held (Target : in out Log);

private

   --  Each key, with the day it was last sent.
   package Key_Maps is new Ada.Containers.Indefinite_Ordered_Maps
     (String, Schedule_Dates.Day_Number);

   type Log is tagged limited record
      Path : Ada.Strings.Unbounded.Unbounded_String;
      Keys : Key_Maps.Map;
      Held_Key  : Ada.Strings.Unbounded.Unbounded_String;   --  "" when none
      Held_Name : Ada.Strings.Unbounded.Unbounded_String;
      Held_About : Ada.Strings.Unbounded.Unbounded_String;
   end record;

end Sent_Log;
