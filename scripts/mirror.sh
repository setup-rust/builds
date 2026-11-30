#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

root=$(cd "$(dirname "$0")/.." && pwd)
repo=setup-rust/builds
origin=https://static.rust-lang.org
hosts="$root/scripts/bootstrap.json"
channel=${1:-}
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
files="$stage/files"
mkdir "$files"
assets="$stage/assets.tsv"
latest=false
version_pattern='^1\.[0-9]+\.[0-9]+$'

die() { echo "$*" >&2; exit 1; }

download() {
  [[ $1 == "$origin/"* ]] || die "Unexpected distribution URL $1"
  curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location \
    --retry 3 --max-time 240 --output "$2" "$1"
}

sha256() { sha256sum "$1" | cut -d' ' -f1; }

manifest() {
  local name="channel-rust-$1.toml"
  download "$origin/dist/$name" "$files/$name"
  download "$origin/dist/$name.asc" "$files/$name.asc"
  gpgv --keyring "$root/keys/rust-release.gpg" "$files/$name.asc" "$files/$name"
  yq -p toml -o json '.' "$files/$name" | jq -cS . > "$stage/$1.json"
}

rust_assets() {
  local version file name
  manifest "$channel"
  version=$(jq -er '.pkg.rustc.version | split(" ")[0]' "$stage/$channel.json")
  [[ $version =~ $version_pattern ]] || die "Unexpected compiler version $version"
  tag="rust-$version"
  if [[ $channel == stable ]]; then
    latest=true
    manifest "$version"
    cmp -s "$stage/stable.json" "$stage/$version.json" || die "Stable and pinned manifests describe different releases"
  else
    [[ $version == "$channel" ]] || die "Expected Rust $channel, found $version"
    for suffix in .toml .toml.asc; do
      cp "$files/channel-rust-$version$suffix" "$files/channel-rust-stable$suffix"
    done
  fi

  for file in "$files/"*; do
    name=${file##*/}
    printf '%s\t%s\t-\n' "$name" "$(sha256 "$file")"
  done > "$assets"
  jq -er --slurpfile hosts "$hosts" '
    ("rustc","cargo","rust-std","rustfmt-preview","clippy-preview") as $pkg
    | ($hosts[0] | keys[]) as $host
    | .pkg[$pkg].target[$host] | select(.available)
    | (.xz_url // .url) as $url
    | [($url | split("/")[-1]), (if .xz_url then .xz_hash else .hash end), $url] | @tsv
  ' "$stage/$version.json" >> "$assets"
}

rustup_assets() {
  local version
  version=$(jq -er '[.[].path | split("/")[3]] | unique |
    if length == 1 then .[0] else error("Inconsistent rustup versions") end' "$hosts")
  [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid rustup version"
  tag="rustup-$version"
  jq -er --arg origin "$origin" 'to_entries[] |
    [(.key + "-" + (.value.path | split("/")[-1])), .value.sha256, ($origin + .value.path)] | @tsv' \
    "$hosts" > "$assets"
}

release() { gh release "$1" "$tag" --repo "$repo" "${@:2}"; }

asset_digests() {
  jq -r '.assets[] | [.name,.digest] | @tsv' "$1" | sort
}

upload() {
  local name=$1 expected=$2 url=$3 path="$files/$1"
  if grep -Fxq -- "$name"$'\t'"sha256:$expected" "$stage/existing"; then return; fi
  if [[ $url != - ]]; then download "$url" "$path"; fi
  [[ $(sha256 "$path") == "$expected" ]] || die "SHA-256 mismatch for $name"
  local upload_args=("$path")
  if awk -F '\t' -v name="$name" '$1 == name { found = 1 } END { exit !found }' "$stage/existing"; then
    jq -e '.isDraft' < <(release view --json isDraft) >/dev/null || die "Release $tag is already public"
    upload_args+=(--clobber)
  fi
  if ! release upload "${upload_args[@]}"; then
    release view --json assets > "$stage/$name.remote"
    jq -e --arg name "$name" --arg digest "sha256:$expected" \
      'any(.assets[]; .name == $name and .digest == $digest)' "$stage/$name.remote" >/dev/null \
      || die "Failed to upload $name"
  fi
  rm -f "$path"
  echo "$name"
}

wait_batch() {
  local pid failed=0
  for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
  pids=()
  return "$failed"
}

publish() {
  local name digest url
  while IFS=$'\t' read -r name digest url; do
    [[ $name =~ ^[[:alnum:]][[:alnum:]_.+-]*$ && $digest =~ ^[0-9a-f]{64}$ ]] || die "Invalid asset $name"
    [[ $url == - || $url == "$origin/"* ]] || die "Unexpected distribution URL $url"
  done < "$assets"
  awk -F '\t' '{print $1 "\tsha256:" $2}' "$assets" | sort > "$stage/expected"
  [[ -s "$stage/expected" ]] || die "Release contains no assets"

  if ! release view --json isDraft,assets > "$stage/view" 2>"$stage/error"; then
    if ! grep -Fqi 'release not found' "$stage/error"; then cat "$stage/error" >&2; return 1; fi
    release create --draft --title "$tag" \
      --notes 'Original files from the Rust project. See the repository README for verification.' \
      || release view --json isDraft >/dev/null
    release view --json isDraft,assets > "$stage/view"
  fi
  if jq -e '.isDraft == false' "$stage/view" >/dev/null; then
    if [[ $latest == true ]]; then release edit --latest; fi
    echo "$tag is already published"
    return
  fi
  asset_digests "$stage/view" > "$stage/existing"
  pids=()
  while IFS=$'\t' read -r name digest url; do
    upload "$name" "$digest" "$url" &
    pids+=("$!")
    if [[ ${#pids[@]} -eq 4 ]]; then wait_batch; fi
  done < "$assets"
  if [[ ${#pids[@]} -gt 0 ]]; then wait_batch; fi

  release view --json assets > "$stage/view"
  asset_digests "$stage/view" > "$stage/uploaded"
  diff -u "$stage/expected" "$stage/uploaded" || die "Uploaded assets differ from the verified release"
  release edit --draft=false "--latest=$latest"
}

if [[ $channel == rustup ]]; then
  rustup_assets
elif [[ $channel == stable || $channel =~ $version_pattern ]]; then
  rust_assets
else
  die "Usage: $0 stable|1.x.y|rustup"
fi
publish
