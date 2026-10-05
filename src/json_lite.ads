--  A small JSON reader, enough for Google API responses, plus a string
--  quoting function for building request bodies.
--
--  A Document holds the whole parsed tree; Nodes are handles into it and
--  are only meaningful with the Document they came from.

private with Ada.Containers.Vectors;
private with Ada.Strings.Unbounded;

package Json_Lite is

   Json_Error : exception;

   type Value_Kind is
     (Null_Value, Boolean_Value, Number_Value, String_Value,
      Array_Value, Object_Value);

   type Document is tagged private;
   type Node is private;

   function Parse (Text : String) return Document;

   function Root (Doc : Document) return Node;

   function Kind (Doc : Document; Item : Node) return Value_Kind;

   --  The decoded text of a string, the literal text of a number,
   --  "true"/"false" for a boolean, and "" for null, arrays and objects.
   function Text (Doc : Document; Item : Node) return String;

   --  Number of elements of an array or members of an object.
   function Length (Doc : Document; Item : Node) return Natural;

   --  Index-th element of an array, or member of an object.
   function Element
     (Doc : Document; Item : Node; Index : Positive) return Node;

   function Has_Member
     (Doc : Document; Item : Node; Key : String) return Boolean;

   --  Raises Json_Error when the member is missing.
   function Member (Doc : Document; Item : Node; Key : String) return Node;

   --  Text of a member, or Default when it is missing.
   function Member_Text
     (Doc : Document; Item : Node; Key : String; Default : String := "")
      return String;

   --  Value as a JSON string literal, including the surrounding quotes.
   function Quote (Value : String) return String;

private

   type Node is new Positive;

   package Node_Lists is new Ada.Containers.Vectors (Positive, Node);

   type Node_Record is record
      Kind     : Value_Kind := Null_Value;
      Text     : Ada.Strings.Unbounded.Unbounded_String;
      Key      : Ada.Strings.Unbounded.Unbounded_String;
      Children : Node_Lists.Vector;
   end record;

   package Node_Stores is new Ada.Containers.Vectors (Node, Node_Record);

   type Document is tagged record
      Nodes : Node_Stores.Vector;
   end record;

end Json_Lite;
