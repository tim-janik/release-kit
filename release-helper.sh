#!/usr/bin/env bash
# This Source Code Form is licensed MPL-2.0: http://mozilla.org/MPL/2.0
set -Eeuo pipefail

ME=$(basename "$0")
die() { echo "${ME##*/}: ${*:-aborted}" >&2; exit 127; }

RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' CYAN=$'\e[36m' RESET=$'\e[0m'
[[ -z ${NO_COLOR-} && -t 1 ]] || RED='' GREEN='' YELLOW='' CYAN='' RESET=''
CHECK_END=$'\n' RESULT_START=''
[[ ! -t 1 ]] || CHECK_END='' RESULT_START=$'\r\e[K'
check() { printf '  %s%-8s%s %s%s' "$CYAN" '[CHECK]' "$RESET" "$*" "$CHECK_END"; }
ok() { printf '%s  %s%-8s%s %s\n' "$RESULT_START" "$GREEN" '[OK]' "$RESET" "$*"; }
warn() { printf '%s  %s%-8s%s %s\n' "$RESULT_START" "$YELLOW" '[WARN]' "$RESET" "$*"; }
error() { printf '%s  %s%-8s%s %s\n' "$RESULT_START" "$RED" '[ERROR]' "$RESET" "$*"; }
fail_check() { error "$*"; exit 127; }

MODE=check
FORCE=0
INSTALL=0
COMMITISH=
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--nightly)	MODE=nightly ;;
    -r|--release)	MODE=release ;;
    -c|--cliff)		MODE=cliff ;;
    -f|--force)		FORCE=1 ;;
    -i|--install)	INSTALL=1 ;;
    -x)			set -x ;;
    -h|--help)
      cat <<EOF
Usage: ${ME##*/} [OPTIONS] [COMMITISH]

Check that a GitHub repository uses release-kit: an annotated version tag,
/version.sh with export-subst, make install with DESTDIR, make distcheck with
DIST_VERSION filling artifacts/ and SHA256SUMS, and a workflow calling the kit's
.github/workflows/release.yml. Then push a nightly or release tag to create
the GitHub release.

Without options, run all checks and show the nightly and release tag.
COMMITISH (default: HEAD) selects the commit to check and tag. -r requires
it to be HEAD, since the release commit must match the working tree.

Options:
  -n, --nightly   Create lightweight tag VERSION.nightlyDATE and push it (prerelease)
  -r, --release   Create annotated tag vVERSION from the NEWS.md heading and push it
  -c, --cliff     Generate NEWS for unreleased commits via git-cliff into xnews.md
                  (cached xnews.md is shown again, -f regenerates it)
  -f, --force     Skip the confirmation prompt, regenerate cached xnews.md
  -i, --install   Copy version.sh, its .gitattributes entry and, unless CI
                  calls the kit already, a release.yml workflow, then check
  -x              Enable shell debugging
  -h, --help      Show this help text and exit
EOF
      exit 0 ;;
    -*)			die "unknown option: $1 (try --help)" ;;
    *)			[[ -z $COMMITISH ]] || die "unexpected argument: $1 (one COMMITISH max)"
    			COMMITISH=$1 ;;
  esac
  shift
done
[[ $INSTALL -eq 0 || $MODE == check ]] || die '--install only runs checks, commit its files before -n or -r'

SCRIPT=$(readlink -f -- "$0")
KIT=${SCRIPT%/*}
CONFIG=$KIT/cliff.toml
USES_RELEASE_YML="^[[:space:]]*uses:[[:space:]]*['\"]?[[:alnum:]_-]+/release-kit/\.github/workflows/release\.yml@[^[:space:]#'\"]+"
# Copies of the kit's release scripts, or workflows that still run them
old_release() { [[ -e .github/workflows/gh-release.sh ]] || grep -qEs '^[^#]*(gh-release|release-test)\.sh' .github/workflows/*.yml; }
# Check that 'origin' is on GitHub, set URL and REPO from it
origin_on_github() {
  check "Git remote 'origin' on GitHub"
  URL=$(git config --get remote.origin.url) || { error "missing remote 'origin'"; return 1; }
  URL=${URL%/}
  URL=${URL%.git}
  REPO=${URL##*/}
  [[ $URL =~ github\.com[:/][^/]+/[^/]+$ ]] || { error "origin is not a GitHub URL: $URL"; return 1; }
  ok "Git remote 'origin' is on GitHub"
}

check 'Git repository'
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || fail_check 'not inside a git repository'
ok "Git repository: $ROOT"
cd "$ROOT"

if [[ -n $COMMITISH ]]; then
  check "commit $COMMITISH"
  git rev-parse -q --verify "${COMMITISH}^{commit}" >/dev/null || fail_check "cannot resolve commit: $COMMITISH"
  ok "commit $COMMITISH exists"
fi

if [[ $MODE == cliff ]]; then
  origin_on_github || exit 127
  [[ -z $COMMITISH ]] || die "COMMITISH does not apply to -c"
  if [[ -s xnews.md && $FORCE -eq 0 ]]; then
    echo "  CLIFF     cached xnews.md (use -f to regenerate)"
    cat xnews.md
    exit 0
  fi

  OWNER=${URL%/*}
  OWNER=${OWNER##*[/:]}
  GH_REPO=$OWNER/$REPO
  check "GitHub owner and repo from 'origin'"
  [[ ($URL == *://* || $URL == *@*) && "$OWNER/$REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] ||
    fail_check "cannot derive GitHub owner/repo from origin: $URL"
  ok "GitHub repo: $GH_REPO"

  check 'git-cliff'
  # Prefer a cached git-cliff release, look for a newer one every 24 hours.
  DIR=${XDG_CACHE_HOME:-$HOME/.cache}/release-kit
  CLIFF=$DIR/git-cliff A=$(uname -sm)
  if [[ $A == 'Linux x86_64' || $A == 'Linux aarch64' ]] && [[ ! -x $CLIFF || -n $(find "$CLIFF" -mmin +1440) ]]; then
    V=$(curl -fsSI -o /dev/null -w '%{redirect_url}' https://github.com/orhun/git-cliff/releases/latest) || :
    V=${V##*/v}
    if [[ -n $V && $("$CLIFF" --version 2>/dev/null) != "git-cliff $V" ]]; then
      TGZ=git-cliff-$V-${A#* }-unknown-linux-musl.tar.gz
      REL=https://github.com/orhun/git-cliff/releases/download/v$V/$TGZ
      echo "  FETCH     $TGZ"
      mkdir -p "$DIR"
      { curl -fsSL -o "$DIR/$TGZ" "$REL" && SUM=$(curl -fsSL "$REL.sha512") &&
          (cd "$DIR" && sha512sum -c --status <<< "$SUM") &&
          tar -xzmf "$DIR/$TGZ" -C "$DIR" --strip-components=1 "git-cliff-$V/git-cliff"; } ||
        warn "cannot download $TGZ"
      rm -f "$DIR/$TGZ"
    elif [[ -n $V ]]; then
      touch "$CLIFF"
    fi
  fi
  [[ -x $CLIFF ]] || CLIFF=$(command -v git-cliff) || fail_check 'git-cliff not installed and no download'
  ok "git-cliff: $CLIFF"

  check 'git-cliff config'
  [[ -f $CONFIG && -r $CONFIG ]] || fail_check "cannot read $CONFIG"
  ok "git-cliff config: $CONFIG"

  echo "  CLIFF     $GH_REPO > xnews.md"
  WORK=$(mktemp -d /tmp/release-cliff-XXXXXX)
  trap 'rm -rf "$WORK"' EXIT
  OUT=$WORK/news.md
  # git-cliff queries the GitHub API; a token avoids rate limits, none is fine too.
  if [[ -z ${GITHUB_TOKEN-} ]] && T=$(gh auth token 2>/dev/null) && [[ -n $T ]]; then
    export GITHUB_TOKEN=$T
  fi
  # cliff.toml runs the kit's github-username-expander
  PATH=${SCRIPT%/*}:$PATH "$CLIFF" -c "$CONFIG" --github-repo "$GH_REPO" -s all -u --tag-pattern '^v\d+\.\d+\.\d+$' | tee "$OUT" || die 'git-cliff failed'
  mv "$OUT" xnews.md
  exit 0
fi

BRANCH=$(git symbolic-ref --short -q HEAD || echo HEAD)
TARGET=${COMMITISH:-HEAD}

if [[ $MODE == release ]]; then
  check 'release commit matches HEAD'
  [[ $(git rev-parse "$TARGET") == "$(git rev-parse HEAD)" ]] ||
    fail_check '-r requires COMMITISH to be HEAD (release commit must match the working tree)'
  ok 'release commit matches HEAD'
fi

if [[ $INSTALL -eq 1 ]]; then
  echo "  INSTALL   version.sh and its .gitattributes entry"
  cp "$KIT/version.sh" version.sh
  if ! grep -qxF "$(cat "$KIT/.gitattributes")" .gitattributes 2>/dev/null; then
    [[ ! -f .gitattributes ]] || sed -i '/^\/\?version\\\?\.sh[[:space:]]/d' .gitattributes
    cat "$KIT/.gitattributes" >> .gitattributes
  fi
  if ! old_release &&
     ! grep -Eqs "$USES_RELEASE_YML" .github/workflows/ci.yml .github/workflows/release.yml; then
    echo "  INSTALL   .github/workflows/release.yml"
    mkdir -p .github/workflows
    cat > .github/workflows/release.yml <<'EOF'
name: Release
on: { push: { tags: [ 'v[0-9]*.[0-9]*' ] } }
permissions: { contents: read }
jobs:
  Release:
    permissions: { contents: write }  # allow github.token to create a release
    uses: tim-janik/release-kit/.github/workflows/release.yml@trunk
    # with: { docker-image: 'IMAGE', docker-env: 'VAR=VAL ...', setup: 'make deps' }
EOF
  fi
fi

check 'annotated version tag'
VTAG=$(git describe --abbrev=0 --match='v[0-9]*.[0-9]*.[0-9]*' "$TARGET" 2>/dev/null) ||
  fail_check "no annotated tag like v0.0.0 before $TARGET (try: git tag -a v0.0.0 -m v0.0.0)"
ok "annotated version tag: $VTAG"

check '/version.sh with export-subst'
[[ -f version.sh ]] || fail_check 'missing /version.sh (try --install)'
[[ $(git check-attr export-subst -- version.sh) == *': set' ]] ||
  fail_check "missing '/version.sh export-subst' in .gitattributes (try --install)"
[[ ! -e .version ]] || fail_check 'read version.sh instead of .version, then remove .version'
ok '/version.sh with export-subst'

check 'install and distcheck targets'
# make -q exits 1 when targets are out of date, 2 on errors
MAKE_DB=$(LC_ALL=C make -prq) || [[ $? == 1 ]] || fail_check 'make failed, see the error above'
MAKEFILES=$(sed -n 's/^MAKEFILE_LIST := //p' <<< "$MAKE_DB")
[[ $MAKEFILES != *' '* ]] || MAKEFILES=${MAKEFILES%% *}...
# Print the make DB entry of target $1: prerequisites and recipe.
make_rule() { awk -v T="$1:" '/^# Files$/ { f = 1 } f && index($0, T) == 1 { r = 1 } r && /^$/ { exit } r' <<< "$MAKE_DB"; }
# Print the make DB entries of target $1 and its direct prerequisites.
make_rules() { local T; make_rule "$1"; for T in $(make_rule "$1" | sed -n '1{ s/^[^:]*://; s/|//; p; }'); do make_rule "$T"; done; }
DISTCHECK=$(make_rule distcheck)
[[ -n $(make_rule install) && -n $DISTCHECK ]] ||
  fail_check "missing 'install' or 'distcheck' target (${MAKEFILES:-no makefile})"
ok "install and distcheck targets: $MAKEFILES"

check 'install uses DESTDIR'
grep -q 'DESTDIR' <<< "$(make_rules install)" || fail_check 'install recipe (or of a prerequisite) does not use DESTDIR'
ok 'install uses DESTDIR'

check 'distcheck uses DIST_VERSION'
grep -q 'DIST_VERSION' <<< "$(make_rules distcheck)" || fail_check 'distcheck recipe (or of a prerequisite) does not use DIST_VERSION'
ok 'distcheck uses DIST_VERSION'

check 'distcheck writes artifacts/ and SHA256SUMS'
grep -q 'artifacts/' <<< "$DISTCHECK" && grep -q 'SHA256SUMS' <<< "$DISTCHECK" ||
  fail_check "distcheck recipe lacks 'artifacts/' or 'SHA256SUMS'"
ok 'distcheck writes artifacts/ and SHA256SUMS'

check 'CI release workflow'
! old_release ||
  fail_check "make ci.yml's Release job call release-kit/.github/workflows/release.yml, then remove gh-release.sh, release-test.sh and their calls"
grep -Eqs "$USES_RELEASE_YML" .github/workflows/ci.yml .github/workflows/release.yml ||
  fail_check 'ci.yml or release.yml must call release-kit/.github/workflows/release.yml (try --install)'
ok 'CI calls release-kit/.github/workflows/release.yml'

check 'clean working tree'
if git diff --quiet "$TARGET" --; then
  ok 'working tree is clean'
else
  warn "working tree differs from $TARGET"
fi

FAIL=0
if [[ $MODE == check || $MODE == nightly ]]; then
  check 'nightly tag from the latest version tag'
  if BASE=$(git describe --match='v[0-9]*.[0-9]*.[0-9]*' "$TARGET" 2>/dev/null) &&
     STAMP=$(date --utc +%y%m%d%H%M); then
    TAG=${BASE%%-*}.nightly$STAMP
    ok "nightly tag: $TAG"
  else
    error 'could not derive a nightly tag from a version tag'
    [[ $MODE == check ]] || exit 127
    FAIL=1
  fi
fi

if [[ $MODE == check || $MODE == release ]]; then
  check 'release version at the top of NEWS.md'
  if [[ -f NEWS.md ]] &&
     V=$(sed -nr '1{ /^##/{ s/.*\bv?([0-9]+\.[0-9]+\.[0-9]+[_a-z.0-9+-]*)\b.*/\1/; tPRNT; q; :PRNT p } }' NEWS.md) &&
     [[ -n $V ]]; then
    TAG=v$V
    ok "release tag: $TAG"
  else
    error 'no release version at the top of NEWS.md'
    [[ $MODE == check ]] || exit 127
    FAIL=1
  fi
fi

if [[ $MODE != check ]]; then
  check "tag $TAG is unused locally"
  if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    fail_check "tag $TAG already exists locally"
  fi
  ok "tag $TAG is unused locally"
fi

origin_on_github || FAIL=1
check "$TARGET on a cached origin branch"
if [[ -n $(git branch -r --contains "$TARGET" --list 'origin/*') ]]; then
  ok "$TARGET is on a cached origin branch"
else
  error "$TARGET is not on any cached origin branch (try 'git fetch origin' or 'git push origin $BRANCH')"
  FAIL=1
fi
[[ $MODE != check && $FAIL -eq 0 ]] || exit "$FAIL"

echo "  PACKAGE:  $REPO"
echo "  TAG:      $TAG"

check "tag $TAG is unused on origin"
if git ls-remote --exit-code origin "refs/tags/$TAG" >/dev/null 2>&1; then
  fail_check "tag $TAG already exists on origin"
elif [[ $? -eq 2 ]]; then
  ok "tag $TAG is unused on origin"
else
  warn "could not check origin for tag $TAG"
fi

git -P log --graph -1 --oneline "$TARGET"
[[ $FORCE -eq 1 ]] || {
  Y=
  read -r -e -p "Push \`${COMMITISH:-$BRANCH}\` tagged as $TAG (y/n) ? " Y || die
  [[ $Y == [YyJj1]* ]] || die
}
set -x
if [[ $MODE == release ]]; then
  git tag -m "$REPO ${TAG#v}" "$TAG" "$TARGET"
else
  git tag "$TAG" "$TARGET"
fi
git push origin "$TAG"
