# release-kit

Shared release tooling for the tim-janik repositories. Consumers call
workflows in this repository by branch, tag, or commit.

## Files

| file | purpose |
| --- | --- |
| `ircbot.py` | announces CI results on IRC |
| `test_ircbot.py` | unit tests for `ircbot.py` |
| `.github/workflows/ping-irc.yml` | reusable Ping-IRC job; callers pass `join(needs.*.result)`, no secrets required |
| `gh-release.sh` | builds and uploads GitHub releases |
| `.github/workflows/release.yml` | reusable Release job |
| `release-helper.sh` | checks a consumer repo and pushes release tags |
| `.github/workflows/ci.yml` | kit CI: runs the test suite and actionlint on every push to trunk |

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

## Development

Run `python3 test_ircbot.py`, `bash release-test.sh`, and
`bash release-helper-test.sh`. The kit's CI runs these tests on every push
to `trunk`. Consumers can pin a tag or commit to keep a fixed version.
