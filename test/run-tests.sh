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
check 'verify-signature takes only auto, true or false' "witnyx/check: verify-signature must be auto, true or false, not 'yes'" \
  "$(verify_signature a b v1.0.0 yes 2>&1)"

# --- install.sh, against a fixture release ------------------------------------------------------------------
release="$work/repo/releases/download/v9.8.7"
mkdir -p "$release"
printf '#!/bin/sh\necho stand-in\n' > "$release/witnyx-linux-x64"
printf 'not a signature' > "$release/SHA256SUMS.sigstore.json"
(cd "$release" && printf '%s  witnyx-linux-x64\n' "$(sha256_of witnyx-linux-x64)" > SHA256SUMS)

install() { # install VERIFY_SIGNATURE: runs install.sh as a Linux x64 runner would, in a fresh temp folder
  rm -rf "$work/runner"
  mkdir -p "$work/runner"
  : > "$work/runner/path"
  : > "$work/runner/output"
  PATH="/usr/bin:/bin" WITNYX_REPO_URL="file://$work/repo" INPUT_VERSION=9.8.7 INPUT_VERIFY_SIGNATURE=$1 \
    RUNNER_OS=Linux RUNNER_ARCH=X64 RUNNER_TEMP="$work/runner" GITHUB_PATH="$work/runner/path" \
    GITHUB_OUTPUT="$work/runner/output" bash "$root/scripts/install.sh" 2>&1
}

out=$(install auto)
check 'install checks the SHA-256 and puts the binary on the PATH' "$work/runner/witnyx-bin" "$(cat "$work/runner/path")"
check 'install says that cosign is missing in auto mode' 1 "$(printf '%s' "$out" | grep -c 'cosign is not installed, so only the SHA-256 is checked')"
check 'install names the tag in its output' tag=v9.8.7 "$(cat "$work/runner/output")"
check 'the installed binary runs' stand-in "$("$work/runner/witnyx-bin/witnyx")"

check 'verify-signature true needs cosign' 1 "$(install true | grep -c 'verify-signature is true, but cosign is not installed')"

printf 'tampered\n' >> "$release/witnyx-linux-x64"
out=$(install false)
check 'a binary that does not match SHA256SUMS is not installed' 1 "$(printf '%s' "$out" | grep -c 'it will not run')"
check 'nothing is added to the PATH then' '' "$(cat "$work/runner/path")"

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
esac
EOF
chmod +x "$work/bin/witnyx"

run() { # run RESULT ARGS SBOM: runs run.sh in the workspace folder and prints the outputs it set
  rm -rf "$work/ws"
  mkdir -p "$work/ws"
  : > "$work/ws.output"
  : > "$work/ws.summary"
  (cd "$work/ws" && PATH="$work/bin:$PATH" FAKE_RESULT=$1 FAKE_ARGS="$work/args" INPUT_ARGS=$2 INPUT_SBOM=$3 \
    INPUT_FAIL_ON=exploited INPUT_REPORT_FILE=witnyx-report.json INPUT_SARIF_FILE=witnyx.sarif \
    CACHE_DIR="$work/cache" RUNNER_TEMP="$work" GITHUB_OUTPUT="$work/ws.output" GITHUB_STEP_SUMMARY="$work/ws.summary" \
    bash "$root/scripts/run.sh" >/dev/null 2>&1)
  echo "step=$?"
  grep -E '^(exit-code|result|exploited-count|sarif-present)=' "$work/ws.output"
}

nl=$'\n'
check 'a passing check' "step=0${nl}exit-code=0${nl}result=pass${nl}exploited-count=0${nl}sarif-present=true" "$(run pass '' '')"
check 'the Markdown report goes to the summary' '## PASS' "$(cat "$work/ws.summary")"
check 'a failing check keeps the step green and passes the exit code on' \
  "step=0${nl}exit-code=1${nl}result=fail${nl}exploited-count=2${nl}sarif-present=true" "$(run fail '' bom.json)"
check 'the SBOM, --fail-on and the outputs reach witnyx check' \
  "check bom.json --no-agent --fail-on exploited --cache-dir $work/cache --output json=witnyx-report.json --output markdown=$work/witnyx-report.md --output sarif=witnyx.sarif" \
  "$(paste -sd' ' - < "$work/args")"
check 'a check that cannot run is an error' "step=0${nl}exit-code=2${nl}result=error${nl}exploited-count=0${nl}sarif-present=false" "$(run error '' '')"
run pass '--strict --timeout 120' '' >/dev/null
check 'args are added word by word' '--strict --timeout 120' "$(tail -n 3 "$work/args" | paste -sd' ' -)"
check '--repo-dir in args is refused' "step=0${nl}exit-code=2${nl}result=error${nl}exploited-count=0${nl}sarif-present=false" \
  "$(run pass '--strict --repo-dir=sub' '')"

if [ "$failures" -gt 0 ]; then
  echo "run-tests: $failures failed"
  exit 1
fi
echo "run-tests: all passed"
