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

# annotate LEVEL MESSAGE: a notice or warning on the run's page.
annotate() { annotation "Witnyx diff" "$1" "$2"; }

# cannot_tell CONFIG: the section for a pull request that changes the configuration in a way not_affected_section
# cannot read.
cannot_tell() {
  echo '### "Not affected" entries changed in this pull request'
  echo
  echo "This pull request changes $(md_code "$1"), and Witnyx could not tell which \"not affected\" entries it adds or changes. An entry counts only once a person has approved it: review every change to the entries in \`notAffected\`."
}

# not_affected_section PR: the Markdown section that lists the "not affected" entries that pull request PR adds or
# changes in the configuration witnyx check read (issue #1), since an approval there is only as trustworthy as the
# review of that change. Prints nothing when the pull request leaves them as they are. The pull request's version is
# the workspace's file; the base branch's is read from GitHub at the base commit. Never fails: what cannot be read is
# a warning, written to file descriptor 3, or the section that asks for a review of every entry.
not_affected_section() {
  local pr=$1 config path files status before sha url base head err found
  config=$(config_file "${INPUT_ARGS:-}")
  path=${config//\\//}
  while [[ "$path" == ./* ]]; do path=${path#./}; done
  # Only a file in the repository can be found among the pull request's files; a deleted one leaves no entry.
  if [ -z "$path" ] || [[ "$path" == /* || "$path" == [A-Za-z]:* || "/$path/" == */../* ]] || ! one_line "$path" \
    || [ ! -f "$config" ]; then
    return 0
  fi
  files="$RUNNER_TEMP/witnyx-pr-files.json"
  err="$RUNNER_TEMP/witnyx-pr-files.err"
  if ! gh api --paginate "repos/$GITHUB_REPOSITORY/pulls/$pr/files" > "$files" 2> "$err" \
    || ! jq -se 'all(type == "array")' "$files" > /dev/null 2>&1; then
    annotate warning "The files of pull request #$pr could not be listed, so the comment does not say whether it changes \"not affected\" entries: $(head -n 1 "$err")" >&3
    return 0
  fi
  status=$(jq -rs --arg p "$path" 'first(.[][] | select(.filename == $p) | .status) // empty' "$files")
  if [ -z "$status" ] || [ "$status" = removed ]; then
    return 0
  fi
  before=$(jq -rs --arg p "$path" 'first(.[][] | select(.filename == $p) | .previous_filename // .filename)' "$files")
  base="$RUNNER_TEMP/witnyx-config-base.yml"
  head="$RUNNER_TEMP/witnyx-config-head.yml"
  : > "$base"
  cp "$config" "$head"
  if [ "$status" != added ]; then
    sha=$(jq -r '.pull_request.base.sha // empty' "${GITHUB_EVENT_PATH:-/dev/null}" 2> /dev/null)
    url=$(jq -rn --arg p "$before" '$p | split("/") | map(@uri) | join("/")')
    found=false
    if ! [[ "$sha" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
      echo 'the pull request event names no base commit' > "$err"
    elif gh api -H 'Accept: application/vnd.github.raw' "repos/$GITHUB_REPOSITORY/contents/$url?ref=$sha" \
      > "$base" 2> "$err"; then
      found=true
    fi
    if [ "$found" = false ]; then
      annotate warning "The base branch's $path could not be read, so the comment cannot list the \"not affected\" entries this pull request changes: $(head -n 1 "$err")" >&3
      cannot_tell "$path"
      return 0
    fi
  fi
  if ! awk -v config="$path" -f "$(dirname "$0")/not-affected.awk" "$base" "$head"; then
    cannot_tell "$path"
  fi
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
  if ! tag=$(latest_release_tag); then
    annotate notice "$GITHUB_REPOSITORY has no published release yet, so there is nothing to compare with."
    exit 0
  fi
else
  tag=$INPUT_BASELINE
fi
if ! release_tag_ok "$tag"; then
  annotate warning "baseline must be latest-release or a release tag, not '$tag'; the diff was not made."
  exit 0
fi
if [ "${GITHUB_REF:-}" = "refs/tags/$tag" ]; then
  annotate notice "The baseline $tag is the release this run builds, so there is nothing to compare with."
  exit 0
fi
if [ -n "${RELEASE_TAG:-}" ] && [ "$tag" = "$RELEASE_TAG" ]; then
  annotate notice "The baseline $tag is the release whose SBOM this run checks (release-sbom), so there is nothing to compare with."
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
  if path=$(release_asset "$tag" "$name" "$dir"); then
    old+=(--old "$path")
  fi
done
if [ ${#old[@]} -eq 0 ]; then
  annotate warning "Release $tag has no asset named ${names[*]}, so there is nothing to compare with. Attach the SBOM and the JSON report to each release with attach-to-release: true in the workflow that publishes it, or with: gh release upload <tag> ${names[*]}"
  exit 0
fi

errors="$RUNNER_TEMP/witnyx-diff.err"
witnyx diff --no-agent "${old[@]}" "${new[@]}" --output "markdown=$markdown" --output "json=$json" >/dev/null 2>"$errors"
code=$?
if [ "$code" -ne 0 ] || ! [ -s "$markdown" ]; then
  annotate warning "witnyx diff could not compare this run with $tag (exit code $code): $(head -n 2 "$errors" 2>/dev/null)"
  exit 0
fi

# On a pull request, the "not affected" entries it adds or changes come first, in the summary and the comment.
pr=
if [ "${GITHUB_EVENT_NAME:-}" = pull_request ]; then
  pr=$(jq -r '.pull_request.number // empty' "${GITHUB_EVENT_PATH:-/dev/null}" 2>/dev/null)
fi
if ! [[ "$pr" =~ ^[0-9]+$ ]]; then
  pr=
fi
section="$RUNNER_TEMP/witnyx-not-affected.md"
: > "$section"
if [ -n "$pr" ]; then
  not_affected_section "$pr" 3>&1 > "$section"
fi
{
  echo
  if [ -s "$section" ]; then
    cat "$section"
    echo
  fi
  cat "$markdown"
} >> "$GITHUB_STEP_SUMMARY"
{
  echo "diff-file=$json"
  echo "diff-markdown-file=$markdown"
} >> "$GITHUB_OUTPUT"
echo "witnyx/check: compared with $tag; changed: $(jq -r '.changed | if type == "boolean" then tostring else "unknown" end' "$json" 2>/dev/null)"

# The pull-request comment.
if [ "$INPUT_PR_COMMENT" != true ] || [ -z "$pr" ]; then
  exit 0
fi
body="$RUNNER_TEMP/witnyx-diff-comment.md"
{
  echo "$MARKER"
  if [ -s "$section" ]; then
    cat "$section"
    echo
  fi
  LC_ALL=C awk -v max="$((COMMENT_BYTES - $(wc -c < "$section")))" '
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
