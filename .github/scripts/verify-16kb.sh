#!/usr/bin/env bash
set -euo pipefail

APK="${1:-app/build/outputs/apk/release/app-release.apk}"
AAB="${2:-app/build/outputs/bundle/release/app-release.aab}"

if [[ ! -f "$APK" ]]; then
  echo "APK not found: $APK" >&2
  exit 1
fi
if [[ ! -f "$AAB" ]]; then
  echo "AAB not found: $AAB" >&2
  exit 1
fi
if ! command -v readelf >/dev/null 2>&1; then
  echo "readelf is required for the 16 KB verification" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

check_elf_dir() {
  local label="$1"
  local root="$2"
  local found=0
  local failed=0

  if [[ ! -d "$root" ]]; then
    echo "❌ $label: native library directory missing: $root" >&2
    return 1
  fi

  while IFS= read -r -d '' so; do
    local relative="${so#"$root"/}"
    local abi="${relative%%/*}"

    # Only 64-bit ABIs are covered by Play's 16 KB page-size check.
    case "$abi" in
      arm64-v8a|x86_64) ;;
      *) continue ;;
    esac

    found=$((found + 1))
    echo "Checking $label: $relative"

    while read -r offset vaddr align; do
      [[ -z "$align" ]] && continue
      if (( align < 0x4000 )); then
        echo "❌ $label: $relative has a LOAD segment aligned at $align (< 0x4000)" >&2
        failed=1
      elif (( (offset % align) != (vaddr % align) )); then
        echo "❌ $label: $relative has a LOAD segment whose file offset and virtual address are not page-congruent" >&2
        failed=1
      fi
    done < <(readelf -lW "$so" | awk '$1 == "LOAD" { print $2, $3, $NF }')

  done < <(find "$root" -type f -name '*.so' -print0)

  if (( found == 0 )); then
    echo "❌ $label: no 64-bit native libraries found" >&2
    return 1
  fi
  if (( failed )); then
    return 1
  fi

  echo "✅ $label: all 64-bit native libraries are 16 KB aligned"
  return 0
}

mkdir -p "$TMP_DIR/apk"
unzip -qq "$APK" 'lib/*/*.so' -d "$TMP_DIR/apk" || true
check_elf_dir "release APK" "$TMP_DIR/apk/lib"

mkdir -p "$TMP_DIR/aab"
unzip -qq "$AAB" 'base/lib/*/*.so' -d "$TMP_DIR/aab" || true
check_elf_dir "release AAB" "$TMP_DIR/aab/base/lib"

if [[ -z "${ANDROID_HOME:-}" ]]; then
  echo "ANDROID_HOME is not set; cannot run zipalign" >&2
  exit 1
fi

ZIPALIGN="$(find "$ANDROID_HOME/build-tools" -type f -name zipalign | sort -V | tail -n 1)"
if [[ -z "$ZIPALIGN" ]]; then
  echo "zipalign not found under $ANDROID_HOME/build-tools" >&2
  exit 1
fi

"$ZIPALIGN" -c -P 16 4 "$APK"
echo "✅ release APK: native libraries are stored with 16 KB zip alignment"
