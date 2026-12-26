#!/bin/zsh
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
#    ./build-release.sh                      the default release below
#    ./build-release.sh release-2026-12-25   a release by name
#
# The checkout is left on the release's commit with no branch checked out
# (a detached HEAD), which is the point: the commit is pinned and cannot
# drift as the branch moves on. The last line says how to return to a branch.
RELEASE=${1:-release-2026-12-25}
BRANCH=template-12-16-2026              # only for the advice at the end
set -e
cd "${0:A:h}"

say () { echo ""; echo "=== $* ==="; }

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

# Whatever origin says the tag means now. A release tag gets moved as the
# release is amended, and git will not update a tag it already has: a plain
# fetch would leave this checkout on the commit the tag meant the first time
# it was seen, build that, and say nothing. So the tag is fetched by name,
# forced, which replaces whatever was here with origin's own value.
say "fetching $RELEASE"
HAD=$(git rev-parse --verify --quiet "refs/tags/$RELEASE" || true)
FETCH=$(mktemp)
#  Braced: in zsh, "$RELEASE:refs/..." reads the :r as a modifier on the
#  parameter and eats it, leaving refs/tags/<name>efs/tags/<name>.
if ! git fetch origin --force "refs/tags/${RELEASE}:refs/tags/${RELEASE}" \
        > "$FETCH" 2>&1
then
   #  Whatever git actually said: it may be an unknown tag, but it may as
   #  easily be no network or no key, and the three want different answers.
   cat "$FETCH" >&2
   rm -f "$FETCH"
   echo "build-release.sh: could not fetch the release tagged $RELEASE." \
        "The releases origin has are:" >&2
   git ls-remote --tags origin 2>/dev/null \
     | sed -n 's|.*refs/tags/\([^^]*\)$|   \1|p' | sort -u >&2
   exit 1
fi
rm -f "$FETCH"
NOW=$(git rev-parse --verify "refs/tags/$RELEASE")
WANTED=$(git rev-parse --verify "refs/tags/$RELEASE^{commit}")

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

say "built"
echo "release   $RELEASE"
echo "commit    $(git rev-parse --short HEAD)  $(git log --format=%s -1)"
echo "ada_lib   $(git -C ada_lib rev-parse --short HEAD)"
echo "built at  $(grep -o '"[^"]*"' src/build_info.adb | tr -d '"')"
echo "binary    $(ls -l bin/emailer | awk '{print $5, $6, $7, $8}')"

cat <<'NEXT'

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

This checkout now has no branch checked out, which pins it to the release.
To go back to the branch:  git checkout template-12-16-2026
NEXT
