# release-kit

Shared release tooling for the tim-janik repositories. Consumers call
workflows in this repository by branch, tag, or commit.

## Files

| file | purpose |
| --- | --- |
| `ircbot.py` | announces CI results on IRC |
| `test_ircbot.py` | unit tests for `ircbot.py` |
| `.github/workflows/ping-irc.yml` | reusable Ping-IRC job; callers pass `join(needs.*.result)`, no secrets required |
| `gh-release.sh` | builds release assets and creates the GitHub release |
| `test-release.sh` | offline tests for `gh-release.sh` |
| `.github/workflows/release.yml` | reusable Release job; takes docker-image, docker-env or setup |
| `release-helper.sh` | maintainer tool; checks a repo and pushes nightly/release tags |
| `github-username-expander` | turns `@user` into `Full Name (@user)` in `-c` notes |
| `test-release-helper.sh` | offline tests for `release-helper.sh` |
| `.github/workflows/ci.yml` | kit CI: tests, shellcheck and actionlint on every push to trunk |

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

Pass the existing Docker image as `docker-image`, its variables as
`docker-env`, or package install commands as `setup`.

The caller needs the kit's `version.sh` and its `.gitattributes` line;
`release-helper.sh --help` lists the other repository requirements. An
annotated tag creates a draft with the top `NEWS.md` entry, a lightweight
tag a public prerelease.

`make dist` must put `DIST_VERSION` into the tarball's `version.sh`, since
`git archive` bakes in `git describe`. Replace its `DESCRIBE` line, keep
the date, and add the copy in place of the archived one:

```make
	V='$(or $(DIST_VERSION),v$(shell bash version.sh -V))' D="$$(bash version.sh -D)" \
	&& mkdir -p tmp/ && sed "s|^DESCRIBE=.*|DESCRIBE='$$V $$D'|" version.sh > tmp/version.sh
	git archive --prefix=NAME/ --add-file tmp/version.sh ... HEAD ':!version.sh'
```

Code that read `.version` runs `bash version.sh -V` instead, or `-deb`,
`-npm` and so on for package versions. Delete `.version` and its
`.gitattributes` line.

## Release helper

Run `release-helper.sh` inside a consumer checkout to check it and push
nightly or release tags; CI creates the GitHub release. Run it with
`--help` for the options, including `--install` and `-c` git-cliff notes.
The kit's CI runs `test-release.sh` and `test-release-helper.sh`;
consumers never run them.

## Development

Run `python3 test_ircbot.py`, `bash test-release.sh`, and
`bash test-release-helper.sh`. The kit's CI runs these tests on every push
to `trunk`. Consumers can pin a tag or commit to keep a fixed version.
