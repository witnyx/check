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
  esac
done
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

# What run() runs with: the report and SARIF paths, and whether reports of an earlier run are there first.
run_report=witnyx-report.json
run_sarif=witnyx.sarif
seed=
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
  (cd "$work/ws" && PATH="$work/bin:$PATH" FAKE_RESULT=$1 FAKE_ARGS="$work/args" INPUT_ARGS=$2 INPUT_SBOM=$3 \
    INPUT_FAIL_ON=exploited INPUT_REPORT_FILE=$run_report INPUT_SARIF_FILE=$run_sarif \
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

if [ "$failures" -gt 0 ]; then
  echo "run-tests: $failures failed"
  exit 1
fi
echo "run-tests: all passed"
