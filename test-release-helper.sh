#!/usr/bin/env bash
# This Source Code Form is licensed MPL-2.0: http://mozilla.org/MPL/2.0/
set -Eeuo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
helper=$scripts/release-helper.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset GITHUB_TOKEN
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# Consumer repository with dist/distcheck rules, NEWS.md and release wiring.
git init -q --initial-branch=trunk "$work/repo"
cd "$work/repo"
git config user.name 'Release Helper Test'
git config user.email rht@example.invalid
printf "install: install-bin\n\ninstall-bin:\n\ttouch \$(DESTDIR)/bin\n\ndist:\n\techo dist \$(DIST_VERSION)\n\n" > Makefile
printf "distcheck: dist\n\tcd artifacts/ && sha256sum -c SHA256SUMS\n" >> Makefile
cp "$scripts/version.sh" "$scripts/.gitattributes" .
printf '## Release Helper Test 0.2.0\n\nNotes.\n' > NEWS.md
mkdir -p .github/workflows
cat > .github/workflows/ci.yml <<'EOF'
name: CI
on: { push: { tags: [ 'v*' ] } }
jobs:
  Release:
    if: github.ref_type == 'tag'
    permissions: { contents: write }
    uses: tim-janik/release-kit/.github/workflows/release.yml@trunk
EOF
git add .; git commit -qm 'Consumer wiring'
git tag -a v0.1.0 -m v0.1.0
git clone -q --bare "$work/repo" "$work/origin.git"
git remote add origin https://github.com/owner/example.git
git config url."$work/origin.git".insteadOf https://github.com/owner/example.git
git fetch -q origin

expect_failure()
{
  if "$@" > "$work/failure" 2>&1; then
    echo "Expected failure: $*" >&2
    exit 1
  fi
}

# Check mode shows the derivable nightly tag and the NEWS.md release tag.
out=$("$helper")
grep -qF 'CI calls release-kit/.github/workflows/release.yml' <<<"$out"
grep -qF 'nightly tag: v0.1.0.nightly' <<<"$out"
grep -qF 'release tag: v0.2.0' <<<"$out"

# -n -f pushes a lightweight nightly tag to origin.
"$helper" -n -f > "$work/nightly"
nightly=$(sed -n 's/^  TAG: *//p' "$work/nightly")
[[ $nightly == v0.1.0.nightly[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9] ]]
[[ $(git cat-file -t "refs/tags/$nightly") == commit ]]
git --git-dir="$work/origin.git" rev-parse -q --verify "refs/tags/$nightly" >/dev/null

# -r -f pushes an annotated vX.Y.Z tag from the NEWS.md heading.
"$helper" -r -f > "$work/release"
grep -qx '  TAG:      v0.2.0' "$work/release"
[[ $(git cat-file -t refs/tags/v0.2.0) == tag ]]
git --git-dir="$work/origin.git" rev-parse -q --verify refs/tags/v0.2.0 >/dev/null

expect_failure "$helper" -r -f
grep -qF 'tag v0.2.0 already exists locally' "$work/failure"

sed -i 's/ [$](DIST_VERSION)//' Makefile
expect_failure "$helper"
grep -qF 'does not use DIST_VERSION' "$work/failure"
git restore -- Makefile

sed -i 's/[$](DESTDIR)//' Makefile
expect_failure "$helper"
grep -qF 'does not use DESTDIR' "$work/failure"
git restore -- Makefile

printf '$(error broken)\n' >> Makefile
expect_failure "$helper"
grep -qF 'make failed' "$work/failure"
git restore -- Makefile

touch .version
expect_failure "$helper"
grep -qF 'read version.sh instead of .version' "$work/failure"
rm .version

sed -i 's/^    uses:/    # uses:/' .github/workflows/ci.yml
expect_failure "$helper"
grep -qF 'ci.yml or release.yml must call release-kit' "$work/failure"

# --install puts version.sh, its .gitattributes entry and release.yml in place.
git rm -q version.sh
printf '*.png binary\n/version\\.sh export-subst\n' > .gitattributes
expect_failure "$helper"
grep -qF 'missing /version.sh (try --install)' "$work/failure"
expect_failure "$helper" --install -n
"$helper" --install > /dev/null
cmp version.sh "$scripts/version.sh"
[[ $(cat .gitattributes) == $'*.png binary\n/version.sh export-subst text eol=lf' ]]
grep -qF 'uses: tim-janik/release-kit/.github/workflows/release.yml@trunk' .github/workflows/release.yml
git add .; git commit -qm 'Install release-kit files'
git push -q origin trunk
"$helper" > /dev/null

printf 'distcheck:\n\ttrue\n' >> Makefile
expect_failure "$helper"
grep -qF "distcheck recipe lacks 'artifacts/' or 'SHA256SUMS'" "$work/failure"
git restore -- Makefile

touch .github/workflows/gh-release.sh
expect_failure "$helper"
grep -qF "make ci.yml's Release job call release-kit" "$work/failure"
rm .github/workflows/gh-release.sh
# A Release job that runs the removed copy gets no second release.yml.
git rm -q .github/workflows/release.yml
printf '    - run: .github/workflows/gh-release.sh --upload\n' >> .github/workflows/ci.yml
expect_failure "$helper" --install
grep -qF "make ci.yml's Release job call release-kit" "$work/failure"
[[ ! -e .github/workflows/release.yml ]]
git reset -q --hard
printf '# Release used to run gh-release.sh\n' >> .github/workflows/release.yml
"$helper" > /dev/null
git reset -q --hard

# Origin problems do not hide local checks and are reported together.
git remote set-url origin "$work/origin.git"
git commit -q --allow-empty -m 'Local only'
expect_failure "$helper"
grep -qF 'release tag: v0.2.0' "$work/failure"
grep -qF 'origin is not a GitHub URL' "$work/failure"
grep -qF 'HEAD is not on any cached origin branch' "$work/failure"
echo 'Release helper tests passed.'
