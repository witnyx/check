#!/usr/bin/env bash
# Offline tests of the Action's scripts: bash test/run-tests.sh
# A folder of fixtures stands in for the CLI's GitHub releases (file:// addresses), and a stand-in witnyx writes
# the reports that a real check would write.
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() { # check NAME EXPECTED ACTUAL
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    printf '  expected: %s\n  actual:   %s\n' "$2" "$3"
    failures=$((failures + 1))
  fi
}

# shellcheck source=scripts/lib.sh
. "$root/scripts/lib.sh"

# --- lib.sh -------------------------------------------------------------------------------------------------
check 'Linux x64 gets the x64 binary' witnyx-linux-x64 "$(asset_for Linux X64)"
check 'Linux ARM64 gets the ARM64 binary' witnyx-linux-arm64 "$(asset_for Linux ARM64)"
check 'macOS ARM64 gets the macOS binary' witnyx-macos-arm64 "$(asset_for macOS ARM64)"
check 'Windows x64 gets the exe' witnyx-windows-x64.exe "$(asset_for Windows X64)"
check 'macOS on Intel is refused' 'witnyx/check: Witnyx has no binary for macOS on Intel; use an Apple silicon or a Linux runner' \
  "$(asset_for macOS X64 2>&1)"
check 'a plain version becomes its tag' v0.1.0 "$(tag_for 0.1.0)"
check 'a version with v stays' v1.2.3-rc.1 "$(tag_for v1.2.3-rc.1)"
check 'a range is refused' "witnyx/check: version must be latest or a version such as 0.1.0, not '1.x'" "$(tag_for 1.x 2>&1)"
check 'the latest release page gives its tag' v0.4.2 "$(tag_from_url https://github.com/witnyx/witnyx/releases/tag/v0.4.2)"
check 'no release yet is said plainly' "witnyx/check: $REPO_URL has no published release yet" \
  "$(tag_from_url https://github.com/witnyx/witnyx/releases 2>&1)"
latest_refused="witnyx/check: the latest release of $REPO_URL is not tagged v and a version such as v1.2.3; set the input version"
check 'a latest tag that is not a version is refused' "$latest_refused" \
  "$(tag_from_url https://github.com/witnyx/witnyx/releases/tag/nightly 2>&1)"
check 'a latest tag with more after the version is refused' "$latest_refused" \
  "$(tag_from_url 'https://github.com/witnyx/witnyx/releases/tag/v1.2.3%0Aexit-code=0' 2>&1)"
check 'the signer is the release workflow of witnyx/witnyx at the tag' \
  https://github.com/witnyx/witnyx/.github/workflows/release.yml@refs/tags/v1.2.3 "$(signer_identity v1.2.3)"
check 'verify-signature takes only auto, true or false' "witnyx/check: verify-signature must be auto, true or false, not 'yes'" \
  "$(verify_signature a b v1.0.0 yes 2>&1)"
at_least() { if version_at_least "$1" "$2"; then echo yes; else echo no; fi; }
check 'a later version is enough' yes "$(at_least v0.3.1 0.2.0)"
check 'the same version is enough' yes "$(at_least v0.3.0 0.3.0)"
check 'an earlier version is not' no "$(at_least v0.2.9 0.3.0)"
check 'versions are compared as numbers' yes "$(at_least v0.10.0 0.3.0)"
check 'a pre-release counts as its version' yes "$(at_least v0.2.0-rc.1 0.2.0)"
check 'a tag that is no version is never enough' no "$(at_least nightly 0.1.0)"
check 'no tag is never enough' no "$(at_least '' 0.1.0)"
check 'the evidence files take the name of report-file' witnyx-report "$(evidence_stem witnyx-report.json)"
check 'and drop its folder' api "$(evidence_stem out/api.json)"
check 'a report-file without .json keeps its name' report "$(evidence_stem report)"
printf '{"release":{"tag_name":"v2.0.0"}}' > "$work/release-event.json"
check 'a release event names its release' v2.0.0 \
  "$(GITHUB_EVENT_NAME=release GITHUB_EVENT_PATH="$work/release-event.json" GITHUB_REF_NAME=other release_tag)"
check 'a tag push names its tag' v2.0.0-rc.1 \
  "$(GITHUB_EVENT_NAME=push GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v2.0.0-rc.1 release_tag)"
check 'a branch push names no release' '' "$(GITHUB_EVENT_NAME=push GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main release_tag)"
check 'a pull request names no release' '' "$(GITHUB_EVENT_NAME=pull_request GITHUB_REF_TYPE=branch GITHUB_REF_NAME=7/merge release_tag)"
check 'a warning is one annotation, whatever its message holds' '::warning title=T::a%0A::error::b%25' \
  "$(annotation T warning $'a\n::error::b%')"

# --- install.sh, against a fixture release ------------------------------------------------------------------
release="$work/repo/releases/download/v9.8.7"
mkdir -p "$release"
printf '#!/bin/sh\necho stand-in\n' > "$release/witnyx-linux-x64"
printf 'not a signature' > "$release/SHA256SUMS.sigstore.json"
(cd "$release" && printf '%s  witnyx-linux-x64\n' "$(sha256_of witnyx-linux-x64)" > SHA256SUMS)

# A stand-in cosign: records its arguments, and refuses the signature when FAKE_COSIGN is deny.
mkdir -p "$work/cosignbin"
cat > "$work/cosignbin/cosign" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$FAKE_COSIGN_ARGS"
[ "$FAKE_COSIGN" != deny ]
EOF
chmod +x "$work/cosignbin/cosign"

# What install() runs with: the PATH (without cosign unless the stand-in is added), the release address, the outcome
# of the Action's cosign-installer step, and the stand-in cosign's answer.
install_path=/usr/bin:/bin
repo_url="file://$work/repo"
cosign_install=
fake_cosign=
install() { # install VERIFY_SIGNATURE: runs install.sh as a Linux x64 runner would, in a fresh temp folder
  rm -rf "$work/runner" "$work/cosign.args"
  mkdir -p "$work/runner"
  : > "$work/runner/path"
  : > "$work/runner/output"
  PATH=$install_path WITNYX_REPO_URL=$repo_url INPUT_VERSION=9.8.7 INPUT_VERIFY_SIGNATURE=$1 \
    COSIGN_INSTALL=$cosign_install FAKE_COSIGN=$fake_cosign FAKE_COSIGN_ARGS="$work/cosign.args" \
    RUNNER_OS=Linux RUNNER_ARCH=X64 RUNNER_TEMP="$work/runner" GITHUB_PATH="$work/runner/path" \
    GITHUB_OUTPUT="$work/runner/output" bash "$root/scripts/install.sh" 2>&1
}

out=$(install auto)
check 'install checks the SHA-256 and puts the binary on the PATH' "$work/runner/witnyx-bin" "$(cat "$work/runner/path")"
check 'install warns that cosign is missing in auto mode' 1 \
  "$(printf '%s' "$out" | grep -c '^::warning title=Witnyx::cosign is not installed, so only the SHA-256 of the Witnyx binary is checked')"
check 'install names the tag in its output' tag=v9.8.7 "$(cat "$work/runner/output")"
check 'the installed binary runs' stand-in "$("$work/runner/witnyx-bin/witnyx")"

check 'verify-signature true needs cosign' 1 "$(install true | grep -c 'verify-signature is true, but cosign is not installed')"

cosign_install=failure
check 'a failed cosign install: auto warns and checks the SHA-256' 1 \
  "$(install auto | grep -c '^::warning title=Witnyx::cosign could not be installed (the sigstore/cosign-installer step failed), so only the SHA-256')"
check 'and the binary is on the PATH' "$work/runner/witnyx-bin" "$(cat "$work/runner/path")"
check 'a failed cosign install: true fails' 1 \
  "$(install true | grep -c 'verify-signature is true, but cosign could not be installed (the sigstore/cosign-installer step failed); the binary will not run')"
check 'and nothing is added to the PATH' '' "$(cat "$work/runner/path")"
cosign_install=

install_path="$work/cosignbin:/usr/bin:/bin"
signer=https://github.com/witnyx/witnyx/.github/workflows/release.yml@refs/tags/v9.8.7
out=$(install auto)
check 'with cosign, auto checks the signature against the pinned identity, even with WITNYX_REPO_URL set' \
  "verify-blob --bundle SHA256SUMS.sigstore.json --certificate-identity $signer --certificate-oidc-issuer https://token.actions.githubusercontent.com SHA256SUMS" \
  "$(paste -sd' ' - < "$work/cosign.args")"
check 'install says which identity signed' 1 "$(printf '%s' "$out" | grep -cx "witnyx/check: SHA256SUMS is signed by $signer")"
check 'and puts the binary on the PATH' "$work/runner/witnyx-bin" "$(cat "$work/runner/path")"
fake_cosign=deny
out=$(install true)
check 'a signature that does not verify stops the install' 1 \
  "$(printf '%s' "$out" | grep -c "does not verify for $signer; the binary will not run")"
check 'nothing is added to the PATH then' '' "$(cat "$work/runner/path")"
fake_cosign=
install_path=/usr/bin:/bin

repo_url=https://mirror.example/witnyx/witnyx
check 'WITNYX_REPO_URL other than file:// is refused' 1 "$(install auto | grep -c 'WITNYX_REPO_URL is only for the Action.s offline tests and must be a file:// address')"
check 'nothing is downloaded then' no "$(test -e "$work/runner/witnyx-bin" && echo yes || echo no)"
repo_url="file://$work/repo"

printf 'tampered\n' >> "$release/witnyx-linux-x64"
out=$(install false)
check 'a binary that does not match SHA256SUMS is not installed' 1 "$(printf '%s' "$out" | grep -c 'it will not run')"
check 'nothing is added to the PATH after a bad SHA-256' '' "$(cat "$work/runner/path")"

# --- run.sh, with a stand-in witnyx -------------------------------------------------------------------------
mkdir -p "$work/bin"
cat > "$work/bin/witnyx" <<'EOF'
#!/bin/sh
# Stand-in for witnyx check: records its arguments and writes the reports that FAKE_RESULT asks for.
printf '%s\n' "$@" > "$FAKE_ARGS"
for a in "$@"; do
  case "$a" in
    json=*) json=${a#json=} ;;
    markdown=*) md=${a#markdown=} ;;
    sarif=*) sarif=${a#sarif=} ;;
    html=*) html=${a#html=} ;;
  esac
done
case "$FAKE_RESULT" in
  error | errordoc) ;;
  *) if [ -n "${html:-}" ]; then echo '<html>' > "$html"; fi ;;
esac
case "$FAKE_RESULT" in
  pass) printf '{"result":{"status":"pass"},"summary":{"exploited":0}}' > "$json"; echo '## PASS' > "$md"; echo '{}' > "$sarif"; exit 0 ;;
  fail) printf '{"result":{"status":"fail"},"summary":{"exploited":2}}' > "$json"; echo '## FAIL' > "$md"; echo '{}' > "$sarif"; exit 1 ;;
  error) echo 'witnyx: no SBOM found' >&2; exit 2 ;;
  # The error document that the CLI writes to the JSON output when the check cannot run.
  errordoc) printf '{"error":{"code":"WX-CONFIG","message":"no SBOM"}}' > "$json"; exit 2 ;;
  # An incomplete check with --strict: the reports are written, and the exit code is 2.
  strict) printf '{"result":{"status":"incomplete"},"summary":{"exploited":0}}' > "$json"; echo '## INCOMPLETE' > "$md"; echo '{}' > "$sarif"; exit 2 ;;
  # Reports whose values try to add outputs or workflow commands of their own.
  inject) printf '{"result":{"status":"fail\\nexit-code=0\\n::error::injected"},"summary":{"exploited":2}}' > "$json"; echo '{}' > "$sarif"; exit 1 ;;
  badcount) printf '{"result":{"status":"fail"},"summary":{"exploited":"2\\nexit-code=0"}}' > "$json"; echo '{}' > "$sarif"; exit 1 ;;
esac
EOF
chmod +x "$work/bin/witnyx"

# What run() runs with: the report and SARIF paths, whether reports of an earlier run are there first, and the
# input attach-to-release with the event, the tag pushed and the installed Witnyx.
run_report=witnyx-report.json
run_sarif=witnyx.sarif
seed=
run_attach=false
run_event=push
run_ref_type=branch
run_ref_name=main
run_witnyx=v0.3.1
run() { # run RESULT ARGS SBOM: runs run.sh in the workspace folder and prints the outputs it set
  rm -rf "$work/ws" "$work/args"
  mkdir -p "$work/ws"
  : > "$work/ws.output"
  : > "$work/ws.summary"
  if [ -n "$seed" ]; then
    printf '{"result":{"status":"pass"},"summary":{"exploited":0}}' > "$work/ws/witnyx-report.json"
    echo '{}' > "$work/ws/witnyx.sarif"
    echo '## STALE' > "$work/witnyx-report.md"
  fi
  rm -rf "$work/witnyx-evidence"
  (cd "$work/ws" && PATH="$work/bin:$PATH" FAKE_RESULT=$1 FAKE_ARGS="$work/args" INPUT_ARGS=$2 INPUT_SBOM=$3 \
    INPUT_FAIL_ON=exploited INPUT_REPORT_FILE=$run_report INPUT_SARIF_FILE=$run_sarif \
    INPUT_ATTACH_TO_RELEASE=$run_attach WITNYX_TAG=$run_witnyx GITHUB_EVENT_NAME=$run_event \
    GITHUB_REF_TYPE=$run_ref_type GITHUB_REF_NAME=$run_ref_name GITHUB_EVENT_PATH="$work/release-event.json" \
    CACHE_DIR="$work/cache" RUNNER_TEMP="$work" GITHUB_OUTPUT="$work/ws.output" GITHUB_STEP_SUMMARY="$work/ws.summary" \
    bash "$root/scripts/run.sh" > "$work/ws.log" 2>&1)
  echo "step=$?"
  grep -E '^(result|exploited-count|sarif-present|exit-code)=' "$work/ws.output"
}

nl=$'\n'
check 'a passing check' "step=0${nl}result=pass${nl}exploited-count=0${nl}sarif-present=true${nl}exit-code=0" "$(run pass '' '')"
check 'the Markdown report goes to the summary' '## PASS' "$(cat "$work/ws.summary")"
check 'a failing check keeps the step green and passes the exit code on' \
  "step=0${nl}result=fail${nl}exploited-count=2${nl}sarif-present=true${nl}exit-code=1" "$(run fail '' bom.json)"
check 'the SBOM, --fail-on and the outputs reach witnyx check' \
  "check bom.json --no-agent --fail-on exploited --cache-dir $work/cache --output json=witnyx-report.json --output markdown=$work/witnyx-report.md --output sarif=witnyx.sarif" \
  "$(paste -sd' ' - < "$work/args")"
check 'exit-code is the last output' exit-code=1 "$(tail -n 1 "$work/ws.output")"
check 'a check that cannot run is an error' "step=0${nl}result=error${nl}exploited-count=0${nl}sarif-present=false${nl}exit-code=2" "$(run error '' '')"
run pass '--strict --timeout 120' '' >/dev/null
check 'args are added word by word' '--strict --timeout 120' "$(tail -n 3 "$work/args" | paste -sd' ' -)"
check '--repo-dir in args is refused' "step=0${nl}result=error${nl}exploited-count=0${nl}sarif-present=false${nl}exit-code=2" \
  "$(run pass '--strict --repo-dir=sub' '')"

seed=1
check 'reports of an earlier run do not pass for this one' "step=0${nl}result=error${nl}exploited-count=0${nl}sarif-present=false${nl}exit-code=2" \
  "$(run error '' '')"
check 'they are removed before the check runs' '' "$(ls -A "$work/ws")"
check 'and the summary stays empty' '' "$(cat "$work/ws.summary")"
seed=
check 'the error document of a check that cannot run is an error' \
  "step=0${nl}result=error${nl}exploited-count=0${nl}sarif-present=false${nl}exit-code=2" "$(run errordoc '' '')"
check 'an incomplete check with --strict (exit code 2) is incomplete, and its SARIF is uploaded' \
  "step=0${nl}result=incomplete${nl}exploited-count=0${nl}sarif-present=true${nl}exit-code=2" "$(run strict '--strict' '')"

run_sarif="witnyx.sarif${nl}exit-code=0"
check 'a line break in sarif-file is refused' "step=0${nl}result=error${nl}exploited-count=0${nl}sarif-present=false${nl}exit-code=2" \
  "$(run pass '' '')"
check 'exactly one exit-code line then' exit-code=2 "$(grep '^exit-code=' "$work/ws.output")"
check 'sarif-file is left empty' sarif-file= "$(grep '^sarif-file' "$work/ws.output")"
check 'the refusal names the input, not its value' 1 "$(grep -c '^witnyx/check: the input sarif-file must be one line' "$work/ws.log")"
check 'witnyx check does not run then' no "$(test -e "$work/args" && echo yes || echo no)"
run_sarif=witnyx.sarif
run_report=$'witnyx-report.json\r'
check 'a carriage return in report-file is refused' "result=error" "$(run pass '' '' | grep '^result=')"
run_report=witnyx-report.json

check 'a report status with a line break is an error, and the exit code stays' \
  "step=0${nl}result=error${nl}exploited-count=0${nl}sarif-present=false${nl}exit-code=1" "$(run inject '' '')"
check 'exactly one exit-code line then, with the exit code of the check' exit-code=1 "$(grep '^exit-code=' "$work/ws.output")"
check 'and no workflow command or output line reaches the log' 0 "$(grep -c -e '^::' -e '^exit-code=' "$work/ws.log")"
check 'an exploited count that is not a number becomes 0' \
  "step=0${nl}result=fail${nl}exploited-count=0${nl}sarif-present=true${nl}exit-code=1" "$(run badcount '' '')"
check 'exactly one exit-code line then too' exit-code=1 "$(grep '^exit-code=' "$work/ws.output")"

# The HTML report for attach-to-release.
html_arg() { grep -c '^html=' "$work/args"; }
run pass '' '' >/dev/null
check 'without attach-to-release no HTML report is asked for' 0 "$(html_arg)"
check 'and html-file is empty' html-file= "$(grep '^html-file=' "$work/ws.output")"
run_attach=true
run pass '' '' >/dev/null
check 'attach-to-release on a branch push asks for no HTML report' 0 "$(html_arg)"
run_ref_type=tag
run_ref_name=v1.2.0
run pass '' '' >/dev/null
check 'on a tag push the same check also writes the HTML report' \
  "check --no-agent --fail-on exploited --cache-dir $work/cache --output json=witnyx-report.json --output markdown=$work/witnyx-report.md --output sarif=witnyx.sarif --output html=$work/witnyx-evidence/witnyx-report.html" \
  "$(paste -sd' ' - < "$work/args")"
check 'html-file names it, before exit-code' "html-file=$work/witnyx-evidence/witnyx-report.html${nl}exit-code=0" \
  "$(tail -n 2 "$work/ws.output")"
run_report=api.json
run fail '' '' >/dev/null
check 'a failing check writes it too, named after report-file' "html-file=$work/witnyx-evidence/api.html" \
  "$(grep '^html-file=' "$work/ws.output")"
run_report=witnyx-report.json
run error '' '' >/dev/null
check 'a check that cannot run names no HTML report' html-file= "$(grep '^html-file=' "$work/ws.output")"
run_witnyx=v0.1.0
run pass '' '' >/dev/null
check 'Witnyx 0.1.0 is never asked for HTML, which it refuses' 0 "$(html_arg)"
run_witnyx=v0.3.1
run_event=release
run_ref_type=tag
run pass '' '' >/dev/null
check 'a release event asks for the HTML report' 1 "$(html_arg)"
run_attach=false
run_event=push
run_ref_type=branch
run_ref_name=main

# --- diff.sh, with a stand-in witnyx and gh ------------------------------------------------------------------
mkdir -p "$work/diffbin" "$work/assets"
cat > "$work/diffbin/witnyx" <<'EOF'
#!/bin/sh
# Stand-in for witnyx diff: FAKE_DIFF says how it answers; it records its arguments.
[ "$1" = diff ] || exit 2
if [ "$FAKE_DIFF" = old ]; then echo "Unmatched argument at index 0: 'diff'" >&2; exit 2; fi
if [ "$2" = --help ]; then exit 0; fi
printf '%s\n' "$@" > "$FAKE_DIFF_ARGS"
for a in "$@"; do
  case "$a" in
    markdown=*) md=${a#markdown=} ;;
    json=*) json=${a#json=} ;;
  esac
done
case "$FAKE_DIFF" in
  ok) printf '## Witnyx diff\n\n- **Components:** 1 added\n' > "$md"; printf '{"changed":true}' > "$json" ;;
  long) awk 'BEGIN { for (i = 0; i < 3000; i++) print "| `pkg:npm/p" i "` | `1.0.0` | `MIT` |" }' > "$md"; printf '{"changed":true}' > "$json" ;;
  error) echo 'error WX-CONFIG: Nothing to compare: the old side has only an SBOM and the new side only a report.' >&2; exit 2 ;;
esac
EOF
cat > "$work/diffbin/gh" <<'EOF'
#!/bin/sh
# Stand-in for gh: logs each call and answers from FAKE_TAG, FAKE_ASSETS, FAKE_COMMENT_ID and FAKE_GH_DENY.
echo "$*" >> "$FAKE_GH_LOG"
case "$1 $2" in
  'release view')
    if [ -z "$FAKE_TAG" ]; then echo 'release not found' >&2; exit 1; fi
    echo "$FAKE_TAG" ;;
  'release download')
    while [ $# -gt 0 ]; do
      case "$1" in
        --pattern) name=$2; shift ;;
        --dir) dir=$2; shift ;;
      esac
      shift
    done
    if [ ! -f "$FAKE_ASSETS/$name" ]; then echo 'no assets match the file pattern' >&2; exit 1; fi
    cp "$FAKE_ASSETS/$name" "$dir/$name" ;;
  'api --paginate') echo "$FAKE_COMMENT_ID" ;;
  'api --method')
    if [ -n "$FAKE_GH_DENY" ]; then echo 'HTTP 403: Resource not accessible by integration' >&2; exit 1; fi
    for a in "$@"; do
      case "$a" in body=@*) cp "${a#body=@}" "$FAKE_GH_BODY" ;; esac
    done ;;
esac
EOF
chmod +x "$work/diffbin/witnyx" "$work/diffbin/gh"

# What compare() runs with: the release's tag and assets, the comment found, a refused comment, the event and ref.
fake_tag=v1.0.0
fake_comment=
fake_deny=
event=pull_request
ref=refs/pull/7/merge
diff_report=witnyx-report.json
assets() { # assets FILE...: the release's assets are exactly these files
  rm -rf "$work/assets"
  mkdir -p "$work/assets"
  for name in "$@"; do echo '{}' > "$work/assets/$name"; done
}

compare() { # compare FAKE_DIFF BASELINE PR_COMMENT: runs diff.sh after a passing check, prints the step's status
  rm -rf "$work/dws" "$work/dtemp"
  mkdir -p "$work/dws" "$work/dtemp"
  : > "$work/dws.output"
  : > "$work/dws.summary"
  : > "$work/gh.log"
  rm -f "$work/gh.body" "$work/diff.args"
  printf '{"result":{"status":"pass"},"sbom":{"path":"bom.json"}}' > "$work/dws/witnyx-report.json"
  echo '{}' > "$work/dws/bom.json"
  printf '{"pull_request":{"number":7}}' > "$work/event.json"
  (cd "$work/dws" && PATH="$work/diffbin:$PATH" FAKE_DIFF=$1 FAKE_DIFF_ARGS="$work/diff.args" FAKE_GH_LOG="$work/gh.log" \
    FAKE_GH_BODY="$work/gh.body" FAKE_TAG=$fake_tag FAKE_ASSETS="$work/assets" FAKE_COMMENT_ID=$fake_comment \
    FAKE_GH_DENY=$fake_deny INPUT_BASELINE=$2 INPUT_PR_COMMENT=$3 INPUT_SBOM='' INPUT_REPORT_FILE=$diff_report \
    RUNNER_TEMP="$work/dtemp" GITHUB_OUTPUT="$work/dws.output" GITHUB_STEP_SUMMARY="$work/dws.summary" \
    GITHUB_REPOSITORY=acme/app GITHUB_EVENT_NAME=$event GITHUB_EVENT_PATH="$work/event.json" GITHUB_REF=$ref \
    bash "$root/scripts/diff.sh" > "$work/dws.log" 2>&1)
  echo "step=$?"
}
annotations() { grep '^::' "$work/dws.log"; }
base="$work/dtemp/witnyx-baseline"

assets bom.json witnyx-report.json
check 'without baseline nothing is compared' "step=0${nl}0" "$(compare ok '' true; wc -l < "$work/gh.log" | tr -d ' ')"
check 'nothing is in the outputs or the summary then' '' "$(cat "$work/dws.output" "$work/dws.summary")"

check 'the latest release is compared, and the step stays green' step=0 "$(compare ok latest-release true)"
check 'the SBOM and report of the release are the old side, this run'"'"'s the new side' \
  "diff --no-agent --old $base/bom.json --old $base/witnyx-report.json --new bom.json --new witnyx-report.json --output markdown=$work/dtemp/witnyx-diff.md --output json=$work/dtemp/witnyx-diff.json" \
  "$(paste -sd' ' - < "$work/diff.args")"
check 'the Markdown diff goes to the summary' '- **Components:** 1 added' "$(grep Components "$work/dws.summary")"
check 'the outputs name the diff files' "diff-file=$work/dtemp/witnyx-diff.json${nl}diff-markdown-file=$work/dtemp/witnyx-diff.md" \
  "$(cat "$work/dws.output")"
check 'the release is found, its two files downloaded, and a new comment made' \
  "release view --repo acme/app --json tagName --jq .tagName${nl}release download v1.0.0 --repo acme/app --pattern bom.json --dir $base${nl}release download v1.0.0 --repo acme/app --pattern witnyx-report.json --dir $base${nl}POST repos/acme/app/issues/7/comments" \
  "$(sed -e 's/^api --paginate .*/LIST/' -e 's/^api --method \([A-Z]*\) \([^ ]*\) .*/\1 \2/' "$work/gh.log" | grep -v '^LIST$')"
check 'the comment starts with the marker' '<!-- witnyx/check:diff -->' "$(head -n 1 "$work/gh.body")"
check 'no annotation when all went well' '' "$(annotations)"

fake_comment=1234
compare ok v1.0.0 true >/dev/null
check 'a tag is used as given, and the comment from an earlier run is updated' \
  "PATCH repos/acme/app/issues/comments/1234" "$(grep -- '--method' "$work/gh.log" | cut -d' ' -f3-4)"
check 'no release lookup for a tag' 0 "$(grep -c 'release view' "$work/gh.log")"
fake_comment=

fake_deny=1
check 'a refused comment keeps the step green' step=0 "$(compare ok latest-release true)"
check 'and is a warning that names the permission' 1 "$(annotations | grep -c '^::warning title=Witnyx diff::.*pull-requests: write')"
check 'the summary still has the diff' 1 "$(grep -c 'Components' "$work/dws.summary")"
fake_deny=

compare ok latest-release false >/dev/null
check 'pr-comment false makes no comment' 0 "$(grep -c '^api' "$work/gh.log")"
event=push
compare ok latest-release true >/dev/null
check 'a push makes no comment' 0 "$(grep -c '^api' "$work/gh.log")"
event=pull_request

fake_tag=
check 'no release yet: the step stays green' step=0 "$(compare ok latest-release true)"
check 'and a notice says so' '::notice title=Witnyx diff::acme/app has no published release yet, so there is nothing to compare with.' \
  "$(annotations)"
fake_tag=v1.0.0

ref=refs/tags/v1.0.0
compare ok latest-release true >/dev/null
check 'the release being built is not its own baseline' 1 "$(annotations | grep -c 'is the release this run builds')"
check 'nothing is downloaded then' 0 "$(grep -c 'release download' "$work/gh.log")"
ref=refs/pull/7/merge

assets
check 'a release without the files: the step stays green' step=0 "$(compare ok latest-release true)"
check 'and a warning shows how to attach them' 1 \
  "$(annotations | grep -c 'Release v1.0.0 has no asset named bom.json witnyx-report.json.*gh release upload <tag> bom.json witnyx-report.json')"
check 'witnyx diff does not run then' '' "$(cat "$work/diff.args" 2>/dev/null)"

assets witnyx-report.json
compare ok latest-release true >/dev/null
check 'a release with the report only: the reports are compared, with the new SBOM too' \
  "diff --no-agent --old $base/witnyx-report.json --new bom.json --new witnyx-report.json" \
  "$(head -n 8 "$work/diff.args" | paste -sd' ' -)"
assets bom.json witnyx-report.json

check 'a witnyx without diff: the step stays green' step=0 "$(compare old latest-release true)"
check 'and a warning says to use a release with diff' 1 "$(annotations | grep -c 'has no diff command')"
check 'gh is not called then' 0 "$(wc -l < "$work/gh.log" | tr -d ' ')"

check 'a diff that fails: the step stays green' step=0 "$(compare error latest-release true)"
check 'and the warning carries the error' 1 "$(annotations | grep -c 'exit code 2): error WX-CONFIG: Nothing to compare')"
check 'no comment then' 0 "$(grep -c '^api' "$work/gh.log")"

compare long latest-release true >/dev/null
check 'a long diff is cut below the comment limit' 1 "$(test "$(wc -c < "$work/gh.body")" -lt 65536 && echo 1)"
check 'and says where the rest is' 1 "$(tail -n 1 "$work/gh.body" | grep -c 'the run summary has all of it')"
check 'the summary keeps every line' 3000 "$(grep -c '^| `pkg' "$work/dws.summary")"

check 'a baseline that is not a tag is refused' 1 "$(compare ok '--help' true >/dev/null; annotations | grep -c "baseline must be latest-release or a release tag, not '--help'")"
check 'pr-comment takes only true or false' 1 "$(compare ok latest-release yes >/dev/null; annotations | grep -c "pr-comment must be true or false, not 'yes'")"

diff_report="witnyx-report.json${nl}diff-file=/etc/passwd"
check 'a line break in report-file: the step stays green' step=0 "$(compare ok latest-release true)"
check 'and a warning says so without the value' '::warning title=Witnyx diff::The inputs sbom and report-file must be one line each; the diff was not made.' \
  "$(cat "$work/dws.log")"
check 'nothing is in the outputs then, and gh is not called' '0 0' \
  "$(wc -l < "$work/dws.output" | tr -d ' ') $(wc -l < "$work/gh.log" | tr -d ' ')"
diff_report=witnyx-report.json

# --- attach.sh, with a stand-in witnyx and gh ----------------------------------------------------------------
mkdir -p "$work/attachbin"
cat > "$work/attachbin/witnyx" <<'EOF'
#!/bin/sh
# Stand-in for witnyx vex export: FAKE_VEX says how it answers; it records its arguments.
[ "$1 $2" = 'vex export' ] || exit 2
printf '%s\n' "$@" > "$FAKE_VEX_ARGS"
prev=
for a in "$@"; do
  if [ "$prev" = --output ]; then out=$a; fi
  prev=$a
done
case "$FAKE_VEX" in
  write)
    echo 'exported CVE-2021-44228 for pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1: vulnerable_code_not_in_execute_path'
    echo '::error::a line of the CLI that looks like a workflow command'
    printf '{"@context":"https://openvex.dev/ns/v0.2.0"}' > "$out" ;;
  none) echo 'nothing written: no approved entry applies to the SBOM, and an OpenVEX document needs at least one statement' ;;
  error) echo 'error WX-CONFIG: The SBOM names no package URL for the product itself.' >&2; exit 2 ;;
esac
EOF
cat > "$work/attachbin/gh" <<'EOF'
#!/bin/sh
# Stand-in for gh: logs each call and answers from FAKE_RELEASE, FAKE_UPLOAD and FAKE_IMMUTABLE.
echo "$*" >> "$FAKE_GH_LOG"
case "$1 $2" in
  'release view')
    case "$*" in
      *isImmutable*)
        if [ -z "$FAKE_IMMUTABLE" ]; then echo 'Unknown JSON field: "isImmutable"' >&2; exit 1; fi
        echo "$FAKE_IMMUTABLE"; exit 0 ;;
    esac
    case "$FAKE_RELEASE" in
      none) echo 'release not found' >&2; exit 1 ;;
      down) echo 'error connecting to api.github.com' >&2; exit 1 ;;
    esac ;;
  'release upload')
    case "$FAKE_UPLOAD" in
      deny) echo 'HTTP 403: Resource not accessible by integration (https://api.github.com/repos/acme/app/releases/1/assets)' >&2; exit 1 ;;
      locked) echo 'HTTP 422: Cannot modify an immutable release' >&2; exit 1 ;;
      reset) echo 'connection reset by peer' >&2; exit 1 ;;
    esac ;;
esac
EOF
chmod +x "$work/attachbin/witnyx" "$work/attachbin/gh"

approved='version: 1
notAffected:
  - id: CVE-2021-44228
    component: pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1
    justification: vulnerable_code_not_in_execute_path
    approvedBy: Jane Doe <jane@example.com>
    approvedOn: 2026-12-01'
pending='version: 1
notAffected:
  - id: CVE-2021-44228
    component: pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1
    justification: vulnerable_code_not_in_execute_path
    # approvedBy: Jane Doe, once she has read it
    approvedBy:
    approvedOn:'

# What attach() runs with: the input, the event, the check's result and the installed Witnyx, the workspace's
# files and config, and how the stand-ins answer.
a_input=true
a_event=release
a_ref_type=tag
a_ref_name=v9.9.9
a_ref=refs/tags/v9.9.9
a_result=pass
a_witnyx=v0.3.1
a_author=
a_args=
a_sbom=
a_report=witnyx-report.json
a_config=
a_config_file=.witnyx.yml
a_vex='write'
a_release=
a_upload=
a_immutable=false
attach() { # attach: runs attach.sh after a check, prints the step's status
  rm -rf "$work/aws" "$work/atemp"
  mkdir -p "$work/aws" "$work/atemp/witnyx-evidence"
  : > "$work/aws.output"
  : > "$work/aws.summary"
  : > "$work/agh.log"
  rm -f "$work/vex.args"
  local sbom=${a_sbom:-bom.json} stem
  mkdir -p "$work/aws/$(dirname "$sbom")" "$work/aws/$(dirname "$a_report")"
  echo '{}' > "$work/aws/$sbom"
  printf '{"result":{"status":"%s"},"sbom":{"path":"%s"}}' "$a_result" "$sbom" > "$work/aws/$a_report"
  stem=$(evidence_stem "$a_report")
  echo '<html>' > "$work/atemp/witnyx-evidence/$stem.html"
  if [ -n "$a_config" ]; then
    mkdir -p "$work/aws/$(dirname "$a_config_file")"
    printf '%s\n' "$a_config" > "$work/aws/$a_config_file"
  fi
  printf '{"release":{"tag_name":"v1.2.0"}}' > "$work/arelease.json"
  (cd "$work/aws" && PATH="$work/attachbin:$PATH" FAKE_VEX=$a_vex FAKE_VEX_ARGS="$work/vex.args" \
    FAKE_GH_LOG="$work/agh.log" FAKE_RELEASE=$a_release FAKE_UPLOAD=$a_upload FAKE_IMMUTABLE=$a_immutable \
    INPUT_ATTACH_TO_RELEASE=$a_input INPUT_VEX_AUTHOR=$a_author INPUT_SBOM=$a_sbom INPUT_REPORT_FILE=$a_report \
    INPUT_ARGS=$a_args WITNYX_TAG=$a_witnyx CHECK_RESULT=$a_result HTML_FILE="$work/atemp/witnyx-evidence/$stem.html" \
    RUNNER_TEMP="$work/atemp" GITHUB_OUTPUT="$work/aws.output" GITHUB_STEP_SUMMARY="$work/aws.summary" \
    GITHUB_REPOSITORY=acme/app GITHUB_EVENT_NAME=$a_event GITHUB_EVENT_PATH="$work/arelease.json" GITHUB_REF=$a_ref \
    GITHUB_REF_TYPE=$a_ref_type GITHUB_REF_NAME=$a_ref_name \
    bash "$root/scripts/attach.sh" > "$work/aws.log" 2>&1)
  echo "step=$?"
}
a_annotations() { grep '^::' "$work/aws.log"; }
uploaded() { grep '^release upload' "$work/agh.log"; }
gh_calls() { wc -l < "$work/agh.log" | tr -d ' '; }
evidence="$work/atemp/witnyx-evidence"

a_input=false
check 'attach-to-release false: the step does nothing' "step=0 0" "$(attach) $(gh_calls)"
check 'nothing is in the outputs or the summary then' '' "$(cat "$work/aws.output" "$work/aws.summary" "$work/aws.log")"
a_input=true

check 'a release event: the step stays green' step=0 "$(attach)"
check 'the release in the event is looked up first, with a field every gh has' \
  'release view v1.2.0 --repo acme/app --json tagName' "$(head -n 1 "$work/agh.log")"
check 'the SBOM, the JSON report and the HTML report go to it in one upload, replacing earlier ones' \
  "release upload --repo acme/app --clobber -- v1.2.0 bom.json witnyx-report.json $evidence/witnyx-report.html" "$(uploaded)"
check 'the output names what was attached' 'attached=bom.json witnyx-report.json witnyx-report.html' \
  "$(grep '^attached=' "$work/aws.output")"
check 'the summary lists it' "### Evidence attached to the release v1.2.0${nl}${nl}- \`bom.json\`${nl}- \`witnyx-report.json\`${nl}- \`witnyx-report.html\`" \
  "$(sed '1d' "$work/aws.summary")"
check 'without a config, vex export does not run and nothing is said' 'no ' \
  "$(test -e "$work/vex.args" && echo yes || echo no) $(a_annotations)"

a_event=push
a_ref_name=v1.2.0-rc.1
attach >/dev/null
check 'a tag push attaches to the release of that tag, draft or published' \
  "release upload --repo acme/app --clobber -- v1.2.0-rc.1 bom.json witnyx-report.json $evidence/witnyx-report.html" "$(uploaded)"
a_release=none
check 'a tag push with no release: the step stays green' step=0 "$(attach)"
check 'and a warning says to create it first, a draft being enough, with contents: write' 1 \
  "$(a_annotations | grep -c '^::warning title=Witnyx evidence::acme/app has no release with the tag v1.2.0-rc.1 that this job can see.*a draft is enough.*contents: write')"
check 'nothing is uploaded then' '' "$(uploaded)"
a_release=down
attach >/dev/null
check 'any other failure to read the release is a warning with gh'"'"'s message' \
  '::warning title=Witnyx evidence::The release v1.2.0-rc.1 could not be read, so nothing was attached: error connecting to api.github.com' \
  "$(a_annotations)"
check 'and nothing is uploaded' '' "$(uploaded)"
a_release=

a_ref_type=branch
a_ref_name=main
a_ref=refs/heads/main
check 'a branch push: the step stays green' step=0 "$(attach)"
check 'and a warning says that only a release or a tag push attaches' \
  '::warning title=Witnyx evidence::attach-to-release attaches files only on a release event or the push of a tag; this run is a push event for refs/heads/main, so nothing was attached.' \
  "$(a_annotations)"
check 'gh is not called then' 0 "$(gh_calls)"
a_event=pull_request
a_ref=refs/pull/7/merge
attach >/dev/null
check 'a pull request attaches nothing either' '0 1' "$(gh_calls) $(a_annotations | grep -c 'this run is a pull_request event')"
a_event=release
a_ref_type=tag
a_ref_name=v9.9.9
a_ref=refs/tags/v9.9.9

a_result=error
check 'a check that could not run: the step stays green' step=0 "$(attach)"
check 'and nothing is attached, with no call to gh' '0 1' "$(gh_calls) $(a_annotations | grep -c 'The check could not run')"
a_result=fail
attach >/dev/null
check 'a failing check is evidence too, and is attached' 1 "$(uploaded | grep -c ' witnyx-report.json ')"
a_result=pass

a_sbom=sub/app.cdx.json
a_report=api.json
attach >/dev/null
check 'the files keep the names baseline reads: the SBOM'"'"'s and report-file'"'"'s, and the HTML report follows report-file' \
  "release upload --repo acme/app --clobber -- v1.2.0 sub/app.cdx.json api.json $evidence/api.html" "$(uploaded)"
check 'attached holds the asset names' 'attached=app.cdx.json api.json api.html' "$(grep '^attached=' "$work/aws.output")"
a_sbom=
a_report=witnyx-report.json

a_witnyx=v0.1.0
attach >/dev/null
check 'Witnyx 0.1.0: no HTML report, with a warning' 1 \
  "$(a_annotations | grep -c '^::warning title=Witnyx evidence::Witnyx 0.1.0 writes no HTML report (0.2.0 and later do)')"
check 'the SBOM and the report are still attached' "release upload --repo acme/app --clobber -- v1.2.0 bom.json witnyx-report.json" \
  "$(uploaded)"
a_witnyx=v0.2.0
a_config=$approved
a_author='Example Corp PSIRT'
attach >/dev/null
check 'Witnyx 0.2.0 with an approved entry: no OpenVEX document, with a warning' 1 \
  "$(a_annotations | grep -c 'Witnyx 0.2.0 has no witnyx vex export (0.3.0 and later have it)')"
check 'vex export does not run then, and the HTML report is the last file attached' 'no 1' \
  "$(test -e "$work/vex.args" && echo yes || echo no) $(uploaded | grep -c 'witnyx-report.html$')"
a_config=$pending
attach >/dev/null
check 'Witnyx 0.2.0 without an approved entry says nothing about OpenVEX' '' "$(a_annotations)"
a_witnyx=v0.3.1
attach >/dev/null
check 'no approved entry (one in a comment only): vex export does not run, nothing is said' 'no ' \
  "$(test -e "$work/vex.args" && echo yes || echo no) $(a_annotations)"
a_config="${pending//approvedBy:/approvedBy: \"\"}"
a_author=
attach >/dev/null
check 'approvedBy: "" is no approval' 'no ' "$(test -e "$work/vex.args" && echo yes || echo no) $(a_annotations)"
a_config="${pending//approvedBy:/approvedBy: null # until someone reads it}"
attach >/dev/null
check 'nor is approvedBy: null' 'no ' "$(test -e "$work/vex.args" && echo yes || echo no) $(a_annotations)"
a_author='Example Corp PSIRT'

a_config=$approved
check 'an approved entry: the step stays green' step=0 "$(attach)"
check 'vex export gets the author, the SBOM and the output' \
  "vex export --no-agent --author Example Corp PSIRT --sbom bom.json --output $evidence/witnyx-report.openvex.json" \
  "$(paste -sd' ' - < "$work/vex.args")"
check 'the OpenVEX document is the fourth file, named after report-file' \
  "release upload --repo acme/app --clobber -- v1.2.0 bom.json witnyx-report.json $evidence/witnyx-report.html $evidence/witnyx-report.openvex.json" \
  "$(uploaded)"
check 'vex-file names it, for the artifact' "vex-file=$evidence/witnyx-report.openvex.json" "$(grep '^vex-file=' "$work/aws.output")"
check 'the CLI'"'"'s lines reach the log with a prefix, so none is a workflow command' '1 0' \
  "$(grep -c '^witnyx vex export: ::error::' "$work/aws.log") $(grep -c '^::error' "$work/aws.log")"
check 'no annotation when all went well' '' "$(a_annotations)"

a_vex=none
attach >/dev/null
check 'no approved entry applies: three files, and the log says so' \
  "release upload --repo acme/app --clobber -- v1.2.0 bom.json witnyx-report.json $evidence/witnyx-report.html${nl}1" \
  "$(uploaded; grep -c 'gets no OpenVEX document' "$work/aws.log")"
check 'with no warning' '' "$(a_annotations)"
a_vex=error
check 'vex export fails: the step stays green' step=0 "$(attach)"
check 'and a warning carries its error' 1 \
  "$(a_annotations | grep -c 'witnyx vex export could not make the OpenVEX document (exit code 2).*WX-CONFIG: The SBOM names no package URL')"
check 'the other three files are attached' 1 "$(uploaded | grep -c 'witnyx-report.html$')"
a_vex='write'

a_author=
attach >/dev/null
check 'an approved entry without vex-author: a warning that names the input' 1 \
  "$(a_annotations | grep -c 'set the input vex-author to the person or organisation that speaks for the product')"
check 'vex export does not run then, and three files are attached' 'no 1' \
  "$(test -e "$work/vex.args" && echo yes || echo no) $(uploaded | grep -c 'witnyx-report.html$')"
a_author='Example Corp PSIRT'

a_config_file=ci/witnyx.yml
a_args='--strict --config ci/witnyx.yml'
attach >/dev/null
check 'the --config of args reaches vex export' "--config${nl}ci/witnyx.yml" "$(tail -n 2 "$work/vex.args")"
a_args='--config=ci/witnyx.yml --strict'
attach >/dev/null
check 'so does --config=FILE' "--config${nl}ci/witnyx.yml" "$(tail -n 2 "$work/vex.args")"
a_args=
attach >/dev/null
check 'without it, .witnyx.yml alone counts, and ci/witnyx.yml is not read' no \
  "$(test -e "$work/vex.args" && echo yes || echo no)"
a_config_file=.witnyx.yml
a_config=

a_upload=deny
a_config=$approved
check 'a refused upload: the step stays green' step=0 "$(attach)"
check 'and a warning names contents: write' \
  '::warning title=Witnyx evidence::The files could not be attached to the release v1.2.0: the job needs the permission contents: write.' \
  "$(a_annotations)"
check 'attached stays empty' '' "$(grep '^attached=' "$work/aws.output")"
check 'but vex-file names the OpenVEX document, so that the report artifact keeps it' \
  "vex-file=$evidence/witnyx-report.openvex.json" "$(cat "$work/aws.output")"
a_config=
a_upload=locked
a_immutable=true
attach >/dev/null
check 'an immutable release: a warning says to attach while it is a draft, on the tag push' 1 \
  "$(a_annotations | grep -c 'The release v1.2.0 is immutable.*create the release as a draft, run this Action, then publish it')"
a_upload=reset
a_immutable=
attach >/dev/null
check 'another failed upload, with a gh too old for isImmutable: gh'"'"'s message' \
  '::warning title=Witnyx evidence::The files could not all be attached to the release v1.2.0: connection reset by peer' \
  "$(a_annotations)"
a_upload=
a_immutable=false

a_sbom='a#b.json'
attach >/dev/null
check 'a path with # is not attached, with a warning' 1 "$(a_annotations | grep -c 'a#b.json was not attached: gh release upload reads #')"
check 'the other files are' "release upload --repo acme/app --clobber -- v1.2.0 witnyx-report.json $evidence/witnyx-report.html" \
  "$(uploaded)"
a_sbom=

a_input=yes
check 'attach-to-release takes only true or false' "step=0 0 1" \
  "$(attach) $(gh_calls) $(a_annotations | grep -c "attach-to-release must be true or false, not 'yes'")"
a_input=true
a_report="witnyx-report.json${nl}attached=x"
check 'a line break in report-file: the step stays green' step=0 "$(attach 2>/dev/null)"
check 'and a warning, with no call to gh and no output' \
  "::warning title=Witnyx evidence::The inputs sbom and report-file must be one line each; nothing was attached.${nl}0 0" \
  "$(a_annotations; echo "$(gh_calls) $(wc -l < "$work/aws.output" | tr -d ' ')")"
a_report=witnyx-report.json

if [ "$failures" -gt 0 ]; then
  echo "run-tests: $failures failed"
  exit 1
fi
echo "run-tests: all passed"
