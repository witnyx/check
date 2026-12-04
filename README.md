# Witnyx release check

A GitHub Action that runs [Witnyx](https://witnyx.dev), a release security check, on your software bill of materials (SBOM). It reports:

- actively exploited vulnerabilities (CISA's catalogue and ENISA's list);
- end-of-life components;
- the SBOM's quality against the EU minimum and BSI TR-03183-2;
- whether your repository says how to report a vulnerability.

These are the topics the EU Cyber Resilience Act asks manufacturers to keep an eye on. Witnyx records evidence and points to gaps; it does not make anyone compliant.

## Use it

```yaml
name: Release security check
on: [push, pull_request]
permissions:
  contents: read
jobs:
  check:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      security-events: write # code scanning
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      # Build your project and write its SBOM here, for example to bom.json.
      - uses: witnyx/check@v1
        with:
          sbom: bom.json
```

Pin the Action to a full commit SHA, with the version in a comment, as you pin every other action; Dependabot keeps such pins current.

## Inputs

| Input | Default | What it does |
|---|---|---|
| `version` | `latest` | The Witnyx release to run: `latest` or a version such as `0.1.0`. |
| `sbom` | | The SBOM's path from the workspace root. Empty: `witnyx check` looks for one. |
| `fail-on` | `exploited` | When the job fails. Always passed to `witnyx check`, so a change to `.witnyx.yml` in a pull request cannot weaken it. Values: `exploited`, `critical`, `high`, `eol`, `quality:<min %>`, `none`, comma-separated. |
| `args` | | More arguments for `witnyx check`, split on spaces; quotes are not read. They must not set `--repo-dir`. |
| `sarif-file` | `witnyx.sarif` | Where the SARIF report is written. |
| `upload-sarif` | `true` | Upload the SARIF report to GitHub code scanning. Needs `security-events: write`. |
| `report-file` | `witnyx-report.json` | Where the JSON report is written. |
| `keep-report` | `true` | Keep the JSON, Markdown and SARIF reports as a workflow artifact for 90 days. |
| `artifact-name` | `witnyx-report` | The artifact's name. Give each use of the Action in one workflow its own. |
| `cache` | `true` | Keep the downloaded public data in the Actions cache, saved once a day. |
| `verify-signature` | `auto` | Check the Sigstore signature of the release's `SHA256SUMS`. Unless it is `false`, the Action installs `cosign` (a pinned `sigstore/cosign-installer`) when it is not on the PATH. `auto`: check; if `cosign` cannot be installed, check the SHA-256 only, with a warning. `true`: fail then. `false`: never check, install nothing. |
| `baseline` | | Compare the run with the SBOM and JSON report attached to a release of your repository: `latest-release` or a tag. Empty: nothing is compared. See below. |
| `pr-comment` | `true` | With `baseline`, on a pull request, also post the diff as one comment that later runs update. Needs `pull-requests: write`. |

## Outputs

`result` (`pass`, `fail`, `incomplete`, or `error` when the check could not run), `exit-code`, `exploited-count`, `report-file`, `sarif-file`, and `diff-file`, the JSON diff when `baseline` is set and the run was compared.

The Markdown report goes to the run's summary. The job fails with the check's exit code after the cache, the SARIF upload and the report artifact are done. Before the check runs, the Action deletes the files at `report-file` and `sarif-file`, so a run that writes none never leaves an earlier run's behind. `result` is `error` whenever the check could not run, and no SARIF is uploaded then.

## Compare with the last release

With `baseline: latest-release`, the Action runs `witnyx diff` between your last release and this run: the components added, removed and updated, licence changes, the findings new and gone, and the change in SBOM quality. The diff goes to the run's summary and, on a pull request, to one comment that each run updates.

It needs the SBOM and the JSON report of each release, attached to the release under the names this run uses (by default `bom.json`, or your `sbom` file's name, and `witnyx-report.json`). Attach them in the workflow that publishes a release:

```yaml
on:
  release:
    types: [published]
permissions:
  contents: read
jobs:
  attach:
    runs-on: ubuntu-latest
    permissions:
      contents: write # attach the files to the release
      security-events: write
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      # Build the release and write its SBOM to bom.json here.
      - uses: witnyx/check@v1
        with:
          sbom: bom.json
      - name: Attach the SBOM and the report to the release
        if: ${{ !cancelled() }}
        env:
          GH_TOKEN: ${{ github.token }}
          TAG: ${{ github.event.release.tag_name }}
        run: gh release upload "$TAG" bom.json witnyx-report.json --clobber
```

Then compare each pull request with it:

```yaml
      - uses: witnyx/check@v1
        with:
          sbom: bom.json
          baseline: latest-release
```

with `pull-requests: write` in the job's `permissions` for the comment. Pull requests from forks never get that permission; their diff stays in the run's summary. Nothing here fails the job: a release without the files, a Witnyx version without `diff`, or a comment that cannot be written is a warning.

A finding in the diff is as it was when its report was written, so "new" means new since the release's report, not always caused by the pull request. A diff does not say whether a release is a substantial modification under the EU Cyber Resilience Act; that is a legal call.

## What it checks before it runs anything

It downloads the binary for the runner, `SHA256SUMS` and `SHA256SUMS.sigstore.json` from one Witnyx release. With `cosign`, which the Action installs unless `verify-signature` is `false`, it verifies that `SHA256SUMS` was signed by the release workflow of `witnyx/witnyx` for that tag (`https://github.com/witnyx/witnyx/.github/workflows/release.yml@refs/tags/<tag>`), and the log names that identity. It then compares the binary's SHA-256 with `SHA256SUMS`. If a check fails, nothing runs. Without the signature (`false`, or `auto` when `cosign` could not be installed, which a warning says), the SHA-256 shows only that the binary matches the `SHA256SUMS` downloaded with it, not who published them.

Runners: Linux x64 and ARM64, macOS on Apple silicon, Windows x64.

## Things to know

- **Approvals live in your repository.** A "not affected" entry in `.witnyx.yml` counts only once a person has approved it, and that approval is only as trustworthy as the review of the change to `.witnyx.yml`. Protect that file as you protect your code: review every change to it.
- **SARIF locations.** The Action checks from the workspace root and refuses `--repo-dir` in `args`, so every location in the SARIF report is relative to the repository root, as code scanning expects. For a project in a subfolder, pass its SBOM with `sbom`.
- **Private repositories.** Code scanning needs GitHub Code Security on a private repository. Without it, set `upload-sarif: false`.
- **What leaves the runner.** The package names and versions of your SBOM go to OSV.dev. The public lists of CISA, ENISA and endoflife.date are downloaded. Nothing goes to Witnyx.
- **The cache** holds only those public lists, never the state of `witnyx upload`.

## Versions

`witnyx/check@v1` follows the latest 1.x release.

| Version | What changed |
|---|---|
| 1.2.0 | Checks the release's Sigstore signature by default (installs `cosign`); hardening of outputs and the signature identity. |
| 1.1.0 | `baseline` and `pr-comment`: compares each run with a release's SBOM and JSON report (`witnyx diff`). |
| 1.0.0 | The first release. |

The full guide is at [docs.witnyx.dev](https://docs.witnyx.dev/ci/github-actions).

Licensed under the Apache License 2.0. Report a security problem as the [security policy of witnyx/witnyx](https://github.com/witnyx/witnyx/security/policy) says.
