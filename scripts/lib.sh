# Functions shared by install.sh, run.sh and the tests of the Witnyx Action. Source it; it runs nothing.
# shellcheck shell=bash

# The CLI's repository. The tests point it at a folder of fixtures (file://).
REPO_URL=${WITNYX_REPO_URL:-https://github.com/witnyx/witnyx}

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

# tag_from_url URL: the tag at the end of a release page address (.../releases/tag/v1.2.3).
tag_from_url() {
  case "$1" in
    */releases/tag/v*) echo "${1##*/}" ;;
    *)
      echo "witnyx/check: $REPO_URL has no published release yet" >&2
      return 1
      ;;
  esac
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
  elif [[ "$1" =~ ^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z][0-9A-Za-z.-]*)?$ ]]; then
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

# verify_signature SUMS BUNDLE TAG MODE: checks the Sigstore bundle of SUMS. MODE is the verify-signature input:
# auto checks when cosign is on the PATH, true requires cosign, false skips the check.
verify_signature() {
  local sums=$1 bundle=$2 tag=$3 mode=$4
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
    if [ "$mode" = true ]; then
      echo "witnyx/check: verify-signature is true, but cosign is not installed; add sigstore/cosign-installer before this step" >&2
      return 1
    fi
    echo "witnyx/check: cosign is not installed, so only the SHA-256 is checked; add sigstore/cosign-installer to check the signature too"
    return 0
  fi
  if ! cosign verify-blob --bundle "$bundle" \
    --certificate-identity "$REPO_URL/.github/workflows/release.yml@refs/tags/$tag" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com "$sums" >/dev/null 2>&1; then
    echo "witnyx/check: the Sigstore signature of SHA256SUMS does not verify for $tag; the binary will not run" >&2
    return 1
  fi
  echo "witnyx/check: SHA256SUMS is signed by release.yml of witnyx/witnyx at $tag"
}
