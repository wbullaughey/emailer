package body Base64_Codec is

   Standard_Alphabet : constant String :=
     "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
   Url_Alphabet : constant String :=
     "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

   function Encode_With
     (Data : String; Alphabet : String; Pad : Boolean) return String
   is
      Result : String (1 .. 4 * ((Data'Length + 2) / 3));
      Last   : Natural := 0;
      I      : Natural := Data'First;

      procedure Put (Six_Bits : Natural) is
      begin
         Last := Last + 1;
         Result (Last) := Alphabet (Alphabet'First + Six_Bits);
      end Put;

      function Byte (Index : Positive) return Natural is
        (Character'Pos (Data (Index)));
   begin
      while I + 2 <= Data'Last loop
         declare
            Group : constant Natural :=
              Byte (I) * 65536 + Byte (I + 1) * 256 + Byte (I + 2);
         begin
            Put (Group / 262144);
            Put (Group / 4096 mod 64);
            Put (Group / 64 mod 64);
            Put (Group mod 64);
         end;
         I := I + 3;
      end loop;

      if Data'Last - I + 1 = 1 then
         Put (Byte (I) / 4);
         Put (Byte (I) mod 4 * 16);
      elsif Data'Last - I + 1 = 2 then
         declare
            Group : constant Natural := Byte (I) * 256 + Byte (I + 1);
         begin
            Put (Group / 1024);
            Put (Group / 16 mod 64);
            Put (Group mod 16 * 4);
         end;
      end if;

      if Pad then
         while Last mod 4 /= 0 loop
            Last := Last + 1;
            Result (Last) := '=';
         end loop;
      end if;

      return Result (1 .. Last);
   end Encode_With;

   function Encode (Data : String) return String is
     (Encode_With (Data, Standard_Alphabet, Pad => True));

   function Encode_Url (Data : String) return String is
     (Encode_With (Data, Url_Alphabet, Pad => False));

end Base64_Codec;
