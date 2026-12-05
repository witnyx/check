#!/usr/bin/env bash
# Second step of the Witnyx Action: run witnyx check from the workspace root, add the Markdown report to the
# run summary and set the outputs. With release-sbom, the SBOM checked is the one attached to a release of this
# repository, downloaded first. With attach-to-release, on a release or a tag push, the same check also writes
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
# With release-sbom: the release's tag and the SBOM downloaded from it (set below).
release_tag=
release_file=

# finish EXIT_CODE RESULT EXPLOITED [RAN]: says the result, sets the outputs and ends the step. Each value is
# checked first, so that none can add a line of its own to $GITHUB_OUTPUT or the log; exit-code is written last, so
# that it wins over any line that got in before it. RAN true (the check ran) lets sarif-present be true and
# html-file name the HTML report.
finish() {
  local code=$1 result=$2 exploited=$3 sarif_ok=${4:-false} report=$INPUT_REPORT_FILE sarif=$INPUT_SARIF_FILE present=false
  local html_file='' tag=$release_tag file=$release_file
  [[ "$code" =~ ^[0-9]+$ ]] || code=2
  case "$result" in
    pass | fail | incomplete | error) ;;
    *) result=error ;;
  esac
  [[ "$exploited" =~ ^[0-9]+$ ]] || exploited=0
  one_line "$report" || report=
  one_line "$sarif" || sarif=
  one_line "$tag" || tag=
  one_line "$file" || file=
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
    echo "release-tag=$tag"
    echo "release-sbom-file=$file"
    echo "html-file=$html_file"
    echo "exit-code=$code"
  } >> "$GITHUB_OUTPUT"
  exit 0
}

# refuse MESSAGE: a release SBOM that cannot be checked. An error on the run's page and in the summary, and the
# step ends as a check that could not run, so the job fails: a green run that checked nothing would look like
# monitoring that is not happening.
refuse() {
  annotation Witnyx error "$1"
  printf '### Witnyx\n\nNothing was checked. %s\n' "$1" >> "$GITHUB_STEP_SUMMARY"
  finish 2 error 0
}

# fetch_release_sbom: with release-sbom, finds the release and downloads its SBOM asset to $RUNNER_TEMP, never into
# the workspace: the asset named like the input sbom (its file name; a pattern such as *.cdx.json works when one
# asset matches), else the one that the release's own JSON report names (sbom.path, as attach-to-release attaches
# it). Only file names count, as attach-to-release names the assets.
fetch_release_sbom() {
  local dir="$RUNNER_TEMP/witnyx-release" report_name name report code
  report_name=$(basename "$INPUT_REPORT_FILE")
  if ! command -v gh >/dev/null 2>&1; then
    refuse "release-sbom needs the GitHub CLI (gh), which is not installed on this runner."
  fi
  if [ "$INPUT_RELEASE_SBOM" = latest-release ]; then
    if ! release_tag=$(latest_release_tag); then
      release_tag=
      refuse "$GITHUB_REPOSITORY has no published release that this job can read, so there is no release SBOM to check (release-sbom: latest-release)."
    fi
  else
    release_tag=$INPUT_RELEASE_SBOM
  fi
  if ! release_tag_ok "$release_tag"; then
    release_tag=
    refuse "release-sbom must be latest-release or a release tag, not '$INPUT_RELEASE_SBOM'."
  fi
  rm -rf "$dir"
  mkdir -p "$dir"
  if [ -n "${INPUT_SBOM:-}" ]; then
    name=$(basename "$INPUT_SBOM")
  else
    if ! report=$(release_asset "$release_tag" "$report_name" "$dir/report"); then
      refuse "The release $release_tag has no asset named $report_name, so the SBOM to check is not known. Attach the SBOM and the JSON report to it once, for example: gh release upload $release_tag bom.json $report_name. attach-to-release: true attaches them to each later release. Or set sbom to the name of the release's SBOM asset."
    fi
    name=$(jq -r '.sbom.path // empty | strings' "$report" 2>/dev/null)
    if [ -n "$name" ]; then name=$(basename "$name"); fi
    if [ -z "$name" ] || [ "$name" = - ] || ! one_line "$name"; then
      refuse "The JSON report attached to the release $release_tag names no SBOM file, so the SBOM to check is not known. Set sbom to the name of the release's SBOM asset."
    fi
  fi
  release_file=$(release_asset "$release_tag" "$name" "$dir")
  code=$?
  case $code in
    0) ;;
    3)
      release_file=
      refuse "More than one asset of the release $release_tag matches $name; set sbom to a name that matches one."
      ;;
    *)
      release_file=
      refuse "The release $release_tag has no asset named $name, so nothing was checked. Attach it and the JSON report to the release once: gh release upload $release_tag $name $report_name. attach-to-release: true attaches them to each later release."
      ;;
  esac
  # shellcheck disable=SC2016 # the backticks are Markdown
  printf 'Checked `%s`, the SBOM attached to the release %s.\n\n' "$name" "$release_tag" >> "$GITHUB_STEP_SUMMARY"
  echo "witnyx/check: checking $name, the SBOM attached to the release $release_tag; its findings are not uploaded to code scanning"
}

# own_security_md: true when the workspace holds a SECURITY.md where GitHub and witnyx check look for one: .github/,
# the root or docs/, its name in any case. witnyx check then reads it, and the owner's default does not apply.
own_security_md() {
  local name='[Ss][Ee][Cc][Uu][Rr][Ii][Tt][Yy].[Mm][Dd]' file
  # shellcheck disable=SC2231 # $name is the glob itself
  for file in .github/$name $name docs/$name; do
    if [ -f "$file" ]; then return 0; fi
  done
  return 1
}

# list_contents REPO FOLDER: prints the GitHub listing of FOLDER of REPO (its root when FOLDER is empty). Fails,
# printing nothing, when it is not there (HTTP 404), and with one line in the log when the call fails otherwise.
list_contents() {
  local err="$RUNNER_TEMP/witnyx-security-md.err"
  if gh api "repos/$1/contents${2:+/$2}" 2>"$err"; then return 0; fi
  if ! grep -q '(HTTP 404)' "$err"; then
    echo "witnyx/check: cannot look for the default SECURITY.md in $1 ($(head -n 1 "$err" | tr -d '\r')); witnyx check reads only this repository's" >&2
  fi
  return 1
}

# owner_security_md_url: the download address of the SECURITY.md that GitHub shows for a repository with none of its
# own: the default in the owner's public .github repository, in .github/, the root or docs/ (GitHub's order, and
# witnyx check's), its name in any case. The root's listing says which of the two folders are there. Prints nothing
# when there is no such repository or file, or when a call fails: a folder that cannot be read may hold the file
# that GitHub shows, so no later folder stands in for it.
owner_security_md_url() {
  local repo="${GITHUB_REPOSITORY_OWNER:-}/.github" root listing folder url
  [[ "${GITHUB_REPOSITORY_OWNER:-}" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] || return 0
  command -v gh >/dev/null 2>&1 || return 0
  root=$(list_contents "$repo" '') || return 0
  for folder in .github '' docs; do
    if [ -z "$folder" ]; then
      listing=$root
    elif jq -e --arg folder "$folder" 'any(arrays | .[]; .type? == "dir" and .name? == $folder)' <<< "$root" >/dev/null 2>&1; then
      listing=$(list_contents "$repo" "$folder") || return 0
    else
      continue
    fi
    url=$(jq -r 'first(arrays | .[] | objects | select(.type == "file" and (.name | strings | ascii_downcase) == "security.md")
      | .download_url | strings) // empty' <<< "$listing" 2>/dev/null)
    if [ -n "$url" ]; then
      printf '%s\n' "$url"
      return 0
    fi
  done
}

# A path input with a line break is refused before anything runs (report-file and sarif-file go to the outputs),
# and its value is not repeated.
for input in sbom report-file sarif-file release-sbom; do
  case "$input" in
    sbom) value=${INPUT_SBOM:-} ;;
    release-sbom) value=${INPUT_RELEASE_SBOM:-} ;;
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
security_md_in_args=false
if [ -n "${INPUT_ARGS:-}" ]; then read -r -a extra <<< "$INPUT_ARGS"; fi
for argument in "${extra[@]+"${extra[@]}"}"; do
  case "$argument" in
    --repo-dir | --repo-dir=*)
      echo "witnyx/check: args must not set --repo-dir; the Action checks from the workspace root so that SARIF locations are right" >&2
      finish 2 error 0
      ;;
    --security-md-url | --security-md-url=*) security_md_in_args=true ;;
  esac
done

# The owner's default SECURITY.md, which GitHub shows for a repository with none of its own; witnyx check reads it
# only then, and Witnyx 0.5.0 is the first with --security-md-url. Not looked for when args set it (the option is
# taken once) or the workspace has its own, and passed only as one line of https.
security_md=()
if [ "$security_md_in_args" = false ] && version_at_least "${WITNYX_TAG:-}" 0.5.0 && ! own_security_md; then
  url=$(owner_security_md_url)
  if [ -n "$url" ] && one_line "$url" && [[ "$url" == https://* ]]; then
    security_md=(--security-md-url "$url")
    echo "witnyx/check: this repository has no SECURITY.md of its own, so witnyx check reads the default of $GITHUB_REPOSITORY_OWNER: $url"
  fi
fi

sbom=()
if [ -n "${INPUT_RELEASE_SBOM:-}" ]; then
  : "${GITHUB_REPOSITORY:?}"
  fetch_release_sbom
  sbom=("$release_file")
elif [ -n "${INPUT_SBOM:-}" ]; then
  sbom=("$INPUT_SBOM")
fi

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
  "${outputs[@]}" "${security_md[@]+"${security_md[@]}"}" "${extra[@]+"${extra[@]}"}"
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
