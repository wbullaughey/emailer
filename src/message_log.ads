--  A copy of every message the program sends, written to a file for
--  reading afterwards. --log on the command line turns it on; without it
--  nothing here writes anything.
--
--  Two files, because an email and a text are not the same thing and
--  reading a file of one kind is the point: message.log takes the emails,
--  with the address, the subject and the body; text.log takes the texts,
--  with the number and the body. Both carry the time the message was sent.
--
--  This is not the console log, which the Options tab's LOG row places and
--  which says what the program did. This is what was sent, in the words the
--  reader got. Nor is it the sent log, which records that a reminder went
--  so the next run does not send it again, and holds no wording at all.
--
--  A message is written when it has gone, not when it was composed: mail
--  held for a batch is written as the batch succeeds, message by message,
--  so a message refused by the server is not in the file. The file is
--  therefore what was sent and not what was meant to be.

package Message_Log is

   --  Start keeping the two files, and say where they go. Until this is
   --  called nothing is written, so a run without --log costs nothing.
   --  Both files are appended to, so a run adds to what earlier runs sent.
   --  Raises Log_Error if either cannot be opened, which is a reason to
   --  stop before sending rather than to find out message by message.
   procedure Keep (Email_Path : String; Text_Path : String);

   Log_Error : exception;

   --  Whether Keep was called and the files are open.
   function Keeping return Boolean;

   --  One message of each kind, stamped with the time it is called. Does
   --  nothing at all when --log was not given, which is why the senders can
   --  call them without asking first.
   --
   --  Neither raises. A log that cannot be written must not stop the
   --  sending it is a record of, so a write that fails turns the keeping
   --  off and says so once, in a line of its own shaped like the program's
   --  other lines: the time, two spaces, and what happened.
   procedure Note_Email (Address : String; Subject : String;
                         Body_Text : String);
   procedure Note_Text (Number : String; Body_Text : String);

   --  Stop writing and close both files. Keeping is False afterwards.
   procedure Close;

   --  What one entry looks like in its file. The body is indented by two
   --  spaces and the first line is not, so no line of a message can be read
   --  as the start of another entry, whatever a template puts in it. Both
   --  end with a blank line, which separates one entry from the next.
   --
   --  Exposed for the tests, which hold them to that shape.
   function Email_Entry (Stamp : String; Address : String; Subject : String;
                         Body_Text : String) return String;
   function Text_Entry (Stamp : String; Number : String;
                        Body_Text : String) return String;

   --  The time an entry is stamped with: the program's own clock, so
   --  --date-offset and --time-offset move it as they move everything else.
   function Stamp return String;

end Message_Log;
