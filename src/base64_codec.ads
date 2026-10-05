--  Base64 encoding (RFC 4648), used for JWTs and MIME headers.

package Base64_Codec is

   --  Standard alphabet with '=' padding.
   function Encode (Data : String) return String;

   --  URL-safe alphabet ('-' and '_') without padding, as JWTs require.
   function Encode_Url (Data : String) return String;

end Base64_Codec;
