with Ada.Strings.Fixed;

package body Sheet_Columns is

   function To_Column
     (Designation : String) return Ada_Lib.Sheet.Column_Type
   is
      Trimmed : constant String :=
        Ada.Strings.Fixed.Trim (Designation, Ada.Strings.Both);
   begin
      if Trimmed'Length in 1 .. 5
        and then (for all C of Trimmed => C in '0' .. '9')
        and then Natural'Value (Trimmed) in Ada_Lib.Sheet.Column_Type
      then
         return Natural'Value (Trimmed);
      end if;
      return Ada_Lib.Sheet.To_Column (Trimmed);
   exception
      when Ada_Lib.Sheet.Sheet_Error =>
         raise Ada_Lib.Sheet.Sheet_Error with
           "invalid column """ & Designation & """ (use a letter or number)";
   end To_Column;

end Sheet_Columns;
