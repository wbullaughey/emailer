--  Columns as they are written in the Options tabs: letters or a number.

with Ada_Lib.Sheet;

package Sheet_Columns is

   --  "C" => 3, "aa" => 27, "7" => 7. Raises Ada_Lib.Sheet.Sheet_Error if
   --  it is neither, or is past the last column, ZZZ.
   function To_Column
     (Designation : String) return Ada_Lib.Sheet.Column_Type;

end Sheet_Columns;
