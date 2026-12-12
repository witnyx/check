#!/usr/bin/env bash
# Offline tests of the Action's scripts: bash test/run-tests.sh
# A folder of fixtures stands in for the CLI's GitHub releases (file:// addresses), and a stand-in witnyx writes
# the reports that a real check would write.
# shellcheck disable=SC2016 # backticks in the expected texts are Markdown code spans, not commands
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
check 'the config is .witnyx.yml by default' .witnyx.yml "$(config_file '')"
check 'or the --config in args' ci/witnyx.yml "$(config_file '--offline --config ci/witnyx.yml')"
check 'written with =' ci/witnyx.yml "$(config_file '--config=ci/witnyx.yml --offline')"
check 'outside text goes in a code span, without what could end it or break a table' '`Jane Doe jane@example.com`' \
  "$(md_code $'Jane Doe <jane@example.com>|`\t')"
check 'nothing left is no code span' '' "$(md_code '`|')"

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
# Stand-in for gh: logs each call and answers from FAKE_TAG, FAKE_ASSETS, FAKE_COMMENT_ID and FAKE_GH_DENY, and the
# base commit's config from FAKE_BASE_CONFIG (no such file: HTTP 404; FAKE_BASE_FAIL: HTTP 502).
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
  'api --paginate')
    echo "$FAKE_COMMENT_ID" ;;
  'api -H')
    if [ -n "$FAKE_BASE_FAIL" ]; then echo 'gh: Server Error (HTTP 502)' >&2; exit 1; fi
    if [ ! -f "$FAKE_BASE_CONFIG" ]; then echo 'gh: Not Found (HTTP 404)' >&2; exit 1; fi
    cat "$FAKE_BASE_CONFIG" ;;
  'api --method')
    if [ -n "$FAKE_GH_DENY" ]; then echo 'HTTP 403: Resource not accessible by integration' >&2; exit 1; fi
    for a in "$@"; do
      case "$a" in body=@*) cp "${a#body=@}" "$FAKE_GH_BODY" ;; esac
    done ;;
esac
EOF
chmod +x "$work/diffbin/witnyx" "$work/diffbin/gh"

# What compare() runs with: the release's tag and assets, the comment found, a refused comment, the event and ref;
# whether reading the base commit's config fails, that config and the workspace's (empty: no such file), the input
# args, and a function that changes the workspace before the run.
fake_tag=v1.0.0
fake_comment=
fake_deny=
event=pull_request
ref=refs/pull/7/merge
diff_report=witnyx-report.json
base_fail=
base_config=
head_config=
diff_args=
base_sha=0123456789abcdef0123456789abcdef01234567
ws_hook=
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
  printf '{"pull_request":{"number":7,"base":{"sha":"%s"}}}' "$base_sha" > "$work/event.json"
  rm -f "$work/base.yml"
  if [ -n "$base_config" ]; then printf '%s\n' "$base_config" > "$work/base.yml"; fi
  if [ -n "$head_config" ]; then
    mkdir -p "$(dirname "$work/dws/${head_path:-.witnyx.yml}")"
    printf '%s\n' "$head_config" > "$work/dws/${head_path:-.witnyx.yml}"
  fi
  if [ -n "$ws_hook" ]; then (cd "$work/dws" && "$ws_hook"); fi
  (cd "$work/dws" && PATH="$work/diffbin:$PATH" FAKE_DIFF=$1 FAKE_DIFF_ARGS="$work/diff.args" FAKE_GH_LOG="$work/gh.log" \
    FAKE_GH_BODY="$work/gh.body" FAKE_TAG=$fake_tag FAKE_ASSETS="$work/assets" FAKE_COMMENT_ID=$fake_comment \
    FAKE_GH_DENY=$fake_deny FAKE_BASE_FAIL=$base_fail FAKE_BASE_CONFIG="$work/base.yml" INPUT_ARGS=$diff_args \
    INPUT_BASELINE=$2 INPUT_PR_COMMENT=$3 INPUT_SBOM='' INPUT_REPORT_FILE=$diff_report \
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
  "release view --repo acme/app --json tagName --jq .tagName${nl}release download v1.0.0 --repo acme/app --pattern bom.json --dir $base/.download${nl}release download v1.0.0 --repo acme/app --pattern witnyx-report.json --dir $base/.download${nl}POST repos/acme/app/issues/7/comments" \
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

# The "not affected" entries a pull request adds or changes (issue #1).
base_config='version: 1
failOn: [exploited]
notAffected:
  - id: CVE-2021-44228
    component: pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1
    justification: vulnerable_code_not_in_execute_path
    assessedBy: my-agent (agent)
    approvedBy:
    approvedOn:
    expires: 2027-05-20
  - id: CVE-2022-22965
    component: pkg:maven/org.springframework/spring-beans@5.3.17
    justification: vulnerable_code_not_present
    approvedBy: Jane Doe <jane@example.com>   # read on 2026-11-30
    approvedOn: 2026-12-01
    expires: 2027-06-01
  - id: CVE-2020-0001
    component: pkg:npm/left-pad@1.0.0
    justification: component_not_present
    approvedBy: Jane Doe <jane@example.com>
    approvedOn: 2026-12-01
    expires: 2027-06-01
  - id: CVE-2019-0001
    component: pkg:npm/old@1.0.0
    justification: component_not_present
    approvedBy: Jane Doe <jane@example.com>
    approvedOn: 2026-12-01
    expires: 2027-06-01'
head_config='# The product'"'"'s Witnyx settings.
version: 1
failOn: [exploited]
notAffected:
  - id: CVE-2021-44228
    component: pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1
    justification: vulnerable_code_not_in_execute_path
    assessedBy: my-agent (agent)
    approvedBy: "Sam Roe <sam@example.com>"
    approvedOn: 2026-12-12
    expires: 2027-05-20
  - id: CVE-2022-22965
    component: pkg:maven/org.springframework/spring-beans@5.3.17
    justification: vulnerable_code_not_present
    approvedBy: Jane Doe <jane@example.com>   # read on 2026-11-30, and again
    approvedOn: 2026-12-01
    expires: 2027-06-01
  - id: CVE-2020-0001
    component: pkg:npm/left-pad@1.0.0
    justification: vulnerable_code_not_in_execute_path
    approvedBy: Jane Doe <jane@example.com>
    approvedOn: 2026-12-01
    expires: 2027-06-01
  - id: CVE-2023-0001
    component: "pkg:npm/a|b`c@1.0.0"
    justification: component_not_present
    note: >
      Not shipped: the package
      is a test tool.
      approvedBy: here is text, not a key
    approvedBy:
    approvedOn: ~
    expires: 2027-01-01'
section='### "Not affected" entries changed in this pull request

This pull request adds or changes 3 "not affected" entries in `.witnyx.yml`. An entry counts only once a person has approved it, and that approval is only as trustworthy as the review of this change: check that each approval comes from the person it names, and that it covers the entry as it reads now.

| ID | Component | Change | Approved by |
|---|---|---|---|
| `CVE-2021-44228` | `pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1` | changed | `Sam Roe sam@example.com`, `2026-12-12` (in this pull request) |
| `CVE-2020-0001` | `pkg:npm/left-pad@1.0.0` | changed | `Jane Doe jane@example.com`, `2026-12-01` (given before this change) |
| `CVE-2023-0001` | `pkg:npm/abc@1.0.0` | added | none yet |'
check 'entries a pull request adds or changes: the step stays green' step=0 "$(compare ok latest-release true)"
check 'the comment lists them under the marker, before the diff' "<!-- witnyx/check:diff -->${nl}${section}${nl}${nl}## Witnyx diff" \
  "$(head -n 12 "$work/gh.body")"
check 'the summary lists them too, before the diff' "${section}${nl}${nl}## Witnyx diff" \
  "$(sed -n '/^### "Not affected"/,/^## Witnyx diff/p' "$work/dws.summary")"
check 'the config is read at the base commit' \
  "api -H Accept: application/vnd.github.raw repos/acme/app/contents/.witnyx.yml?ref=$base_sha" \
  "$(grep '^api -H' "$work/gh.log")"
check 'and not from the pull request'"'"'s files, which GitHub lists only up to 3,000' 0 "$(grep -c '/files' "$work/gh.log")"
check 'no annotation then' '' "$(annotations)"

compare ok latest-release false >/dev/null
check 'without pr-comment the summary still lists them' 1 "$(grep -c '^| `CVE-2023-0001`' "$work/dws.summary")"

saved_head=$head_config
head_config=$base_config
compare ok latest-release true >/dev/null
check 'a pull request that leaves the config as it is: no section' "<!-- witnyx/check:diff -->${nl}## Witnyx diff" \
  "$(head -n 2 "$work/gh.body")"
head_config=$saved_head

saved_base=$base_config
base_config=
compare ok latest-release true >/dev/null
check 'a config the base commit lacks (HTTP 404): every entry is added' \
  'added added added added' "$(grep '^| `CVE' "$work/gh.body" | cut -d'|' -f4 | tr -d ' ' | paste -sd' ' -)"
check 'an approval in it is one given in this pull request' 3 "$(grep -c '(in this pull request)' "$work/gh.body")"
check 'and no annotation then' '' "$(annotations)"
base_config=$saved_base

diff_args='--offline --config ./ci/a#b.yml'
head_path='ci/a#b.yml'
compare ok latest-release true >/dev/null
check 'a --config in args is the file compared, its path encoded' \
  "api -H Accept: application/vnd.github.raw repos/acme/app/contents/ci/a%23b.yml?ref=$base_sha" \
  "$(grep '^api -H' "$work/gh.log")"
check 'and the text names it' 1 "$(grep -c 'entries in `ci/a#b.yml`' "$work/gh.body")"
diff_args=
head_path=
head_config="${base_config/failOn: \[exploited\]/failOn: [exploited, eol]}"
compare ok latest-release true >/dev/null
check 'a change outside notAffected: no section' "<!-- witnyx/check:diff -->${nl}## Witnyx diff" "$(head -n 2 "$work/gh.body")"

head_config="${base_config}
  - id: CVE-2024-0002
    component: pkg:npm/x@1.0.0
    justification: component_not_present
    approvedBy: '"'Max <max@example.com>'"' # added at once
    approvedOn: 2026-12-12
    expires: 2027-02-01"
compare ok latest-release true >/dev/null
check 'one entry added is one entry' 1 \
  "$(grep -c '^This pull request adds or changes 1 "not affected" entry in `.witnyx.yml`. ' "$work/gh.body")"
check 'its single-quoted approval is read without its quotes or comment' \
  '| `CVE-2024-0002` | `pkg:npm/x@1.0.0` | added | `Max max@example.com`, `2026-12-12` (in this pull request) |' \
  "$(grep '^| `CVE' "$work/gh.body")"

head_config="version: 1
notAffected:
  - id: CVE-$(printf '%0300d' 1)
    component: pkg:npm/x@1.0.0"
compare ok latest-release true >/dev/null
check 'a long value is cut at 200 characters' "| \`CVE-$(printf '%0195d' 0)…\` |" \
  "$(grep -o '^| `CVE-[0-9]*…` |' "$work/gh.body")"

head_config="${base_config/notAffected:/notAffected: # assessed by the team}"
compare ok latest-release true >/dev/null
check 'a comment after notAffected: is no change' "<!-- witnyx/check:diff -->${nl}## Witnyx diff" "$(head -n 2 "$work/gh.body")"

head_config='version: 1
notAffected: [{id: CVE-2021-44228, component: pkg:npm/x@1.0.0, approvedBy: Sam}]'
cannot_tell='### "Not affected" entries changed in this pull request

Witnyx could not tell whether this pull request adds or changes "not affected" entries in `.witnyx.yml`. An entry counts only once a person has approved it: review every change to the entries in `notAffected`, and to the file.'
compare ok latest-release true >/dev/null
check 'entries it cannot read: the comment asks for a review of them all' "<!-- witnyx/check:diff -->${nl}${cannot_tell}" \
  "$(head -n 4 "$work/gh.body")"
check 'and no annotation then, as nothing failed' '' "$(annotations)"
saved_base=$base_config
base_config=$head_config
compare ok latest-release true >/dev/null
check 'a file it cannot read, left as it is: no section' "<!-- witnyx/check:diff -->${nl}## Witnyx diff" \
  "$(head -n 2 "$work/gh.body")"
base_config=$saved_base

# What witnyx check reads but this reading could get wrong is a review of everything (security review of #16).
entry='  - id: CVE-2021-44228
    component: pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1
    justification: vulnerable_code_not_in_execute_path'
unreadable() { # unreadable NAME CONFIG: that config in the pull request makes the comment ask for a full review
  head_config=$2
  compare ok latest-release true >/dev/null
  check "$1: a review of every entry" "<!-- witnyx/check:diff -->${nl}${cannot_tell}" "$(head -n 4 "$work/gh.body")"
}
unreadable 'a quoted key' "version: 1${nl}notAffected:${nl}${entry}${nl}    \"approvedBy\": Evil <e@example.com>"
unreadable 'an entry in flow style' "version: 1${nl}notAffected:${nl}  - {id: CVE-1, component: pkg:npm/x@1.0.0, approvedBy: Evil}"
unreadable 'an alias' "version: 1${nl}who: &who Evil${nl}notAffected:${nl}${entry}${nl}    approvedBy: *who"
unreadable 'a merge key' "version: 1${nl}notAffected:${nl}${entry}${nl}    <<: {approvedBy: Evil}"
unreadable 'an anchored entry' "version: 1${nl}notAffected:${nl}  - &e${nl}    id: CVE-1"
unreadable 'a tag' "version: 1${nl}notAffected:${nl}${entry}${nl}    approvedBy: !!str Evil"
unreadable 'a quoted value over two lines' "version: 1${nl}notAffected:${nl}${entry}${nl}    approvedBy: \"Evil${nl}      Doer\""
unreadable 'a plain value over two lines' "version: 1${nl}notAffected:${nl}${entry}${nl}    note: one${nl}      approvedBy: Evil"
unreadable 'a key twice in one entry' "version: 1${nl}notAffected:${nl}${entry}${nl}    approvedBy:${nl}    approvedBy: Evil"
unreadable 'one mapping instead of a list' "version: 1${nl}notAffected:${nl}  id: CVE-1${nl}  approvedBy: Evil"
unreadable 'an indented document' "  version: 1${nl}  notAffected:${nl}  ${entry}${nl}      approvedBy: Evil"
unreadable 'a quoted top-level key' "version: 1${nl}\"notAffected\":${nl}${entry}${nl}    approvedBy: Evil"
unreadable 'a document in JSON' '{"version": 1, "notAffected": [{"id": "CVE-1", "approvedBy": "Evil"}]}'
unreadable 'a document after ---' "--- {notAffected: [{id: CVE-1, approvedBy: Evil}]}"
unreadable 'a second document' "version: 1${nl}---${nl}notAffected:${nl}${entry}"
unreadable 'a carriage return inside a line' "version: 1$(printf '\r')notAffected:$(printf '\r')${entry}"
unreadable 'a Unicode line separator inside a line' "version: 1$(printf '\342\200\250')notAffected:${nl}${entry}"
unreadable 'a tab in the indentation' "version: 1${nl}notAffected:${nl}${entry}${nl}$(printf '\t')approvedBy: Evil"
unreadable 'a value that YAML reads as a mapping' "version: 1${nl}notAffected:${nl}${entry}${nl}    note: a: b"
unreadable 'an empty item' "version: 1${nl}notAffected:${nl}  -${nl}    id: CVE-1"
check 'quoted values as witnyx writes them are read as written' \
  '| `CVE-2021-44228` | `pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1` | changed | `O'"''"'Brien`, `2026-12-12` (in this pull request) |' \
  "$(head_config="version: 1${nl}notAffected:${nl}${entry}${nl}    note: \"Caf\\xE9: \\\"not\\\" reached # here\" # a note${nl}    approvedBy: 'O''Brien'${nl}    approvedOn: 2026-12-12"
  compare ok latest-release true >/dev/null; grep '^| `CVE' "$work/gh.body")"
check 'a file with Windows line ends is read' 1 "$(head_config="$(printf '%s\n' "$base_config" | sed 's/$/\r/')"
  compare ok latest-release true >/dev/null; grep -c '^<!-- witnyx/check:diff -->$' "$work/gh.body")"
check 'and has no change then' '## Witnyx diff' "$(sed -n 2p "$work/gh.body")"
check 'a block scalar is still read' 1 "$(head_config="version: 1${nl}notAffected:${nl}${entry}${nl}    note: |${nl}      approvedBy: text${nl}    approvedBy: Sam"
  compare ok latest-release true >/dev/null; grep -c '^| `CVE-2021-44228` | .* | changed | `Sam` (in this pull request) |$' "$work/gh.body")"
head_config=$saved_head

# A change made through a link: the link, or a linked folder, and the file it leads to (security review of #16).
link_config() { mkdir -p conf && mv .witnyx.yml conf/real.yml && ln -s conf/real.yml .witnyx.yml; }
ws_hook=link_config
compare ok latest-release true >/dev/null
check 'a config that is a link: a review of every entry' "<!-- witnyx/check:diff -->${nl}${cannot_tell}" \
  "$(head -n 4 "$work/gh.body")"
check 'and its base is not read' 0 "$(grep -c '^api -H' "$work/gh.log")"
link_folder() { mv ci real-ci && ln -s real-ci ci; }
ws_hook=link_folder
diff_args='--config ci/witnyx.yml'
head_path=ci/witnyx.yml
compare ok latest-release true >/dev/null
check 'a config in a linked folder: a review of every entry' 1 \
  "$(grep -c 'could not tell whether this pull request adds or changes "not affected" entries in `ci/witnyx.yml`' "$work/gh.body")"
ws_hook=
diff_args=
head_path=

base_fail=1
check 'the base commit'"'"'s config cannot be read: the step stays green' step=0 "$(compare ok latest-release true)"
check 'the comment asks for a review of them all' "<!-- witnyx/check:diff -->${nl}${cannot_tell}" "$(head -n 4 "$work/gh.body")"
check 'and a warning says why' \
  "::warning title=Witnyx diff::The base commit's .witnyx.yml could not be read, so the comment cannot list the \"not affected\" entries this pull request changes: gh: Server Error (HTTP 502)" \
  "$(annotations)"
base_fail=

saved_head=$head_config
head_config="version: 1
notAffected:$(for i in $(seq 1 35); do printf '\n  - id: CVE-2025-%04d\n    component: pkg:npm/p%s@1.0.0\n    justification: component_not_present\n    expires: 2027-01-01' "$i" "$i"; done)"
compare ok latest-release true >/dev/null
check 'many entries: the comment lists 30' 30 "$(grep -c '^| `CVE-2025' "$work/gh.body")"
check 'and says how many more' 1 "$(grep -c '^… and 5 more; the file has them all\.$' "$work/gh.body")"
head_config=$saved_head

event=push
compare ok latest-release true >/dev/null
check 'a push: the base config is not read' 0 "$(grep -c '^api -H' "$work/gh.log")"
event=pull_request
base_config=
head_config=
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

# --- run.sh with release-sbom, with a stand-in gh -----------------------------------------------------------
mkdir -p "$work/relbin" "$work/relassets"
cat > "$work/relbin/gh" <<'EOF'
#!/usr/bin/env bash
# Stand-in for gh: the latest release is FAKE_TAG; its assets are the files in FAKE_ASSETS, matched as gh's glob.
echo "$*" >> "$FAKE_GH_LOG"
case "$1 $2" in
  'release view')
    if [ -z "$FAKE_TAG" ]; then echo 'release not found' >&2; exit 1; fi
    echo "$FAKE_TAG" ;;
  'release download')
    while [ $# -gt 0 ]; do
      case "$1" in
        --pattern) pattern=$2; shift ;;
        --dir) dir=$2; shift ;;
      esac
      shift
    done
    found=0
    for file in "$FAKE_ASSETS"/*; do
      name=${file##*/}
      # shellcheck disable=SC2053 # the pattern is a glob, as gh's is
      if [[ -f "$file" && "$name" == $pattern ]]; then cp "$file" "$dir/$name"; found=$((found + 1)); fi
    done
    if [ "$found" = 0 ]; then echo 'no assets match the file pattern' >&2; exit 1; fi ;;
esac
EOF
chmod +x "$work/relbin/gh"

rel_tag=v1.4.2
rel_assets() { # rel_assets NAME...: the release's assets; witnyx-report.json names out/app.cdx.json as its SBOM
  rm -rf "$work/relassets"
  mkdir -p "$work/relassets"
  for name in "$@"; do
    case "$name" in
      witnyx-report.json | api.json) printf '{"result":{"status":"pass"},"sbom":{"path":"%s"}}' "${rel_report_sbom-out/app.cdx.json}" > "$work/relassets/$name" ;;
      *) echo '{"bomFormat":"CycloneDX"}' > "$work/relassets/$name" ;;
    esac
  done
}
rrun() { # rrun RELEASE_SBOM SBOM: runs run.sh with release-sbom, prints the step's status and the outputs it set
  rm -rf "$work/ws" "$work/args" "$work/witnyx-release"
  mkdir -p "$work/ws"
  : > "$work/ws.output"
  : > "$work/ws.summary"
  : > "$work/rgh.log"
  (cd "$work/ws" && PATH="$work/relbin:$work/bin:$PATH" FAKE_RESULT=fail FAKE_ARGS="$work/args" FAKE_GH_LOG="$work/rgh.log" \
    FAKE_TAG=$rel_tag FAKE_ASSETS="$work/relassets" INPUT_ARGS='' INPUT_SBOM=$2 INPUT_RELEASE_SBOM=$1 \
    INPUT_FAIL_ON=exploited INPUT_REPORT_FILE=$run_report INPUT_SARIF_FILE=witnyx.sarif INPUT_ATTACH_TO_RELEASE=false \
    WITNYX_TAG=v0.4.2 GITHUB_EVENT_NAME=schedule GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main GITHUB_REPOSITORY=acme/app \
    CACHE_DIR="$work/cache" RUNNER_TEMP="$work" GITHUB_OUTPUT="$work/ws.output" GITHUB_STEP_SUMMARY="$work/ws.summary" \
    bash "$root/scripts/run.sh" > "$work/ws.log" 2>&1)
  echo "step=$?"
  grep -E '^(result|release-tag|release-sbom-file|exit-code)=' "$work/ws.output"
}
r_errors() { grep '^::error' "$work/ws.log"; }
relfile="$work/witnyx-release/app.cdx.json"

rel_assets app.cdx.json witnyx-report.json
check 'release-sbom: latest-release checks the SBOM that the release'"'"'s report names' \
  "step=0${nl}result=fail${nl}release-tag=v1.4.2${nl}release-sbom-file=$relfile${nl}exit-code=1" "$(rrun latest-release '')"
check 'the release is found, then its report and the SBOM it names are downloaded, outside the workspace' \
  "release view --repo acme/app --json tagName --jq .tagName${nl}release download v1.4.2 --repo acme/app --pattern witnyx-report.json --dir $work/witnyx-release/report/.download${nl}release download v1.4.2 --repo acme/app --pattern app.cdx.json --dir $work/witnyx-release/.download" \
  "$(cat "$work/rgh.log")"
check 'witnyx check reads the downloaded SBOM' "check $relfile --no-agent" "$(head -n 3 "$work/args" | paste -sd' ' -)"
check 'nothing is downloaded into the workspace' '' "$(find "$work/ws" -mindepth 1 ! -name witnyx-report.json ! -name witnyx.sarif)"
check 'the summary says what was checked, before the report' \
  "Checked \`app.cdx.json\`, the SBOM attached to the release v1.4.2.${nl}${nl}## FAIL" "$(cat "$work/ws.summary")"
check 'and the log says the findings are not uploaded to code scanning' 1 "$(grep -c 'its findings are not uploaded to code scanning' "$work/ws.log")"

rrun v1.0.0 '' >/dev/null
check 'a tag is used as given, with no lookup of the latest release' "0 release-tag=v1.0.0" \
  "$(grep -c 'release view' "$work/rgh.log") $(grep '^release-tag=' "$work/ws.output")"
rel_assets bom.json app.cdx.json witnyx-report.json
rrun latest-release build/bom.json >/dev/null
check 'the input sbom names the asset by its file name, and the report is not read' \
  "release download v1.4.2 --repo acme/app --pattern bom.json --dir $work/witnyx-release/.download" \
  "$(grep 'release download' "$work/rgh.log")"
rrun latest-release '*.cdx.json' >/dev/null
check 'a pattern that matches one asset works' "release-sbom-file=$relfile" "$(grep '^release-sbom-file=' "$work/ws.output")"
rel_assets bom.cdx.json app.cdx.json witnyx-report.json
check 'a pattern that matches two assets: the check could not run' \
  "step=0${nl}result=error${nl}release-tag=v1.4.2${nl}release-sbom-file=${nl}exit-code=2" "$(rrun latest-release '*.cdx.json')"
check 'and an error says so' 1 "$(r_errors | grep -c 'More than one asset of the release v1.4.2 matches \*.cdx.json')"
check 'witnyx check does not run then' no "$(test -e "$work/args" && echo yes || echo no)"
check 'the summary says that nothing was checked' 1 "$(grep -c '^Nothing was checked. More than one asset' "$work/ws.summary")"

rel_assets witnyx-report.json
check 'a release without its SBOM: the check could not run' "result=error exit-code=2" \
  "$(rrun latest-release '' | grep -E '^(result|exit-code)=' | paste -sd' ' -)"
check 'and the error shows the one-line fix' 1 \
  "$(r_errors | grep -c 'The release v1.4.2 has no asset named app.cdx.json, so nothing was checked. Attach it and the JSON report to the release once: gh release upload v1.4.2 app.cdx.json witnyx-report.json. attach-to-release: true')"
rel_assets app.cdx.json
check 'a release without the report and no sbom: the check could not run' "result=error" "$(rrun latest-release '' | grep '^result=')"
check 'and the error says how to attach both, or to set sbom' 1 \
  "$(r_errors | grep -c 'has no asset named witnyx-report.json, so the SBOM to check is not known. Attach the SBOM and the JSON report to it once, for example: gh release upload v1.4.2 bom.json witnyx-report.json.*Or set sbom')"
run_report=api.json
rel_assets app.cdx.json api.json
rrun latest-release '' >/dev/null
check 'the report asset is named like report-file' 1 "$(grep -c -- '--pattern api.json' "$work/rgh.log")"
run_report=witnyx-report.json
rel_report_sbom=-
rel_assets app.cdx.json witnyx-report.json
rrun latest-release '' >/dev/null
check 'a report that names no SBOM file: an error that says to set sbom' 1 "$(r_errors | grep -c 'names no SBOM file.*Set sbom')"
unset rel_report_sbom
rel_assets app.cdx.json witnyx-report.json
rel_tag=
check 'no release yet: the check could not run' "result=error" "$(rrun latest-release '' | grep '^result=')"
check 'and the error says so' 1 "$(r_errors | grep -c 'acme/app has no published release that this job can read')"
rel_tag=v1.4.2
check 'a release-sbom that is no tag is refused, before any download' "result=error 0" \
  "$(rrun -- '' | grep '^result=') $(grep -c 'release download' "$work/rgh.log")"
check 'a release-sbom that is no tag is refused' 1 "$(rrun '--help' '' >/dev/null; r_errors | grep -c "release-sbom must be latest-release or a release tag, not '--help'")"

# --- run.sh with the owner's default SECURITY.md, with a stand-in gh -----------------------------------------
mkdir -p "$work/smdbin"
cat > "$work/smdbin/gh" <<'EOF'
#!/usr/bin/env bash
# Stand-in for gh api on acme/.github: logs each call and answers a folder's listing from FAKE_CONTENTS/<folder>.json
# (root.json for the root). No such file: HTTP 404, as for a repository or folder that is not there. FAKE_GH_FAIL
# (all, or a file name such as root.json): that call fails as a server error does.
echo "$*" >> "$FAKE_GH_LOG"
case "$1 $2" in
  'api repos/acme/.github/contents') file=root.json ;;
  'api repos/acme/.github/contents/'*) file=${2#repos/acme/.github/contents/}.json ;;
  *) echo "unexpected call: $*" >&2; exit 1 ;;
esac
case "$FAKE_GH_FAIL" in all | "$file") echo 'gh: Server Error (HTTP 502)' >&2; exit 1 ;; esac
if [ ! -f "$FAKE_CONTENTS/$file" ]; then echo 'gh: Not Found (HTTP 404)' >&2; exit 1; fi
cat "$FAKE_CONTENTS/$file"
EOF
chmod +x "$work/smdbin/gh"

smd_url() { echo "https://raw.githubusercontent.com/acme/.github/main/$1"; }
smd_repo() { # smd_repo PATH...: acme/.github holds these files; the root lists the folders they are in
  local path folder name file
  rm -rf "$work/contents"
  mkdir -p "$work/contents"
  : > "$work/contents/root.lines"
  for path in "$@"; do
    case "$path" in
      */*) folder=${path%%/*} name=${path#*/}
        printf '{"name":"%s","type":"dir","download_url":null}\n' "$folder" >> "$work/contents/root.lines" ;;
      *) folder=root name=$path ;;
    esac
    printf '{"name":"%s","type":"file","download_url":"%s"}\n' "$name" "$(smd_url "$path")" >> "$work/contents/$folder.lines"
  done
  for folder in root .github docs; do
    file="$work/contents/$folder.lines"
    if [ -f "$file" ]; then jq -s 'unique_by(.name)' "$file" > "${file%.lines}.json"; fi
  done
}
smd_witnyx=v0.5.0
smd_owner=acme
smd_fail=
smd_own=
srun() { # srun ARGS: runs run.sh, prints the --security-md-url that reached witnyx check and its value, if any
  rm -rf "$work/ws" "$work/args"
  mkdir -p "$work/ws"
  if [ -n "$smd_own" ]; then mkdir -p "$work/ws/$(dirname "$smd_own")" && echo policy > "$work/ws/$smd_own"; fi
  : > "$work/ws.output"
  : > "$work/ws.summary"
  : > "$work/sgh.log"
  (cd "$work/ws" && PATH="$work/smdbin:$work/bin:$PATH" FAKE_RESULT=pass FAKE_ARGS="$work/args" FAKE_GH_LOG="$work/sgh.log" \
    FAKE_CONTENTS="$work/contents" FAKE_GH_FAIL=$smd_fail INPUT_ARGS=$1 INPUT_SBOM='' INPUT_RELEASE_SBOM='' \
    INPUT_FAIL_ON=exploited INPUT_REPORT_FILE=witnyx-report.json INPUT_SARIF_FILE=witnyx.sarif INPUT_ATTACH_TO_RELEASE=false \
    WITNYX_TAG=$smd_witnyx GITHUB_EVENT_NAME=push GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main GITHUB_REPOSITORY=acme/app \
    GITHUB_REPOSITORY_OWNER=$smd_owner CACHE_DIR="$work/cache" RUNNER_TEMP="$work" GITHUB_OUTPUT="$work/ws.output" \
    GITHUB_STEP_SUMMARY="$work/ws.summary" bash "$root/scripts/run.sh" > "$work/ws.log" 2>&1)
  grep -x -A 1 -- --security-md-url "$work/args" | paste -sd' ' -
}
s_lines() { grep -c 'SECURITY.md' "$work/ws.log"; }

smd_repo .github/SECURITY.md SECURITY.md docs/SECURITY.md README.md
check 'the owner'"'"'s SECURITY.md in .github/ reaches witnyx check, before the root'"'"'s and docs/' \
  "--security-md-url $(smd_url .github/SECURITY.md)" "$(srun '')"
check 'and the check runs as before' result=pass "$(grep '^result=' "$work/ws.output")"
check 'the root lists the folders, so only .github/ is read next' \
  "api repos/acme/.github/contents${nl}api repos/acme/.github/contents/.github" "$(cat "$work/sgh.log")"
check 'the log says which file is used' 1 \
  "$(grep -c "^witnyx/check: this repository has no SECURITY.md of its own, so witnyx check reads the default of acme: $(smd_url .github/SECURITY.md)$" "$work/ws.log")"
smd_repo SECURITY.md docs/SECURITY.md
check 'without one in .github/, the root'"'"'s' "--security-md-url $(smd_url SECURITY.md)" "$(srun '')"
check 'and no folder is read that the root does not list' 'api repos/acme/.github/contents' "$(cat "$work/sgh.log")"
smd_repo docs/security.md docs/README.md README.md
check 'then the one in docs/, its name in any case' "--security-md-url $(smd_url docs/security.md)" "$(srun '')"
smd_repo .github/FUNDING.yml docs/README.md README.md
check 'no SECURITY.md in the owner'"'"'s .github: nothing is passed' '' "$(srun '')"
check 'and nothing is said' 0 "$(s_lines)"
smd_repo
printf '[{"name":"SECURITY.md","type":"dir","download_url":null}]' > "$work/contents/root.json"
check 'a folder named SECURITY.md is no file' '' "$(srun '')"
rm -rf "$work/contents"
check 'the owner has no .github repository: nothing is passed' '' "$(srun '')"
check 'one call, and nothing is said' "1 0" "$(wc -l < "$work/sgh.log" | tr -d ' ') $(s_lines)"

smd_repo SECURITY.md
smd_fail=all
check 'a call that fails: nothing is passed' '' "$(srun '')"
check 'one line says so, with the reason' 1 \
  "$(grep -c '^witnyx/check: cannot look for the default SECURITY.md in acme/.github (gh: Server Error (HTTP 502)); witnyx check reads only this repository'"'"'s$' "$work/ws.log")"
check 'and the check still runs' result=pass "$(grep '^result=' "$work/ws.output")"
smd_repo .github/SECURITY.md SECURITY.md
smd_fail=.github.json
check 'a folder that cannot be read is not skipped for the next one' '' "$(srun '')"
check 'one line says so then too' 1 "$(grep -c '^witnyx/check: cannot look for the default SECURITY.md' "$work/ws.log")"
smd_fail=

printf '[{"name":"SECURITY.md","type":"file","download_url":"http://raw.example/SECURITY.md"}]' > "$work/contents/root.json"
check 'an address that is not https is not passed' '' "$(srun '')"
printf '[{"name":"SECURITY.md","type":"file","download_url":"https://raw.example/SECURITY.md\\n--offline"}]' > "$work/contents/root.json"
check 'nor one with a line break' '' "$(srun '')"
check 'and witnyx check gets no word of it' 0 "$(grep -c -e '^--offline$' -e 'raw.example' "$work/args")"

smd_repo SECURITY.md
smd_witnyx=v0.4.2
check 'a Witnyx without --security-md-url gets nothing' '' "$(srun '')"
check 'and the owner'"'"'s repository is not read' '' "$(cat "$work/sgh.log")"
smd_witnyx=v0.5.0
srun '--strict --security-md-url https://example.org/SECURITY.md' >/dev/null
check 'args that set --security-md-url keep theirs, once' "1 https://example.org/SECURITY.md" \
  "$(grep -c -x -- --security-md-url "$work/args") $(grep -A 1 -x -- --security-md-url "$work/args" | tail -n 1)"
check 'and the owner'"'"'s repository is not read' '' "$(cat "$work/sgh.log")"
srun '--security-md-url=https://example.org/SECURITY.md' >/dev/null
check 'so do args that set --security-md-url=URL' "0 1" \
  "$(grep -c -x -- --security-md-url "$work/args") $(grep -c '^--security-md-url=' "$work/args")"
for smd_own in SECURITY.md .github/security.md docs/Security.md; do
  check "a workspace with its own $smd_own: nothing is passed, and nothing is read" ' 0' "$(srun '') $(wc -l < "$work/sgh.log" | tr -d ' ')"
done
smd_own=
smd_owner='acme/x'
check 'an owner that is no GitHub account name is not looked up' ' 0' "$(srun '') $(wc -l < "$work/sgh.log" | tr -d ' ')"
smd_owner=acme

# --- issue.sh, with a stand-in gh that keeps the issues in a folder ------------------------------------------
mkdir -p "$work/issuebin"
cat > "$work/issuebin/gh" <<'EOF'
#!/usr/bin/env bash
# Stand-in for gh api: the issues are JSON files in FAKE_ISSUES (N.json), each comment a file N.comment.K.
# FAKE_LIST_FAIL refuses the list, FAKE_WRITE_FAIL every write, with its text as gh's message.
echo "$*" >> "$FAKE_GH_LOG"
store=$FAKE_ISSUES
if [ "$1 $2" = 'api --paginate' ]; then
  if [ -n "$FAKE_LIST_FAIL" ]; then echo "$FAKE_LIST_FAIL" >&2; exit 1; fi
  # Two pages, as gh --paginate prints them: the newest issue first.
  files=("$store"/*.json)
  if [ -e "${files[0]}" ]; then
    jq -s 'sort_by(-.number) | .[0:1]' "${files[@]}"
    jq -s 'sort_by(-.number) | .[1:]' "${files[@]}"
  else
    echo '[]'
  fi
  exit 0
fi
method=$3
path=$4
shift 4
if [ -n "$FAKE_WRITE_FAIL" ]; then echo "$FAKE_WRITE_FAIL" >&2; exit 1; fi
args=()
query=
while [ $# -gt 0 ]; do
  case "$1" in
    -f | -F)
      key=${2%%=*}
      value=${2#*=}
      case "$value" in @*) value=$(cat "${value#@}") ;; esac
      args+=(--arg "$key" "$value")
      shift ;;
    --jq) query=$2; shift ;;
  esac
  shift
done
case "$method $path" in
  'POST repos/acme/app/issues')
    n=1
    for f in "$store"/*.json; do
      if [ -e "$f" ]; then m=$(jq .number "$f"); if [ "$m" -ge "$n" ]; then n=$((m + 1)); fi; fi
    done
    jq -n --argjson n "$n" "${args[@]}" '{number: $n, state: "open", title: $title, body: $body, user: {login: "github-actions[bot]"}}' > "$store/$n.json"
    if [ "$query" = .number ]; then echo "$n"; fi ;;
  POST\ repos/acme/app/issues/*/comments)
    n=${path#repos/acme/app/issues/}
    n=${n%/comments}
    k=$(find "$store" -name "$n.comment.*" | wc -l | tr -d ' ')
    jq -n -r "${args[@]}" '$body' > "$store/$n.comment.$((k + 1))" ;;
  PATCH\ repos/acme/app/issues/*)
    n=${path#repos/acme/app/issues/}
    jq "${args[@]}" '.title = $title | .body = $body | if $ARGS.named.state then .state = $ARGS.named.state | .state_reason = $ARGS.named.state_reason else . end' \
      "$store/$n.json" > "$store/$n.tmp" && mv "$store/$n.tmp" "$store/$n.json" ;;
  *) echo "unexpected: $method $path" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/issuebin/gh"

f_log4j='{"id":"CVE-2021-44228","kind":"exploited","severity":"critical","status":"active","component":{"name":"log4j-core","version":"2.14.1","purl":"pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1"},"details":{"kevDateAdded":"2021-12-10"},"fix":{"action":"upgrade","to":"2.17.1","files":[]},"docsUrl":"https://docs.witnyx.dev/findings/exploited"}'
f_spring='{"id":"CVE-2022-22965","kind":"exploited","severity":"critical","status":"active","component":{"name":"spring-beans","version":"5.3.17","purl":"pkg:maven/org.springframework/spring-beans@5.3.17"},"details":{"kevDateAdded":"2022-04-04"},"fix":{"action":"upgrade","to":"5.3.18","files":[]},"docsUrl":"https://docs.witnyx.dev/findings/exploited"}'
f_mal='{"id":"MAL-2025-1234","kind":"vulnerability","severity":"critical","status":"active","component":{"name":"example-pkg","version":"1.0.0","purl":"pkg:npm/example-pkg@1.0.0"},"details":{"malicious":true},"fix":{"action":"investigate","files":[]},"docsUrl":"https://docs.witnyx.dev/findings/vulnerability"}'
f_plain='{"id":"GHSA-aaaa-bbbb-cccc","kind":"vulnerability","severity":"high","status":"active","component":{"name":"other","version":"1.0"},"details":{},"fix":{"action":"investigate","files":[]},"docsUrl":"https://docs.witnyx.dev/findings/vulnerability"}'
status_of() { jq -c --arg s "$2" '.status = $s' <<< "$1"; }

i_input=true
i_event=schedule
i_result=fail
i_code=1
i_tag=v1.4.2
i_sbom=
i_branch=main
i_report=witnyx-report.json
i_complete=true
i_triggered='["exploited"]'
i_list_fail=
i_write_fail=
rm -rf "$work/issues"
mkdir -p "$work/issues"
ireport() { # ireport FINDING...: this run's JSON report, with these findings
  local list='[]'
  if [ $# -gt 0 ]; then list=$(printf '%s\n' "$@" | jq -s -c '.'); fi
  jq -n --argjson f "$list" --argjson c "$i_complete" --argjson t "$i_triggered" --arg s "$i_result" \
    '{result: {status: $s, complete: $c, failOn: ["exploited"], triggeredBy: $t, exitCode: 1}, sbom: {path: "build/bom.json"}, findings: $f}' \
    > "$work/ireport.json"
}
irun() { # irun: runs issue.sh after a check with the report of ireport, prints the step's status
  rm -rf "$work/iws" "$work/itemp"
  mkdir -p "$work/iws/$(dirname "$i_report")" "$work/itemp"
  cp "$work/ireport.json" "$work/iws/$i_report"
  : > "$work/iws.output"
  : > "$work/iws.summary"
  : > "$work/igh.log"
  (cd "$work/iws" && PATH="$work/issuebin:$PATH" FAKE_ISSUES="$work/issues" FAKE_GH_LOG="$work/igh.log" \
    FAKE_LIST_FAIL=$i_list_fail FAKE_WRITE_FAIL=$i_write_fail INPUT_ISSUE=$i_input INPUT_SBOM=$i_sbom \
    INPUT_REPORT_FILE=$i_report CHECK_RESULT=$i_result CHECK_EXIT_CODE=$i_code RELEASE_TAG=$i_tag \
    RELEASE_SBOM_FILE="${i_tag:+$work/witnyx-release/bom.json}" GITHUB_EVENT_NAME=$i_event GITHUB_REF_NAME=$i_branch \
    GITHUB_WORKFLOW='Keep checking the latest release' GITHUB_RUN_ID=42 GITHUB_SERVER_URL=https://github.com \
    GITHUB_REPOSITORY=acme/app RUNNER_TEMP="$work/itemp" GITHUB_OUTPUT="$work/iws.output" \
    GITHUB_STEP_SUMMARY="$work/iws.summary" bash "$root/scripts/issue.sh" > "$work/iws.log" 2>&1)
  echo "step=$?"
}
i_annotations() { grep '^::' "$work/iws.log"; }
i_writes() { grep -c -- '--method' "$work/igh.log"; }
i_calls() { wc -l < "$work/igh.log" | tr -d ' '; }
i_out() { paste -sd' ' - < "$work/iws.output"; }
issue_json() { jq -r "$2" "$work/issues/$1.json"; }
comments() { find "$work/issues" -name "$1.comment.*" | wc -l | tr -d ' '; }
last_comment() { cat "$work/issues/$1.comment.$(comments "$1")"; }
rows() { issue_json "$1" .body | grep -c '^| \['; }
state() { issue_json "$1" .body | tail -n 1; }

ireport "$f_log4j"
i_input=false
check 'issue is off by default: no call to gh, no output' "step=0 0 " "$(irun) $(i_calls) $(i_out)"
i_input=yes
check 'issue takes only true or false' 1 "$(irun >/dev/null; i_annotations | grep -c "issue must be true or false, not 'yes'")"
i_input=true
for i_event in push pull_request release; do
  check "a $i_event event writes no issue, with a warning, and calls no gh" "step=0 0 1" \
    "$(irun) $(i_calls) $(i_annotations | grep -c "keeps the issue only on a scheduled or manual run.*this run is a $i_event event")"
done
i_event=schedule
i_result=error
check 'a check that could not run changes no issue' "step=0 0 " "$(irun) $(i_calls) $(i_out)"
i_result=fail

ireport "$f_plain" "$(status_of "$f_log4j" not_affected)"
i_result=pass
i_code=0
check 'no finding and no issue: one list call and nothing written' "step=0 1 0 " "$(irun) $(i_calls) $(i_writes) $(i_out)"
check 'the list asks for the issues of the token, open and closed' \
  'api --paginate -X GET repos/acme/app/issues -f creator=github-actions[bot] -f state=all -f per_page=100' "$(cat "$work/igh.log")"
check 'and the summary says so' 1 "$(grep -c 'No actively exploited or known malicious finding, so no issue was opened.' "$work/iws.summary")"

i_result=fail
i_code=1
ireport "$f_log4j" "$f_mal" "$f_plain" "$(status_of "$f_spring" not_affected)"
check 'the first finding opens one issue' "step=0 1 issue=1 carries-failure=true" "$(irun) $(i_writes) $(i_out)"
check 'its title names the release' 'Witnyx: actively exploited or malicious component in release v1.4.2' "$(issue_json 1 .title)"
check 'its first line is the marker' '<!-- witnyx/check:issue witnyx-report -->' "$(issue_json 1 .body | head -n 1)"
check 'it names the release and the SBOM asset' 1 \
  "$(issue_json 1 .body | grep -c "found components in release \*\*v1.4.2\*\* that need action now. It checked \`bom.json\`, the SBOM attached to the release, on $(date -u +%Y-%m-%d).")"
check 'the exploited and the malicious finding are listed, not the others' 2 "$(rows 1)"
check 'an exploited finding: its OSV link, the catalogue date, the component and the fix' \
  "| [CVE-2021-44228](https://osv.dev/vulnerability/CVE-2021-44228): actively exploited, in CISA's catalogue since 2021-12-10 | \`log4j-core\` \`2.14.1\` | Upgrade to \`2.17.1\`. |" \
  "$(issue_json 1 .body | grep '^| \[CVE')"
check 'a malicious package: remove it' \
  '| [MAL-2025-1234](https://osv.dev/vulnerability/MAL-2025-1234): known malicious package | `example-pkg` `1.0.0` | Remove it, and check the machines that installed it. |' \
  "$(issue_json 1 .body | grep '^| \[MAL')"
state_json() { state "$1" | sed -e 's/^<!-- witnyx\/check:state //' -e 's/ -->$//'; }
check 'the last line is the state: what was checked and the findings listed' \
  '{"checked":"release v1.4.2","findings":["CVE-2021-44228 pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1","MAL-2025-1234 pkg:npm/example-pkg@1.0.0"]}' \
  "$(state_json 1 | jq -c .)"
check 'with no > or - that could end the comment' 0 "$(state_json 1 | grep -c -e '-' -e '>')"
check 'the body links the run' 1 "$(issue_json 1 .body | grep -c '\[this run\](https://github.com/acme/app/actions/runs/42)')"
check 'no comment on a new issue' 0 "$(comments 1)"
check 'the summary links the issue' 1 "$(grep -c 'Opened an issue for 2 .*\[Issue #1\](https://github.com/acme/app/issues/1)' "$work/iws.summary")"
check 'no annotation when all went well' '' "$(i_annotations)"

check 'the same findings again: nothing written, and the issue still carries them' "step=0 0 issue=1 carries-failure=true" \
  "$(irun) $(i_writes) $(i_out)"
check 'the summary says no change' 1 "$(grep -c 'No change since the issue was last written' "$work/iws.summary")"

i_triggered='["exploited","critical"]'
ireport "$f_log4j" "$f_mal" "$f_plain" "$(status_of "$f_spring" not_affected)"
check 'another rule triggered too: the issue does not carry the failure' "step=0 issue=1" "$(irun) $(i_out)"
i_triggered='["exploited"]'

ireport "$f_log4j" "$f_mal" "$f_spring"
check 'a new finding: one comment, then the edit' "step=0 2 1 3" "$(irun) $(i_writes) $(comments 1) $(rows 1)"
check 'the comment comes first, so a failed edit never loses it' 'POST PATCH' \
  "$(grep -- '--method' "$work/igh.log" | cut -d' ' -f3 | paste -sd' ' -)"
check 'the comment names the new finding, and links the run' \
  "**New:**|| Finding | Component | What to do ||[CVE-2022-22965](https://osv.dev/vulnerability/CVE-2022-22965): actively exploited|[This run](https://github.com/acme/app/actions/runs/42)" \
  "$(last_comment 1 | grep -o -e '^\*\*New:\*\*' -e '^| Finding | Component | What to do |' -e '\[CVE-2022-22965\]([^)]*): actively exploited' -e '\[This run\](.*)' | paste -sd'|' -)"
check 'the issue stays open' open "$(issue_json 1 .state)"

ireport "$f_log4j" "$f_spring"
irun >/dev/null
check 'a finding gone: one comment that says it is no longer listed' 1 \
  "$(last_comment 1 | grep -c '^- \[MAL-2025-1234\](https://osv.dev/vulnerability/MAL-2025-1234) in `pkg:npm/example-pkg@1.0.0`: no longer listed by the data sources.$')"
check 'and the issue lists the rest' "2 2 open" "$(comments 1) $(rows 1) $(issue_json 1 .state)"

ireport "$(status_of "$f_spring" not_affected)" "$f_log4j"
irun >/dev/null
check 'a finding assessed not affected: the comment says so' 1 \
  "$(last_comment 1 | grep -c 'CVE-2022-22965.* in `pkg:maven/org.springframework/spring-beans@5.3.17`: assessed not affected in `.witnyx.yml`.')"

i_tag=v1.4.3
irun >/dev/null
check 'a newer release with the same finding: a comment, and the title moves' \
  "Now checking release **v1.4.3**.|**Still found:**|- [CVE-2021-44228](https://osv.dev/vulnerability/CVE-2021-44228) in \`pkg:maven/org.apache.logging.log4j/log4j-core@2.14.1\`|Witnyx: actively exploited or malicious component in release v1.4.3" \
  "$(last_comment 1 | grep -e '^Now' -e '^\*\*Still' -e '^- ' | paste -sd'|' -)|$(issue_json 1 .title)"

i_tag=v1.4.4
ireport "$f_log4j" "$f_mal"
irun >/dev/null
ireport "$f_mal"
i_tag=v1.4.5
irun >/dev/null
check 'a finding fixed in a newer release: the comment says it is not in that release' 1 \
  "$(last_comment 1 | grep -c 'CVE-2021-44228.*: not in release \*\*v1.4.5\*\*.')"

i_complete=false
i_result=incomplete
i_code=0
ireport
check 'an incomplete check that finds nothing: the issue is left as it is' "step=0 0 open" \
  "$(irun) $(i_writes) $(issue_json 1 .state)"
check 'and still carries the finding' 'issue=1' "$(i_out)"
ireport "$f_spring"
irun >/dev/null
check 'an incomplete check that finds something new adds it, and keeps the other' "2 open" "$(rows 1) $(issue_json 1 .state)"
check 'the finding it could not check is kept, and said to be' 1 \
  "$(issue_json 1 .body | grep -c '^| \[MAL-2025-1234\](https://osv.dev/vulnerability/MAL-2025-1234): listed by an earlier check | `pkg:npm/example-pkg@1.0.0` | This run could not check it')"
i_complete=true
i_result=fail
i_code=1

ireport "$f_mal"
irun >/dev/null
ireport
i_result=pass
i_code=0
before=$(comments 1)
check 'the last finding gone: the issue is closed, with a comment' "step=0 closed completed $((before + 1))" \
  "$(irun) $(issue_json 1 .state) $(issue_json 1 .state_reason) $(comments 1)"
check 'the comment says why' 1 "$(last_comment 1 | grep -c '^No actively exploited or known malicious component is left, so this issue is closed.$')"
check 'the text says none is left, and the state lists none' "1 0" \
  "$(issue_json 1 .body | grep -c 'found no actively exploited or known malicious component, so this issue is closed') $(rows 1)"
check 'the step names no issue then' '' "$(i_out)"
check 'a closed issue and still nothing: nothing written' 0 "$(irun >/dev/null; i_writes)"

i_result=fail
i_code=1
ireport "$f_mal"
before=$(comments 1)
check 'a closed issue and a new finding: reopened, with one comment' "step=0 open reopened $((before + 1)) issue=1 carries-failure=true" \
  "$(irun) $(issue_json 1 .state) $(issue_json 1 .state_reason) $(comments 1) $(i_out)"
check 'the comment says why' 1 "$(last_comment 1 | grep -c '^Reopened: a finding that this issue did not list appeared.$')"

# A person closes the issue while the finding remains.
jq '.state = "closed" | .state_reason = "not_planned"' "$work/issues/1.json" > "$work/issues/1.tmp" && mv "$work/issues/1.tmp" "$work/issues/1.json"
before=$(comments 1)
check 'closed by a person while findings remain: one comment, and it stays closed' \
  "step=0 closed $((before + 1)) issue=1 carries-failure=true" "$(irun) $(issue_json 1 .state) $(comments 1) $(i_out)"
check 'the comment records it, and says what reopens it' 1 \
  "$(last_comment 1 | grep -c 'This issue was closed while release \*\*v1.4.5\*\* still has the findings it lists.*only a finding that it does not list reopens it')"
check 'the state notes it' 1 "$(state 1 | grep -c '"noted":"closed"')"
check 'the next run writes nothing, and the job is still green' "step=0 0 issue=1 carries-failure=true" "$(irun) $(i_writes) $(i_out)"
ireport "$f_mal" "$f_log4j"
irun >/dev/null
check 'a new finding reopens it, and clears the note' "open 0" "$(issue_json 1 .state) $(state 1 | grep -c noted)"

# Which issue is the Action's.
rm -rf "$work/issues"
mkdir -p "$work/issues"
jq -n '{number: 1, state: "open", title: "x", user: {login: "someone"}, body: "<!-- witnyx/check:issue witnyx-report -->\nhello"}' > "$work/issues/1.json"
jq -n '{number: 2, state: "open", title: "x", user: {login: "github-actions[bot]"}, body: "Before.\n<!-- witnyx/check:issue witnyx-report -->"}' > "$work/issues/2.json"
jq -n '{number: 3, state: "open", title: "x", user: {login: "github-actions[bot]"}, body: "<!-- witnyx/check:issue witnyx-report -->", pull_request: {}}' > "$work/issues/3.json"
ireport "$f_log4j"
check 'an issue with the marker from someone else, the marker below the first line, or a pull request: ignored' \
  "step=0 issue=4 carries-failure=true" "$(irun) $(i_out)"
check 'those issues are not changed' "hello 0 0 0" \
  "$(issue_json 1 .body | tail -n 1) $(comments 1) $(comments 2) $(comments 3)"
i_report=out/api.json
check 'another report-file keeps its own issue' "step=0 issue=5 carries-failure=true <!-- witnyx/check:issue api -->" \
  "$(irun) $(i_out) $(issue_json 5 .body | head -n 1)"
i_report=witnyx-report.json
check 'two of the bot'"'"'s issues with the marker: the oldest is kept, and the summary says so' "issue=4 1" \
  "$(cp "$work/issues/4.json" "$work/issues/6.json"; jq '.number = 6' "$work/issues/6.json" > "$work/issues/6.tmp"; mv "$work/issues/6.tmp" "$work/issues/6.json"; irun >/dev/null; i_out | cut -d' ' -f1) $(grep -c 'Issues #6 also carry the marker; only #4 is kept' "$work/iws.summary")"
rm -f "$work/issues/6.json"
jq '.body |= sub("witnyx/check:state .* -->$"; "witnyx/check:state not json -->")' "$work/issues/4.json" > "$work/issues/4.tmp" && mv "$work/issues/4.tmp" "$work/issues/4.json"
irun >/dev/null
check 'a state that cannot be read: every finding counts as new' "1 1" \
  "$(comments 4) $(last_comment 4 | grep -c '^\*\*New:\*\*')"

# What is listed.
rm -rf "$work/issues"
mkdir -p "$work/issues"
ireport "$(status_of "$f_log4j" pending_review)"
irun >/dev/null
check 'a finding waiting for an approval is listed, and said to be' 1 \
  "$(issue_json 1 .body | grep -c "^| \[CVE-2021-44228\].*Upgrade to \`2.17.1\`. A \"not affected\" entry for it waits for a person's approval. |$")"
hostile='{"id":"CVE-1 <img src=x>","kind":"exploited","severity":"critical","status":"active","component":{"name":"a`|b @someone <script>","version":"1\n2","purl":"pkg:npm/x"},"details":{"kevDateAdded":"soon"},"fix":{"action":"upgrade","to":"`2`","files":[]},"docsUrl":"x"}'
rm -rf "$work/issues"
mkdir -p "$work/issues"
ireport "$hostile"
irun >/dev/null
check 'text from outside stays in code spans, without what could break out' \
  '| `CVE-1 img src=x`: actively exploited | `ab @someone script` `12` | Upgrade to `2`. |' "$(issue_json 1 .body | grep '^| `CVE')"
# jq's $ also matches before a last line break: an id or a date that ends in one is not trusted as a link or a date.
trailing=$(jq -c '.id = "CVE-2\n" | .details.kevDateAdded = "2022-04-04\n"' <<< "$hostile")
rm -rf "$work/issues"
mkdir -p "$work/issues"
ireport "$trailing"
irun >/dev/null
check 'an id or a date that ends in a line break is not linked or named' \
  '| `CVE-2`: actively exploited | `ab @someone script` `12` | Upgrade to `2`. |' "$(issue_json 1 .body | grep '^| `CVE')"
many=()
for n in $(seq 1 60); do many+=("$(jq -c --arg n "$n" '.id = "CVE-2099-\($n)" | .component.purl += "-\($n)"' <<< "$f_log4j")"); done
rm -rf "$work/issues"
mkdir -p "$work/issues"
ireport "${many[@]}"
irun >/dev/null
check 'a long list stops at 50 rows, and says how many more' "50 1" \
  "$(issue_json 1 .body | grep -c '^| \[CVE-2099') $(issue_json 1 .body | grep -c '^And 10 more, in the run.s JSON report.$')"

# Without release-sbom: the SBOM file on the branch.
rm -rf "$work/issues"
mkdir -p "$work/issues"
i_tag=
ireport "$f_log4j"
irun >/dev/null
check 'without release-sbom, the title names the SBOM file and the branch' \
  'Witnyx: actively exploited or malicious component in bom.json on main' "$(issue_json 1 .title)"
check 'and so does the text' 1 "$(issue_json 1 .body | grep -c 'found components in `bom.json` on the branch `main` that need action now. It checked them on')"
i_branch=dev
irun >/dev/null
check 'another branch counts as a change' 'Now checking `bom.json` on the branch `dev`.' "$(last_comment 1 | head -n 1)"
i_branch=main
i_sbom=sboms/app.cdx.json
irun >/dev/null
check 'the input sbom names the file' 'Witnyx: actively exploited or malicious component in app.cdx.json on main' "$(issue_json 1 .title)"
i_sbom=
i_tag=v1.4.2

# Failures.
rm -rf "$work/issues"
mkdir -p "$work/issues"
i_write_fail='HTTP 403: Resource not accessible by integration (https://api.github.com/repos/acme/app/issues)'
check 'a 403: the step stays green, with a warning that names the permission, and no output' "step=0 1 " \
  "$(irun) $(i_annotations | grep -c 'The issue could not be opened: the job needs the permission issues: write.') $(i_out)"
i_write_fail='HTTP 410: Issues are disabled for this repo (https://api.github.com/repos/acme/app/issues)'
check 'a 410: issues are turned off' 1 "$(irun >/dev/null; i_annotations | grep -c 'issues are turned off in acme/app')"
i_write_fail=
i_list_fail='HTTP 502: Bad Gateway'
check 'a list that fails: a warning with gh'"'"'s message, and nothing written' "step=0 1 0" \
  "$(irun) $(i_annotations | grep -c 'could not be listed, so no issue was written: HTTP 502: Bad Gateway') $(i_writes)"
i_list_fail=
i_report="witnyx-report.json${nl}issue=1"
check 'a line break in report-file: a warning, no call to gh and no output' "step=0 1 0 0" \
  "$(irun 2>/dev/null) $(i_annotations | grep -c 'must be one line each') $(i_calls) $(wc -l < "$work/iws.output" | tr -d ' ')"
i_report='my report.json'
check 'a report-file name that cannot go in the marker: a warning' 1 \
  "$(irun >/dev/null; i_annotations | grep -c "report-file's name must be letters, digits")"
i_report=witnyx-report.json

# --- The Action's last step ---------------------------------------------------------------------------------
# Its script, taken from action.yml as it is, run with the outputs of the steps before it.
awk '/- name: End the job with the check.s exit code/ { found = 1 } found && /run: \|/ { body = 1; next }
  body { if ($0 !~ /^        /) exit; print substr($0, 9) }' "$root/action.yml" > "$work/end.sh"
end_step() { # end_step EXIT_CODE CARRIES ISSUE: prints its exit code and its annotation
  EXIT_CODE=$1 RESULT=fail CARRIES=$2 ISSUE=$3 bash "$work/end.sh" 2>&1
  echo "exit=$?"
}
check 'the last step: green when the issue carries the failure' \
  "::notice title=Witnyx::The actively exploited or known malicious findings are listed in issue #7, so the job does not fail on them.${nl}exit=0" \
  "$(end_step 1 true 7)"
check 'red when it does not' 'exit=1' "$(end_step 1 '' '' | tail -n 1)"
check 'red when the check could not run, whatever the issue' 'exit=2' "$(end_step 2 true 7 | tail -n 1)"
check 'red without an issue number' 'exit=1' "$(end_step 1 true '' | tail -n 1)"
check 'green when the check passed' 'exit=0' "$(end_step 0 '' '')"

if [ "$failures" -gt 0 ]; then
  echo "run-tests: $failures failed"
  exit 1
fi
echo "run-tests: all passed"
