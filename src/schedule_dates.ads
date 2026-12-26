--  Calendar dates as whole day numbers, and reading them from sheet cells.

with Ada.Calendar;

package Schedule_Dates is

   --  What the program takes now to be: the clock, moved on by Days whole
   --  days and by Time within the day, either of them negative to go back.
   --  Both zero, which is how it starts, is the clock itself.
   --
   --  This is for trying a schedule out against dates that have not come:
   --  everything here that asks what day or what time it is goes through the
   --  one offset, so a single call moves the program's whole idea of when it
   --  is, and nothing else in the program has to know.
   procedure Set_Now_Offset (Days : Integer; Time : Duration);

   --  The date and time now, as the offset leaves it, for stamping a line of
   --  a log: the stamp and the dates the program works from then say the same
   --  thing, and a log the program reads back is read as it was written.
   function Now return Ada.Calendar.Time;

   --  Days since 1970-01-01.
   type Day_Number is new Integer;

   function From_Civil (Year, Month, Day : Integer) return Day_Number;
   procedure To_Civil
     (Date : Day_Number; Year : out Integer; Month, Day : out Integer);

   --  Today in the local time zone.
   function Today return Day_Number;

   --  Accepts a Google Sheets serial date ("46285", "46285.5"), or text
   --  in the forms 2026-09-20, 9/20/2026 and 9/20/26. Anything else, or a
   --  date outside 1990 .. 2200, sets Valid to False.
   procedure Parse
     (Value : String; Valid : out Boolean; Date : out Day_Number);

   --  Minutes since midnight.
   subtype Minute_Number is Natural range 0 .. 24 * 60 - 1;

   --  The time now in the local time zone.
   function Time_Now return Minute_Number;

   --  Accepts the time of a Google Sheets serial date, which is a fraction
   --  of a day ("0.75", "46285.75"), or text in the forms 19:00, 7:00 PM,
   --  7 pm and 7:00 p.m. Anything else sets Valid to False.
   procedure Parse_Time
     (Value : String; Valid : out Boolean; Time : out Minute_Number);

   function Time_Image (Time : Minute_Number) return String;   --  7:00 PM

   --  Days of the week, counted from Sunday = 0.
   type Weekday_Number is range 0 .. 6;

   --  Accepts an English day name in any case, in full or cut short to
   --  three letters or more ("Saturday", "sat", "Tues"). Anything else sets
   --  Valid to False.
   procedure Parse_Weekday
     (Value : String; Valid : out Boolean; Day : out Weekday_Number);

   --  The first Day on or after From.
   function Next_Weekday
     (Day : Weekday_Number; From : Day_Number) return Day_Number;

   function Iso_Image (Date : Day_Number) return String;   --  2026-09-20
   --  Long_Image: Sunday, September 20, 2026
   function Long_Image (Date : Day_Number) return String;
   function Short_Image (Date : Day_Number) return String; --  Sun Sep 20

end Schedule_Dates;
