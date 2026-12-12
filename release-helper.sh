#!/usr/bin/env bash
# This Source Code Form is licensed MPL-2.0: http://mozilla.org/MPL/2.0
set -Eeuo pipefail

ME=${0##*/}
die() { echo "$ME: ${*:-aborted}" >&2; exit 127; }

RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' CYAN=$'\e[36m' RESET=$'\e[0m'
[[ -z ${NO_COLOR-} && -t 1 ]] || RED='' GREEN='' YELLOW='' CYAN='' RESET=''
CHECK_END=$'\n' RESULT_START=''
[[ ! -t 1 ]] || CHECK_END='' RESULT_START=$'\r\e[K'
check() { printf '  %s%-8s%s %s%s' "$CYAN" '[CHECK]' "$RESET" "$*" "$CHECK_END"; }
ok() { printf '%s  %s%-8s%s %s\n' "$RESULT_START" "$GREEN" '[OK]' "$RESET" "$*"; }
warn() { printf '%s  %s%-8s%s %s\n' "$RESULT_START" "$YELLOW" '[WARN]' "$RESET" "$*"; }
ERRORS=0
error() {
  printf '%s  %s%-8s%s %s\n' "$RESULT_START" "$RED" '[ERROR]' "$RESET" "$*"
  ((++ERRORS))
}
fail_check() { error "$*"; exit 127; }

MODE=check
FORCE=0
INSTALL=0
COMMITISH=
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--nightly)	MODE=lightweight ;;
    -r|--release)	MODE=release ;;
    -c|--cliff)		MODE=cliff ;;
    -f|--force)		FORCE=1 ;;
    -i|--install)	INSTALL=1 ;;
    -x)			set -x ;;
    -h|--help)
      cat <<EOF
Usage: $ME [OPTIONS] [COMMITISH]

Check that a GitHub repository uses release-kit: an annotated tag like v1 or v1.2.3,
/version.sh with export-subst, make install and uninstall with DESTDIR, make
distcheck with DIST_VERSION, and a workflow calling the kit's
.github/workflows/release.yml.
Push a lightweight tag for a prerelease or an annotated tag for a draft release.

Without options, check both -n and -r locally. Only -r requires a version in NEWS.md.
The helper checks tags on origin only when preparing to push.

Options:
  -n, --nightly      Push a lightweight tag vVERSION.nightlyYYMMDDhhmm (UTC)
  -r, --release      Push an annotated tag vVERSION from the NEWS.md heading
  -c, --cliff        Generate NEWS for unreleased commits via git-cliff into xnews.md
                     (cached xnews.md is shown again, -f regenerates it)
  -f, --force        Skip the confirmation prompt, regenerate cached xnews.md
  -i, --install      Copy version.sh, its .gitattributes entry and, unless CI
                     calls the kit already, a release.yml workflow, then check
  -x                 Enable shell debugging
  -h, --help         Show this help text and exit
EOF
      exit 0 ;;
    -*)			die "unknown option: $1 (try --help)" ;;
    *)			[[ -z $COMMITISH ]] || die "unexpected argument: $1 (one COMMITISH max)"
    			COMMITISH=$1 ;;
  esac
  shift
done
[[ $INSTALL -eq 0 || $MODE == check ]] || die 'run --install separately and commit its files before using -n or -r'

SCRIPT=$(readlink -f -- "$0")
KIT=${SCRIPT%/*}
CONFIG=$KIT/cliff.toml
TAG_PATTERN='v[0-9]+(\.[0-9]+)*([a-zA-Z]+[0-9]*|\.[a-zA-Z]+[0-9]+)?(-[a-zA-Z0-9.-]+)?'
USES_RELEASE_YML="^[[:space:]]*uses:[[:space:]]*['\"]?[[:alnum:]_-]+/release-kit/\.github/workflows/release\.yml@[^[:space:]#'\"]+"

old_release() {
  [[ -e .github/workflows/gh-release.sh ]] ||
    grep -qEs '^[^#]*(gh-release|release-test)\.sh' .github/workflows/*.yml
}

uses_release_workflow() {
  grep -Eqs "$USES_RELEASE_YML" .github/workflows/ci.yml .github/workflows/release.yml
}

# Check that 'origin' is on GitHub, set URL and REPO from it
origin_on_github() {
  check "Git remote 'origin' on GitHub"
  URL=$(git config --get remote.origin.url) || { error "add a GitHub remote named 'origin'"; return 1; }
  URL=${URL%/}
  URL=${URL%.git}
  REPO=${URL##*/}
  [[ $URL =~ github\.com[:/][^/]+/[^/]+$ ]] || { error "origin is not a GitHub URL: $URL"; return 1; }
  ok "Git remote 'origin' is on GitHub"
}

find_git_cliff() {
  local cache platform version archive url checksum
  check 'git-cliff'
  # Prefer a cached git-cliff release, look for a newer one every 24 hours.
  cache=${XDG_CACHE_HOME:-$HOME/.cache}/release-kit
  CLIFF=$cache/git-cliff
  platform=$(uname -sm)
  if [[ $platform == 'Linux x86_64' || $platform == 'Linux aarch64' ]] &&
     [[ ! -x $CLIFF || -n $(find "$CLIFF" -mmin +1440) ]]; then
    version=$(curl -fsSI -o /dev/null -w '%{redirect_url}' https://github.com/orhun/git-cliff/releases/latest) || :
    version=${version##*/v}
    if [[ -n $version && $("$CLIFF" --version 2>/dev/null) != "git-cliff $version" ]]; then
      archive=git-cliff-$version-${platform#* }-unknown-linux-musl.tar.gz
      url=https://github.com/orhun/git-cliff/releases/download/v$version/$archive
      echo "  FETCH     $archive"
      mkdir -p "$cache"
      { curl -fsSL -o "$cache/$archive" "$url" && checksum=$(curl -fsSL "$url.sha512") &&
          (cd "$cache" && sha512sum -c --status <<< "$checksum") &&
          tar -xzmf "$cache/$archive" -C "$cache" --strip-components=1 "git-cliff-$version/git-cliff"; } ||
        warn "cannot download $archive"
      rm -f "$cache/$archive"
    elif [[ -n $version ]]; then
      touch "$CLIFF"
    fi
  fi
  [[ -x $CLIFF ]] || CLIFF=$(command -v git-cliff) || fail_check 'cannot find or download git-cliff'
  ok "using git-cliff at $CLIFF"
}

generate_news() {
  [[ -z $COMMITISH ]] || die "COMMITISH does not apply to -c"
  origin_on_github || exit 127
  if [[ -s xnews.md && $FORCE -eq 0 ]]; then
    echo "  CLIFF     cached xnews.md (use -f to regenerate)"
    cat xnews.md
    return
  fi

  OWNER=${URL%/*}
  OWNER=${OWNER##*[/:]}
  GH_REPO=$OWNER/$REPO
  check "GitHub owner and repo from 'origin'"
  [[ ($URL == *://* || $URL == *@*) && "$GH_REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] ||
    fail_check "cannot derive GitHub owner/repo from origin: $URL"
  ok "found GitHub repository $GH_REPO on origin"

  check 'git-cliff config'
  [[ -f $CONFIG && -r $CONFIG ]] || fail_check "cannot read $CONFIG"
  ok "git-cliff can read $CONFIG"
  find_git_cliff

  echo "  CLIFF     $GH_REPO > xnews.md"
  WORK=$(mktemp -d /tmp/release-cliff-XXXXXX)
  trap 'rm -rf "$WORK"' EXIT
  OUT=$WORK/news.md
  # git-cliff queries the GitHub API; a token avoids rate limits, none is fine too.
  if [[ -z ${GITHUB_TOKEN-} ]] && T=$(gh auth token 2>/dev/null) && [[ -n $T ]]; then
    export GITHUB_TOKEN=$T
  fi
  # cliff.toml runs the kit's github-username-expander
  PATH=$KIT:$PATH "$CLIFF" -c "$CONFIG" --github-repo "$GH_REPO" -s all -u \
    --tag-pattern '^v[0-9]+(\.[0-9]+)*$' | tee "$OUT" || die 'git-cliff failed'
  mv "$OUT" xnews.md
}

install_kit() {
  echo "  INSTALL   version.sh and its .gitattributes entry"
  cp "$KIT/version.sh" version.sh
  if ! grep -qxF "$(cat "$KIT/.gitattributes")" .gitattributes 2>/dev/null; then
    [[ ! -f .gitattributes ]] || sed -i '/^\/\?version\\\?\.sh[[:space:]]/d' .gitattributes
    cat "$KIT/.gitattributes" >> .gitattributes
  fi
  if ! old_release && ! uses_release_workflow; then
    echo "  INSTALL   .github/workflows/release.yml"
    mkdir -p .github/workflows
    cat > .github/workflows/release.yml <<'EOF'
name: Release
on: { push: { tags: [ 'v[0-9]*' ] } }
permissions: { contents: read }
jobs:
  Release:
    permissions: { contents: write }  # allow github.token to create a release
    uses: tim-janik/release-kit/.github/workflows/release.yml@trunk
    # with: { docker-image: 'IMAGE', docker-env: 'VAR=VAL ...', setup: 'make deps' }
EOF
  fi
}

check_files() {
  local before=$ERRORS
  [[ -f version.sh ]] || error 'run --install to add /version.sh'
  [[ $(git check-attr export-subst -- version.sh) == *': set' ]] ||
    error "run --install to add '/version.sh export-subst' to .gitattributes"
  [[ ! -e .version ]] || error 'read version.sh instead of .version, then remove .version'
  if (( ERRORS == before )); then
    ok 'git archive embeds the version in /version.sh via export-subst'
  fi

  if old_release; then
    error 'remove gh-release.sh, release-test.sh and their calls from .github/workflows/'
  fi
  if uses_release_workflow; then
    ok 'CI calls release-kit/.github/workflows/release.yml'
  else
    error 'ci.yml or release.yml must call release-kit/.github/workflows/release.yml (try --install)'
  fi
}

make_rule() {
  awk -v target="$1:" '
    /^# Files$/ { files = 1 }
    files && index($0, target) == 1 { found = 1 }
    found && /^$/ { exit }
    found { print }
  ' <<< "$MAKE_DB"
}

check_make_target() {
  local target=$1 variable=$2 rule prerequisite
  local -a prerequisites
  rule=$(make_rule "$target")
  if [[ -z $rule ]]; then
    error "define the '$target' target in ${MAKEFILES:-a makefile}"
    return
  fi
  read -ra prerequisites <<< "${rule#*:}"
  for prerequisite in "${prerequisites[@]}"; do
    [[ $prerequisite == '|' ]] || rule+=$'\n'$(make_rule "$prerequisite")
  done
  if [[ $rule == *"$variable"* ]]; then
    ok "$target uses $variable"
  else
    error "$target does not use $variable in its recipe or direct prerequisites"
  fi
}

check_make() {
  local MAKE_DB MAKEFILES
  check 'install, uninstall and distcheck targets'
  # make -q exits 1 when targets are out of date, 2 on errors.
  if MAKE_DB=$(LC_ALL=C make -prq) || [[ $? == 1 ]]; then
    MAKEFILES=$(sed -n 's/^MAKEFILE_LIST := //p' <<< "$MAKE_DB")
    check_make_target install DESTDIR
    check_make_target uninstall DESTDIR
    check_make_target distcheck DIST_VERSION
  else
    error 'make failed, see the error above'
  fi
}

set_tag() {
  local invalid=${2//[a-zA-Z0-9.-]/}
  if [[ -n $invalid ]]; then
    error "cannot create $1 tag $2 because it contains invalid characters ($invalid)"
  elif [[ ! $2 =~ ^$TAG_PATTERN$ ]] || ! git check-ref-format "refs/tags/$2"; then
    error "cannot create $1 tag $2 because it is not a valid version tag"
  else
    TAG=$2
    if [[ $1 == lightweight ]]; then
      ok "use $TAG as lightweight tag for -n"
    else
      ok "use $TAG as annotated tag for -r"
    fi
  fi
}

check_lightweight() {
  local base=$1 release_tag stamp
  if release_tag=$(git describe --exact-match --match='v[0-9]*' "$COMMIT" 2>/dev/null); then
    if [[ $MODE == lightweight ]]; then
      error "cannot create lightweight tag: $TARGET already has annotated version tag $release_tag"
    else
      warn "cannot create a lightweight tag with -n because $TARGET already has annotated version tag $release_tag"
    fi
  elif [[ $base =~ ^v[0-9]+(\.[0-9]+)* ]] && stamp=$(date --utc +%y%m%d%H%M); then
    set_tag lightweight "${BASH_REMATCH[0]}.nightly$stamp"
  else
    error 'could not derive a lightweight tag from a version tag'
  fi
}

check_commit() {
  local vtag
  if [[ $MODE == release && $COMMIT != "$(git rev-parse HEAD)" ]]; then
    error 'use HEAD with -r because the release commit must match the working tree'
  fi
  if git diff --quiet "$COMMIT" --; then
    ok 'working tree is clean'
  else
    warn "working tree differs from $TARGET"
  fi
  if ! vtag=$(git describe --abbrev=0 --match='v[0-9]*' --exclude='*[!a-zA-Z0-9.-]*' "$COMMIT" 2>/dev/null); then
    error "git describe needs an annotated version tag at or before $TARGET (try: git tag -a v0.0.0 -m v0.0.0)"
  elif [[ ! $vtag =~ ^$TAG_PATTERN$ ]]; then
    error "cannot use annotated tag $vtag as a base. Expected v followed by dot-separated numbers and an optional suffix like -rc.1"
  else
    ok "git describe uses annotated tag $vtag as the version base for $TARGET"
    [[ $MODE == release ]] || check_lightweight "$vtag"
  fi
}

check_news() {
  local version
  if [[ -f NEWS.md ]] &&
     version=$(awk '/^##? / {
       for (i = 2; i <= NF; i++)
         if ($i ~ /^v?[0-9]/ && $i !~ /^[0-9]+-[0-9]+-[0-9]+$/) { print $i; exit }
       if ($1 == "##") exit
     }' NEWS.md) &&
     [[ -n $version ]]; then
    set_tag release "v${version#v}"
  else
    error 'release version at the top of NEWS.md is required for -r'
  fi
}

check_local_tag() {
  if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    error "tag $TAG already exists locally"
  else
    ok "tag $TAG is unused locally"
  fi
}

check_cached_branch() {
  if [[ -n $(git branch -r --contains "$COMMIT" --list 'origin/*') ]]; then
    ok "$TARGET is on a cached origin branch"
  else
    error "$TARGET is not on any cached origin branch (try 'git fetch origin' or 'git push origin $BRANCH')"
  fi
}

check_remote_tags() {
  local before=$ERRORS remote_tags hash ref
  local -a refs=("refs/tags/$TAG")
  if [[ $MODE == lightweight ]]; then
    refs+=('refs/tags/v[0-9]*^{}')
  fi
  check "tag $TAG is unused on origin"
  if ! remote_tags=$(git ls-remote origin "${refs[@]}"); then
    error 'cannot read version tags from origin'
    return
  fi
  while read -r hash ref; do
    if [[ $ref == "refs/tags/$TAG" ]]; then
      error "tag $TAG already exists on origin"
    elif [[ $hash == "$COMMIT" && $ref != "refs/tags/$TAG^{}" ]]; then
      error "cannot create lightweight tag: $TARGET already has annotated version tag ${ref%'^{}'} on origin"
    fi
  done <<< "$remote_tags"
  if (( ERRORS == before )); then
    ok "tag $TAG is unused on origin"
  fi
}

check 'Git repository'
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || fail_check 'run this helper inside a Git repository'
ok "found Git repository at $ROOT"
cd "$ROOT"

if [[ $MODE == cliff ]]; then
  generate_news
  exit 0
fi

BRANCH=$(git symbolic-ref --short -q HEAD || echo HEAD)
TARGET=${COMMITISH:-HEAD}
TAG=
if ! COMMIT=$(git rev-parse -q --verify "$TARGET^{commit}"); then
  error "cannot resolve commit: $TARGET"
fi
if [[ $INSTALL == 1 && ( -z $COMMITISH || -n $COMMIT ) ]]; then
  install_kit
fi

check_files
check_make
if [[ -n $COMMIT ]]; then
  check_commit
fi
if [[ $MODE != lightweight ]]; then
  check_news
fi
if [[ $MODE != check && -n $TAG ]]; then
  check_local_tag
fi

if [[ -n $COMMIT ]]; then
  check_cached_branch
fi
if origin_on_github && [[ $MODE != check && -n $TAG ]]; then
  check_remote_tags
fi

if (( ERRORS )); then
  echo "  Checks failed: $ERRORS"
  exit 1
fi
[[ $MODE != check ]] || exit 0

echo "  PACKAGE:  $REPO"
echo "  TAG:      $TAG"
git -P log --graph -1 --oneline "$COMMIT"
if [[ $FORCE == 0 ]]; then
  Y=
  read -r -e -p "Push \`${COMMITISH:-$BRANCH}\` tagged as $TAG (y/n) ? " Y || die
  [[ $Y == [YyJj1]* ]] || die
fi
set -x
if [[ $MODE == release ]]; then
  git tag -m "$REPO ${TAG#v}" "$TAG" "$COMMIT"
else
  git tag "$TAG" "$COMMIT"
fi
git push origin "$TAG"
