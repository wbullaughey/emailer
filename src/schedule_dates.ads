--  Calendar dates as whole day numbers, and reading them from sheet cells.

package Schedule_Dates is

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
   procedure Parse (Value : String; Valid : out Boolean; Date : out Day_Number);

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
   function Long_Image (Date : Day_Number) return String;  --  Sunday, September 20, 2026
   function Short_Image (Date : Day_Number) return String; --  Sun Sep 20

end Schedule_Dates;
