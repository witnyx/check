#!/usr/bin/env bash
# Third step of the Witnyx Action, when the input baseline is set: download the SBOM and the JSON report attached
# to a release of this repository, compare them with this run's using witnyx diff, add the Markdown diff to the run
# summary and, on a pull request, to one comment that is updated in place. Nothing here fails the job: a release
# without the files, a CLI without diff, or a comment that cannot be written is a notice or a warning.
set -uo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

: "${INPUT_BASELINE?}" "${INPUT_PR_COMMENT?}" "${INPUT_REPORT_FILE:?}" "${RUNNER_TEMP:?}"
: "${GITHUB_OUTPUT:?}" "${GITHUB_STEP_SUMMARY:?}" "${GITHUB_REPOSITORY:?}"

# The hidden first line of the pull-request comment, by which a later run finds it again.
MARKER='<!-- witnyx/check:diff -->'
# GitHub refuses a comment over 65,536 characters; the diff is cut at a line well below that.
COMMENT_BYTES=60000

dir="$RUNNER_TEMP/witnyx-baseline"
markdown="$RUNNER_TEMP/witnyx-diff.md"
json="$RUNNER_TEMP/witnyx-diff.json"

# annotate LEVEL MESSAGE: a notice or warning on the run's page, with the message escaped as a workflow command.
annotate() {
  local message=${2//'%'/'%25'}
  message=${message//$'\r'/'%0D'}
  message=${message//$'\n'/'%0A'}
  echo "::$1 title=Witnyx diff::$message"
}

if [ -z "$INPUT_BASELINE" ]; then
  exit 0
fi
# A path with a line break is refused here too, as run.sh refuses it, and not repeated in the warning.
if ! one_line "${INPUT_SBOM:-}" || ! one_line "$INPUT_REPORT_FILE"; then
  annotate warning "The inputs sbom and report-file must be one line each; the diff was not made."
  exit 0
fi
case "$INPUT_PR_COMMENT" in
  true | false) ;;
  *)
    annotate warning "pr-comment must be true or false, not '$INPUT_PR_COMMENT'; the diff was not made."
    exit 0
    ;;
esac
if ! witnyx diff --help >/dev/null 2>&1; then
  annotate warning "The installed witnyx has no diff command, so the run was not compared with the baseline. Use a Witnyx release that has witnyx diff (the input version)."
  exit 0
fi
if ! command -v gh >/dev/null 2>&1; then
  annotate warning "The GitHub CLI (gh) is not installed on this runner, so the baseline release cannot be downloaded."
  exit 0
fi

# The release: the latest one, or the tag given.
if [ "$INPUT_BASELINE" = latest-release ]; then
  if ! tag=$(gh release view --repo "$GITHUB_REPOSITORY" --json tagName --jq .tagName 2>/dev/null) || [ -z "$tag" ]; then
    annotate notice "$GITHUB_REPOSITORY has no published release yet, so there is nothing to compare with."
    exit 0
  fi
else
  tag=$INPUT_BASELINE
fi
if ! [[ "$tag" =~ ^[A-Za-z0-9][A-Za-z0-9._/+-]*$ ]]; then
  annotate warning "baseline must be latest-release or a release tag, not '$tag'; the diff was not made."
  exit 0
fi
if [ "${GITHUB_REF:-}" = "refs/tags/$tag" ]; then
  annotate notice "The baseline $tag is the release this run builds, so there is nothing to compare with."
  exit 0
fi

# The new side: the report check wrote, when it is a report, and the SBOM it read (the input sbom, else the
# report's sbom.path), when it is a file.
new=()
report_ok=false
if [ -s "$INPUT_REPORT_FILE" ] && jq -e '.result.status' "$INPUT_REPORT_FILE" >/dev/null 2>&1; then
  report_ok=true
fi
sbom=${INPUT_SBOM:-}
if [ -z "$sbom" ] && [ "$report_ok" = true ]; then
  sbom=$(jq -r '.sbom.path // empty' "$INPUT_REPORT_FILE" 2>/dev/null)
fi
if [ -n "$sbom" ] && [ "$sbom" != - ] && one_line "$sbom" && [ -f "$sbom" ]; then
  new+=(--new "$sbom")
else
  sbom=
fi
if [ "$report_ok" = true ]; then
  new+=(--new "$INPUT_REPORT_FILE")
fi
if [ ${#new[@]} -eq 0 ]; then
  annotate warning "This run has neither an SBOM file nor a report to compare with $tag."
  exit 0
fi

# The old side: the release's assets named like this run's SBOM and report.
rm -rf "$dir"
mkdir -p "$dir"
old=()
names=()
for file in "$sbom" "$INPUT_REPORT_FILE"; do
  if [ -z "$file" ]; then continue; fi
  name=$(basename "$file")
  names+=("$name")
  if gh release download "$tag" --repo "$GITHUB_REPOSITORY" --pattern "$name" --dir "$dir" >/dev/null 2>&1 \
    && [ -f "$dir/$name" ]; then
    old+=(--old "$dir/$name")
  fi
done
if [ ${#old[@]} -eq 0 ]; then
  annotate warning "Release $tag has no asset named ${names[*]}, so there is nothing to compare with. Attach the SBOM and the JSON report to each release, for example with: gh release upload <tag> ${names[*]}"
  exit 0
fi

errors="$RUNNER_TEMP/witnyx-diff.err"
witnyx diff --no-agent "${old[@]}" "${new[@]}" --output "markdown=$markdown" --output "json=$json" >/dev/null 2>"$errors"
code=$?
if [ "$code" -ne 0 ] || ! [ -s "$markdown" ]; then
  annotate warning "witnyx diff could not compare this run with $tag (exit code $code): $(head -n 2 "$errors" 2>/dev/null)"
  exit 0
fi
{
  echo
  cat "$markdown"
} >> "$GITHUB_STEP_SUMMARY"
{
  echo "diff-file=$json"
  echo "diff-markdown-file=$markdown"
} >> "$GITHUB_OUTPUT"
echo "witnyx/check: compared with $tag; changed: $(jq -r '.changed | if type == "boolean" then tostring else "unknown" end' "$json" 2>/dev/null)"

# The pull-request comment.
if [ "$INPUT_PR_COMMENT" != true ] || [ "${GITHUB_EVENT_NAME:-}" != pull_request ]; then
  exit 0
fi
pr=$(jq -r '.pull_request.number // empty' "${GITHUB_EVENT_PATH:-/dev/null}" 2>/dev/null)
if ! [[ "$pr" =~ ^[0-9]+$ ]]; then
  exit 0
fi
body="$RUNNER_TEMP/witnyx-diff-comment.md"
{
  echo "$MARKER"
  LC_ALL=C awk -v max="$COMMENT_BYTES" '
    { size += length($0) + 1 }
    size > max { cut = 1; exit }
    { print }
    END { if (cut) print "\n… The diff is cut here; the run summary has all of it." }' "$markdown"
} > "$body"

answer="$RUNNER_TEMP/witnyx-diff-comment.err"
id=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$pr/comments" \
  --jq ".[] | select(.user.login == \"github-actions[bot]\" and (.body | startswith(\"$MARKER\"))) | .id" \
  2>"$answer" | head -n 1)
if [ -n "$id" ]; then
  gh api --method PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$id" -F "body=@$body" >/dev/null 2>"$answer"
else
  gh api --method POST "repos/$GITHUB_REPOSITORY/issues/$pr/comments" -F "body=@$body" >/dev/null 2>"$answer"
fi
code=$?
if [ "$code" -ne 0 ]; then
  if grep -q -e 403 -e 'not accessible' "$answer"; then
    annotate warning "The diff could not be posted on the pull request: the job needs the permission pull-requests: write, which GitHub never gives to pull requests from forks. The run summary has the diff."
  else
    annotate warning "The diff could not be posted on the pull request: $(head -n 1 "$answer"). The run summary has the diff."
  fi
  exit 0
fi
echo "witnyx/check: the diff is on pull request #$pr"
