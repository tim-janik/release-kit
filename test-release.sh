#!/usr/bin/env bash
# This Source Code Form is licensed MPL-2.0: http://mozilla.org/MPL/2.0
set -Eeuo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset GITHUB_REF_TYPE GITHUB_REF_NAME GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
unset DOCKER_IMAGE DOCKER_ENV DOCKER_PLATFORM
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$work/repo" "$work/bin"
cd "$work/repo"
git init -q --initial-branch=trunk
git config user.name 'Release Test'
git config user.email test-release@example.invalid
git remote add origin git@example.invalid:owner/example.git
cp "$scripts/version.sh" "$scripts/.gitattributes" .
git add .; git commit -qm baseline; git tag v0.0.0
[[ $(bash version.sh -V) == 0.0.0 ]]
bash version.sh --bake > "$work/baked.sh"
[[ $(bash "$work/baked.sh" -V) == 0.0.0 ]]
printf '# NEWS\n\n## 0.1.0-rc.5\n\nCandidate notes.\n\n## 0.0.0\n\nOld notes.\n' > NEWS.md
git add NEWS.md; git commit -qm 'Add release notes'
git tag -a v0.1.0-rc.5 -m candidate
git commit -qm 'Nightly work' --allow-empty
git tag v0.1.0-nightly.1
nightly_hash=$(git rev-parse --short HEAD)

# version.sh describes from annotated tags only, also on a nightly tag.
[[ $(git archive HEAD version.sh | tar -xOf - | bash -s -- -V) == 0.1.0-rc.5-1+g* ]]
for option in deb rpm docker go npm pypi; do
  case $option in
    deb|rpm) expected="0.1.0~rc.5.1+g$nightly_hash" ;;
    docker)  expected="0.1.0-rc.5-1-g$nightly_hash" ;;
    go|npm)  expected="0.1.0-rc.5.1+g$nightly_hash" ;;
    pypi)    expected="0.1.0-rc.5-1" ;;
  esac
  [[ $(bash version.sh "--$option" -V) == "$expected" ]]
  [[ $(bash version.sh "-$option" -V) == "$expected" ]]
done
# Bake the current version or an override and keep the date.
bash version.sh --bake "$(bash version.sh -V)" > "$work/baked.sh"
[[ $(bash "$work/baked.sh") == "$(bash version.sh)" ]]
bash version.sh --bake 1.2.3 > "$work/baked.sh"
[[ $(bash "$work/baked.sh" -V) == 1.2.3 ]]
bash version.sh -bake 1.2.3.nightly4+gabc > "$work/baked.sh"
[[ $(bash "$work/baked.sh") == "1.2.3.nightly4+gabc $(bash version.sh -D)" ]]
bash version.sh -bake '' > "$work/baked.sh"
[[ $(bash "$work/baked.sh") == "$(bash version.sh)" ]]

export GH_TEST_LOG="$work/gh.log" GH_TEST_NOTES="$work/notes" DOCKER_TEST_LOG="$work/docker.log"
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$@" >> "$GH_TEST_LOG"
while [[ $# -gt 0 ]]; do
  [[ $1 != --notes-file ]] || cp "$2" "$GH_TEST_NOTES"
  shift
done
exit "${GH_TEST_STATUS:-0}"
EOF
cat > "$work/bin/make" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ ${1-} == distcheck && ${2-} == DIST_VERSION=[0-9]* ]]
if [[ ${FAKE_MAKE_STATUS:-0} != 0 ]]; then
  echo 'make: simulated failure' >&2
  exit "$FAKE_MAKE_STATUS"
fi
version=${FAKE_MAKE_VERSION:-${2#DIST_VERSION=}}
rm -rf artifacts && mkdir artifacts
printf 'Test archive\n' > "artifacts/example-$version.tar.xz"
(cd artifacts && sha256sum "example-$version.tar.xz" > SHA256SUMS)
if [[ -n ${FAKE_MAKE_BADSUM-} ]]; then
  printf 'Tampered\n' >> "artifacts/example-$version.tar.xz"
fi
EOF
cat > "$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$@" >> "$DOCKER_TEST_LOG"
args=("$@")
for i in "${!args[@]}"; do
  [[ ${args[i]} != make ]] || exec "${args[@]:i}"
done
EOF
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"

expect_failure()
{
  if "$@" > "$work/failure" 2>&1; then
    echo "Expected failure: $*" >&2
    exit 1
  fi
}

expect_failure bash version.sh --bake v1.2.3
expect_failure bash version.sh -bake "1.2.3'x"

for tag in v1 v1.2 v1.2.3.4 v1.2.3.4.5 v2026.12-custom.1; do
  git tag -a "$tag" -m "$tag"
  echo "## $tag 2026-12-11" > NEWS.md
  [[ $(bash version.sh -V) == "${tag#v}" ]]
  [[ $(git archive HEAD version.sh | tar -xOf - | bash -s -- -V) == "${tag#v}" ]]
  bash version.sh -bake "${tag#v}" > "$work/baked.sh"
  [[ $(bash "$work/baked.sh" -V) == "${tag#v}" ]]
  [[ $(bash "$work/baked.sh" -go -V) == "${tag#v}" ]]
  "$scripts/gh-release.sh" "$tag" > "$work/echo"
  git tag -d "$tag" >/dev/null
done
git restore NEWS.md
for tag in v1_custom v1+build; do
  git tag -a "$tag" -m "$tag"
  [[ $(bash version.sh -V) == 0.1.0-rc.5-1+g* ]]
  expect_failure "$scripts/gh-release.sh" "$tag"
  grep -qF "invalid release tag: $tag" "$work/failure"
  git tag -d "$tag" >/dev/null
done
git tag -a "v1'2" -m 'Unrelated tag'
[[ $(git archive HEAD version.sh | tar -xOf - | bash -s -- -V) == 0.1.0-rc.5-1+g* ]]
git tag -d "v1'2" >/dev/null

# First lightweight tag has no earlier release.
git checkout -q v0.0.0
"$scripts/gh-release.sh" v0.0.0 > "$work/echo"
grep -qE '(^| )--prerelease( |$)' "$work/echo"
grep -q baseline artifacts/.notes
[[ ! -s $GH_TEST_LOG ]]
# Annotated tag on its own commit: draft release with NEWS.md notes.
git checkout -q v0.1.0-rc.5
"$scripts/gh-release.sh" v0.1.0-rc.5 > "$work/echo"
grep -q 'gh release create' "$work/echo"
grep -q -- '--verify-tag' "$work/echo"
grep -qE '(^| )--draft( |$)' "$work/echo"
grep -q 'Candidate notes.' "$work/echo"
expect_failure grep -q 'Old notes.' "$work/echo"
[[ ! -s $GH_TEST_LOG ]]
GITHUB_REF_NAME=v0.1.0-rc.5 "$scripts/gh-release.sh" --upload
[[ $(grep -cx create "$GH_TEST_LOG") == 1 ]]
grep -qx -- '--verify-tag' "$GH_TEST_LOG"
grep -qx -- '--draft' "$GH_TEST_LOG"
grep -qx 'artifacts/SHA256SUMS' "$GH_TEST_LOG"
grep -qx 'artifacts/example-0.1.0-rc.5.tar.xz' "$GH_TEST_LOG"
grep -qxi 'example 0.1.0-rc.5' "$GH_TEST_LOG"
grep -qx 'Candidate notes.' "$GH_TEST_NOTES"
expect_failure grep -q 'Old notes.' "$GH_TEST_NOTES"
printf '## 0.1.0-rc.50\n' > NEWS.md
expect_failure env FAKE_MAKE_STATUS=3 "$scripts/gh-release.sh" v0.1.0-rc.5
grep -q 'NEWS mismatch' "$work/failure"
printf '## Unreleased\n\nFuture notes.\n\n## 0.1.0-rc.5\n\nCandidate notes.\n' > NEWS.md
expect_failure env FAKE_MAKE_STATUS=3 "$scripts/gh-release.sh" v0.1.0-rc.5
grep -q 'NEWS mismatch' "$work/failure"
rm NEWS.md
expect_failure env FAKE_MAKE_STATUS=3 "$scripts/gh-release.sh" v0.1.0-rc.5
grep -q 'NEWS mismatch' "$work/failure"

# Lightweight tag on the trunk tip: prerelease with git-log notes.
git checkout -q -- NEWS.md
git checkout -q trunk
: > "$GH_TEST_LOG"
"$scripts/gh-release.sh" v0.1.0-nightly.1 > "$work/echo"
grep -q 'gh release create' "$work/echo"
grep -qE '(^| )--prerelease( |$)' "$work/echo"
grep -q 'Nightly work' "$work/echo"
expect_failure grep -q 'Add release notes' "$work/echo"
expect_failure grep -q baseline "$work/echo"
[[ ! -s $GH_TEST_LOG ]]
"$scripts/gh-release.sh" --upload v0.1.0-nightly.1
[[ $(grep -cx create "$GH_TEST_LOG") == 1 ]]
grep -qx -- '--prerelease' "$GH_TEST_LOG"
grep -qxi 'example 0.1.0-nightly.1' "$GH_TEST_LOG"
grep -qx "artifacts/example-0.1.0-nightly.1+g$nightly_hash.tar.xz" "$GH_TEST_LOG"
grep -q 'Nightly work' "$GH_TEST_NOTES"
expect_failure grep -q baseline "$GH_TEST_NOTES"

# Lightweight tag with a matching top NEWS entry: prerelease with NEWS notes.
git checkout -qb candidate
printf '# NEWS\n\n## Example v0.1.2-rc1: 2026-12-11\n\nRC notes.\n\n## 0.1.0-rc.5\n\nOld notes.\n' > NEWS.md
git add NEWS.md; git commit -qm 'Candidate work'
git tag v0.1.2-rc1
: > "$GH_TEST_LOG"
"$scripts/gh-release.sh" --upload v0.1.2-rc1 > "$work/echo"
grep -qx -- '--prerelease' "$GH_TEST_LOG"
grep -qx 'RC notes.' "$GH_TEST_NOTES"
expect_failure grep -q 'Old notes.' "$GH_TEST_NOTES"
expect_failure grep -q 'Candidate work' "$GH_TEST_NOTES"
for heading in '## Unreleased' '## 0.1.2-rc10'; do
  printf '%s\n\nFuture notes.\n\n## 0.1.2-rc1\n\nRC notes.\n' "$heading" > NEWS.md
  "$scripts/gh-release.sh" v0.1.2-rc1 > "$work/echo"
  grep -q 'Candidate work' artifacts/.notes
  grep -q "Nightly work" artifacts/.notes
  expect_failure grep -q 'RC notes.' artifacts/.notes
done
git checkout -q -- NEWS.md
git checkout -q trunk

# Long git log notes are cut at a paragraph to fit GitHub's 125000 character limit.
git checkout -qb longlog
{ printf 'Long log\n\n'; printf 'Paragraph %s pads the git log beyond the release body limit.\n\n' {1..3000}; } |
  git commit -q --allow-empty -F -
git tag v0.1.0-nightly.3
"$scripts/gh-release.sh" v0.1.0-nightly.3 > "$work/echo"
(( $(wc -m < artifacts/.notes) <= 125000 ))
grep -q 'Long log' artifacts/.notes
expect_failure grep -q 'Paragraph 3000 pads' artifacts/.notes
[[ $(grep -B1 -Fx '[...]' artifacts/.notes | head -n1) =~ ^[[:space:]]*$ ]]
git checkout -q trunk

: > "$GH_TEST_LOG"
git tag -a v0.1.0-nightly.2 -m 'second tag'
expect_failure env FAKE_MAKE_STATUS=3 "$scripts/gh-release.sh" --upload v0.1.0-nightly.1
grep -qF 'lightweight tag v0.1.0-nightly.1 is on a commit with an annotated version tag' "$work/failure"
[[ ! -s $GH_TEST_LOG ]]
git tag -d v0.1.0-nightly.2 > /dev/null

# Docker mode: each DOCKER_ENV item gets its own --env, image precedes the command.
: > "$GH_TEST_LOG"
export DOCKER_IMAGE='example-ci:latest' DOCKER_ENV='GOPATH=/tmp/go GOCACHE=/tmp/go-build'
GITHUB_REF_NAME=v0.1.0-nightly.1 "$scripts/gh-release.sh" --upload --docker
[[ $(grep -B1 -x 'GOPATH=/tmp/go' "$DOCKER_TEST_LOG" | head -n1) == --env ]]
[[ $(grep -cx -- '--env' "$DOCKER_TEST_LOG") == 4 ]]
grep -qx 'GOCACHE=/tmp/go-build' "$DOCKER_TEST_LOG"
[[ $(tail -n4 "$DOCKER_TEST_LOG") == $'example-ci:latest\nmake\ndistcheck\nDIST_VERSION=0.1.0-nightly.1+g'"$nightly_hash" ]]
[[ $(grep -cx create "$GH_TEST_LOG") == 1 ]]
unset DOCKER_IMAGE DOCKER_ENV

: > "$GH_TEST_LOG"
expect_failure env GH_TEST_STATUS=9 "$scripts/gh-release.sh" --upload v0.1.0-nightly.1
[[ $(grep -cx create "$GH_TEST_LOG") == 1 ]]
expect_failure grep -Eq '^(list|delete|upload|api)$' "$GH_TEST_LOG"
: > "$GH_TEST_LOG"
expect_failure env FAKE_MAKE_BADSUM=1 "$scripts/gh-release.sh" --upload v0.1.0-nightly.1
[[ ! -s $GH_TEST_LOG ]]
expect_failure env FAKE_MAKE_VERSION=0.1.0-nightly.1 "$scripts/gh-release.sh" --upload v0.1.0-nightly.1
grep -qF "SHA256SUMS lacks example-0.1.0-nightly.1+g$nightly_hash" "$work/failure"
[[ ! -s $GH_TEST_LOG ]]
expect_failure env FAKE_MAKE_STATUS=3 "$scripts/gh-release.sh" --upload v0.1.0-nightly.1
expect_failure "$scripts/gh-release.sh" v0.0.0
grep -qF 'v0.0.0 does not point to HEAD' "$work/failure"
expect_failure "$scripts/gh-release.sh"
grep -qF 'missing release tag' "$work/failure"
expect_failure "$scripts/gh-release.sh" --docker v0.1.0-nightly.1
[[ ! -s $GH_TEST_LOG ]]
echo 'Release tests passed.'
