#!/bin/bash
set -euo pipefail

scheme="CoreAISamples-iOS"
bundle_id="com.coreai-samples.DemoApp.ios"
rust_version="1.96.0"
rust_dist="https://static.rust-lang.org/dist/2026-05-28"

if [[ "${CI_XCODE_SCHEME:-}" != "$scheme" ]]; then
  echo "Core AI Tools iOS setup skipped for scheme '${CI_XCODE_SCHEME:-}'."
  exit 0
fi

fail() {
  echo "error: $*" >&2
  exit 1
}

in_xcode_cloud() {
  case "${CI_XCODE_CLOUD:-}" in
    [Tt][Rr][Uu][Ee] | 1) return 0 ;;
    *) return 1 ;;
  esac
}

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
pins="$root/ci_scripts/rust-toolchain.sha256"
local_config="$root/Config/Local.xcconfig"
cargo_home="$HOME/.cargo"
team_id=""

[[ "${CI_BUNDLE_ID:-}" == "$bundle_id" ]] || fail "CI_BUNDLE_ID is not $bundle_id."
if [[ "${CI_TEAM_ID:-}" =~ ^[A-Z0-9]{10}$ ]]; then
  team_id="$CI_TEAM_ID"
elif ! in_xcode_cloud; then
  fail "CI_TEAM_ID is not a 10-character team ID."
fi
[[ "${CI_BUILD_NUMBER:-}" =~ ^[1-9][0-9]{0,8}$ ]] && (( CI_BUILD_NUMBER >= 2 )) \
  || fail "CI_BUILD_NUMBER must be an integer of 2 or more; build 1 is the bootstrap upload."
[[ ! -e "$local_config" ]] || fail "Config/Local.xcconfig already exists."
[[ ! -e "$cargo_home/bin/cargo" && ! -e "$cargo_home/config.toml" ]] || fail "$cargo_home already has a Cargo setup."
if [[ -z "$team_id" ]]; then
  echo "CI_TEAM_ID is missing or not a 10-character team ID; Xcode Cloud automatic signing selects the team."
fi

archives=(
  "rustc-$rust_version-aarch64-apple-darwin.tar.xz"
  "cargo-$rust_version-aarch64-apple-darwin.tar.xz"
  "rust-std-$rust_version-aarch64-apple-darwin.tar.xz"
  "rust-std-$rust_version-aarch64-apple-ios.tar.xz"
)
work="$(mktemp -d "${TMPDIR:-/tmp}/coreai-rust.XXXXXX")"
trap 'rm -rf "$work"' EXIT

for archive in "${archives[@]}"; do
  digest="$(awk -v name="$archive" '$2 == name { print $1 }' "$pins")"
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || fail "ci_scripts/rust-toolchain.sha256 has no single SHA-256 for $archive."
  curl --proto '=https' --tlsv1.2 --fail --silent --show-error --retry 3 --output "$work/$archive" "$rust_dist/$archive" \
    || fail "Could not download $archive."
  (cd "$work" && printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 --check --status) \
    || fail "$archive does not match its pinned SHA-256."
  echo "Verified $archive."
done

for archive in "${archives[@]}"; do
  tar -xJf "$work/$archive" -C "$work"
  /bin/bash "$work/${archive%.tar.xz}/install.sh" --prefix="$cargo_home" --disable-ldconfig
done
printf '[build]\nrustc = "%s"\n' "$cargo_home/bin/rustc" > "$cargo_home/config.toml"

installed="$("$cargo_home/bin/rustc" --version)"
[[ "$installed" == "rustc $rust_version "* ]] || fail "The installed compiler reports '$installed'."
[[ -d "$cargo_home/lib/rustlib/aarch64-apple-ios/lib" ]] || fail "The aarch64-apple-ios standard library is missing."
"$cargo_home/bin/cargo" fetch --locked --manifest-path "$root/Vendor/IrodoriInputKit/rust/Cargo.toml"

{
  if [[ -n "$team_id" ]]; then
    echo "DEVELOPMENT_TEAM = $team_id"
  fi
  cat <<CONFIG
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
CODE_SIGNING_ALLOWED[sdk=iphoneos*] = YES
COREAI_IOS_BUILD_NUMBER = $CI_BUILD_NUMBER
CONFIG
} > "$local_config"
echo "Prepared Rust $rust_version for aarch64-apple-ios, automatic signing and build number $CI_BUILD_NUMBER."
