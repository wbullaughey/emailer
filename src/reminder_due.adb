package body Reminder_Due is

   use type Schedule_Dates.Day_Number;

   function Minutes_Until (Date  : Day_Number; Time : Minute_Number;
                           Today : Day_Number; Now  : Minute_Number)
      return Integer is
     (Integer (Date - Today) * 24 * 60 + Integer (Time) - Integer (Now));

   function Is_Over (Date     : Day_Number; Time : Minute_Number;
                     Has_Time : Boolean;
                     Today    : Day_Number; Now  : Minute_Number)
      return Boolean is
     (Date < Today
      or else (Date = Today and then Has_Time and then Now >= Time));

   function Within_Days (Date  : Day_Number; Day   : Day_Number;
                         Ahead : Integer;    After : Integer := -1)
      return Boolean
   is
      Away : constant Integer := Integer (Date - Day);
   begin
      return Away <= Ahead and then Away > After;
   end Within_Days;

   function Days_Reminder_Due (Date : Day_Number; Day : Day_Number;
                               Days_Before : Natural) return Boolean is
     (Days_Before > 0 and then Within_Days (Date, Day, Days_Before));

   function Hours_Reminder_Due (Date     : Day_Number; Time : Minute_Number;
                                Has_Time : Boolean;
                                Today    : Day_Number; Now  : Minute_Number;
                                Hours_Before : Natural) return Boolean is
   begin
      if Hours_Before = 0 or else not Has_Time then
         return False;
      end if;
      declare
         Minutes : constant Integer :=
           Minutes_Until (Date, Time, Today, Now);
      begin
         return Minutes >= 0 and then Minutes <= Hours_Before * 60;
      end;
   end Hours_Reminder_Due;

end Reminder_Due;
