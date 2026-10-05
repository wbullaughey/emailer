with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

package body Json_Lite is

   Hex_Digits : constant String := "0123456789abcdef";

   function Parse (Text : String) return Document is
      Doc : Document;
      Pos : Natural := Text'First;

      procedure Fail (Message : String) with No_Return is
      begin
         raise Json_Error with
           Message & " at offset" & Natural'Image (Pos - Text'First);
      end Fail;

      function Peek return Character is
        (if Pos <= Text'Last then Text (Pos) else ASCII.NUL);

      procedure Skip_Space is
      begin
         while Pos <= Text'Last
           and then Text (Pos) in ' ' | ASCII.HT | ASCII.LF | ASCII.CR
         loop
            Pos := Pos + 1;
         end loop;
      end Skip_Space;

      procedure Expect (C : Character) is
      begin
         if Peek /= C then
            Fail ("expected '" & C & "'");
         end if;
         Pos := Pos + 1;
      end Expect;

      procedure Append_Utf8 (Target : in out Unbounded_String; Code : Natural)
      is
         function Char (N : Natural) return Character is (Character'Val (N));
      begin
         if Code < 16#80# then
            Append (Target, Char (Code));
         elsif Code < 16#800# then
            Append (Target, Char (16#C0# + Code / 64));
            Append (Target, Char (16#80# + Code mod 64));
         elsif Code < 16#10000# then
            Append (Target, Char (16#E0# + Code / 4096));
            Append (Target, Char (16#80# + Code / 64 mod 64));
            Append (Target, Char (16#80# + Code mod 64));
         else
            Append (Target, Char (16#F0# + Code / 262144));
            Append (Target, Char (16#80# + Code / 4096 mod 64));
            Append (Target, Char (16#80# + Code / 64 mod 64));
            Append (Target, Char (16#80# + Code mod 64));
         end if;
      end Append_Utf8;

      function Hex4 return Natural is
         Result : Natural := 0;
      begin
         for I in 1 .. 4 loop
            declare
               C : constant Character := Peek;
            begin
               Result := Result * 16;
               case C is
                  when '0' .. '9' =>
                     Result := Result + Character'Pos (C) - Character'Pos ('0');
                  when 'a' .. 'f' =>
                     Result := Result + Character'Pos (C) - Character'Pos ('a')
                       + 10;
                  when 'A' .. 'F' =>
                     Result := Result + Character'Pos (C) - Character'Pos ('A')
                       + 10;
                  when others =>
                     Fail ("bad \u escape");
               end case;
               Pos := Pos + 1;
            end;
         end loop;
         return Result;
      end Hex4;

      function Parse_String return Unbounded_String is
         Result : Unbounded_String;
      begin
         Expect ('"');
         loop
            if Pos > Text'Last then
               Fail ("unterminated string");
            end if;
            declare
               C : constant Character := Text (Pos);
            begin
               Pos := Pos + 1;
               exit when C = '"';
               if C /= '\' then
                  Append (Result, C);
               else
                  declare
                     E : constant Character := Peek;
                  begin
                     Pos := Pos + 1;
                     case E is
                        when '"' | '\' | '/' => Append (Result, E);
                        when 'b' => Append (Result, ASCII.BS);
                        when 'f' => Append (Result, ASCII.FF);
                        when 'n' => Append (Result, ASCII.LF);
                        when 'r' => Append (Result, ASCII.CR);
                        when 't' => Append (Result, ASCII.HT);
                        when 'u' =>
                           declare
                              Code : Natural := Hex4;
                           begin
                              if Code in 16#D800# .. 16#DBFF#
                                and then Peek = '\'
                                and then Pos + 1 <= Text'Last
                                and then Text (Pos + 1) = 'u'
                              then
                                 Pos := Pos + 2;
                                 declare
                                    Low : constant Natural := Hex4;
                                 begin
                                    Code := 16#10000#
                                      + (Code - 16#D800#) * 1024
                                      + (Low - 16#DC00#);
                                 end;
                              end if;
                              Append_Utf8 (Result, Code);
                           end;
                        when others =>
                           Fail ("bad escape");
                     end case;
                  end;
               end if;
            end;
         end loop;
         return Result;
      end Parse_String;

      function New_Node (Kind : Value_Kind; Value : String := "") return Node
      is
      begin
         Doc.Nodes.Append
           (Node_Record'(Kind => Kind, Text => To_Unbounded_String (Value),
             others => <>));
         return Doc.Nodes.Last_Index;
      end New_Node;

      function Parse_Value return Node;

      function Parse_Array return Node is
         Result   : constant Node := New_Node (Array_Value);
         Children : Node_Lists.Vector;
      begin
         Expect ('[');
         Skip_Space;
         if Peek = ']' then
            Pos := Pos + 1;
         else
            loop
               Children.Append (Parse_Value);
               Skip_Space;
               exit when Peek = ']';
               Expect (',');
            end loop;
            Pos := Pos + 1;
         end if;
         Doc.Nodes (Result).Children := Children;
         return Result;
      end Parse_Array;

      function Parse_Object return Node is
         Result   : constant Node := New_Node (Object_Value);
         Children : Node_Lists.Vector;
      begin
         Expect ('{');
         Skip_Space;
         if Peek = '}' then
            Pos := Pos + 1;
         else
            loop
               Skip_Space;
               declare
                  Key : constant Unbounded_String := Parse_String;
               begin
                  Skip_Space;
                  Expect (':');
                  declare
                     Child : constant Node := Parse_Value;
                  begin
                     Doc.Nodes (Child).Key := Key;
                     Children.Append (Child);
                  end;
               end;
               Skip_Space;
               exit when Peek = '}';
               Expect (',');
            end loop;
            Pos := Pos + 1;
         end if;
         Doc.Nodes (Result).Children := Children;
         return Result;
      end Parse_Object;

      function Parse_Literal (Word : String; Kind : Value_Kind) return Node is
      begin
         if Pos + Word'Length - 1 > Text'Last
           or else Text (Pos .. Pos + Word'Length - 1) /= Word
         then
            Fail ("unexpected character");
         end if;
         Pos := Pos + Word'Length;
         return New_Node (Kind, (if Kind = Boolean_Value then Word else ""));
      end Parse_Literal;

      function Parse_Number return Node is
         First : constant Positive := Pos;
      begin
         while Pos <= Text'Last
           and then Text (Pos) in '0' .. '9' | '-' | '+' | '.' | 'e' | 'E'
         loop
            Pos := Pos + 1;
         end loop;
         return New_Node (Number_Value, Text (First .. Pos - 1));
      end Parse_Number;

      function Parse_Value return Node is
      begin
         Skip_Space;
         case Peek is
            when '{' => return Parse_Object;
            when '[' => return Parse_Array;
            when '"' =>
               return New_Node (String_Value, To_String (Parse_String));
            when 't' => return Parse_Literal ("true", Boolean_Value);
            when 'f' => return Parse_Literal ("false", Boolean_Value);
            when 'n' => return Parse_Literal ("null", Null_Value);
            when '-' | '0' .. '9' => return Parse_Number;
            when others => Fail ("unexpected character");
         end case;
      end Parse_Value;

      Top : Node;
   begin
      Top := Parse_Value;
      pragma Assert (Top = 1);
      Skip_Space;
      if Pos <= Text'Last then
         Fail ("trailing characters");
      end if;
      return Doc;
   end Parse;

   function Root (Doc : Document) return Node is
   begin
      if Doc.Nodes.Is_Empty then
         raise Json_Error with "empty document";
      end if;
      return 1;
   end Root;

   function Kind (Doc : Document; Item : Node) return Value_Kind is
     (Doc.Nodes (Item).Kind);

   function Text (Doc : Document; Item : Node) return String is
     (To_String (Doc.Nodes (Item).Text));

   function Length (Doc : Document; Item : Node) return Natural is
     (Natural (Doc.Nodes (Item).Children.Length));

   function Element
     (Doc : Document; Item : Node; Index : Positive) return Node is
   begin
      if Index > Length (Doc, Item) then
         raise Json_Error with "index out of range";
      end if;
      return Doc.Nodes (Item).Children (Index);
   end Element;

   function Find (Doc : Document; Item : Node; Key : String) return Natural is
   begin
      if Doc.Nodes (Item).Kind = Object_Value then
         for Child of Doc.Nodes (Item).Children loop
            if Doc.Nodes (Child).Key = Key then
               return Natural (Child);
            end if;
         end loop;
      end if;
      return 0;
   end Find;

   function Has_Member
     (Doc : Document; Item : Node; Key : String) return Boolean is
     (Find (Doc, Item, Key) /= 0);

   function Member (Doc : Document; Item : Node; Key : String) return Node is
      Found : constant Natural := Find (Doc, Item, Key);
   begin
      if Found = 0 then
         raise Json_Error with "missing member """ & Key & """";
      end if;
      return Node (Found);
   end Member;

   function Member_Text
     (Doc : Document; Item : Node; Key : String; Default : String := "")
      return String
   is
      Found : constant Natural := Find (Doc, Item, Key);
   begin
      return (if Found = 0 then Default else Text (Doc, Node (Found)));
   end Member_Text;

   function Quote (Value : String) return String is
      Result : Unbounded_String := To_Unbounded_String ("""");
   begin
      for C of Value loop
         case C is
            when '"' => Append (Result, "\""");
            when '\' => Append (Result, "\\");
            when ASCII.LF => Append (Result, "\n");
            when ASCII.CR => Append (Result, "\r");
            when ASCII.HT => Append (Result, "\t");
            when others =>
               if C < ' ' then
                  Append (Result, "\u00");
                  Append (Result, Hex_Digits (Character'Pos (C) / 16 + 1));
                  Append (Result, Hex_Digits (Character'Pos (C) mod 16 + 1));
               else
                  Append (Result, C);
               end if;
         end case;
      end loop;
      Append (Result, '"');
      return To_String (Result);
   end Quote;

end Json_Lite;
