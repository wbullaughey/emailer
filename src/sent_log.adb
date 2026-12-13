with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones;
with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Strings.Fixed;
with Ada.Text_IO;

package body Sent_Log is

   use Ada.Strings.Unbounded;

   Separator : constant Character := ASCII.HT;

   function Default_Path return String is
     (Ada.Environment_Variables.Value ("HOME", ".") & "/.emailer/sent.log");

   --  Text with tabs and line breaks made spaces, so a name or job typed
   --  with one in the sheet cannot split a line of the file.
   function On_One_Line (Text : String) return String is
      Result : String := Text;
   begin
      for C of Result loop
         if Ada.Characters.Handling.Is_Control (C) then
            C := ' ';
         end if;
      end loop;
      return Result;
   end On_One_Line;

   --  Whether Line starts with a time such as "2026-12-12 13:00:06" and a
   --  tab. Earlier versions put the key there instead.
   function Starts_With_Time (Line : String) return Boolean is
      Pattern : constant String := "0000-00-00 00:00:00" & Separator;
   begin
      return Line'Length >= Pattern'Length
        and then (for all I in Pattern'Range =>
                    (if Pattern (I) = '0'
                     then Line (Line'First + I - Pattern'First) in '0' .. '9'
                     else Line (Line'First + I - Pattern'First)
                            = Pattern (I)));
   end Starts_With_Time;

   --  The key on a line of the file: the last field, or the first one when
   --  an earlier version wrote the line.
   function Key_Of (Line : String) return String is
      Tab : constant Natural := Ada.Strings.Fixed.Index
        (Line, (1 => Separator),
         Going => (if Starts_With_Time (Line) then Ada.Strings.Backward
                   else Ada.Strings.Forward));
   begin
      if Tab = 0 then
         return Line;
      elsif Starts_With_Time (Line) then
         return Line (Tab + 1 .. Line'Last);
      else
         return Line (Line'First .. Tab - 1);
      end if;
   end Key_Of;

   --  The day on a line of the file, or long ago when it has none.
   function Day_Of (Line : String) return Schedule_Dates.Day_Number is
      Length  : constant := 10;   --  of "2026-12-12"
      Old     : constant String := Separator & "sent ";
      At_Sent : constant Natural := Ada.Strings.Fixed.Index (Line, Old);
      First   : constant Natural :=
        (if Starts_With_Time (Line) then Line'First
         elsif At_Sent > 0 then At_Sent + Old'Length
         else 0);
      Valid   : Boolean := False;
      Day     : Schedule_Dates.Day_Number := Schedule_Dates.Day_Number'First;
   begin
      if First > 0 and then First + Length - 1 <= Line'Last then
         Schedule_Dates.Parse
           (Line (First .. First + Length - 1), Valid, Day);
      end if;
      return (if Valid then Day else Schedule_Dates.Day_Number'First);
   end Day_Of;

   --  What comes between the key and the phone number, which starts with a
   --  plus, on the line of a message sent as a text: alone or with an email.
   Text_Mark : constant String := "|text|";
   Both_Mark : constant String := "|email+text|";

   --  Remember Key, and what it stands for when it ends in a mark and number.
   procedure Include
     (Target : in out Log; Key : String; Day : Schedule_Dates.Day_Number)
   is
      use Ada.Strings;
      At_Text : constant Natural :=
        Fixed.Index (Key, Text_Mark & "+", Going => Backward);
      At_Both : constant Natural :=
        Fixed.Index (Key, Both_Mark & "+", Going => Backward);
   begin
      Target.Keys.Include (Key, Day);
      if At_Both > 0 then
         Target.Keys.Include (Key (Key'First .. At_Both - 1), Day);
         Include (Target, Key (Key'First .. At_Both - 1) & Text_Mark
                  & Key (At_Both + Both_Mark'Length .. Key'Last), Day);
      elsif At_Text > 0 then
         --  Without the number, as Dynamic schedules look it up.
         Target.Keys.Include (Key (Key'First .. At_Text - 1) & "|text", Day);
      end if;
   end Include;

   procedure Open (Target : in out Log; Path : String) is
      use Ada.Text_IO;
      File : File_Type;
   begin
      Target.Path := To_Unbounded_String (Path);
      Target.Keys.Clear;
      Ada.Directories.Create_Path
        (Ada.Directories.Containing_Directory (Path));
      if not Ada.Directories.Exists (Path) then
         return;
      end if;
      Open (File, In_File, Path);
      while not End_Of_File (File) loop
         declare
            Line : constant String := Get_Line (File);
            Key  : constant String := Key_Of (Line);
         begin
            if Key /= "" then
               Include (Target, Key, Day_Of (Line));
            end if;
         end;
      end loop;
      Close (File);
   end Open;

   function Contains (Target : Log; Key : String) return Boolean is
     (Target.Keys.Contains (On_One_Line (Key)));

   function Sent_Since
     (Target : Log; Key : String; Day : Schedule_Dates.Day_Number)
      return Boolean is
     (Contains (Target, Key)
      and then Target.Keys.Element (On_One_Line (Key)) >= Day);

   procedure Write_Line (Target : Log; Key, Name, About : String) is
      use Ada.Text_IO;
      File : File_Type;
      Path : constant String := To_String (Target.Path);
   begin
      if Ada.Directories.Exists (Path) then
         Open (File, Append_File, Path);
      else
         Create (File, Out_File, Path);
      end if;
      Put_Line (File,
                Ada.Calendar.Formatting.Image
                  (Ada.Calendar.Clock,
                   Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset)
                & Separator & (if Name = "" then "-" else On_One_Line (Name))
                & Separator & (if About = "" then "-" else On_One_Line (About))
                & Separator & On_One_Line (Key));
      Close (File);
   end Write_Line;

   procedure Add
     (Target : in out Log; Key : String; Name, About : String := "") is
   begin
      Include (Target, On_One_Line (Key), Schedule_Dates.Today);
      Write_Line (Target, Key, Name, About);
   end Add;

   procedure Add_Email (Target : in out Log; Key, Name, About : String) is
   begin
      Write_Held (Target);
      Include (Target, On_One_Line (Key), Schedule_Dates.Today);
      Target.Held_Key := To_Unbounded_String (Key);
      Target.Held_Name := To_Unbounded_String (Name);
      Target.Held_About := To_Unbounded_String (About);
   end Add_Email;

   procedure Add_Text
     (Target : in out Log; Key, Phone, Name, About : String) is
   begin
      if Target.Held_Key = Key then
         Target.Held_Key := Null_Unbounded_String;
         Add (Target, Key & Both_Mark & Phone, Name, About);
      else
         Add (Target, Key & Text_Mark & Phone, Name, About);
      end if;
   end Add_Text;

   procedure Write_Held (Target : in out Log) is
      Key : constant String := To_String (Target.Held_Key);
   begin
      if Key /= "" then
         Target.Held_Key := Null_Unbounded_String;
         Write_Line (Target, Key, To_String (Target.Held_Name),
                     To_String (Target.Held_About));
      end if;
   end Write_Held;

end Sent_Log;
