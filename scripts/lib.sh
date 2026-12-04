# Functions shared by install.sh, run.sh and the tests of the Witnyx Action. Source it; it runs nothing.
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
