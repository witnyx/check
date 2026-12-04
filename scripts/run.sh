#!/usr/bin/env bash
# Second step of the Witnyx Action: run witnyx check from the workspace root, add the Markdown report to the
# run summary and set the outputs. With attach-to-release, on a release or a tag push, the same check also writes
# the HTML report for attach.sh. It does not fail the step: the Action's last step ends the job with exit-code,
# after the cache, the SARIF upload and the report artifact.
set -uo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

: "${INPUT_FAIL_ON?}" "${INPUT_REPORT_FILE:?}" "${INPUT_SARIF_FILE:?}" "${CACHE_DIR:?}" "${RUNNER_TEMP:?}"
: "${GITHUB_OUTPUT:?}" "${GITHUB_STEP_SUMMARY:?}"

markdown="$RUNNER_TEMP/witnyx-report.md"
# The HTML report for the release, when this run attaches one (set below).
html=

# finish EXIT_CODE RESULT EXPLOITED [RAN]: says the result, sets the outputs and ends the step. Each value is
# checked first, so that none can add a line of its own to $GITHUB_OUTPUT or the log; exit-code is written last, so
# that it wins over any line that got in before it. RAN true (the check ran) lets sarif-present be true and
# html-file name the HTML report.
finish() {
  local code=$1 result=$2 exploited=$3 sarif_ok=${4:-false} report=$INPUT_REPORT_FILE sarif=$INPUT_SARIF_FILE present=false
  local html_file=
  [[ "$code" =~ ^[0-9]+$ ]] || code=2
  case "$result" in
    pass | fail | incomplete | error) ;;
    *) result=error ;;
  esac
  [[ "$exploited" =~ ^[0-9]+$ ]] || exploited=0
  one_line "$report" || report=
  one_line "$sarif" || sarif=
  if [ "$sarif_ok" = true ] && [ -n "$sarif" ] && [ -s "$sarif" ]; then present=true; fi
  if [ "$sarif_ok" = true ] && [ -n "$html" ] && [ -s "$html" ]; then html_file=$html; fi
  echo "witnyx/check: result $result, exit code $code, actively exploited: $exploited"
  {
    echo "result=$result"
    echo "exploited-count=$exploited"
    echo "report-file=$report"
    echo "sarif-file=$sarif"
    echo "markdown-file=$markdown"
    echo "sarif-present=$present"
    echo "html-file=$html_file"
    echo "exit-code=$code"
  } >> "$GITHUB_OUTPUT"
  exit 0
}

# A path input with a line break is refused before anything runs (report-file and sarif-file go to the outputs),
# and its value is not repeated.
for input in sbom report-file sarif-file; do
  case "$input" in
    sbom) value=${INPUT_SBOM:-} ;;
    report-file) value=$INPUT_REPORT_FILE ;;
    sarif-file) value=$INPUT_SARIF_FILE ;;
  esac
  if ! one_line "$value"; then
    echo "witnyx/check: the input $input must be one line; a path with a line break is refused" >&2
    finish 2 error 0
  fi
done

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

outputs=(--output "json=$INPUT_REPORT_FILE" --output "markdown=$markdown" --output "sarif=$INPUT_SARIF_FILE")
# The HTML report to attach to the release comes from this same check, not from a second run with its own lookups.
# Witnyx writes it from 0.2.0 on; an older one refuses the format, so it is never asked (attach.sh says so).
if [ "${INPUT_ATTACH_TO_RELEASE:-false}" = true ] && [ -n "$(release_tag)" ] && version_at_least "${WITNYX_TAG:-}" 0.2.0; then
  html="$RUNNER_TEMP/witnyx-evidence/$(evidence_stem "$INPUT_REPORT_FILE").html"
  mkdir -p "$RUNNER_TEMP/witnyx-evidence"
  outputs+=(--output "html=$html")
fi

# The reports of an earlier run (an earlier use of the Action in this job, or files in the repository) must not pass
# for this run's when it writes none.
rm -f -- "$INPUT_REPORT_FILE" "$INPUT_SARIF_FILE" "$markdown" ${html:+"$html"}

witnyx check "${sbom[@]+"${sbom[@]}"}" --no-agent --fail-on "$INPUT_FAIL_ON" --cache-dir "$CACHE_DIR" \
  "${outputs[@]}" "${extra[@]+"${extra[@]}"}"
code=$?

if [ -s "$markdown" ]; then cat "$markdown" >> "$GITHUB_STEP_SUMMARY"; fi

# The report is read when the check ran: exit code 0 or 1, or 2 with an incomplete report (--strict). Otherwise
# the run is an error, whatever the file holds (on exit 2 it is the error document), and so is a report whose
# status is none of pass, fail and incomplete.
result=error
exploited=0
ran=false
if [ -s "$INPUT_REPORT_FILE" ]; then
  status=$(jq -r '.result.status // empty' "$INPUT_REPORT_FILE" 2>/dev/null)
  case "$code/$status" in
    0/pass | 0/fail | 0/incomplete | 1/pass | 1/fail | 1/incomplete | 2/incomplete)
      ran=true
      result=$status
      exploited=$(jq -r '.summary.exploited // 0' "$INPUT_REPORT_FILE" 2>/dev/null)
      ;;
  esac
fi
finish "$code" "$result" "$exploited" "$ran"
