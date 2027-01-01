#!/usr/bin/env bash
# Builds the program. The shebang names bash because the staleness test below
# reads a process substitution, and the array and string handling throughout
# is bash's; nothing here runs under zsh any more, though ~/.zshrc below is
# still where the build's settings live.
cd "$(dirname "$0")" || exit 1
#  The build needs what this file exports -- the Alire and compiler paths,
#  SDKROOT and the ADA_* settings. It is zsh's rc file, and parses under bash,
#  so it is still the one place those live; a machine without it has to put
#  them in the environment some other way.
[ -r ~/.zshrc ] && source ~/.zshrc

# src/build_info.ads and src/build_info.adb are in the repository, so that a
# clone builds by any route and not only through this script. That makes
# rewriting them on every build a nuisance: the stamp in the body is the only
# thing that ever changes, so every build left the file modified whether
# anything had been compiled or not.
#
# The stamp cannot simply be frozen -- it is the whole point of the file, and
# emailer reports it in the status tab, so a stamp that never moved would say
# the program was built at a time it was not. Instead it is written only when
# there is something to build: when the program is older than any source, or
# is not there at all. A build with nothing to do leaves both files as they
# are, and the stamp goes on saying when the program really was built.
#
# The spec never varies, so it is written only when it is missing or has
# drifted from what belongs there -- and a spec that has to be written counts
# as something to build, since the compiler will act on it.
spec='--  Written by build.sh; do not edit. Kept in the repository so that a
--  clone builds without this script.
package Build_Info is

   --  When the program was built, for example "2026-10-27 13:20 EDT".
   function Built_At return String;

end Build_Info;'

spec_differs=0
if [[ ! -f src/build_info.ads ]] \
   || ! printf '%s\n' "$spec" | cmp -s - src/build_info.ads
then
   spec_differs=1
fi

stale=0
if [[ ! -x bin/emailer || ! -f src/build_info.adb ]] || (( spec_differs )); then
   stale=1
else
   #  find rather than a glob: bash has no recursive glob before version 4,
   #  and /bin/bash on a Mac is 3.2.
   while IFS= read -r file; do
      [ -n "$file" ] || continue
      #  build_info itself is this script's own output, not a reason to
      #  stamp it again.
      case "$file" in
         src/build_info.ads|src/build_info.adb) continue ;;
      esac
      if [[ "$file" -nt bin/emailer ]]; then
         stale=1
         break
      fi
   done < <(
      { find src ada_lib -type f \
             \( -name '*.ads' -o -name '*.adb' -o -name '*.gpr' \) 2> /dev/null
        find . -maxdepth 1 -type f \
             \( -name '*.gpr' -o -name 'alire.toml' \) 2> /dev/null
      }
   )
fi

if (( spec_differs )); then
   printf '%s\n' "$spec" > src/build_info.ads
fi

if (( stale )); then
   # Record when this build was made; emailer reports it in the status tab.
   built_at=$(date '+%Y-%m-%d %H:%M %Z')
   cat > src/build_info.adb <<ADB
--  Written by build.sh; do not edit. Kept in the repository so that a
--  clone builds without this script.
package body Build_Info is

   function Built_At return String is
   begin
      return "$built_at";
   end Built_At;

end Build_Info;
ADB
   printf '%s\n' "build_info stamped $built_at"
else
   printf '%s\n' "nothing to build, so build_info is left as it is"
fi

alr build
