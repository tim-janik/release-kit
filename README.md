# release-kit

Shared release tooling for the tim-janik repositories.

## Consumer requirements

- Use annotated tags starting with `v` and one or more dot-separated numbers,
  such as `v1`, `v1.2`, `v1.2.3-rc.1` or `v1.2.3.4`. Use a narrower workflow
  filter if you move tags like `v1` between releases and want to skip those pushes.
- `distcheck` (or `dist`) cleans `artifacts/`, writes the release assets and
  creates `artifacts/SHA256SUMS`, and honors `DIST_VERSION`. The workflow passes
  the version without the leading `v` and appends `+g<hash>` for lightweight
  tags. Use this value directly in artifact names.
- `install` and `uninstall` honor a custom install prefix and `DESTDIR`.
- Reuse the kit's `version.sh` and its `.gitattributes` entry as-is.
- Use the kit's `release.yml` workflow for GitHub releases, not a local
  `gh-release.sh`.
- Optionally use the kit's IRC notifier, with `channel` and `server` set for
  the project.

Run `release-helper.sh` in a consumer checkout to check these requirements.
Use `-n` to push a lightweight tag for a public prerelease or `-r` to push
an annotated tag for a draft release. `--install` adds `version.sh`, its
`.gitattributes` entry, and a Release workflow. `--help` lists all options,
including `-c` git-cliff notes.

## Version and date

`./version.sh` prints the version without the tag's leading `v` and the commit
date. Use `-V` for the version alone or `-D` for the date. Packaging options
are `--deb`, `--rpm`, `--docker`, `--go`, `--npm` and `--pypi`.

`./version.sh --bake "$DIST_VERSION"` writes a standalone script to stdout.
Pass a version such as `1.2.3` without `v`. An empty or omitted argument keeps the
current version.

## Release workflow

Replace the project's Release job with a call to `release.yml`. Use
`on.push.tags: ['v[0-9]*']` to include single-number tags. Keep `needs`
and write permission. Pass the existing Docker image as
`docker-image`, its variables as `docker-env`, or package install commands
as `setup`.

```yaml
  Release:
    if: github.ref_type == 'tag'
    needs: [ Build-And-Test ]
    permissions: { contents: write }
    uses: tim-janik/release-kit/.github/workflows/release.yml@trunk
```

Remove the project's copies of `gh-release.sh`, `release-test.sh`, and their
calls. The workflow runs the kit's `gh-release.sh` in the project checkout.

## IRC notifications

Call `ping-irc.yml` from a job that depends on the jobs to announce. Set
`channel` and `server` for the project. The defaults are `#Anklang` on
`irc.libera.chat:6697`.

This example announces only pushes to `trunk` or tags.

```yaml
  Ping-IRC:
    needs: [ Build-And-Test, Release ]
    if: ${{ !cancelled() && github.event_name == 'push' && (github.ref_name == 'trunk' || github.ref_type == 'tag') }}
    uses: tim-janik/release-kit/.github/workflows/ping-irc.yml@trunk
    with:
      jobs: "${{ join(needs.*.result, ' ') }}"
      channel: '#project'
      server: 'irc.example.org:6697'
```

## Development

Run `python3 test_ircbot.py`, `bash test-release.sh`, and
`bash test-release-helper.sh`. The kit's CI runs these on every push to
`trunk`. Consumers can pin a tag or commit.
