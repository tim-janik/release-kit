# release-kit

Shared release tooling for the tim-janik repositories. Consumers call
workflows in this repository by branch, tag, or commit.

## Files

| file | purpose |
| --- | --- |
| `ircbot.py` | announces CI results on IRC |
| `test_ircbot.py` | unit tests for `ircbot.py` |
| `.github/workflows/ping-irc.yml` | reusable Ping-IRC job; callers pass `join(needs.*.result)`, no secrets required |
| `gh-release.sh` | builds release assets via `make distcheck` and creates the GitHub release |
| `test-release.sh` | offline tests for `gh-release.sh` |
| `.github/workflows/release.yml` | reusable Release job; callers pass docker-image, docker-env or setup inputs |
| `release-helper.sh` | maintainer tool: checks a consumer repo, pushes nightly/release tags |
| `github-username-expander` | turns `@user` into `Full Name (@user)` in `-c` notes |
| `test-release-helper.sh` | offline tests for `release-helper.sh` |
| `.github/workflows/ci.yml` | kit CI: runs the test suites, shellcheck and actionlint on every push to trunk |

## Consumer wiring

Announce CI results from any repository:

```yaml
  Ping-IRC:
    # !cancelled() && push on trunk or tag, needs: [ CI, Release ]
    uses: tim-janik/release-kit/.github/workflows/ping-irc.yml@trunk
    with: { jobs: "${{ join(needs.*.result, ' ') }}" }   # no secrets: inherit
```

Scheduled (nightly) runs carry no push payload, so they pass a `title` and
get "<title> <git describe --always> - <run URL>" announced; the kit checks
out the caller repository just to run `git describe`:

```yaml
  Ping-IRC:
    # schedule: cron '42 3 * * *', needs: [ Distcheck ]
    uses: tim-janik/release-kit/.github/workflows/ping-irc.yml@trunk
    with:
      jobs: "${{ join(needs.*.result, ' ') }}"
      title: 'Distcheck'
```

## GitHub releases

Replace the caller's Release job with a call to `release.yml`. Keep the
tag filter, `needs`, and write permission. The workflow runs the kit's
root `gh-release.sh` in the caller checkout. Remove the caller's copies of
`gh-release.sh` and `release-test.sh` under `.github/workflows/` and any
calls to those copies, including calls from Makefiles.

```yaml
  Release:
    if: github.ref_type == 'tag'
    needs: [ Build-And-Test ]
    permissions: { contents: write }
    uses: tim-janik/release-kit/.github/workflows/release.yml@trunk
```

Under `with`, pass the existing Docker image as `docker-image` and any
space-separated Docker variables as `docker-env`. This covers cmscout and
anklang. For jj-fzf, pass the existing package install commands as a
multiline `setup` value. Setup runs in the caller checkout.

The caller needs `.version` and a `.version export-subst` entry in
`.gitattributes`. `make distcheck` must honor `DIST_VERSION` and write the
release files and `SHA256SUMS` to `artifacts/`. An annotated tag creates a
draft and needs a matching top entry in `NEWS.md`. A lightweight tag
creates a public prerelease.

## Release helper

Maintainers check a consumer repository and push release tags with the
helper, run from inside the consumer checkout:

    /path/to/release-kit/release-helper.sh           # checks, shows nightly and release tag
    /path/to/release-kit/release-helper.sh -n -f     # push lightweight nightly tag
    /path/to/release-kit/release-helper.sh -r -f     # push annotated vX.Y.Z tag from NEWS.md

It verifies the `dist`/`distcheck` make rules, the ci.yml release workflow
wiring, a clean tree and origin coverage, then pushes the tag; CI creates the
GitHub release. The kit's CI runs `test-release.sh` and
`test-release-helper.sh`, consumers never run them.

`-c` writes git-cliff notes for unreleased commits to `xnews.md`. It reads
`GITHUB_TOKEN`, or else `gh auth token`, to avoid GitHub API rate limits.
It downloads git-cliff into `~/.cache/release-kit/` and uses that over an
installed one. Every 7 days it looks for a newer git-cliff release.

## Development

Run `python3 test_ircbot.py`, `bash test-release.sh`, and
`bash test-release-helper.sh`. The kit's CI runs these tests on every push
to `trunk`. Consumers can pin a tag or commit to keep a fixed version.
