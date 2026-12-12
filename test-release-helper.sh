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
printf "install: install-bin\n\ninstall-bin:\n\ttouch \$(DESTDIR)/bin\n\nuninstall:\n\trm -f \$(DESTDIR)/bin\n\ndist:\n\techo dist \$(DIST_VERSION)\n\n" > Makefile
printf "distcheck: dist\n\tcd artifacts/ && sha256sum -c SHA256SUMS\n" >> Makefile
cp "$scripts/version.sh" "$scripts/.gitattributes" .
printf '# NEWS\n\n## Release Helper Test 0.2.0\n\nNotes.\n' > NEWS.md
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

git commit -q --allow-empty -m 'Development work'
git push -q origin trunk
out=$("$helper" HEAD^)
grep -qF 'cannot create a lightweight tag with -n because HEAD^ already has annotated version tag v0.1.0' <<<"$out"
git tag -a v1.bad.format -m 'Valid suffix'
out=$("$helper")
grep -qF 'uses annotated tag v1.bad.format' <<<"$out"
git tag -d v1.bad.format >/dev/null

expect_failure "$helper" -n -f HEAD^
grep -qF 'cannot create lightweight tag: HEAD^ already has annotated version tag v0.1.0' "$work/failure"
[[ -z $(git tag -l '*.nightly*') ]]
[[ -z $(git --git-dir="$work/origin.git" tag -l '*.nightly*') ]]

git tag -a v1 -m 'Remote release'
git push -q origin refs/tags/v1
git tag -d v1 > /dev/null
expect_failure "$helper" --nightly -f
grep -qF 'annotated version tag refs/tags/v1 on origin' "$work/failure"
[[ -z $(git tag -l '*.nightly*') ]]
git push -q origin :refs/tags/v1

for tag in v1 v12.34 v1.2.3.4 v1.2.3.4.5; do
  echo "## Example $tag 2026-12-11" > NEWS.md
  out=$("$helper")
  grep -qxF "  [OK]     use $tag as annotated tag for -r" <<<"$out"
done

for chars in _ + '+@' ä; do
  echo "## Example v0.2.0-rc${chars}1" > NEWS.md
  expect_failure "$helper" -r -f
  grep -qF "cannot create release tag v0.2.0-rc${chars}1 because it contains invalid characters ($chars)" "$work/failure"
done
[[ -z $(git tag -l 'v0.2.0*') ]]
echo '# Example_project v0.2.0-rc.4.5.6' > NEWS.md
out=$("$helper")
grep -qF 'use v0.2.0-rc.4.5.6 as annotated tag for -r' <<<"$out"
git restore -- NEWS.md

# Report independent problems together, even with -f, and check origin last.
touch .version
expect_failure "$helper" --nightly -f
grep -qF 'read version.sh instead of .version' "$work/failure"
[[ -z $(git tag -l '*.nightly*') ]]
[[ -z $(git --git-dir="$work/origin.git" tag -l '*.nightly*') ]]

sed -i 's/[$](DESTDIR)//g; s/[$](DIST_VERSION)//g' Makefile
expect_failure env GIT_ALLOW_PROTOCOL=none "$helper" -r -f
grep -qF 'read version.sh instead of .version' "$work/failure"
grep -qF ' install does not use DESTDIR' "$work/failure"
grep -qF 'uninstall does not use DESTDIR' "$work/failure"
grep -qF 'distcheck does not use DIST_VERSION' "$work/failure"
grep -qF 'tag v0.2.0 is unused locally' "$work/failure"
tail -2 "$work/failure" | grep -qF 'cannot read version tags from origin'
grep -qFx '  Checks failed: 5' "$work/failure"
[[ -z $(git tag -l v0.2.0) ]]
rm .version
git restore -- Makefile

# Check mode shows the proposed lightweight tag and the NEWS.md release tag.
out=$(GIT_ALLOW_PROTOCOL=none "$helper")
grep -qF 'CI calls release-kit/.github/workflows/release.yml' <<<"$out"
grep -qF 'uses annotated tag v0.1.0 as the version base for HEAD' <<<"$out"
grep -qF 'use v0.1.0.nightly' <<<"$out"
grep -qF 'use v0.2.0 as annotated tag for -r' <<<"$out"

echo '## Unreleased' > NEWS.md
expect_failure "$helper"
grep -qF 'as lightweight tag for -n' "$work/failure"
grep -qF 'release version at the top of NEWS.md is required for -r' "$work/failure"

# -n can push a lightweight tag without a release version in NEWS.md.
"$helper" -n -f > "$work/lightweight"
lightweight=$(sed -n 's/^  TAG: *//p' "$work/lightweight")
[[ $lightweight =~ ^v0\.1\.0\.nightly[0-9]{10}$ ]]
[[ $(git cat-file -t "refs/tags/$lightweight") == commit ]]
git --git-dir="$work/origin.git" rev-parse -q --verify "refs/tags/$lightweight" >/dev/null

git restore NEWS.md

# -r -f pushes an annotated vX.Y.Z tag from the NEWS.md heading.
"$helper" -r -f > "$work/release"
grep -qx '  TAG:      v0.2.0' "$work/release"
[[ $(git cat-file -t refs/tags/v0.2.0) == tag ]]
git --git-dir="$work/origin.git" rev-parse -q --verify refs/tags/v0.2.0 >/dev/null

expect_failure "$helper" -r -f
grep -qF 'tag v0.2.0 already exists locally' "$work/failure"
grep -qF 'tag v0.2.0 already exists on origin' "$work/failure"
expect_failure "$helper"
grep -qF "tag v0.2.0 already exists locally" "$work/failure"
echo "## 0.3.0" > NEWS.md

sed -i '/^uninstall:/,+1d; s/[$](DIST_VERSION)//' Makefile
expect_failure "$helper"
grep -qF "define the 'uninstall' target" "$work/failure"
grep -qF 'distcheck does not use DIST_VERSION' "$work/failure"
grep -qF 'Checks failed: 2' "$work/failure"
git restore -- Makefile

echo "\$(error broken)" >> Makefile
printf '## Unreleased\n\n## v0.1.0\n' > NEWS.md
expect_failure "$helper" missing-commit
grep -qF 'cannot resolve commit: missing-commit' "$work/failure"
grep -qF 'make failed' "$work/failure"
grep -qF 'release version at the top of NEWS.md' "$work/failure"
grep -qF 'Checks failed: 3' "$work/failure"
git restore -- Makefile NEWS.md
echo "## 0.3.0" > NEWS.md

sed -i 's/^    uses:/    # uses:/' .github/workflows/ci.yml
expect_failure "$helper"
grep -qF 'ci.yml or release.yml must call release-kit' "$work/failure"

# --install puts version.sh, its .gitattributes entry and release.yml in place.
git rm -q version.sh
echo '*.png binary' > .gitattributes
expect_failure "$helper"
grep -qF 'run --install to add /version.sh' "$work/failure"
grep -qF "run --install to add '/version.sh export-subst'" "$work/failure"
grep -qF 'ci.yml or release.yml must call release-kit' "$work/failure"
expect_failure "$helper" --install -n
printf '/version\\.sh export-subst\n' >> .gitattributes
"$helper" --install > /dev/null
cmp version.sh "$scripts/version.sh"
[[ $(cat .gitattributes) == $'*.png binary\n/version.sh export-subst text eol=lf' ]]
grep -qF 'uses: tim-janik/release-kit/.github/workflows/release.yml@trunk' .github/workflows/release.yml
grep -qF "tags: [ 'v[0-9]*' ]" .github/workflows/release.yml
git add .; git commit -qm 'Install release-kit files'
git push -q origin trunk
"$helper" > /dev/null

touch .github/workflows/gh-release.sh
expect_failure "$helper"
grep -qF 'remove gh-release.sh' "$work/failure"
rm .github/workflows/gh-release.sh
# A Release job that runs the removed copy gets no second release.yml.
git rm -q .github/workflows/release.yml
printf '    - run: .github/workflows/gh-release.sh --upload\n' >> .github/workflows/ci.yml
expect_failure "$helper" --install
grep -qF 'remove gh-release.sh' "$work/failure"
[[ ! -e .github/workflows/release.yml ]]
git reset -q --hard
printf '# Release used to run gh-release.sh\n' >> .github/workflows/release.yml
"$helper" > /dev/null
git reset -q --hard

# Origin problems do not hide local checks and are reported together.
git remote set-url origin "$work/origin.git"
git commit -q --allow-empty -m 'Local only'
expect_failure "$helper"
grep -qF 'use v0.3.0 as annotated tag for -r' "$work/failure"
grep -qF 'origin is not a GitHub URL' "$work/failure"
grep -qF 'HEAD is not on any cached origin branch' "$work/failure"
echo 'Release helper tests passed.'
