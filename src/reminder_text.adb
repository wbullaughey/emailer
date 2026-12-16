with Ada.Strings.Fixed;
with Ada_Lib.Directory;

package body Reminder_Text is

   use Ada.Strings.Unbounded;

   LF : constant Character := ASCII.LF;

   function Default_Template return Template is
     ((Subject   => To_Unbounded_String ("Reminder: {date}"),
       Body_Text => To_Unbounded_String
         ("Hello {name}," & LF & LF
          & "This is a reminder that you are scheduled for {date} ({when})."
          & LF)));

   function Default_Job_Template return Template is
     ((Subject   => To_Unbounded_String ("Reminder: {job} on {date}"),
       Body_Text => To_Unbounded_String
         ("Hello {name}," & LF & LF
          & "This is a reminder that you are scheduled for {job} on {date}"
          & " ({when})." & LF & LF & "{description}" & LF)));

   function Default_Event_Template (With_Tab : Boolean) return Template is
     ((Subject   => To_Unbounded_String
         ("Reminder: {description} on {date} at {time}"),
       Body_Text => To_Unbounded_String
         ("Hello {name}," & LF & LF
          & "This is a reminder that you are scheduled for "
          & (if With_Tab then "{tab} at " else "")
          & "a special event ({when})." & LF & LF
          & "{description}" & LF & "{date} at {time}" & LF)));

   function Default_Event_Text (With_Tab : Boolean) return Template is
     ((Subject   => Null_Unbounded_String,
       Body_Text => To_Unbounded_String
         ("You are scheduled for " & (if With_Tab then "{tab} at " else "")
          & "a special event: {description},"
          & " {short} at {time}. Reply STOP to stop texts.")));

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
                    Body_Text => To_Unbounded_String (Content));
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
      Time        : String := "") return String
   is
      Days_Image : constant String :=
        Ada.Strings.Fixed.Trim (Natural'Image (Days_Until), Ada.Strings.Left);
      When_Text  : constant String :=
        (case Days_Until is
            when 0 => "today",
            when 1 => "tomorrow",
            when others => "in " & Days_Image & " days");
      Result     : Unbounded_String;
      I          : Natural := Pattern'First;

      function At_Word (Word : String) return Boolean is
        (I + Word'Length - 1 <= Pattern'Last
         and then Pattern (I .. I + Word'Length - 1) = Word);

      procedure Replace (Word, Value : String) is
      begin
         Append (Result, Value);
         I := I + Word'Length;
      end Replace;
   begin
      while I <= Pattern'Last loop
         if At_Word ("{name}") then
            Replace ("{name}", Name);
         elsif At_Word ("{email}") then
            Replace ("{email}", Email);
         elsif At_Word ("{date}") then
            Replace ("{date}", Date_Text);
         elsif At_Word ("{when}") then
            Replace ("{when}", When_Text);
         elsif At_Word ("{days}") then
            Replace ("{days}", Days_Image);
         elsif At_Word ("{tab}") then
            Replace ("{tab}", Tab);
         elsif At_Word ("{short}") then
            Replace ("{short}", Short_Date);
         elsif At_Word ("{job}") then
            Replace ("{job}", Job);
         elsif At_Word ("{description}") then
            Replace ("{description}", Description);
         elsif At_Word ("{time}") then
            Replace ("{time}", Time);
         else
            Append (Result, Pattern (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (Result);
   end Fill;

end Reminder_Text;
