#!/usr/bin/env bash
# Second step of the Witnyx Action: run witnyx check from the workspace root, add the Markdown report to the
# run summary and set the outputs. It does not fail the step: the Action's last step ends the job with exit-code,
# after the cache, the SARIF upload and the report artifact.
set -uo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

: "${INPUT_FAIL_ON?}" "${INPUT_REPORT_FILE:?}" "${INPUT_SARIF_FILE:?}" "${CACHE_DIR:?}" "${RUNNER_TEMP:?}"
: "${GITHUB_OUTPUT:?}" "${GITHUB_STEP_SUMMARY:?}"

markdown="$RUNNER_TEMP/witnyx-report.md"

finish() { # finish EXIT_CODE RESULT EXPLOITED
  {
    echo "exit-code=$1"
    echo "result=$2"
    echo "exploited-count=$3"
    echo "report-file=$INPUT_REPORT_FILE"
    echo "sarif-file=$INPUT_SARIF_FILE"
    echo "markdown-file=$markdown"
    if [ -s "$INPUT_SARIF_FILE" ]; then echo "sarif-present=true"; else echo "sarif-present=false"; fi
  } >> "$GITHUB_OUTPUT"
  exit 0
}

# The extra arguments, split on spaces. --repo-dir is refused: SARIF locations are relative to the workspace root
# only while the check runs there with the default --repo-dir.
extra=()
if [ -n "${INPUT_ARGS:-}" ]; then read -r -a extra <<< "$INPUT_ARGS"; fi
for argument in "${extra[@]+"${extra[@]}"}"; do
  case "$argument" in
    --repo-dir | --repo-dir=*)
      echo "witnyx/check: args must not set --repo-dir; the Action checks from the workspace root so that SARIF locations are right" >&2
      finish 2 error 0
      ;;
  esac
done

sbom=()
if [ -n "${INPUT_SBOM:-}" ]; then sbom=("$INPUT_SBOM"); fi

witnyx check "${sbom[@]+"${sbom[@]}"}" --no-agent --fail-on "$INPUT_FAIL_ON" --cache-dir "$CACHE_DIR" \
  --output "json=$INPUT_REPORT_FILE" --output "markdown=$markdown" --output "sarif=$INPUT_SARIF_FILE" \
  "${extra[@]+"${extra[@]}"}"
code=$?

if [ -s "$markdown" ]; then cat "$markdown" >> "$GITHUB_STEP_SUMMARY"; fi

result=error
exploited=0
if [ -s "$INPUT_REPORT_FILE" ] && status=$(jq -r '.result.status // empty' "$INPUT_REPORT_FILE" 2>/dev/null) && [ -n "$status" ]; then
  result=$status
  exploited=$(jq -r '.summary.exploited // 0' "$INPUT_REPORT_FILE")
fi
echo "witnyx/check: result $result, exit code $code, actively exploited: $exploited"
finish "$code" "$result" "$exploited"
