--  When a reminder is due: the arithmetic behind DAYS_BEFORE, HOURS_BEFORE
--  and UNASSIGNED_EARLY_DAYS, with every input a parameter and no state of
--  its own.
--
--  It is kept out of the program proper because it is the part worth trying
--  on its own: at any date and time, and for any value of the three
--  settings, without a spreadsheet to read them from or a clock to wait for.
--  Test_Emailer does exactly that.
--
--  Nothing here knows about dry runs. Whether a run is previewing a message
--  -- showing it as it will read on the day it goes out, rather than asking
--  what is due at this moment -- is the caller's business, and the caller
--  settles it in the one place where it works out which day it is judging
--  from. These functions only ever answer honestly about the day and time
--  they are given.

with Schedule_Dates;

package Reminder_Due is

   subtype Day_Number    is Schedule_Dates.Day_Number;
   subtype Minute_Number is Schedule_Dates.Minute_Number;

   --  Minutes from Now on Today until Time on Date; negative once it has
   --  started. A day counts as 24 * 60 minutes: a clock change makes one day
   --  of the year an hour out, which is better than being an hour out on the
   --  other 364 by reckoning in seconds from some epoch.
   function Minutes_Until (Date  : Day_Number; Time : Minute_Number;
                           Today : Day_Number; Now  : Minute_Number)
      return Integer;

   --  Whether the event on Date has been and gone. An event written without
   --  a time of its own is over when its day is.
   function Is_Over (Date     : Day_Number; Time : Minute_Number;
                     Has_Time : Boolean;
                     Today    : Day_Number; Now  : Minute_Number)
      return Boolean;

   --  Whether Date falls in the window that opens Ahead days before it and
   --  closes once it is nearer than After days:  Ahead >= Date - Day > After.
   --
   --  Day is the day being judged from, which is today for a run asking what
   --  is due now. After is -1 for a window that stays open through the day
   --  itself, which is the usual case, and the lead of the next window where
   --  two run one behind the other: the early warning closes where the
   --  DAYS_BEFORE notice opens, so that one date is not announced twice.
   function Within_Days (Date  : Day_Number; Day   : Day_Number;
                         Ahead : Integer;    After : Integer := -1)
      return Boolean;

   --  The DAYS_BEFORE reminder: due while the date is within Days_Before
   --  days of Day and has not passed. Zero sends none.
   function Days_Reminder_Due (Date : Day_Number; Day : Day_Number;
                               Days_Before : Natural) return Boolean;

   --  The HOURS_BEFORE reminder: due once the event itself is within
   --  Hours_Before hours and has not started. Zero sends none, and a date
   --  written with no time has nothing to count back from, so it can have
   --  the days reminder only.
   function Hours_Reminder_Due (Date     : Day_Number; Time : Minute_Number;
                                Has_Time : Boolean;
                                Today    : Day_Number; Now  : Minute_Number;
                                Hours_Before : Natural) return Boolean;

end Reminder_Due;
