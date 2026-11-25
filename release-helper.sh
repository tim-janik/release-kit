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
and CI publishes them via .github/workflows/gh-release.sh. Then push a nightly
or release tag, CI creates the GitHub release.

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
OWNER=${URL%/*}
OWNER=${OWNER##*[/:]}
GH_REPO=$OWNER/$REPO
BRANCH=$(git symbolic-ref --short -q HEAD || echo HEAD)

if [[ -n $COMMITISH ]]; then
  check "commit $COMMITISH"
  git rev-parse -q --verify "${COMMITISH}^{commit}" >/dev/null || fail_check "cannot resolve commit: $COMMITISH"
  ok "commit $COMMITISH exists"
fi
TARGET=${COMMITISH:-HEAD}

if [[ $MODE != cliff ]]; then
  if [[ $MODE == release ]]; then
    check 'release commit matches HEAD'
    [[ $(git rev-parse "$TARGET") == "$(git rev-parse HEAD)" ]] ||
      fail_check '-r requires COMMITISH to be HEAD (release commit must match the working tree)'
    ok 'release commit matches HEAD'
  fi

  check 'distcheck and dist targets'
  MAKE_DB=$(make -pRrq : 2>/dev/null || :)
  MAKEFILES=$(sed -n 's/^MAKEFILE_LIST := //p' <<< "$MAKE_DB")
  [[ $MAKEFILES != *' '* ]] || MAKEFILES=${MAKEFILES%% *}...
  RULES=$(sed -n 's/^\(dist\|distcheck\):.*/\1/p' <<< "$MAKE_DB" | sort -u | paste -sd' ' || :)
  [[ " $RULES " == *' distcheck '* && " $RULES " == *' dist '* ]] ||
    fail_check "missing 'distcheck' or 'dist' target (found: ${RULES:-none}, ${MAKEFILES:-no makefile})"
  ok "distcheck and dist targets: $MAKEFILES"

  check 'CI release helper: .github/workflows/gh-release.sh'
  grep -q 'gh release' .github/workflows/gh-release.sh 2>/dev/null ||
    fail_check "missing 'gh release' in .github/workflows/gh-release.sh"
  ok 'gh-release.sh calls gh release'

  check 'CI release automation: .github/workflows/ci.yml'
  grep -q 'gh-release\.sh' .github/workflows/ci.yml 2>/dev/null ||
    fail_check 'ci.yml does not run .github/workflows/gh-release.sh'
  ok 'ci.yml runs gh-release.sh'

  if [[ -f .github/workflows/release-test.sh ]]; then
    check 'release test: .github/workflows/release-test.sh'
    if OUT=$(bash .github/workflows/release-test.sh 2>&1); then
      ok 'release-test.sh passed'
    else
      error '.github/workflows/release-test.sh failed'
      echo "$OUT" >&2
      exit 127
    fi
  fi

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
  exit 0
fi

[[ -z $COMMITISH ]] || die "COMMITISH does not apply to -c"
if [[ -s xnews.md && $FORCE -eq 0 ]]; then
  echo "  CLIFF     cached xnews.md (use -f to regenerate)"
  cat xnews.md
  exit 0
fi
check "GitHub owner and repo from 'origin'"
[[ ($URL == *://* || $URL == *@*) && "$OWNER/$REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] ||
  fail_check "cannot derive GitHub owner/repo from origin: $URL"
ok "GitHub repo: $GH_REPO"

check 'git-cliff is installed'
command -v git-cliff >/dev/null || fail_check 'git-cliff not installed'
ok 'git-cliff is installed'

echo "  CLIFF     $GH_REPO > xnews.md"
WORK=$(mktemp -d /tmp/release-cliff-XXXXXX)
trap 'rm -rf "$WORK"' EXIT
CONFIG=$WORK/cliff.toml
OUT=$WORK/news.md
cat > "$CONFIG" <<'CLIFF_EOF'
# git-cliff ~ default configuration file
# https://git-cliff.org/docs/configuration
[remote.github]
owner = "OWNER"
repo = "REPO"
[changelog]
# template for the changelog header
header = """
# Changelog\n
All notable changes to this project will be documented in this file.\n
"""
# template for the changelog body, https://keats.github.io/tera/docs/#introduction
body = """
{% raw %}\n{% endraw -%}
{% if version %}\
    ## [{{ version | trim_start_matches(pat="v") }}] - {{ timestamp | date(format="%Y-%m-%d") }}
{% else %}\
    ## [unreleased]
{% endif %}\
{% for group, commits in commits | group_by(attribute="group") %}
    ### {{ group | upper_first | trim }}:
    {%- for commit in commits | unique(attribute="message") %}
        * {% if commit.scope %}*({{ commit.scope }})* {% endif %}\
            {% if commit.breaking %}[**breaking**] {% endif %}\
            {{ commit.message | split(pat="\n") | first | upper_first | trim }}\
              {% for link in commit.links | unique(attribute="href") %} \n{{ link.href }}{%- endfor -%}\
              {% if commit.remote.pr_number %}, #{{ commit.remote.pr_number }}{%- endif %}\
    {% endfor %}
{% endfor %}\n
{%- if github -%}
{% if github.contributors | length != 0 %}
  ### Contributors
  Thanks to everyone who made this release happen!
{% for contributor in github.contributors %}
  * @{{ contributor.username }}
{%- endfor -%}
{%- endif %}
{%- endif %}
{% raw %}\n{% endraw -%}
"""
# template for the changelog footer
footer = """
<!-- generated by git-cliff -->
"""
# remove the leading and trailing s
trim = true
# postprocessors
postprocessors = [
  # { pattern = '<REPO>', replace = "https://github.com/orhun/git-cliff" }, # replace repository URL
  { pattern = '.*', replace_command = 'github-username-expander -' },  # '@jd' -> 'John Doe (@jd)'
  # Allow non-trimmed Tabs via special marker
  { pattern = '§', replace = '	' },
]
[git]
# parse the commits based on https://www.conventionalcommits.org
conventional_commits = true
# filter out the commits that are not conventional
filter_unconventional = false
# process each line of a commit as an individual commit
split_commits = false
# regex for preprocessing the commit messages
commit_preprocessors = [
  { pattern = 'Signed-off-by.*', replace = "" },
]
# regex for parsing and grouping commits
commit_parsers = [
  { message = "\\b[Aa]dd", group = "Added" },
  { message = "\\b[Ss]upport", group = "Added" },
  { message = "\\b[Ii]mplement", group = "Added" },
  { message = "\\b[Rr]emove", group = "Removed" },
  { message = "\\b[Dd]elete", group = "Removed" },
  { message = "\\b[Ss]kip", group = "Removed" },
  { message = "\\b[Dd]eprecate", body = "\\b[Dd]eprecate", group = "Deprecation" },
  { message = "\\b[Bb]reaking", body = "\\b[Bb]reaking", group = "Breaking" },
  { message = "\\b[Dd]epend", body = "\\b[Dd]epend", group = "Breaking" },
  { message = "\\b[Tt]est", group = "Fixed" },
  { message = "\\b[Ff]ix", group = "Fixed" },
  { message = "\\b[Ee]nsure", group = "Fixed" },
  { message = "^.*", group = "Changed" },
]
# https://git-cliff.org/docs/configuration/git/
link_parsers = [
  # Turn every #123 into a clickable GitHub issue link
  { pattern = "#(\\d+)\\b", href = "<REPO>/issues/$1" },
]
# Fail on a commit that is not matched by any commit parser.
fail_on_unmatched_commit = true
# filter out the commits that are not matched by commit parsers
filter_commits = false
# Any breaking changes will be protected against being skipped
protect_breaking_commits = true
# sort the tags topologically
topo_order = true
# sort the commits inside sections by oldest/newest order
sort_commits = "newest"
CLIFF_EOF
TOKEN=$(grep -m1 -oE '^ *GITHUB_TOKEN=[^ ]+' "$HOME/.config/credentials.sh" 2>/dev/null || :)
[[ -z $TOKEN ]] || export "${TOKEN// /}"
git-cliff -c "$CONFIG" --github-repo "$GH_REPO" -s all -u --tag-pattern '^v\d+\.\d+\.\d+$' | tee "$OUT" || die 'git-cliff failed'
mv "$OUT" xnews.md
