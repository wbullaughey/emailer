cd "$(dirname "$0")" || exit 1
source ~/.zshrc

# Record when this build was made; emailer reports it in the status tab.
built_at=$(date '+%Y-%m-%d %H:%M %Z')
cat > src/build_info.ads <<ADS
--  Written by build.sh on every build; do not edit.
package Build_Info is

   --  When the program was built, for example "2026-10-27 13:20 EDT".
   function Built_At return String;

end Build_Info;
ADS
cat > src/build_info.adb <<ADB
--  Written by build.sh on every build; do not edit.
package body Build_Info is

   function Built_At return String is
   begin
      return "$built_at";
   end Built_At;

end Build_Info;
ADB

alr build
