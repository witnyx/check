#!/usr/bin/env bash
# Step of the Witnyx Action after the baseline, when the input attach-to-release is not false: attach this run's
# evidence to the GitHub release it builds, on a release event or the push of a tag (to that tag's release, draft or
# published). The files: the SBOM and the JSON report under the names baseline reads, the HTML report, and the
# OpenVEX document of the approved "not affected" entries of .witnyx.yml. Nothing here fails the job: another
# event, a missing release or permission, or a Witnyx too old for a file is a warning.
set -uo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

: "${INPUT_ATTACH_TO_RELEASE?}" "${INPUT_VEX_AUTHOR?}" "${INPUT_REPORT_FILE:?}" "${RUNNER_TEMP:?}"
: "${GITHUB_OUTPUT:?}" "${GITHUB_STEP_SUMMARY:?}" "${GITHUB_REPOSITORY:?}"

dir="$RUNNER_TEMP/witnyx-evidence"
answer="$RUNNER_TEMP/witnyx-evidence.err"
version=${WITNYX_TAG:-}
version=${version#v}

# annotate LEVEL MESSAGE: a notice or warning on the run's page.
annotate() { annotation "Witnyx evidence" "$1" "$2"; }

case "$INPUT_ATTACH_TO_RELEASE" in
  false) exit 0 ;;
  true) ;;
  *)
    annotate warning "attach-to-release must be true or false, not '$INPUT_ATTACH_TO_RELEASE'; nothing was attached."
    exit 0
    ;;
esac

tag=$(release_tag)
if [ -z "$tag" ]; then
  annotate warning "attach-to-release attaches files only on a release event or the push of a tag; this run is a ${GITHUB_EVENT_NAME:-} event for ${GITHUB_REF:-}, so nothing was attached."
  exit 0
fi
if ! [[ "$tag" =~ ^[A-Za-z0-9][A-Za-z0-9._/+-]*$ ]]; then
  annotate warning "The release tag '$tag' is not one that the Action attaches files to; nothing was attached."
  exit 0
fi
# A path with a line break is refused, as run.sh refuses it, and not repeated in the warning.
if ! one_line "${INPUT_SBOM:-}" || ! one_line "$INPUT_REPORT_FILE"; then
  annotate warning "The inputs sbom and report-file must be one line each; nothing was attached."
  exit 0
fi

# Only the reports of a check that ran are evidence; run.sh has decided that (result). No network call before this.
case "${CHECK_RESULT:-}" in
  pass | fail | incomplete) ;;
  *)
    annotate warning "The check could not run, so nothing was attached to the release $tag."
    exit 0
    ;;
esac
if ! [ -s "$INPUT_REPORT_FILE" ]; then
  annotate warning "The check wrote no JSON report, so nothing was attached to the release $tag."
  exit 0
fi
if ! command -v gh >/dev/null 2>&1; then
  annotate warning "The GitHub CLI (gh) is not installed on this runner, so nothing was attached to the release $tag."
  exit 0
fi

# The release. tagName is a field that every gh has. Only gh's "release not found" means that there is none, or
# none that this job can see: GitHub shows a draft only to a token that can push.
if ! gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json tagName >/dev/null 2>"$answer"; then
  if grep -q 'release not found' "$answer"; then
    annotate warning "$GITHUB_REPOSITORY has no release with the tag $tag that this job can see, so nothing was attached. Create the release before this step (a draft is enough), and give the job the permission contents: write; without it, a draft cannot be seen."
  else
    annotate warning "The release $tag could not be read, so nothing was attached: $(head -n 1 "$answer")"
  fi
  exit 0
fi

files=()
names=()
# add FILE: attach FILE under its file name, unless gh would misread it or the name is taken.
add() {
  local file=$1 name taken
  name=$(basename "$file")
  case "$file" in
    *'#'*)
      annotate warning "$name was not attached: gh release upload reads # in a path as the start of a label."
      return
      ;;
    -*) file="./$file" ;;
  esac
  for taken in "${names[@]+"${names[@]}"}"; do
    if [ "$taken" = "$name" ]; then
      annotate warning "$file was not attached: another file of this run is attached as $name."
      return
    fi
  done
  files+=("$file")
  names+=("$name")
}

# The SBOM the check read (the input sbom, else the report's sbom.path) and the JSON report: the names that the
# input baseline downloads.
sbom=${INPUT_SBOM:-}
if [ -z "$sbom" ]; then
  sbom=$(jq -r '.sbom.path // empty' "$INPUT_REPORT_FILE" 2>/dev/null)
fi
if [ -n "$sbom" ] && [ "$sbom" != - ] && one_line "$sbom" && [ -f "$sbom" ]; then
  add "$sbom"
else
  sbom=
  annotate warning "The SBOM is not a file in the workspace, so it was not attached to the release $tag."
fi
add "$INPUT_REPORT_FILE"

# The HTML report, written by the same check (run.sh).
if ! version_at_least "${WITNYX_TAG:-}" 0.2.0; then
  annotate warning "Witnyx ${version:-of this run} writes no HTML report (0.2.0 and later do), so none was attached to the release $tag."
elif [ -n "${HTML_FILE:-}" ] && [ -s "$HTML_FILE" ]; then
  add "$HTML_FILE"
else
  annotate warning "The check wrote no HTML report, so none was attached to the release $tag."
fi

# The OpenVEX document. witnyx vex export decides which entries are approved, unexpired and about a component of
# the SBOM; it runs only when the config holds an approvedBy with a value (not "", '', null or ~), outside a
# comment line, so that a repository without approvals sees no warning about it. The config is .witnyx.yml, or
# the --config in args.
config=.witnyx.yml
config_args=()
extra=()
if [ -n "${INPUT_ARGS:-}" ]; then read -r -a extra <<< "$INPUT_ARGS"; fi
for ((i = 0; i < ${#extra[@]}; i++)); do
  case "${extra[i]}" in
    --config) config=${extra[i + 1]:-} ;;
    --config=*) config=${extra[i]#--config=} ;;
    *) continue ;;
  esac
  config_args=(--config "$config")
done
vex=
unset_value='approvedBy:[[:space:]]*(""|'"''"'|~|null|Null|NULL)[[:space:]]*(#.*)?$'
if [ -n "$config" ] && [ -f "$config" ] && grep -Eq 'approvedBy:[[:space:]]*[^[:space:]#]' \
  < <(grep -Ev "^[[:space:]]*#|$unset_value" "$config" 2>/dev/null); then
  if ! version_at_least "${WITNYX_TAG:-}" 0.3.0; then
    annotate warning "Witnyx ${version:-of this run} has no witnyx vex export (0.3.0 and later have it), so the approved \"not affected\" entries were not attached to the release $tag as an OpenVEX document."
  elif [ -z "$INPUT_VEX_AUTHOR" ]; then
    annotate warning "The approved \"not affected\" entries were not attached to the release $tag as an OpenVEX document: set the input vex-author to the person or organisation that speaks for the product, such as your PSIRT. It is published in the document."
  elif ! one_line "$INPUT_VEX_AUTHOR"; then
    annotate warning "The input vex-author must be one line, so no OpenVEX document was attached to the release $tag."
  elif [ -z "$sbom" ]; then
    annotate warning "No OpenVEX document was attached to the release $tag: witnyx vex export needs the SBOM as a file in the workspace."
  else
    vex="$dir/$(evidence_stem "$INPUT_REPORT_FILE").openvex.json"
    mkdir -p "$dir"
    rm -f -- "$vex"
    # Each line of the CLI's output gets a prefix, so that none can start a workflow command.
    witnyx vex export --no-agent --author "$INPUT_VEX_AUTHOR" --sbom "$sbom" --output "$vex" \
      "${config_args[@]+"${config_args[@]}"}" 2>"$answer" | sed 's/^/witnyx vex export: /'
    code=${PIPESTATUS[0]}
    if [ "$code" -ne 0 ]; then
      annotate warning "witnyx vex export could not make the OpenVEX document (exit code $code), so none was attached to the release $tag: $(head -n 2 "$answer")"
      vex=
    elif [ -s "$vex" ]; then
      add "$vex"
      # Named now, so that the report artifact keeps the document even when the upload fails.
      echo "vex-file=$vex" >> "$GITHUB_OUTPUT"
    else
      echo "witnyx/check: no approved \"not affected\" entry applies to the SBOM, so the release $tag gets no OpenVEX document"
      vex=
    fi
  fi
fi

if [ ${#files[@]} -eq 0 ]; then
  annotate warning "No file could be attached to the release $tag."
  exit 0
fi

# One upload. --clobber replaces a file that an earlier run of this job attached; gh deletes it first, so a failed
# upload can leave the release without it.
if ! gh release upload --repo "$GITHUB_REPOSITORY" --clobber -- "$tag" "${files[@]}" >/dev/null 2>"$answer"; then
  if immutable=$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json isImmutable --jq .isImmutable 2>/dev/null) \
    && [ "$immutable" = true ]; then
    annotate warning "The release $tag is immutable: GitHub allows no change to its files once it is published, so the files could not be attached. Attach them while it is a draft: on the push of its tag, create the release as a draft, run this Action, then publish it."
  elif grep -q -e 403 -e 'not accessible' "$answer"; then
    annotate warning "The files could not be attached to the release $tag: the job needs the permission contents: write."
  else
    annotate warning "The files could not all be attached to the release $tag: $(head -n 1 "$answer")"
  fi
  exit 0
fi

{
  echo
  echo "### Evidence attached to the release $tag"
  echo
  printf -- "- \`%s\`\n" "${names[@]}"
} >> "$GITHUB_STEP_SUMMARY"
echo "attached=${names[*]}" >> "$GITHUB_OUTPUT"
echo "witnyx/check: attached ${names[*]} to the release $tag"
