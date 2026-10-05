with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Strings.Fixed;
with Ada.Text_IO;

package body Sent_Log is

   use Ada.Strings.Unbounded;

   Separator : constant Character := ASCII.HT;

   function Default_Path return String is
     (Ada.Environment_Variables.Value ("HOME", ".") & "/.emailer/sent.log");

   procedure Open (Target : in out Log; Path : String) is
      use Ada.Text_IO;
      File : File_Type;
   begin
      Target.Path := To_Unbounded_String (Path);
      Target.Keys.Clear;
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
      if not Ada.Directories.Exists (Path) then
         return;
      end if;
      Open (File, In_File, Path);
      while not End_Of_File (File) loop
         declare
            Line : constant String := Get_Line (File);
            Tab  : constant Natural :=
              Ada.Strings.Fixed.Index (Line, (1 => Separator));
            Key  : constant String :=
              (if Tab = 0 then Line else Line (Line'First .. Tab - 1));
         begin
            if Key /= "" then
               Target.Keys.Include (Key);
            end if;
         end;
      end loop;
      Close (File);
   end Open;

   function Contains (Target : Log; Key : String) return Boolean is
     (Target.Keys.Contains (Key));

   procedure Add (Target : in out Log; Key : String) is
      use Ada.Text_IO;
      File : File_Type;
      Path : constant String := To_String (Target.Path);
   begin
      Target.Keys.Include (Key);
      if Ada.Directories.Exists (Path) then
         Open (File, Append_File, Path);
      else
         Create (File, Out_File, Path);
      end if;
      Put_Line (File, Key & Separator & "sent "
                & Ada.Calendar.Formatting.Image
                    (Ada.Calendar.Clock,
                     Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset));
      Close (File);
   end Add;

end Sent_Log;
