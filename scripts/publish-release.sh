#!/usr/bin/env bash
# Publish built Multi Desktop DMGs: upload them to the release bucket behind the
# download links on multi.bighelp.ai, then tag the commit and create the GitHub
# release. The release workflow runs this on CI; it also works from a laptop.
#
# Usage: scripts/publish-release.sh <version> <dmg>...
#   DMGs must be named Multi-Desktop-<version>-<arm64|x64>.dmg.
#
# A pre-release version (5.0.0-beta.1) goes to the `mac-beta` prefix with the
# `Multi-Desktop-beta-<arch>.dmg` alias and a GitHub pre-release; a stable one
# goes to `mac` with the `Multi-Desktop-latest-<arch>.dmg` alias.
#
# Needs the aws CLI with credentials for the bucket, an authenticated gh CLI and
# a checkout whose HEAD is the commit to release.
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "usage: $0 <version> <dmg>..." >&2
  exit 2
fi

version="$1"
shift
bucket="${MULTI_DESKTOP_RELEASE_BUCKET:-multi-desktop-releases-632795836081-us-east-1}"

if [[ "$version" == *-* ]]; then
  prefix=mac-beta
  alias_name=beta
  release_flags=(--prerelease)
else
  prefix=mac
  alias_name=latest
  release_flags=()
fi
base_url="https://${bucket}.s3.amazonaws.com/${prefix}"

upload() {
  local file="$1" key="$2" cache_control="$3"
  aws s3 cp "$file" "s3://${bucket}/${prefix}/${key}" \
    --acl public-read \
    --content-type application/x-apple-diskimage \
    --cache-control "$cache_control"
  curl --fail --head --silent --show-error "${base_url}/${key}" >/dev/null
  echo "${base_url}/${key}"
}

for dmg in "$@"; do
  name="$(basename "$dmg")"
  if [[ "$name" != "Multi-Desktop-${version}-"*.dmg ]]; then
    echo "unexpected DMG name: $name (want Multi-Desktop-${version}-<arch>.dmg)" >&2
    exit 1
  fi
  arch="${name##*-}"
  arch="${arch%.dmg}"
  upload "$dmg" "$name" "public, max-age=31536000, immutable"
  upload "$dmg" "Multi-Desktop-${alias_name}-${arch}.dmg" "public, max-age=300"
done

tag="v${version}"
if ! git rev-parse -q --verify "refs/tags/${tag}" >/dev/null; then
  git tag -a "$tag" -m "Release $tag"
fi
git push origin "refs/tags/${tag}"
gh release create "$tag" "$@" --title "$tag" --generate-notes ${release_flags[@]+"${release_flags[@]}"}
