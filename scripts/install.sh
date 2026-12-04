#!/usr/bin/env bash
# First step of the Witnyx Action after cosign: download the release binary for this runner and SHA256SUMS, check
# the Sigstore signature of SHA256SUMS, then the binary's SHA-256 against it, and put the binary on the PATH. Nothing
# here runs the binary, and it reaches the PATH only if every check made passes. The signature is not checked with
# verify-signature false, or with auto when cosign could not be installed (a warning says so); the SHA-256 alone
# shows only that the binary matches the SHA256SUMS downloaded with it, not who published them.
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

: "${INPUT_VERSION:?}" "${INPUT_VERIFY_SIGNATURE:?}" "${RUNNER_OS:?}" "${RUNNER_ARCH:?}" "${RUNNER_TEMP:?}"
: "${GITHUB_PATH:?}" "${GITHUB_OUTPUT:?}"

check_release_source
asset=$(asset_for "$RUNNER_OS" "$RUNNER_ARCH")
tag=$(tag_for "$INPUT_VERSION")
dir="$RUNNER_TEMP/witnyx-bin"
mkdir -p "$dir"
cd "$dir"

base="$REPO_URL/releases/download/$tag"
for file in "$asset" SHA256SUMS SHA256SUMS.sigstore.json; do
  if ! curl -fsSL --retry 3 -o "$file" "$base/$file"; then
    echo "witnyx/check: cannot download $base/$file" >&2
    exit 1
  fi
done

verify_signature SHA256SUMS SHA256SUMS.sigstore.json "$tag" "$INPUT_VERIFY_SIGNATURE" "${COSIGN_INSTALL:-}"
verify_sum "$asset" SHA256SUMS

if [ "$RUNNER_OS" = Windows ]; then
  mv "$asset" witnyx.exe
  cygpath -w "$dir" >> "$GITHUB_PATH"
else
  mv "$asset" witnyx
  chmod 0755 witnyx
  echo "$dir" >> "$GITHUB_PATH"
fi
echo "tag=$tag" >> "$GITHUB_OUTPUT"
echo "witnyx/check: installed Witnyx ${tag#v} ($asset)"
