#!/bin/bash
# Derlenen uygulamayı denetler ve tek bir ZIP yapar. Uygulama ad hoc imzalıdır: kimliği yoktur.
# Checks the built app and packs it into one ZIP. The app is signed ad hoc: it has no identity.
#
#   make build && scripts/package-app.sh <output zip>
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <output zip>" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
facts=$(python3 "$root/scripts/release_info.py")
fact() { printf '%s\n' "$facts" | sed -n "s/^$1=//p"; }
fail() { echo "package failed: $1" >&2; exit 1; }
plist() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }

name=$(fact name)
app="$root/build/DerivedData/Build/Products/Release/$name.app"
[ -d "$app" ] || fail "run 'make build' first"

[ "$(plist CFBundleShortVersionString)" = "$(fact app_version)" ] || fail "the app has another version"
[ "$(plist CFBundleIdentifier)" = "$(fact bundle_id)" ] || fail "the app has another identifier"
[ "$(plist LSMinimumSystemVersion)" = "$(fact minimum_system)" ] || fail "the app has another minimum system version"
[ "$(plist ReleaseRepository)" = "$(fact owner)/$(fact slug)" ] || fail "the app looks for updates elsewhere"

# Tam dosya listesi, yardımcı program ve launchd listesi / The exact file list, the helper program and its launchd list
python3 "$root/scripts/check_bundle.py" "$app" || fail "the bundle is not as expected"

order=$(mktemp)
trap 'rm -f "$order"' EXIT
python3 "$root/scripts/code_order.py" "$app" > "$order"
while IFS= read -r -d '' item; do
    binary=$item
    if [ -d "$item" ]; then
        binary="$item/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$item/Contents/Info.plist")"
    fi
    for architecture in arm64 x86_64; do
        lipo "$binary" -verify_arch "$architecture" || fail "not universal: ${binary#"$app/"}"
    done
    codesign --verify --strict "$item" || fail "broken signature: ${item#"$app/"}"
done < "$order"

mkdir -p "$(dirname "$1")"
rm -f "$1"
# Genişletilmiş öznitelikler arşive girmez; `._` dosyaları imzayı bozardı
# Extended attributes stay out; `._` files would break the signature
ditto -c -k --norsrc --noextattr --keepParent "$app" "$1"
echo "Packed $1"
