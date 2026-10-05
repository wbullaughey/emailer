--  Remembers which reminders have gone out, so a restart or the next
--  check of the schedule does not send them again. One line per reminder,
--  appended as soon as it is sent.

private with Ada.Containers.Indefinite_Ordered_Sets;
private with Ada.Strings.Unbounded;

package Sent_Log is

   type Log is tagged limited private;

   --  $HOME/.emailer/sent.log
   function Default_Path return String;

   --  Load Path, creating its directory if needed.
   procedure Open (Target : in out Log; Path : String);

   function Contains (Target : Log; Key : String) return Boolean;

   procedure Add (Target : in out Log; Key : String);

private

   package Key_Sets is new Ada.Containers.Indefinite_Ordered_Sets (String);

   type Log is tagged limited record
      Path : Ada.Strings.Unbounded.Unbounded_String;
      Keys : Key_Sets.Set;
   end record;

end Sent_Log;
