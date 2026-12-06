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
COMMITISH=
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--nightly)	MODE=nightly ;;
    -r|--release)	MODE=release ;;
    -c|--cliff)		MODE=cliff ;;
    -f|--force)		FORCE=1 ;;
    -x)			set -x ;;
    -h|--help)
      cat <<EOF
Usage: ${ME##*/} [OPTIONS] [COMMITISH]

Check that a repository can release: a make rule builds the release artifacts
and CI runs the release workflow. Then push a nightly or release tag to
create the GitHub release.

Without options, run all checks and show the nightly and release tag.
COMMITISH (default: HEAD) selects the commit to check and tag. -r requires
it to be HEAD, since the release commit must match the working tree.

Options:
  -n, --nightly   Create lightweight tag VERSION.nightlyDATE and push it (prerelease)
  -r, --release   Create annotated tag vVERSION from the NEWS.md heading and push it
  -c, --cliff     Generate NEWS for unreleased commits via git-cliff into xnews.md
                  (cached xnews.md is shown again, -f regenerates it)
  -f, --force     Skip the confirmation prompt, regenerate cached xnews.md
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

if [[ $MODE == cliff ]]; then
  SCRIPT=$(readlink -f -- "$0")
  CONFIG=${SCRIPT%/*}/cliff.toml
fi

check 'Git repository'
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || fail_check 'not inside a git repository'
ok "Git repository: $ROOT"
cd "$ROOT"

check "Git remote 'origin'"
URL=$(git remote get-url origin 2>/dev/null) || fail_check "missing remote 'origin'"
ok "Git remote 'origin' is set"

URL=${URL%/}
URL=${URL%.git}
REPO=${URL##*/}

if [[ -n $COMMITISH ]]; then
  check "commit $COMMITISH"
  git rev-parse -q --verify "${COMMITISH}^{commit}" >/dev/null || fail_check "cannot resolve commit: $COMMITISH"
  ok "commit $COMMITISH exists"
fi

if [[ $MODE == cliff ]]; then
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

check 'distcheck and dist targets'
MAKE_DB=$(LC_ALL=C make -pRrq : 2>/dev/null || :)
MAKEFILES=$(sed -n 's/^MAKEFILE_LIST := //p' <<< "$MAKE_DB")
[[ $MAKEFILES != *' '* ]] || MAKEFILES=${MAKEFILES%% *}...
RULES=$(sed -n 's/^\(dist\|distcheck\):.*/\1/p' <<< "$MAKE_DB" | sort -u | paste -sd' ' || :)
[[ " $RULES " == *' distcheck '* && " $RULES " == *' dist '* ]] ||
  fail_check "missing 'distcheck' or 'dist' target (found: ${RULES:-none}, ${MAKEFILES:-no makefile})"
ok "distcheck and dist targets: $MAKEFILES"

check 'dist recipe uses DIST_VERSION'
awk '
  /^# Files$/ { files = 1 }
  files && /^dist:/ { dist = 1 }
  /^$/ { dist = recipe = 0 }
  recipe && /\$\(DIST_VERSION[):]|\$\{DIST_VERSION[^[:alnum:]_]|\$\$DIST_VERSION([^[:alnum:]_]|$)/ { found = 1 }
  dist && /^#  recipe to execute / { recipe = 1 }
  END { exit !found }
' <<< "$MAKE_DB" || fail_check 'dist recipe does not use DIST_VERSION'
ok 'dist recipe uses DIST_VERSION'

check 'CI release automation: .github/workflows/ci.yml'
grep -Eq "^[[:space:]]*uses:[[:space:]]*['\"]?[[:alnum:]_-]+/release-kit/\.github/workflows/release\.yml@[^[:space:]#'\"]+" \
     .github/workflows/ci.yml 2>/dev/null ||
  fail_check 'ci.yml must call release-kit/.github/workflows/release.yml'
ok 'ci.yml uses release-kit/.github/workflows/release.yml'

check 'clean working tree'
if git diff --quiet "$TARGET" --; then
  ok 'working tree is clean'
else
  warn "working tree differs from $TARGET"
fi

check "$TARGET on a cached origin branch"
[[ -n $(git branch -r --contains "$TARGET" --list 'origin/*') ]] ||
  fail_check "$TARGET is not on any cached origin branch (try 'git fetch origin' or 'git push origin $BRANCH')"
ok "$TARGET is on a cached origin branch"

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

[[ $MODE != check ]] || exit "$FAIL"

echo "  PACKAGE:  $REPO"
echo "  TAG:      $TAG"

check "tag $TAG is unused locally"
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  fail_check "tag $TAG already exists locally"
fi
ok "tag $TAG is unused locally"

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
