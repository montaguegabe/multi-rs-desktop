#!/usr/bin/env bash
# Publish a built Multi Desktop release: upload the DMGs and the signed updater
# archives to the release bucket behind the download links on multi.bighelp.ai,
# write the updater feed, then tag the commit and create the GitHub release.
# The release workflow runs this on CI; it also works from a laptop.
#
# Usage: scripts/publish-release.sh <version> <release-dir>
#   <release-dir> holds, for each of arm64 and x64:
#     Multi-Desktop-<version>-<arch>.dmg             the download
#     Multi-Desktop-<version>-<arch>.app.tar.gz      the updater archive
#     Multi-Desktop-<version>-<arch>.app.tar.gz.sig  its minisign signature
#   (the last two come from `tauri build` with bundle.createUpdaterArtifacts).
#
# A pre-release version (5.1.0-beta.1) goes to the `mac-beta` prefix with the
# `Multi-Desktop-beta-<arch>.dmg` alias and a GitHub pre-release; a stable one
# goes to `mac` with the `Multi-Desktop-latest-<arch>.dmg` alias. Each prefix
# gets its own `latest.json`; the app's updater reads the one under `mac`, so
# a pre-release is never offered as an update.
#
# Needs the aws CLI with credentials for the bucket, jq, an authenticated gh
# CLI and a checkout whose HEAD is the commit to release.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <version> <release-dir>" >&2
  exit 2
fi

version="$1"
release_dir="$2"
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

content_type() {
  case "$1" in
    *.dmg) echo application/x-apple-diskimage ;;
    *.tar.gz) echo application/gzip ;;
    *.json) echo application/json ;;
    *) echo application/octet-stream ;;
  esac
}

upload() {
  local file="$1" key="$2" cache_control="$3"
  # Only the URL goes to stdout: callers capture it for latest.json.
  aws s3 cp "$file" "s3://${bucket}/${prefix}/${key}" \
    --acl public-read \
    --content-type "$(content_type "$key")" \
    --cache-control "$cache_control" \
    --only-show-errors
  curl --fail --head --silent --show-error "${base_url}/${key}" >/dev/null
  echo "${base_url}/${key}"
}

platforms='{}'
assets=()
for arch in arm64 x64; do
  dmg="${release_dir}/Multi-Desktop-${version}-${arch}.dmg"
  archive="${release_dir}/Multi-Desktop-${version}-${arch}.app.tar.gz"
  for file in "$dmg" "$archive" "${archive}.sig"; do
    if [[ ! -f "$file" ]]; then
      echo "missing $file" >&2
      exit 1
    fi
  done
  upload "$dmg" "$(basename "$dmg")" "public, max-age=31536000, immutable"
  upload "$dmg" "Multi-Desktop-${alias_name}-${arch}.dmg" "public, max-age=300"
  archive_url="$(upload "$archive" "$(basename "$archive")" "public, max-age=31536000, immutable")"
  case "$arch" in
    arm64) platform=darwin-aarch64 ;;
    x64) platform=darwin-x86_64 ;;
  esac
  platforms="$(jq --arg platform "$platform" --arg url "$archive_url" \
    --rawfile signature "${archive}.sig" \
    '.[$platform] = {signature: ($signature | rtrimstr("\n")), url: $url}' <<< "$platforms")"
  assets+=("$dmg" "$archive")
done

feed="${release_dir}/latest.json"
jq -n --arg version "$version" --arg pub_date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --argjson platforms "$platforms" \
  '{version: $version, pub_date: $pub_date, platforms: $platforms}' > "$feed"
upload "$feed" latest.json "public, max-age=300"

tag="v${version}"
if ! git rev-parse -q --verify "refs/tags/${tag}" >/dev/null; then
  git tag -a "$tag" -m "Release $tag"
fi
git push origin "refs/tags/${tag}"
gh release create "$tag" "${assets[@]}" --title "$tag" --generate-notes ${release_flags[@]+"${release_flags[@]}"}
