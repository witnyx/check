# Functions shared by the scripts of the Witnyx Action and their tests. Source it; it runs nothing.
# shellcheck shell=bash

# The CLI's repository. Its release workflow signs SHA256SUMS, and the signature is always checked against it.
WITNYX_REPO=https://github.com/witnyx/witnyx
# Where releases are downloaded from: the repository, or for the offline tests a folder of fixtures
# (WITNYX_REPO_URL=file://...). check_release_source refuses any other address.
REPO_URL=${WITNYX_REPO_URL:-$WITNYX_REPO}
# A release version, with or without its v: 1.2.3 or 1.2.3-rc.1. Tags are v and a version.
VERSION_RE='(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z][0-9A-Za-z.-]*)?'

# check_release_source: fails unless releases come from the CLI's repository or a file:// folder. WITNYX_REPO_URL
# exists only for the offline tests; refused rather than ignored, so that nobody believes a mirror is in use.
check_release_source() {
  case "$REPO_URL" in
    "$WITNYX_REPO" | file://*) return 0 ;;
  esac
  echo "witnyx/check: WITNYX_REPO_URL is only for the Action's offline tests and must be a file:// address; unset it to download Witnyx from $WITNYX_REPO" >&2
  return 1
}

# one_line VALUE: fails when VALUE holds a line break (LF or CR), which could add lines of its own to a file such as
# $GITHUB_OUTPUT, or start a workflow command in the log.
one_line() {
  case "$1" in
    *$'\n'* | *$'\r'*) return 1 ;;
  esac
}

# annotation TITLE LEVEL MESSAGE: a notice or warning on the run's page, with the message escaped as a workflow
# command so that it stays one annotation.
annotation() {
  local message=${3//'%'/'%25'}
  message=${message//$'\r'/'%0D'}
  message=${message//$'\n'/'%0A'}
  echo "::$2 title=$1::$message"
}

# config_file ARGS: the configuration file that witnyx check reads, from the workspace root: the --config in ARGS
# (the input args, split on spaces), else .witnyx.yml.
config_file() {
  local config=.witnyx.yml extra=() i
  if [ -n "${1:-}" ]; then read -r -a extra <<< "$1"; fi
  for ((i = 0; i < ${#extra[@]}; i++)); do
    case "${extra[i]}" in
      --config) config=${extra[i + 1]:-} ;;
      --config=*) config=${extra[i]#--config=} ;;
    esac
  done
  printf '%s\n' "$config"
}

# md_code VALUE: outside text as a Markdown code span, without what could end the span, break a table or start HTML,
# as issue.jq writes it; nothing when nothing is left. A mention inside a code span notifies nobody.
md_code() {
  local value
  value=$(printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177`|<>')
  value=${value#"${value%%[! ]*}"}
  value=${value%"${value##*[! ]}"}
  # shellcheck disable=SC2016 # the backticks are Markdown, not a command
  if [ -n "$value" ]; then printf '`%s`\n' "$value"; fi
}

# version_at_least TAG MIN: true when the Witnyx release TAG (v0.3.1, or v0.2.0-rc.1) is version MIN (0.2.0) or
# later. Only the numbers count, so a pre-release counts as its version; a TAG that is no version is never enough.
version_at_least() {
  local have want i
  [[ "$1" =~ ^v?${VERSION_RE}$ ]] || return 1
  have=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}")
  [[ "$2" =~ ^v?${VERSION_RE}$ ]] || return 1
  want=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}")
  for i in 0 1 2; do
    if ((have[i] != want[i])); then
      ((have[i] > want[i]))
      return
    fi
  done
}

# release_tag: the tag of the release that attach-to-release attaches to: the release of a release event, or the
# tag of a tag push. Prints nothing on any other event.
release_tag() {
  case "${GITHUB_EVENT_NAME:-}" in
    release) jq -r '.release.tag_name // empty' "${GITHUB_EVENT_PATH:-/dev/null}" 2>/dev/null ;;
    push)
      if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ -n "${GITHUB_REF_NAME:-}" ]; then
        printf '%s\n' "$GITHUB_REF_NAME"
      fi
      ;;
  esac
}

# release_tag_ok TAG: true when TAG can name a release of this repository in a gh call: no option, no space.
release_tag_ok() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/+-]*$ ]]
}

# latest_release_tag: the tag of this repository's latest release (never a draft or a pre-release). Fails, printing
# nothing, when there is none, or none that gh can read.
latest_release_tag() {
  local tag
  tag=$(gh release view --repo "$GITHUB_REPOSITORY" --json tagName --jq .tagName 2>/dev/null) || return 1
  [ -n "$tag" ] || return 1
  printf '%s\n' "$tag"
}

# release_asset TAG PATTERN DIR: downloads the one asset of the release TAG of this repository whose name matches
# PATTERN (gh's glob; a plain file name matches itself) into the folder DIR, and prints its path. Returns 1 when no
# asset matches or the download fails, and 3 when more than one matches; DIR then gets nothing.
release_asset() {
  local tag=$1 pattern=$2 dir=$3 staging count file
  staging="$dir/.download"
  rm -rf "$staging"
  mkdir -p "$staging"
  if ! gh release download "$tag" --repo "$GITHUB_REPOSITORY" --pattern "$pattern" --dir "$staging" >/dev/null 2>&1; then
    rm -rf "$staging"
    return 1
  fi
  count=$(find "$staging" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')
  if [ "$count" != 1 ]; then
    rm -rf "$staging"
    if [ "$count" = 0 ]; then return 1; fi
    return 3
  fi
  file=$(find "$staging" -mindepth 1 -maxdepth 1 -type f)
  mv -f -- "$file" "$dir/"
  rm -rf "$staging"
  printf '%s\n' "$dir/$(basename "$file")"
}

# evidence_stem REPORT_FILE: the name that the HTML report and the OpenVEX document attached to a release share:
# report-file's file name without .json (witnyx-report by default), so that two uses of the Action with their own
# report-file never overwrite each other's files.
evidence_stem() {
  local name
  name=$(basename "$1")
  name=${name%.json}
  echo "${name:-witnyx-report}"
}

# asset_for OS ARCH: the release asset for a runner, from RUNNER_OS and RUNNER_ARCH.
asset_for() {
  case "$1/$2" in
    Linux/X64) echo witnyx-linux-x64 ;;
    Linux/ARM64) echo witnyx-linux-arm64 ;;
    macOS/ARM64) echo witnyx-macos-arm64 ;;
    Windows/X64) echo witnyx-windows-x64.exe ;;
    macOS/X64)
      echo "witnyx/check: Witnyx has no binary for macOS on Intel; use an Apple silicon or a Linux runner" >&2
      return 1
      ;;
    *)
      echo "witnyx/check: Witnyx has no binary for $1 on $2" >&2
      return 1
      ;;
  esac
}

# tag_from_url URL: the tag at the end of a release page address (.../releases/tag/v1.2.3). It must be v and a
# version, as for the input version: it goes into the download addresses, the signature identity and the outputs.
tag_from_url() {
  local tag
  case "$1" in
    */releases/tag/*) tag=${1##*/} ;;
    *)
      echo "witnyx/check: $REPO_URL has no published release yet" >&2
      return 1
      ;;
  esac
  if ! [[ "$tag" =~ ^v${VERSION_RE}$ ]]; then
    echo "witnyx/check: the latest release of $REPO_URL is not tagged v and a version such as v1.2.3; set the input version" >&2
    return 1
  fi
  echo "$tag"
}

# tag_for VERSION: the release tag for the version input: latest (asks GitHub once), X.Y.Z or vX.Y.Z.
tag_for() {
  local url
  if [ "$1" = latest ]; then
    if ! url=$(curl -fsSIL --retry 3 -o /dev/null -w '%{url_effective}' "$REPO_URL/releases/latest"); then
      echo "witnyx/check: cannot reach $REPO_URL/releases/latest" >&2
      return 1
    fi
    tag_from_url "$url"
  elif [[ "$1" =~ ^v?${VERSION_RE}$ ]]; then
    echo "v${1#v}"
  else
    echo "witnyx/check: version must be latest or a version such as 0.1.0, not '$1'" >&2
    return 1
  fi
}

# sha256_of FILE: the file's SHA-256 in hex (sha256sum on Linux and Windows, shasum on macOS).
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{ print $1 }'
  else
    shasum -a 256 "$1" | awk '{ print $1 }'
  fi
}

# verify_sum FILE SUMS: fails unless SUMS lists FILE's name once, with FILE's SHA-256.
verify_sum() {
  local name expected actual
  name=$(basename "$1")
  expected=$(awk -v f="$name" '$2 == f || $2 == "*" f { print $1 }' "$2")
  if ! [[ "$expected" =~ ^[0-9a-f]{64}$ ]]; then
    echo "witnyx/check: SHA256SUMS does not list $name once" >&2
    return 1
  fi
  actual=$(sha256_of "$1")
  if [ "$actual" != "$expected" ]; then
    echo "witnyx/check: $name has the SHA-256 $actual, but SHA256SUMS lists $expected; it will not run" >&2
    return 1
  fi
  echo "witnyx/check: $name matches SHA256SUMS"
}

# signer_identity TAG: the certificate identity that must have signed SHA256SUMS of TAG: the release workflow of the
# CLI's repository at that tag, wherever the files were downloaded from.
signer_identity() {
  echo "$WITNYX_REPO/.github/workflows/release.yml@refs/tags/$1"
}

# verify_signature SUMS BUNDLE TAG MODE [INSTALL]: checks the Sigstore bundle of SUMS. MODE is the verify-signature
# input: auto checks when cosign is on the PATH, true requires cosign, false skips the check. INSTALL is the outcome of
# the Action's cosign-installer step (success, failure, skipped or empty), which only changes what is said.
verify_signature() {
  local sums=$1 bundle=$2 tag=$3 mode=$4 install=${5:-} identity
  case "$mode" in
    false)
      echo "witnyx/check: the signature of SHA256SUMS is not checked (verify-signature: false)"
      return 0
      ;;
    auto | true) ;;
    *)
      echo "witnyx/check: verify-signature must be auto, true or false, not '$mode'" >&2
      return 1
      ;;
  esac
  if ! command -v cosign >/dev/null 2>&1; then
    local why="cosign is not installed"
    if [ "$install" = failure ]; then why="cosign could not be installed (the sigstore/cosign-installer step failed)"; fi
    if [ "$mode" = true ]; then
      echo "witnyx/check: verify-signature is true, but $why; the binary will not run" >&2
      return 1
    fi
    echo "::warning title=Witnyx::$why, so only the SHA-256 of the Witnyx binary is checked, not the Sigstore signature of SHA256SUMS. Set verify-signature: true to fail instead."
    return 0
  fi
  identity=$(signer_identity "$tag")
  if ! cosign verify-blob --bundle "$bundle" \
    --certificate-identity "$identity" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com "$sums" >/dev/null 2>&1; then
    echo "witnyx/check: the Sigstore signature of SHA256SUMS does not verify for $identity; the binary will not run" >&2
    return 1
  fi
  echo "witnyx/check: SHA256SUMS is signed by $identity"
}
