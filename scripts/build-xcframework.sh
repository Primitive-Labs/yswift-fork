#!/usr/bin/env bash
#
# Builds yniffiFFI.xcframework (iOS device, iOS simulator, macOS) and the
# UniFFI Swift scaffold from swift-client/yswift-fork/lib, pinned by the lock
# the Android build uses: android-client/native-build/yrs/Cargo.lock. Runs
# from the js-bao-wss monorepo on macOS with Xcode and the five Apple Rust
# targets installed; it installs nothing.
#
# Usage:
#   bash swift-client/yswift-fork/scripts/build-xcframework.sh [--work-dir <dir>]
#
#   (default)       build, then replace lib/yniffiFFI.xcframework/ and the
#                   three lib/swift/scaffold/ files and write
#                   lib/yniffiFFI.xcframework.VERSION
#   --work-dir <d>  build in <d> and keep it (default: a temporary directory,
#                   removed on exit); refused inside the checkout
#
# The crate is never built in place: cargo reads a lock only beside the
# manifest, so the crate's build inputs (Cargo.toml, build.rs,
# uniffi-bindgen.rs, src/) are copied with the lock into the scratch
# directory, every cargo call passes --locked, and nothing else under
# swift-client/ is written. VERSION is written from that scratch copy, and
# nothing is replaced when the checkout's lock or inputs moved during the
# build. To move yrs, run `bash android-client/native-build/build-yrs.sh
# --update-lock`, then rebuild both platforms.
#
# Exit status: 0 done; 1 a build or check failed; 2 a refusal (usage, another
# host, a missing tool or Rust target, no lock, uncommitted build inputs, a
# --work-dir inside the checkout).

set -uo pipefail

NAME="build-xcframework.sh"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
CRATE_REL="swift-client/yswift-fork/lib"
CRATE="$REPO/$CRATE_REL"
INPUTS=(Cargo.toml build.rs uniffi-bindgen.rs src)
LOCK_REL="android-client/native-build/yrs/Cargo.lock"
LOCK="$REPO/$LOCK_REL"
LIBRARY="libuniffi_yniffi.a"
FRAMEWORK="yniffiFFI.xcframework"
SCAFFOLD_FILES=(yniffi.swift yniffiFFI.h yniffiFFI.modulemap)
TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin x86_64-apple-darwin)

refuse() { echo "$NAME: $*" >&2; exit 2; }
fail() { echo "$NAME: $*" >&2; exit 1; }

sha256_of() { shasum -a 256 "$1" | cut -d' ' -f1; }
sha256_stdin() { shasum -a 256 | cut -d' ' -f1; }

# The absolute, symlink-free form of a path that may not exist yet. A missing
# directory starts the unresolved tail, and '..' pops the tail before it moves
# to a physical parent, so "missing/../checkout" resolves to the checkout.
canonical() {
  local base tail="" comp
  local -a comps
  case "$1" in /*) base=/ ;; *) base="$(pwd -P)" ;; esac
  IFS=/ read -r -a comps <<< "$1"
  for comp in ${comps[@]+"${comps[@]}"}; do
    case "$comp" in
      ''|.) ;;
      ..)
        if [ -n "$tail" ]; then tail="${tail%/*}"
        else base="$(CDPATH='' cd -P -- "${base%/}/.." && pwd -P)"; fi ;;
      *)
        if [ -z "$tail" ] && [ -d "${base%/}/$comp" ]; then base="$(CDPATH='' cd -P -- "${base%/}/$comp" && pwd -P)"
        else tail="$tail/$comp"; fi ;;
    esac
  done
  base="${base%/}$tail"
  printf '%s' "${base:-/}"
}

refuse_inside_checkout() {
  case "$1/" in
    "$REPO"/*) refuse "--work-dir $1 is inside the checkout $REPO; build output there would leave it unclean" ;;
  esac
}

# The crate inputs hash, as android-client's NativeCrate.inputsSha256 and
# scripts/check-native-yrs-pin.mjs compute it: SHA-256 over the lines
# `<sha256>  <path>`, one per input file under <dir> whose path has no
# dot-named part, sorted bytewise.
inputs_sha256() {
  local dir="$1" input path
  (
    cd "$dir" || exit 1
    for input in "${INPUTS[@]}"; do
      [ -e "$input" ] || continue
      find "$input" \( -name '.*' -prune \) -o -type f -print
    done | LC_ALL=C sort | while IFS= read -r path; do
      printf '%s  %s\n' "$(sha256_of "$path")" "$path"
    done
  ) | sha256_stdin
}

# `<path> sha256 <hex> bytes <n>` for each output under <lib dir>, sorted
# bytewise: every non-dot file of the xcframework and the three scaffold files.
file_lines() {
  local dir="$1" path
  (
    cd "$dir" || exit 1
    find "$FRAMEWORK" \( -name '.*' -prune \) -o -type f -print
    for path in "${SCAFFOLD_FILES[@]}"; do echo "swift/scaffold/$path"; done
  ) | LC_ALL=C sort | while IFS= read -r path; do
    printf '%s sha256 %s bytes %s\n' "$path" "$(sha256_of "$dir/$path")" "$(wc -c < "$dir/$path" | tr -d ' ')"
  done
}

# The field of a crate's [[package]] entry in a lock: lock_field <lock> <crate> <field>.
lock_field() {
  awk -v name="\"$2\"" -v field="$3" '
    /^\[\[package\]\]/ { current = "" }
    /^name = / { current = $3 }
    $1 == field && current == name { gsub(/"/, "", $3); print $3; exit }
  ' "$1"
}

WORK_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --work-dir)
      [ $# -ge 2 ] || refuse "--work-dir needs a directory"
      WORK_DIR="$2"; shift 2 ;;
    -h|--help) sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) refuse "unknown argument $1 (usage: build-xcframework.sh [--work-dir <dir>])" ;;
  esac
done

if [ -n "$WORK_DIR" ]; then
  WORK_DIR="$(canonical "$WORK_DIR")"
  refuse_inside_checkout "$WORK_DIR"
fi

host="$(uname -s)"
[ "$host" = "Darwin" ] || refuse "an xcframework is built on macOS only, and this host is $host"
for tool in xcodebuild lipo; do
  command -v "$tool" >/dev/null 2>&1 || refuse "$tool is not on PATH; install Xcode and its command-line tools"
done
[ -d "$HOME/.cargo/bin" ] && PATH="$HOME/.cargo/bin:$PATH"
for tool in rustup cargo rustc; do
  command -v "$tool" >/dev/null 2>&1 || refuse "$tool is not on PATH; install Rust with rustup"
done
installed="$(rustup target list --installed)" || refuse "rustup target list --installed failed"
missing=()
for target in "${TARGETS[@]}"; do
  printf '%s\n' "$installed" | grep -qx "$target" || missing+=("$target")
done
if [ "${#missing[@]}" -gt 0 ]; then
  refuse "these Rust targets are not installed; this script installs nothing, so add each with \`rustup target add <target>\`:
$(printf '  %s\n' "${missing[@]}")"
fi

if [ ! -f "$LOCK" ]; then
  refuse "no lock at $LOCK_REL. This script runs from the js-bao-wss monorepo, where the Android build keeps the lock; create it there with: bash android-client/native-build/build-yrs.sh --update-lock"
fi

# VERSION names the commit of the build inputs, so they must be committed.
cd "$REPO" || exit 2
input_paths=()
for input in "${INPUTS[@]}"; do input_paths+=("$CRATE_REL/$input"); done
changed="$(git status --porcelain --untracked-files=all -- "${input_paths[@]}")" || refuse "git status failed in $REPO"
if [ -n "$changed" ]; then
  refuse "the crate's build inputs have uncommitted changes; commit them first:
$(printf '%s\n' "$changed" | sed 's/^.../  /')"
fi

# The scratch directory: the crate copy, cargo's target directory, outputs.
if [ -n "$WORK_DIR" ]; then
  mkdir -p "$WORK_DIR" || fail "cannot create --work-dir $WORK_DIR"
  SCRATCH="$WORK_DIR"
else
  SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/build-xcframework.XXXXXX")" || fail "mktemp failed"
  trap 'rm -rf "$SCRATCH"' EXIT
fi
SCRATCH="$(cd "$SCRATCH" && pwd -P)"
# Again on the physical directory, before anything in it is removed or written.
refuse_inside_checkout "$SCRATCH"
rm -rf "$SCRATCH/crate" "$SCRATCH/scaffold" "$SCRATCH/includes" "$SCRATCH/lipo" "$SCRATCH/out"
mkdir -p "$SCRATCH/crate" "$SCRATCH/scaffold" "$SCRATCH/includes" "$SCRATCH/lipo/ios-simulator" "$SCRATCH/lipo/macos" "$SCRATCH/out"
while IFS= read -r -d '' path; do
  mkdir -p "$SCRATCH/crate/$(dirname "${path#"$CRATE_REL"/}")"
  cp "$path" "$SCRATCH/crate/${path#"$CRATE_REL"/}" || fail "cannot copy $path"
done < <(git ls-files -z -- "${input_paths[@]}")
cp "$LOCK" "$SCRATCH/crate/Cargo.lock" || fail "cannot copy $LOCK_REL"

# The snapshot: everything VERSION records about the inputs, read from the
# copy cargo builds and the commits current now, before the first cargo call.
snap_lock_sha="$(sha256_of "$SCRATCH/crate/Cargo.lock")"
snap_inputs_sha="$(inputs_sha256 "$SCRATCH/crate")"
snap_inputs_commit="$(git log -1 --format=%H -- "${input_paths[@]}")"
snap_head="$(git rev-parse HEAD)"
yrs_source="$(lock_field "$SCRATCH/crate/Cargo.lock" yrs source)"
yrs_source="${yrs_source#git+}"
yrs_url="${yrs_source%%\?*}"
yrs_branch="$(printf '%s' "$yrs_source" | sed -E 's/^[^?]*\?branch=([^#]*)#.*$/\1/; s/%2[Ff]/\//g')"
yrs_commit="${yrs_source##*#}"
[[ "$yrs_commit" =~ ^[0-9a-f]{40}$ ]] || fail "the lock pins no 40-hex yrs commit (source: ${yrs_source:-none}); nothing built"
uniffi_version="$(lock_field "$SCRATCH/crate/Cargo.lock" uniffi version)"
[ -n "$uniffi_version" ] || fail "the lock has no uniffi package; nothing built"

cd "$SCRATCH/crate" || exit 1
export CARGO_TARGET_DIR="$SCRATCH/target"
unset CARGO_ENCODED_RUSTFLAGS
# Paths compiled into the libraries name fixed roots, not this machine's.
REMAP="--remap-path-prefix=$SCRATCH=/scratch --remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"

echo "$NAME: generating the Swift scaffold (yrs $yrs_commit, uniffi $uniffi_version)"
RUSTFLAGS="$REMAP" cargo run --locked --features uniffi/cli --bin uniffi-bindgen -- \
  generate src/yniffi.udl --language swift --no-format --out-dir "$SCRATCH/scaffold" \
  || fail "generating the Swift scaffold failed; nothing written"
for file in "${SCAFFOLD_FILES[@]}"; do
  [ -f "$SCRATCH/scaffold/$file" ] || fail "uniffi-bindgen wrote no $file; nothing written"
done

for target in "${TARGETS[@]}"; do
  echo "$NAME: building $target"
  RUSTFLAGS="$REMAP" cargo build --locked --release --package yniffi --target "$target" \
    || fail "the $target build failed; nothing written"
  [ -f "$CARGO_TARGET_DIR/$target/release/$LIBRARY" ] || fail "no $LIBRARY for $target; nothing written"
done

lipo -create "$CARGO_TARGET_DIR/x86_64-apple-ios/release/$LIBRARY" "$CARGO_TARGET_DIR/aarch64-apple-ios-sim/release/$LIBRARY" \
  -output "$SCRATCH/lipo/ios-simulator/$LIBRARY" || fail "lipo could not merge the simulator libraries; nothing written"
lipo -create "$CARGO_TARGET_DIR/x86_64-apple-darwin/release/$LIBRARY" "$CARGO_TARGET_DIR/aarch64-apple-darwin/release/$LIBRARY" \
  -output "$SCRATCH/lipo/macos/$LIBRARY" || fail "lipo could not merge the macOS libraries; nothing written"

# Each slice must hold exactly its architectures, in any order.
check_archs() { # <label> <library> <expected, sorted, space-separated>
  local have
  have="$(lipo -archs "$2" | tr ' ' '\n' | grep . | LC_ALL=C sort | tr '\n' ' ')"
  have="${have% }"
  [ "$have" = "$3" ] || fail "the $1 library has architectures \"$have\", expected \"$3\"; nothing written"
}
check_archs "iOS device" "$CARGO_TARGET_DIR/aarch64-apple-ios/release/$LIBRARY" "arm64"
check_archs "iOS simulator" "$SCRATCH/lipo/ios-simulator/$LIBRARY" "arm64 x86_64"
check_archs "macOS" "$SCRATCH/lipo/macos/$LIBRARY" "arm64 x86_64"

cp "$SCRATCH/scaffold/yniffiFFI.h" "$SCRATCH/includes/yniffiFFI.h" || fail "cannot copy the header"
cp "$SCRATCH/scaffold/yniffiFFI.modulemap" "$SCRATCH/includes/module.modulemap" || fail "cannot copy the modulemap"
xcodebuild -create-xcframework \
  -library "$CARGO_TARGET_DIR/aarch64-apple-ios/release/$LIBRARY" -headers "$SCRATCH/includes" \
  -library "$SCRATCH/lipo/ios-simulator/$LIBRARY" -headers "$SCRATCH/includes" \
  -library "$SCRATCH/lipo/macos/$LIBRARY" -headers "$SCRATCH/includes" \
  -output "$SCRATCH/out/$FRAMEWORK" \
  || fail "xcodebuild -create-xcframework failed; nothing written"

# Before writing: the checkout's lock and inputs are still the snapshot's, and
# cargo did not rewrite the lock it built from.
cd "$REPO" || exit 1
moved=()
if [ ! -f "$LOCK" ]; then moved+=("$LOCK_REL was removed")
elif [ "$(sha256_of "$LOCK")" != "$snap_lock_sha" ]; then moved+=("$LOCK_REL changed (sha256 $snap_lock_sha when the build started, $(sha256_of "$LOCK") now)"); fi
[ "$(sha256_of "$SCRATCH/crate/Cargo.lock")" = "$snap_lock_sha" ] || moved+=("cargo rewrote the scratch copy of Cargo.lock")
changed="$(git status --porcelain --untracked-files=all -- "${input_paths[@]}")"
[ -z "$changed" ] || moved+=("the crate's build inputs have uncommitted changes:
$(printf '%s\n' "$changed" | sed 's/^.../    /')")
now_inputs_commit="$(git log -1 --format=%H -- "${input_paths[@]}")"
[ "$now_inputs_commit" = "$snap_inputs_commit" ] || moved+=("the build inputs under $CRATE_REL were committed during the build ($snap_inputs_commit when it started, $now_inputs_commit now)")
now_inputs_sha="$(inputs_sha256 "$CRATE")"
[ "$now_inputs_sha" = "$snap_inputs_sha" ] || moved+=("the build inputs under $CRATE_REL changed (inputs-sha256 $snap_inputs_sha when the build started, $now_inputs_sha now)")
if [ "${#moved[@]}" -gt 0 ]; then
  echo "$NAME: the inputs moved during the build, so its outputs would be recorded against inputs they were not built from; nothing written:" >&2
  printf '  %s\n' "${moved[@]}" >&2
  exit 1
fi

rustc_version="$(rustc --version)"
xcodebuild_version="$(xcodebuild -version | tr '\n' ' ' | sed 's/ *$//')"

rm -rf "${CRATE:?}/$FRAMEWORK"
cp -R "$SCRATCH/out/$FRAMEWORK" "$CRATE/$FRAMEWORK" || fail "cannot write $CRATE_REL/$FRAMEWORK"
mkdir -p "$CRATE/swift/scaffold"
for file in "${SCAFFOLD_FILES[@]}"; do
  cp "$SCRATCH/scaffold/$file" "$CRATE/swift/scaffold/$file" || fail "cannot write $CRATE_REL/swift/scaffold/$file"
done
{
  echo "# yrs for swift-client, written by swift-client/yswift-fork/scripts/build-xcframework.sh; do not edit."
  echo "yrs: $yrs_url $yrs_branch $yrs_commit"
  echo "uniffi: $uniffi_version"
  echo "crate: $CRATE_REL $snap_inputs_commit inputs-sha256 $snap_inputs_sha"
  echo "Cargo.lock: sha256 $snap_lock_sha"
  echo "lock path: $LOCK_REL"
  echo "rustc: $rustc_version"
  echo "xcodebuild: $xcodebuild_version"
  echo "built: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "commit: $snap_head"
  file_lines "$CRATE" | sed 's/^/file: /'
} > "$SCRATCH/VERSION" || fail "cannot write VERSION"
mv "$SCRATCH/VERSION" "$CRATE/$FRAMEWORK.VERSION" || fail "cannot write $CRATE_REL/$FRAMEWORK.VERSION"
echo "$NAME: wrote $CRATE_REL/$FRAMEWORK, swift/scaffold and $FRAMEWORK.VERSION (yrs $yrs_commit)"
