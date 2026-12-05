#!/usr/bin/env bash
# Step of the Witnyx Action after the attach step, when the input issue is not false: on a scheduled or manual run,
# keep one issue that lists this check's actively exploited and known malicious findings (those of the fail-on rule
# exploited). The issue is found again by its first line, a hidden marker, among the issues that the job's token
# opened. issue.jq decides what to write: a run writes only when something changed, and each change is a comment,
# since GitHub notifies watchers of a comment, not of an edit. Nothing here fails the job: when the issue cannot be
# written, a warning says why, and the Action's last step then fails the job on the findings as usual.
set -uo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

: "${INPUT_ISSUE?}" "${INPUT_REPORT_FILE:?}" "${RUNNER_TEMP:?}"
: "${GITHUB_OUTPUT:?}" "${GITHUB_STEP_SUMMARY:?}" "${GITHUB_REPOSITORY:?}"

# The login of the job's token: only its issues count.
BOT='github-actions[bot]'
# Rows in a table of the issue or a comment, well below GitHub's 65,536 characters.
ROWS=50

dir="$RUNNER_TEMP/witnyx-issue"
answer="$dir/gh.err"
server=${GITHUB_SERVER_URL:-https://github.com}

# annotate LEVEL MESSAGE: a notice or warning on the run's page.
annotate() { annotation "Witnyx issue" "$1" "$2"; }

case "$INPUT_ISSUE" in
  false) exit 0 ;;
  true) ;;
  *)
    annotate warning "issue must be true or false, not '$INPUT_ISSUE'; no issue was written."
    exit 0
    ;;
esac
case "${GITHUB_EVENT_NAME:-}" in
  schedule | workflow_dispatch) ;;
  *)
    annotate warning "issue: true keeps the issue only on a scheduled or manual run (schedule or workflow_dispatch); this run is a ${GITHUB_EVENT_NAME:-} event, so no issue was written. Here the failing check is the signal."
    exit 0
    ;;
esac
# A path with a line break is refused, as run.sh refuses it, and not repeated in the warning.
if ! one_line "${INPUT_SBOM:-}" || ! one_line "$INPUT_REPORT_FILE"; then
  annotate warning "The inputs sbom and report-file must be one line each; no issue was written."
  exit 0
fi
# Only a check that ran says what the release holds; one that could not run fails the job, which is the signal.
case "${CHECK_RESULT:-}" in
  pass | fail | incomplete) ;;
  *)
    echo "witnyx/check: the check could not run, so the issue was not changed"
    exit 0
    ;;
esac
if ! jq -e '.result.status' "$INPUT_REPORT_FILE" >/dev/null 2>&1; then
  echo "witnyx/check: there is no report to read, so the issue was not changed"
  exit 0
fi
if ! command -v gh >/dev/null 2>&1; then
  annotate warning "The GitHub CLI (gh) is not installed on this runner, so no issue was written."
  exit 0
fi

# The marker names report-file's name, so that two uses of the Action, each with its own report-file, keep their own
# issues. It must stay inside the HTML comment.
stem=$(evidence_stem "$INPUT_REPORT_FILE")
if ! [[ "$stem" =~ ^[A-Za-z0-9._-]+$ ]]; then
  annotate warning "For the issue, report-file's name must be letters, digits, dots, hyphens and underscores only; no issue was written."
  exit 0
fi
marker="<!-- witnyx/check:issue $stem -->"

# What was checked: the release (release-sbom), or the SBOM file on this branch.
tag=${RELEASE_TAG:-}
if [ -n "$tag" ]; then
  sbom=$(basename "${RELEASE_SBOM_FILE:-bom.json}")
else
  sbom=${INPUT_SBOM:-}
  if [ -z "$sbom" ]; then sbom=$(jq -r '.sbom.path // empty | strings' "$INPUT_REPORT_FILE" 2>/dev/null); fi
  if [ -n "$sbom" ] && [ "$sbom" != - ]; then sbom=$(basename "$sbom"); else sbom='the SBOM'; fi
fi
if ! one_line "$tag" || ! one_line "$sbom" || ! one_line "${GITHUB_REF_NAME:-}" || ! one_line "${GITHUB_WORKFLOW:-}"; then
  annotate warning "What was checked cannot be named on one line; no issue was written."
  exit 0
fi

rm -rf "$dir"
mkdir -p "$dir"

# The issues that the job's token opened, open or closed, every page.
if ! gh api --paginate -X GET "repos/$GITHUB_REPOSITORY/issues" -f creator="$BOT" -f state=all -f per_page=100 \
  > "$dir/issues.json" 2>"$answer"; then
  annotate warning "The issues of $GITHUB_REPOSITORY could not be listed, so no issue was written: $(head -n 1 "$answer")"
  exit 0
fi

if ! jq -n -f "$(dirname "$0")/issue.jq" --slurpfile report "$INPUT_REPORT_FILE" --slurpfile pages "$dir/issues.json" \
  --arg marker "$marker" --arg bot "$BOT" --arg tag "$tag" --arg sbom "$sbom" --arg branch "${GITHUB_REF_NAME:-}" \
  --arg today "$(date -u +%Y-%m-%d)" --arg workflow "${GITHUB_WORKFLOW:-}" \
  --arg run_url "$server/$GITHUB_REPOSITORY/actions/runs/${GITHUB_RUN_ID:-}" --argjson max "$ROWS" \
  > "$dir/plan.json" 2>"$answer"; then
  annotate warning "The report or the list of issues could not be read, so no issue was written: $(head -n 1 "$answer")"
  exit 0
fi
field() { jq -r --arg f "$1" '.[$f] // empty | tostring' "$dir/plan.json"; }
action=$(field action)
number=$(field number)
summary=$(field summary)
jq -r '.body // empty' "$dir/plan.json" > "$dir/body.md"
jq -r '.comment // empty' "$dir/plan.json" > "$dir/comment.md"

# failed WHAT: a warning that says why GitHub refused a write, from gh's message.
failed() {
  if grep -q -e 'HTTP 410' -e 'disabled' "$answer"; then
    annotate warning "The issue could not be $1: issues are turned off in $GITHUB_REPOSITORY. Turn them on, or set issue: false."
  elif grep -q -e 'HTTP 403' -e 'HTTP 404' -e 'not accessible' "$answer"; then
    annotate warning "The issue could not be $1: the job needs the permission issues: write."
  else
    annotate warning "The issue could not be $1: $(head -n 1 "$answer")"
  fi
  exit 0
}

case "$action" in
  none) ;;
  create)
    number=$(gh api --method POST "repos/$GITHUB_REPOSITORY/issues" -f "title=$(field title)" -F "body=@$dir/body.md" \
      --jq .number 2>"$answer") || failed opened
    ;;
  update)
    if ! [[ "$number" =~ ^[0-9]+$ ]]; then
      annotate warning "The issue's number could not be read, so it was not updated."
      exit 0
    fi
    # The comment first: if the edit then fails, the next run writes the comment again rather than never.
    if [ -s "$dir/comment.md" ]; then
      gh api --method POST "repos/$GITHUB_REPOSITORY/issues/$number/comments" -F "body=@$dir/comment.md" \
        >/dev/null 2>"$answer" || failed "commented on"
    fi
    edit=(-f "title=$(field title)" -F "body=@$dir/body.md")
    state=$(field state)
    if [ -n "$state" ]; then edit+=(-f "state=$state" -f "state_reason=$(field state_reason)"); fi
    gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/$number" "${edit[@]}" >/dev/null 2>"$answer" || failed updated
    ;;
  *)
    annotate warning "The issue step could not decide what to write, so no issue was written."
    exit 0
    ;;
esac

link=
if [[ "$number" =~ ^[0-9]+$ ]]; then link=" [Issue #$number]($server/$GITHUB_REPOSITORY/issues/$number)"; fi
{
  echo
  echo "### The issue"
  echo
  echo "$summary$link"
} >> "$GITHUB_STEP_SUMMARY"
echo "witnyx/check: $summary${number:+ (issue #$number)}"

# The issue carries the findings when it lists every one of them. The last step then ends the job green, if the
# rule exploited is the only one that triggered: the issue is the signal, not a red run every day.
if [ "$(field listed)" = true ] && [[ "$number" =~ ^[0-9]+$ ]]; then
  echo "issue=$number" >> "$GITHUB_OUTPUT"
  if [ "${CHECK_EXIT_CODE:-}" = 1 ] && jq -e '.result.triggeredBy == ["exploited"]' "$INPUT_REPORT_FILE" >/dev/null 2>&1; then
    echo "carries-failure=true" >> "$GITHUB_OUTPUT"
  fi
fi
