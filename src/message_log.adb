with Ada.Calendar.Formatting;
with Ada.Calendar.Time_Zones;
with Ada.Exceptions;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;
with Schedule_Dates;

package body Message_Log is

   LF : constant Character := ASCII.LF;

   Wanted : Boolean := False;
   Emails : Ada.Text_IO.File_Type;
   Texts  : Ada.Text_IO.File_Type;
   function Keeping return Boolean is (Wanted);

   function Stamp return String is
     (Ada.Calendar.Formatting.Image
        (Schedule_Dates.Now,
         Time_Zone => Ada.Calendar.Time_Zones.UTC_Time_Offset));

   --  Every line of Text, indented, so that none of them can be mistaken
   --  for the line that opens an entry. A body that ends with a newline
   --  does not get an empty indented line for the nothing after it.
   function Indented (Text : String) return String is
      Result : Unbounded_String;
      First  : Positive := Text'First;
   begin
      for I in Text'First .. Text'Last + 1 loop
         if I > Text'Last or else Text (I) = LF then
            if I > Text'Last and then First > Text'Last then
               null;   --  the nothing after a closing newline
            else
               Append (Result, "  " & Text (First .. I - 1) & LF);
            end if;
            First := I + 1;
         end if;
      end loop;
      return To_String (Result);
   end Indented;

   --  A word of the message written where markup is read: the three
   --  characters that would otherwise be taken as markup, named instead.
   --  The body is never put through this, because the markup in it is what
   --  the reader is meant to see.
   function Escaped (Text : String) return String is
      Result : Unbounded_String;
   begin
      for C of Text loop
         case C is
            when '&' => Append (Result, "&amp;");
            when '<' => Append (Result, "&lt;");
            when '>' => Append (Result, "&gt;");
            when others => Append (Result, C);
         end case;
      end loop;
      return To_String (Result);
   end Escaped;

   --  No <html>, <head> or <body>, and no closing tags for them: HTML5 says
   --  they may be left out, and leaving them out is what lets a run add to
   --  a page an earlier run started. A browser reads the result as one
   --  document either way.
   function Opening return String is
     ("<!DOCTYPE html>" & LF
      & "<meta charset=""utf-8"">" & LF
      & "<title>Messages the emailer sent</title>" & LF
      & "<style>" & LF
      & "  body { font: 15px/1.5 -apple-system, ""Helvetica Neue"", Arial,"
      & " sans-serif;" & LF
      & "         margin: 2em auto; max-width: 44em; padding: 0 1em;"
      & " color: #111; }" & LF
      & "  article { border-top: 1px solid #ccc; padding: 1.2em 0; }" & LF
      & "  article:first-of-type { border-top: 0; }" & LF
      & "  .when { font: 12px/1 ui-monospace, Menlo, monospace;"
      & " color: #666; }" & LF
      & "  .to { font-weight: 600; }" & LF
      & "  .subject { font-size: 1em; margin: .35em 0 .8em; }" & LF
      & "  .body { white-space: pre-wrap; }" & LF
      & "</style>" & LF & LF);

   function Email_Entry (Stamp : String; Address : String; Subject : String;
                         Body_Text : String) return String is
     ("<article>" & LF
      & "<p class=""when"">" & Stamp & "</p>" & LF
      & "<p class=""to"">To: " & Escaped (Address) & "</p>" & LF
      & "<h2 class=""subject"">" & Escaped (Subject) & "</h2>" & LF
      & "<div class=""body"">" & Body_Text & "</div>" & LF
      & "</article>" & LF & LF);

   function Text_Entry (Stamp : String; Number : String;
                        Body_Text : String) return String is
     (Stamp & " to " & Number & LF & Indented (Body_Text) & LF);

   --  Opened for appending, or created when it is not there yet. Append_File
   --  on a file that does not exist raises Name_Error, which is not an
   --  error here: the first run with --log is the one that makes the file.
   procedure Open_For_Adding (File : in out Ada.Text_IO.File_Type;
                              Path : String;
                              Made : out Boolean) is
   begin
      Made := False;
      begin
         Ada.Text_IO.Open (File, Ada.Text_IO.Append_File, Path);
      exception
         when Ada.Text_IO.Name_Error =>
            Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Path);
            Made := True;
      end;
   exception
      when E : others =>
         raise Log_Error with
           Path & ": " & Ada.Exceptions.Exception_Message (E);
   end Open_For_Adding;

   procedure Keep (Email_Path : String; Text_Path : String) is
      New_Page : Boolean;
      New_File : Boolean;
   begin
      Open_For_Adding (Emails, Email_Path, New_Page);
      if New_Page then
         Ada.Text_IO.Put (Emails, Opening);
         Ada.Text_IO.Flush (Emails);
      end if;
      begin
         Open_For_Adding (Texts, Text_Path, New_File);
      exception
         when others =>
            --  The first one opened, so close it again rather than leave a
            --  run half keeping.
            Ada.Text_IO.Close (Emails);
            raise;
      end;
      Wanted := True;
   end Keep;

   --  Written and flushed as it goes: the file is read while the program is
   --  still running, and a run that is killed has still sent what it sent.
   procedure Write (File : in out Ada.Text_IO.File_Type; What : String;
                    Path : String) is
   begin
      Ada.Text_IO.Put (File, What);
      Ada.Text_IO.Flush (File);
   exception
      when E : others =>
         --  Keeping the record is worth less than sending the messages, so
         --  this gives up on the record rather than on the run.
         Wanted := False;
         Ada.Text_IO.Put_Line
           (Stamp & "  stopped writing " & Path & ": "
            & Ada.Exceptions.Exception_Message (E));
         Ada.Text_IO.Flush;
   end Write;

   procedure Note_Email (Address : String; Subject : String;
                         Body_Text : String) is
   begin
      if Wanted then
         Write (Emails, Email_Entry (Stamp, Address, Subject, Body_Text),
                "the message log");
      end if;
   end Note_Email;

   procedure Note_Text (Number : String; Body_Text : String) is
   begin
      if Wanted then
         Write (Texts, Text_Entry (Stamp, Number, Body_Text),
                "the text log");
      end if;
   end Note_Text;

   procedure Close is
   begin
      Wanted := False;
      if Ada.Text_IO.Is_Open (Emails) then
         Ada.Text_IO.Close (Emails);
      end if;
      if Ada.Text_IO.Is_Open (Texts) then
         Ada.Text_IO.Close (Texts);
      end if;
   end Close;

end Message_Log;
