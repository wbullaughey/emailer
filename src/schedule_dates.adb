with Ada.Calendar;
with Ada.Characters.Handling;
with Ada.Strings.Fixed;

package body Schedule_Dates is

   --  Google Sheets serial day 25569 is 1970-01-01.
   Serial_Of_Epoch : constant := 25_569;

   --  Howard Hinnant's days_from_civil, for years after 0.
   function From_Civil (Year, Month, Day : Integer) return Day_Number is
      Y   : constant Integer := (if Month <= 2 then Year - 1 else Year);
      Era : constant Integer := Y / 400;
      Yoe : constant Integer := Y - Era * 400;
      Doy : constant Integer :=
        (153 * (if Month > 2 then Month - 3 else Month + 9) + 2) / 5 + Day - 1;
      Doe : constant Integer := Yoe * 365 + Yoe / 4 - Yoe / 100 + Doy;
   begin
      return Day_Number (Era * 146_097 + Doe - 719_468);
   end From_Civil;

   procedure To_Civil
     (Date : Day_Number; Year : out Integer; Month, Day : out Integer)
   is
      Z   : constant Integer := Integer (Date) + 719_468;
      Era : constant Integer := Z / 146_097;
      Doe : constant Integer := Z - Era * 146_097;
      Yoe : constant Integer :=
        (Doe - Doe / 1460 + Doe / 36_524 - Doe / 146_096) / 365;
      Doy : constant Integer := Doe - (365 * Yoe + Yoe / 4 - Yoe / 100);
      Mp  : constant Integer := (5 * Doy + 2) / 153;
   begin
      Day := Doy - (153 * Mp + 2) / 5 + 1;
      Month := (if Mp < 10 then Mp + 3 else Mp - 9);
      Year := Yoe + Era * 400 + (if Month <= 2 then 1 else 0);
   end To_Civil;

   function Today return Day_Number is
      Year    : Ada.Calendar.Year_Number;
      Month   : Ada.Calendar.Month_Number;
      Day     : Ada.Calendar.Day_Number;
      Seconds : Ada.Calendar.Day_Duration;
   begin
      Ada.Calendar.Split (Ada.Calendar.Clock, Year, Month, Day, Seconds);
      return From_Civil (Year, Month, Day);
   end Today;

   --  1970-01-01 was a Thursday.
   function Weekday_Of (Date : Day_Number) return Weekday_Number is
     (Weekday_Number ((Integer (Date) + 4) mod 7));

   procedure Parse_Weekday
     (Value : String; Valid : out Boolean; Day : out Weekday_Number)
   is
      Text : constant String := Ada.Characters.Handling.To_Lower
        (Ada.Strings.Fixed.Trim (Value, Ada.Strings.Both));

      function Full_Name (N : Weekday_Number) return String is
        (case N is
            when 0 => "sunday", when 1 => "monday", when 2 => "tuesday",
            when 3 => "wednesday", when 4 => "thursday", when 5 => "friday",
            when 6 => "saturday");
   begin
      Valid := False;
      Day := 0;
      if Text'Length < 3 then
         return;
      end if;
      for N in Weekday_Number loop
         if Ada.Strings.Fixed.Index (Full_Name (N), Text) = 1 then
            Valid := True;
            Day := N;
            return;
         end if;
      end loop;
   end Parse_Weekday;

   function Next_Weekday
     (Day : Weekday_Number; From : Day_Number) return Day_Number is
     (From + Day_Number ((Integer (Day) - Integer (Weekday_Of (From))) mod 7));

   function Days_In_Month (Year, Month : Integer) return Integer is
     (case Month is
         when 4 | 6 | 9 | 11 => 30,
         when 2 => (if (Year mod 4 = 0 and Year mod 100 /= 0)
                       or Year mod 400 = 0 then 29 else 28),
         when others => 31);

   procedure Parse (Value : String; Valid : out Boolean; Date : out Day_Number)
   is
      Text : constant String := Ada.Strings.Fixed.Trim (Value, Ada.Strings.Both);

      --  Up to three runs of digits separated by Separator, then nothing
      --  (or, for ISO dates, a time after a space or 'T').
      Parts : array (1 .. 3) of Integer := (others => -1);

      function Split (Separator : Character) return Boolean is
         Part : Positive := 1;
         Seen : Natural := 0;
      begin
         Parts := (others => 0);
         for I in Text'Range loop
            declare
               C : constant Character := Text (I);
            begin
               if C in '0' .. '9' then
                  if Seen >= 4 then
                     return False;
                  end if;
                  Parts (Part) :=
                    Parts (Part) * 10 + Character'Pos (C) - Character'Pos ('0');
                  Seen := Seen + 1;
               elsif C = Separator and then Part < 3 and then Seen > 0 then
                  Part := Part + 1;
                  Seen := 0;
               elsif C in ' ' | 'T' and then Separator = '-'
                 and then Part = 3 and then Seen > 0
               then
                  exit;
               else
                  return False;
               end if;
            end;
         end loop;
         return Part = 3 and then Seen > 0;
      end Split;

      procedure Accept_Civil (Year, Month, Day : Integer) is
      begin
         if Year in 1990 .. 2200 and then Month in 1 .. 12
           and then Day in 1 .. Days_In_Month (Year, Month)
         then
            Date := From_Civil (Year, Month, Day);
            Valid := True;
         end if;
      end Accept_Civil;
   begin
      Valid := False;
      Date := 0;
      if Text = "" then
         return;
      end if;

      if (for all C of Text => C in '0' .. '9' | '.')
        and then Text (Text'First) /= '.'
      then
         declare
            Dot   : constant Natural := Ada.Strings.Fixed.Index (Text, ".");
            Whole : constant String :=
              (if Dot = 0 then Text else Text (Text'First .. Dot - 1));
         begin
            if Whole'Length in 1 .. 6 then
               declare
                  Candidate : constant Day_Number :=
                    Day_Number (Integer'Value (Whole) - Serial_Of_Epoch);
                  Y, M, D   : Integer;
               begin
                  To_Civil (Candidate, Y, M, D);
                  Accept_Civil (Y, M, D);
               end;
            end if;
         end;
      elsif Split ('-') then
         Accept_Civil (Parts (1), Parts (2), Parts (3));
      elsif Split ('/') then
         Accept_Civil ((if Parts (3) < 100 then 2000 + Parts (3) else Parts (3)),
                       Parts (1), Parts (2));
      end if;
   end Parse;

   function Pad (N, Width : Natural) return String is
      Image : constant String :=
        Ada.Strings.Fixed.Trim (Natural'Image (N), Ada.Strings.Left);
   begin
      return (1 .. Width - Integer'Min (Width, Image'Length) => '0') & Image;
   end Pad;

   function Iso_Image (Date : Day_Number) return String is
      Y, M, D : Integer;
   begin
      To_Civil (Date, Y, M, D);
      return Pad (Y, 4) & "-" & Pad (M, 2) & "-" & Pad (D, 2);
   end Iso_Image;

   function Long_Image (Date : Day_Number) return String is
      function Weekday (N : Natural) return String is
        (case N is
            when 0 => "Sunday", when 1 => "Monday", when 2 => "Tuesday",
            when 3 => "Wednesday", when 4 => "Thursday", when 5 => "Friday",
            when others => "Saturday");
      function Month_Name (N : Integer) return String is
        (case N is
            when 1 => "January", when 2 => "February", when 3 => "March",
            when 4 => "April", when 5 => "May", when 6 => "June",
            when 7 => "July", when 8 => "August", when 9 => "September",
            when 10 => "October", when 11 => "November",
            when others => "December");
      Y, M, D : Integer;
   begin
      To_Civil (Date, Y, M, D);
      return Weekday ((Integer (Date) + 4) mod 7) & ", "
        & Month_Name (M) & " " & Pad (D, 1) & ", " & Pad (Y, 4);
   end Long_Image;

   function Short_Image (Date : Day_Number) return String is
      function Weekday (N : Natural) return String is
        (case N is
            when 0 => "Sun", when 1 => "Mon", when 2 => "Tue",
            when 3 => "Wed", when 4 => "Thu", when 5 => "Fri",
            when others => "Sat");
      function Month_Name (N : Integer) return String is
        (case N is
            when 1 => "Jan", when 2 => "Feb", when 3 => "Mar",
            when 4 => "Apr", when 5 => "May", when 6 => "Jun",
            when 7 => "Jul", when 8 => "Aug", when 9 => "Sep",
            when 10 => "Oct", when 11 => "Nov",
            when others => "Dec");
      Y, M, D : Integer;
   begin
      To_Civil (Date, Y, M, D);
      return Weekday ((Integer (Date) + 4) mod 7) & " " & Month_Name (M)
        & " " & Pad (D, 1);
   end Short_Image;

end Schedule_Dates;
