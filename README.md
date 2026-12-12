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
| `keep-report` | `true` | Keep the JSON, Markdown and SARIF reports, and the HTML report and OpenVEX document made for a release, as a workflow artifact for 90 days. |
| `artifact-name` | `witnyx-report` | The artifact's name. Give each use of the Action in one workflow its own. |
| `cache` | `true` | Keep the downloaded public data in the Actions cache, saved once a day. |
| `verify-signature` | `auto` | Check the Sigstore signature of the release's `SHA256SUMS`. Unless it is `false`, the Action installs `cosign` (a pinned `sigstore/cosign-installer`) when it is not on the PATH. `auto`: check; if `cosign` cannot be installed, check the SHA-256 only, with a warning. `true`: fail then. `false`: never check, install nothing. |
| `baseline` | | Compare the run with the SBOM and JSON report attached to a release of your repository: `latest-release` or a tag. Empty: nothing is compared. See below. |
| `pr-comment` | `true` | With `baseline`, on a pull request, also post the diff as one comment that later runs update, with the "not affected" entries the pull request adds or changes. Needs `pull-requests: write`. |
| `attach-to-release` | `false` | On a release event or the push of a tag, attach the SBOM, the JSON and HTML reports and the OpenVEX document to that release. Needs `contents: write`. See below. |
| `vex-author` | | With `attach-to-release`, who issues the OpenVEX document of your approved "not affected" entries, such as `Example Corp PSIRT`. It is published. Empty: no OpenVEX document. |
| `release-sbom` | | Check the SBOM attached to a release of your repository instead of one in the workspace: `latest-release` or a tag. Nothing is uploaded to code scanning. See below. |
| `issue` | `false` | On a scheduled or manual run, keep one issue that lists the actively exploited and known malicious findings. Needs `issues: write`. See below. |

## Outputs

`result` (`pass`, `fail`, `incomplete`, or `error` when the check could not run), `exit-code`, `exploited-count`, `report-file`, `sarif-file`, `diff-file`, the JSON diff when `baseline` is set and the run was compared, `attached`, the names of the files attached to the release, separated by spaces (empty when none were), and `issue`, the number of the issue that lists the findings (empty when there is none).

The Markdown report goes to the run's summary. The job fails with the check's exit code after the cache, the SARIF upload and the report artifact are done. Before the check runs, the Action deletes the files at `report-file` and `sarif-file`, so a run that writes none never leaves an earlier run's behind. `result` is `error` whenever the check could not run, and no SARIF is uploaded then.

## Attach the evidence to each release

With `attach-to-release: true`, the Action attaches this run's evidence to the GitHub release it builds:

| File | Name | When |
|---|---|---|
| The SBOM it checked | its file name, such as `bom.json` | When it is a file in the workspace. |
| The JSON report | the name of `report-file`: `witnyx-report.json` | Always. |
| The HTML report | `report-file`'s name with `.html`: `witnyx-report.html` | Witnyx 0.2.0 and later. |
| The OpenVEX document of the approved "not affected" entries of `.witnyx.yml` (`witnyx vex export`) | `report-file`'s name with `.openvex.json`: `witnyx-report.openvex.json` | Witnyx 0.3.0 and later, with `vex-author`, when an approved entry that has not expired applies to the SBOM. |

The SBOM and the JSON report keep the names that `baseline` reads, so pull requests compare with the last release with no extra step. The HTML report comes from the same check as the JSON report. Two uses of the Action, each with its own `report-file`, never overwrite each other's files.

It acts on two events:

- a `release` event: the release in the event;
- the push of a tag: the release with that tag, draft or published. Create it before the Action's step; a draft is enough.

GitHub starts no workflow for a release that a workflow creates with its own token, so a workflow that runs `gh release create` never gets a `release` event: attach on the push of the tag instead. On any other event the Action attaches nothing and says so in a warning.

The job needs `contents: write`. Give it to the job that attaches the files only, never to the whole workflow. Without it, a draft cannot even be seen.

The files are attached whatever the check found, failing findings included: they record what was known when the release went out. Only when the check could not run is nothing attached. A re-run of the job replaces them. Nothing here fails the job: another event, a release that cannot be found, a missing permission, or a Witnyx version too old for a file is a warning, and the other files are still attached.

```yaml
name: Release evidence
on:
  release:
    types: [published]
permissions:
  contents: read
jobs:
  evidence:
    runs-on: ubuntu-latest
    permissions:
      contents: write # attach the files to the release
      security-events: write # code scanning
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      # Build the release and write its SBOM to bom.json here.
      - uses: witnyx/check@v1
        with:
          sbom: bom.json
          attach-to-release: true
          vex-author: Example Corp PSIRT
```

`vex-author` is published in the OpenVEX document: name the person or organisation that speaks for the product, such as your PSIRT, not a personal account. Without it, a repository with approved entries gets a warning instead of the document.

**Immutable releases.** When your repository locks its releases, GitHub allows no new files on a release once it is published. Attach them while the release is a draft, on the push of its tag:

```yaml
name: Release
on:
  push:
    tags: ['v*']
permissions:
  contents: read
jobs:
  release:
    runs-on: ubuntu-latest
    permissions:
      contents: write # create the release, attach the files and publish it
      security-events: write # code scanning
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      # Build the release and write its SBOM to bom.json here.
      - name: Create the release as a draft
        env:
          GH_TOKEN: ${{ github.token }}
        run: gh release create "$GITHUB_REF_NAME" --repo "$GITHUB_REPOSITORY" --draft --verify-tag --generate-notes
      - uses: witnyx/check@v1
        with:
          sbom: bom.json
          attach-to-release: true
          vex-author: Example Corp PSIRT
      - name: Publish the release
        env:
          GH_TOKEN: ${{ github.token }}
        run: gh release edit "$GITHUB_REF_NAME" --repo "$GITHUB_REPOSITORY" --draft=false
```

When the check fails the job, it stops before the last step, and the draft keeps its files until you publish or delete it.

## Keep checking the latest release

A component can turn up in CISA's catalogue of actively exploited vulnerabilities, or as a malicious package, months after you released it. With `release-sbom: latest-release` and `issue: true`, a scheduled workflow checks the SBOM attached to your latest release once a day, and keeps one issue that lists what it finds:

```yaml
name: Keep checking the latest release
on:
  schedule:
    - cron: '23 5 * * *' # once a day; choose your own minute
  workflow_dispatch:
permissions:
  contents: read
concurrency:
  group: witnyx-recheck # one run at a time, so two runs never both open the issue
jobs:
  recheck:
    runs-on: ubuntu-latest
    permissions:
      contents: read # the repository's .witnyx.yml and its releases
      issues: write # open and update the one issue
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: witnyx/check@v1
        with:
          release-sbom: latest-release
          issue: true
```

**Before you turn it on.** It checks the files that `attach-to-release` attaches to each release ([see above](#attach-the-evidence-to-each-release)):

- The Action reads the SBOM's name from the release's JSON report, so use the same `report-file` here as in the workflow that publishes your releases. The default, `witnyx-report.json`, in both is fine. Or set `sbom` to the name of the release's SBOM asset. Only the file name counts, and a pattern such as `*.cdx.json` works when exactly one asset matches.
- If your latest release has no such files yet, attach them to it once: `gh release upload <tag> bom.json witnyx-report.json`.

A latest release without its SBOM, or no release at all, fails the run: nothing was checked, and a green run would hide that. GitHub emails the person who last changed the workflow's `cron` line about each failed scheduled run, so that is a daily email until it is fixed.

**The issue.**

- It opens when the release has an actively exploited vulnerability (CISA's catalogue or ENISA's list) or a known malicious package (an OSV `MAL-` record): the findings of `fail-on: exploited`. Its table says what each one is and what to do.
- Later runs write to the same issue only when something changes, each time with a comment, since GitHub notifies watchers of a comment, not of an edit. That is: a new finding; one that went away (fixed in a newer release, assessed "not affected", or no longer listed); or a newer release that still has findings. A run with nothing new writes nothing.
- When no finding is left, it closes the issue. It never does so after an incomplete check: a source that could not be reached is no evidence that a finding went away.
- If you close it yourself while findings remain, one comment records that. It then stays closed until a finding it does not list appears. To clear a finding for good, ship a fix, or record an approved "not affected" entry in `.witnyx.yml`.
- It is found again by a hidden first line, among the issues that the workflow's token opened. Labels you add to it stay. Two uses of the Action, each with its own `report-file`, keep their own issues.
- While the issue lists the findings, the job stays green: the issue is the signal, not a red run every day. The job fails when the check could not run, when the issue could not be written, or when another `fail-on` rule triggered.

**Things to know.**

- The approvals come from `.witnyx.yml` on the default branch, which the workflow checks out, so an assessment approved after a release counts for that release.
- `issue` acts only on a scheduled or manual run (`schedule` or `workflow_dispatch`). On a push or a pull request, the failing check is already the signal, so it writes nothing and says so in a warning.
- With `release-sbom`, nothing is uploaded to code scanning: a release's findings would replace your default branch's alerts. The JSON report is still kept as an artifact for 90 days.
- In a public repository, GitHub turns scheduled workflows off after 60 days without activity in it. The Actions tab turns them back on.
- `issue: true` also works without `release-sbom`, for a daily check of a branch. The issue then names the SBOM file and the branch.
- It checks the latest release only. GitHub's latest release is never a draft or a pre-release.

## Compare with the last release

With `baseline: latest-release`, the Action runs `witnyx diff` between your last release and this run: the components added, removed and updated, licence changes, the findings new and gone, and the change in SBOM quality. The diff goes to the run's summary and, on a pull request, to one comment that each run updates.

It needs the SBOM and the JSON report of each release, attached to the release under the names this run uses (by default `bom.json`, or your `sbom` file's name, and `witnyx-report.json`). `attach-to-release: true` in the workflow that publishes your releases attaches them, as [the section above](#attach-the-evidence-to-each-release) shows. Then compare each pull request with it:

```yaml
      - uses: witnyx/check@v1
        with:
          sbom: bom.json
          baseline: latest-release
```

with `pull-requests: write` in the job's `permissions` for the comment. Pull requests from forks never get that permission; their diff stays in the run's summary. Nothing here fails the job: a release without the files, a Witnyx version without `diff`, or a comment that cannot be written is a warning.

When a pull request adds or changes "not affected" entries in `.witnyx.yml` (or the file that `--config` in `args` names), the comment and the summary list them first: each entry's ID and component, whether it was added or changed, and who approved it. An approval written in that pull request is marked, and so is one given before a change to its entry. The Action compares the file with the base commit's copy, which it reads with the job's token; a file the base commit lacks counts as all new. It reads the file only as witnyx writes it. When the file is written in a way YAML could read otherwise (flow style, an alias, a quoted key, a value over several lines), or is a link or sits in a linked folder, the comment asks instead for a review of every change to the entries.

A finding in the diff is as it was when its report was written, so "new" means new since the release's report, not always caused by the pull request. A diff does not say whether a release is a substantial modification under the EU Cyber Resilience Act; that is a legal call.

## What it checks before it runs anything

It downloads the binary for the runner, `SHA256SUMS` and `SHA256SUMS.sigstore.json` from one Witnyx release. With `cosign`, which the Action installs unless `verify-signature` is `false`, it verifies that `SHA256SUMS` was signed by the release workflow of `witnyx/witnyx` for that tag (`https://github.com/witnyx/witnyx/.github/workflows/release.yml@refs/tags/<tag>`), and the log names that identity. It then compares the binary's SHA-256 with `SHA256SUMS`. If a check fails, nothing runs. Without the signature (`false`, or `auto` when `cosign` could not be installed, which a warning says), the SHA-256 shows only that the binary matches the `SHA256SUMS` downloaded with it, not who published them.

Runners: Linux x64 and ARM64, macOS on Apple silicon, Windows x64.

## Things to know

- **Approvals live in your repository.** A "not affected" entry in `.witnyx.yml` counts only once a person has approved it, and that approval is only as trustworthy as the review of the change to `.witnyx.yml`. Protect that file as you protect your code: review every change to it. With `baseline`, the pull-request comment lists the entries each pull request adds or changes.
- **SARIF locations.** The Action checks from the workspace root and refuses `--repo-dir` in `args`, so every location in the SARIF report is relative to the repository root, as code scanning expects. For a project in a subfolder, pass its SBOM with `sbom`.
- **Private repositories.** Code scanning needs GitHub Code Security on a private repository. Without it, set `upload-sarif: false`.
- **Your account's default SECURITY.md.** A repository with no SECURITY.md of its own (in `.github/`, the root or `docs/`) gets the one in the public `.github` repository of its owner, and GitHub shows that one on the Security tab. With Witnyx 0.5.0 or later, the Action looks for it there with the job's token, which needs no extra permission, and passes its address to `witnyx check` as `--security-md-url`. So such a repository is no longer reported for a missing SECURITY.md. If the file cannot be read, the report says it was not checked, as a note, not a finding. A `--security-md-url` in `args` is used instead.
- **What leaves the runner.** The package names and versions of your SBOM go to OSV.dev. The public lists of CISA, ENISA and endoflife.date are downloaded. For a repository without its own SECURITY.md, your account's default is read from GitHub. Nothing goes to Witnyx.
- **The cache** holds only those public lists, never the state of `witnyx upload`.

## Versions

`witnyx/check@v1` follows the latest 1.x release.

| Version | What changed |
|---|---|
| 1.5.0 | With `baseline`, the pull-request comment and the run summary list the "not affected" entries a pull request adds or changes, and who approved each. No new input. |
| 1.4.0 | With Witnyx 0.5.0 or later, a repository without a SECURITY.md of its own is checked against its account's default one, so it is no longer reported as missing one. No new input. |
| 1.3.0 | `release-sbom` and `issue`: keeps checking the SBOM attached to your latest release, with one issue for actively exploited and malicious findings. |
| 1.2.0 | `attach-to-release` and `vex-author`: attaches each release's SBOM, reports and OpenVEX document to it. Checks the release's Sigstore signature by default (installs `cosign`); hardening of outputs and the signature identity. |
| 1.1.0 | `baseline` and `pr-comment`: compares each run with a release's SBOM and JSON report (`witnyx diff`). |
| 1.0.0 | The first release. |

The full guide is at [docs.witnyx.dev](https://docs.witnyx.dev/ci/github-actions).

Licensed under the Apache License 2.0. Report a security problem as the [security policy of witnyx/witnyx](https://github.com/witnyx/witnyx/security/policy) says.
