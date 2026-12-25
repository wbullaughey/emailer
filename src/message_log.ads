--  A copy of every message the program sends, written to a file for
--  reading afterwards. --log on the command line turns it on; without it
--  nothing here writes anything.
--
--  Two files, because an email and a text are not the same thing and
--  reading a file of one kind is the point: message.html takes the emails,
--  with the address, the subject and the body; text.log takes the texts,
--  with the number and the body. Both carry the time the message was sent.
--
--  The emails go in an HTML page because that is what they are. A reminder
--  holds <a href="..."> and is sent as text/html, so a reader opening
--  message.html in a browser sees what the person who got it saw, link and
--  all, instead of the markup. Each message is one <article>, which the
--  page's own style rules put a rule and a space between.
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

   --  What the page says before the first message: the doctype, the title
   --  and the style rules that separate one entry from the next. Written
   --  only when the file is made, so a run that adds to a page does not say
   --  it twice. The closing </body> and </html> are not written at all,
   --  which HTML5 allows and which is what lets a page be added to: a file
   --  closed off could not be.
   function Opening return String;

   --  What one entry looks like in its file.
   --
   --  An email is an <article>: the time, the address and the subject, then
   --  the body as it was sent. The address and the subject are escaped,
   --  being words rather than markup, and the body is not, since the markup
   --  in it is the point. The body sits in a block styled white-space:
   --  pre-wrap, so the newlines a template wrote are the line breaks shown,
   --  without a <br> having to be put in anywhere.
   --
   --  A text is a plain line: the time and the number, then the body
   --  indented by two spaces, so that no line of a message can be read as
   --  the start of another entry.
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
