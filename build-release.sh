#!/usr/bin/env bash
# Builds this checkout as a named release, exactly as it was built on the
# machine the release was made on: the release's own commit, the ada_lib
# commit its submodule gitlink pins, and nothing else of whatever the
# checkout happened to be sitting at.
#
# It builds and tests. It does NOT install the daemon: that asks for a
# password, reloads the running job and, on a machine whose installed plist
# was edited by hand, can change which user the daemon runs as. What to check
# before installing is printed at the end.
#
#    ./build-release.sh             ask which release or branch to build
#    ./build-release.sh --where     say what is pinned, build nothing
#
# What to build is chosen from a menu rather than typed. The names are long
# and easily mistyped, a wrong one is only found out after a fetch, and the
# list origin actually has is the thing worth seeing before choosing. The
# menu is answered at the keyboard, so a run with nothing to read from stops
# rather than choosing for itself.
#
# A release tag gets moved as the release is amended, so a machine that
# tracked the tag would quietly change under the daemon's feet. It does not:
# a successful build writes .release-built, naming the commit it built, and
# the menu offers that commit first, so Enter rebuilds exactly what this
# machine is already running. Picking a release by name is how the pin moves,
# which is a thing somebody does on purpose.
#
# A branch can be picked too, for trying work that has no release yet. That
# builds its tip as origin has it at that moment, which is not a release and
# will not be repeatable from the name later. The script says so when one is
# picked; the pin still records the commit, so a rebuild from the pin repeats
# that very build.
#
# The checkout is left on that commit with no branch checked out (a detached
# HEAD), so nothing drifts as the branch moves on either. The last line says
# how to return to a branch.
ARG=${1:-}         # --where, or nothing: the rest is the menu
PINNED_TO=release-2026-12-27            # until .release-built says otherwise
BRANCH=MultiSchedule                    # the fallback fetch, and the advice
PIN=.release-built
set -e
#  zsh's ${0:A:h} followed a symlink to the script itself; dirname alone
#  does not, and a link run from elsewhere would name the link's directory
#  as the checkout. Follow the links by hand: readlink -f is GNU only.
SELF="${BASH_SOURCE[0]}"
while [ -L "$SELF" ]; do
   TARGET="$(readlink -- "$SELF")"
   case "$TARGET" in
      /*) SELF="$TARGET" ;;
      *)  SELF="$(dirname -- "$SELF")/$TARGET" ;;
   esac
done
DIR="$(cd -- "$(dirname -- "$SELF")" > /dev/null 2>&1 && pwd -P)"
cd "$DIR"

say () { echo ""; echo "=== $* ==="; }

# It works on the checkout it is sitting in, not the directory it was called
# from: the cd above goes to wherever this file is. So it can be run from
# anywhere, but it has to live in the checkout -- left in a downloads folder
# it would otherwise fail with git complaining about a missing .git and an
# empty list of releases, which says nothing about what is actually wrong.
if ! git rev-parse --git-dir > /dev/null 2>&1 || [ ! -f emailer.gpr ]; then
   echo "build-release.sh: this builds the emailer checkout it is sitting" \
        "in, and $DIR is not one. Copy the script into the checkout" \
        "and run it from there" >&2
   exit 1
fi

# What this machine built last, if it has built one: the pin. Read before
# the checks below, because --where answers from this file alone: it builds
# nothing and checks nothing out, so an edit in the checkout is no reason to
# refuse to say what the machine is pinned to -- which is most of what the
# question is for when something looks wrong.
HELD=
HELD_RELEASE=
if [ -f "$PIN" ]; then
   HELD=$(awk '$1 == "commit"  { print $2 }' "$PIN")
   HELD_RELEASE=$(awk '$1 == "release" { print $2 }' "$PIN")
fi

if [ "$ARG" = "--where" ]; then
   if [ -n "$HELD" ]; then
      echo "pinned to $HELD_RELEASE as it was at $HELD"
      git log --oneline -1 "$HELD" 2>/dev/null \
        || echo "  (that commit is not in this checkout yet)"
      echo ""
      cat "$PIN"
   else
      echo "nothing is pinned: no $PIN, so a build would take" \
           "$PINNED_TO as origin has it now"
   fi
   exit 0
fi

#  The release used to be the argument. Said now, rather than quietly
#  ignored, because a hand or a script still passing one means to build
#  that and would otherwise be answered by a menu it is not watching.
if [ -n "$ARG" ]; then
   echo "build-release.sh: \"$ARG\" is not an option. What to build is" \
        "chosen from a menu now; run it with nothing, or --where to see" \
        "what is pinned without building" >&2
   exit 1
fi

# Nothing here is allowed to throw away work. A tracked file changed, in this
# repo or in the submodule, stops the script rather than being checked out
# over: on this machine that is most likely somebody's edit, and the whole
# point of a release build is that it needs none.
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
   echo "build-release.sh: this checkout has changes that are not committed;" \
        "commit or stash them first" >&2
   git status --short --untracked-files=no >&2
   exit 1
fi
if [ -d ada_lib ] && [ -n "$(git -C ada_lib status --porcelain --untracked-files=no 2>/dev/null)" ]; then
   echo "build-release.sh: the ada_lib submodule has changes that are not" \
        "committed; commit or stash them first" >&2
   git -C ada_lib status --short --untracked-files=no >&2
   exit 1
fi

#  What to build is asked here. One ls-remote is the whole list: the tags
#  and branches origin has this minute, so a name cannot be mistyped and a
#  release that is not there cannot be picked.
if [ ! -t 0 ]; then
   echo "build-release.sh: this asks at the keyboard which release to" \
        "build, and there is no terminal to ask at. --where says what is" \
        "pinned without asking" >&2
   exit 1
fi

say "what origin has"
LS=$(git ls-remote origin 2>/dev/null) || LS=
#  Read line by line rather than split on newlines: bash has no mapfile
#  before version 4, and /bin/bash on a Mac is 3.2. Blank lines are dropped
#  here, which is what the empty-element filter used to do.
TAGS=()
while IFS= read -r line; do
   [ -n "$line" ] && TAGS+=("$line")
done < <(printf '%s\n' "$LS" \
           | sed -n 's|.*refs/tags/\([^^]*\)$|\1|p' | sort -ru)
HEADS=()
while IFS= read -r line; do
   [ -n "$line" ] && HEADS+=("$line")
done < <(printf '%s\n' "$LS" \
           | sed -n 's|.*refs/heads/\(.*\)$|\1|p' | sort)
if [ ${#TAGS[@]} -eq 0 ] && [ ${#HEADS[@]} -eq 0 ]; then
   echo "build-release.sh: origin lists neither a tag nor a branch, which" \
        "is usually no network or no key rather than an empty repository." \
        "git ls-remote origin will say which" >&2
   exit 1
fi

#  What origin says the pinned name points at now, so the menu can say when
#  the pin and the tag of the same name have parted company.
AT_ORIGIN () {
   printf '%s\n' "$LS" \
     | awk -v a="refs/tags/$1^{}" -v b="refs/tags/$1" -v c="refs/heads/$1" \
           '$2 == a { print $1; found = 1; exit }
            $2 == b { keep = $1 }
            $2 == c { keep = $1 }
            END { if (! found && keep != "") print keep }'
}

KINDS=()
NAMES=()
N=0
echo ""
echo "Which code should this machine build?"
if [ -n "$HELD" ]; then
   MOVED=
   PIN_AT=$(AT_ORIGIN "$HELD_RELEASE")
   if [ -n "$PIN_AT" ] && [ "$PIN_AT" != "$HELD" ]; then
      MOVED="  ($HELD_RELEASE now names ${PIN_AT:0:7})"
   fi
   echo ""
   N=$((N + 1)); KINDS+=(pin); NAMES+=("$HELD_RELEASE")
   printf "%3d) what this machine is pinned to: %s at %s%s\n" \
          $N "$HELD_RELEASE" "${HELD:0:7}" "$MOVED"
fi
if [ ${#TAGS[@]} -gt 0 ]; then
   echo ""
   echo "     releases, newest name first:"
   for T in "${TAGS[@]}"; do
      N=$((N + 1)); KINDS+=(tag); NAMES+=("$T")
      printf "%3d) %s\n" $N "$T"
   done
fi
if [ ${#HEADS[@]} -gt 0 ]; then
   echo ""
   echo "     branches, whose tip is not a release:"
   for B in "${HEADS[@]}"; do
      N=$((N + 1)); KINDS+=(branch); NAMES+=("$B")
      printf "%3d) %s\n" $N "$B"
   done
fi

echo ""
printf "number [1]: "
if ! read PICK; then
   echo ""
   echo "build-release.sh: nothing to read, so nothing was chosen" >&2
   exit 1
fi
[ -z "$PICK" ] && PICK=1
if [[ ! "$PICK" =~ ^[0-9]+$ ]] || [ "$PICK" -lt 1 ] \
   || [ "$PICK" -gt $N ]; then
   echo "build-release.sh: \"$PICK\" is not one of 1 to $N" >&2
   exit 1
fi
#  bash counts array elements from zero, and the menu from one.
KIND=${KINDS[$((PICK - 1))]}
RELEASE=${NAMES[$((PICK - 1))]}

MOVING=yes
HAD=
NOW=
case $KIND in
   pin)
      #  Build what was built before, whatever the tag says today. The
      #  daemon on this machine is running that code, and a rebuild that
      #  quietly produced different code would be the one surprise this
      #  script exists to prevent.
      MOVING=
      WANTED=$HELD
      if ! git cat-file -e "$WANTED^{commit}" 2>/dev/null; then
         #  The pinned commit is not here: the tag moved and this checkout
         #  never had it, or the pin was written on another machine.
         say "fetching the pinned commit"
         git fetch origin "$BRANCH" > /dev/null 2>&1 || true
         if ! git cat-file -e "$WANTED^{commit}" 2>/dev/null; then
            echo "build-release.sh: the pinned commit $WANTED is not in" \
                 "this checkout and origin does not have it on $BRANCH." \
                 "Pick a release instead, or delete $PIN" >&2
            exit 1
         fi
      fi
      ;;
   tag)
      #  Whatever origin says the tag means now. A release tag gets moved as
      #  the release is amended, and git will not update a tag it already
      #  has: a plain fetch would leave this checkout on the commit the tag
      #  meant the first time it was seen, build that, and say nothing. So
      #  the tag is fetched by name, forced, which replaces whatever was
      #  here with origin's own value.
      say "fetching $RELEASE"
      HAD=$(git rev-parse --verify --quiet "refs/tags/$RELEASE" || true)
      FETCH=$(mktemp)
      #  Braced: in zsh, "$RELEASE:refs/..." reads the :r as a modifier on
      #  the parameter and eats it, leaving refs/tags/<name>efs/tags/<name>.
      if ! git fetch origin --force \
              "refs/tags/${RELEASE}:refs/tags/${RELEASE}" > "$FETCH" 2>&1
      then
         cat "$FETCH" >&2
         rm -f "$FETCH"
         echo "build-release.sh: could not fetch the release tagged" \
              "$RELEASE, though origin listed it a moment ago" >&2
         exit 1
      fi
      rm -f "$FETCH"
      NOW=$(git rev-parse --verify "refs/tags/$RELEASE")
      WANTED=$(git rev-parse --verify "refs/tags/$RELEASE^{commit}")
      ;;
   branch)
      say "fetching $RELEASE"
      FETCH=$(mktemp)
      if ! git fetch origin "refs/heads/${RELEASE}" > "$FETCH" 2>&1; then
         cat "$FETCH" >&2
         rm -f "$FETCH"
         echo "build-release.sh: could not fetch the branch $RELEASE," \
              "though origin listed it a moment ago" >&2
         exit 1
      fi
      rm -f "$FETCH"
      WANTED=$(git rev-parse --verify "FETCH_HEAD^{commit}")
      echo ""
      echo "$RELEASE is a branch, not a release: this builds its tip as"
      echo "origin has it now, and picking the same name tomorrow will"
      echo "build something else. The pin records the commit rather than"
      echo "the name, so a later rebuild from the pin repeats this build."
      ;;
esac

# Said out loud rather than passed over: a machine built yesterday and built
# again today from the same release name has not built the same thing, and
# that is worth knowing before wondering why it behaves differently.
if [ -n "$HAD" ] && [ "$HAD" != "$NOW" ]; then
   echo "$RELEASE has been moved since this checkout last saw it;" \
        "taking what origin says now"
fi
echo "$RELEASE is $(git log --oneline -1 "$WANTED")"

say "checking out $RELEASE"
git checkout --detach "$WANTED"

# A plain pull leaves the submodule where it was, which is the usual way to
# build a release against the wrong library. sync first, in case the URL in
# .gitmodules has changed since this checkout was made.
say "ada_lib, as this release pins it"
git submodule sync --recursive
git submodule update --init --recursive
PINNED=$(git rev-parse "HEAD:ada_lib")
ACTUAL=$(git -C ada_lib rev-parse HEAD)
if [ "$PINNED" != "$ACTUAL" ]; then
   echo "build-release.sh: ada_lib is at $ACTUAL but this release pins" \
        "$PINNED; the submodule did not update" >&2
   exit 1
fi
echo "ada_lib $PINNED  $(git -C ada_lib log --oneline -1)"

# Not fatal: a different compiler usually builds this the same. Said out loud
# because "exactly as on that machine" stops being true here, and a build that
# behaves oddly later should have this in its record.
say "toolchain"
alr toolchain 2>/dev/null | awk 'NR==1 || /Default/'
echo ""
echo "the release was built with gnat_native 15.2.1 and gprbuild 25.0.1;"
echo "if the lines above say otherwise, that is the difference to look at"

# The build's own output is kept rather than shown: on a Mac whose system is
# older than the toolchain was built for, the linker says so once per object
# and buries everything worth reading. What is shown is anything that looks
# like a complaint, and the line that says it worked.
say "building"
LOG=$(mktemp)
./build.sh > "$LOG" 2>&1 || true
grep -E "error:|\(style\)|^Success:" "$LOG" | head -12
WARNINGS=$(grep -c "ld: warning" "$LOG" || true)
if [ "$WARNINGS" -gt 0 ]; then
   echo "($WARNINGS linker warnings about the macOS version, not shown:" \
        "they say the toolchain was built for a newer system than this one," \
        "once per object file, and the program runs regardless)"
fi
if ! grep -q "^Success:" "$LOG"; then
   echo ""
   tail -25 "$LOG"
   echo "build-release.sh: the build failed; its output is in $LOG" >&2
   exit 1
fi
rm -f "$LOG"
if [ ! -x bin/emailer ]; then
   echo "build-release.sh: bin/emailer was not built" >&2
   exit 1
fi

# -t so that a failure says why, rather than only that it failed. The tests
# print nothing when they pass but the last line, so all of it is shown.
say "unit tests"
TESTS=$(mktemp)
bin/test_emailer -t > "$TESTS" 2>&1 || true
if ! grep -q "all tests passed" "$TESTS"; then
   tail -25 "$TESTS"
   echo "build-release.sh: the unit tests did not all pass; their output is" \
        "in $TESTS" >&2
   exit 1
fi
tail -1 "$TESTS"
rm -f "$TESTS"

#  Written only now, with the build and the tests behind it: a pin naming a
#  commit that does not build would send the next run at it again.
cat > "$PIN" <<PINNED
#  Written by build-release.sh. This machine is pinned to the commit named
#  here and rebuilds it however the release tag moves. Run build-release.sh
#  again and pick a release to move the pin, or delete this file to stop
#  pinning.
release $RELEASE
commit  $(git rev-parse HEAD)
ada_lib $(git -C ada_lib rev-parse HEAD)
built   $(date '+%Y-%m-%d %H:%M %Z')
PINNED

say "built"
echo "release   $RELEASE$([ -z "$MOVING" ] && echo '  (pinned)')"
echo "commit    $(git rev-parse --short HEAD)  $(git log --format=%s -1)"
echo "ada_lib   $(git -C ada_lib rev-parse --short HEAD)"
echo "built at  $(grep -o '"[^"]*"' src/build_info.adb | tr -d '"')"
echo "binary    $(ls -l bin/emailer | awk '{print $5, $6, $7, $8}')"

cat <<NEXT

Nothing has been installed. Before ./install-daemon.sh, check what the
daemon on this machine has been running as:

   plutil -extract UserName raw /Library/LaunchDaemons/local.emailer.plist
   ls -l ~/.emailer

The plist template says UserName root. If this machine's daemon has been
running as an ordinary user, installing would leave a root process writing
files that user owns, the sent log among them -- stop and sort that out
first. Then:

   ./install-daemon.sh          # asks for your password, reloads the job
   ./restart-emailer.sh         # the log must say
                                #   took its options from EMAILER_OPTIONS: --log

Do not also run ./launch_mailer.sh: the boot daemon or the login agent, one
or the other, or every reminder goes out twice.

This checkout now has no branch checked out, and .release-built names the
commit it was built at. Run this again to build something else: the menu
offers that pinned commit first, so Enter repeats exactly this build however
the release tag has moved since.

To see what is pinned without building:  ./build-release.sh --where
To go back to the branch:  git checkout $BRANCH
NEXT
