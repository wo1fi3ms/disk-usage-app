#!/bin/bash
# İmzalı ZIP'i dağıtılacağı hâliyle denetler: içerik, kimlik, imza, ekip ve zımbalanmış Apple onayı.
# Checks a signed ZIP as it will be shipped: contents, identity, signature, team and stapled notarization.
#
#   scripts/check-signed-zip.sh <zip> <team id>
#
# Ad ve sürüm bu çalışma kopyasından okunur; betik, sürümün etiketinden çalıştırılmalıdır.
# Name and version are read from this checkout, so run it from the tag of the release.
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <zip> <team id>" >&2; exit 2; }
archive=$1
team=$2
root=$(cd "$(dirname "$0")/.." && pwd)
fail() { echo "signed archive refused: $1" >&2; exit 1; }
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "the team id is missing or not valid"

facts=$(python3 "$root/scripts/release_info.py")
fact() { printf '%s\n' "$facts" | sed -n "s/^$1=//p"; }

work=$(mktemp -d)
finished=no
# macOS'un bash'i, EXIT tuzağı varken tanımsız bir değişkende 0 ile çıkabilir; sona varmayan denetim geçmiş sayılmaz
# The bash of macOS can exit with 0 on an unset variable when there is an EXIT trap; a check that did not reach
# its end never passes
cleanup() {
    local status=$?
    rm -rf "$work"
    [ "$finished" = yes ] || [ "$status" -ne 0 ] || status=1
    exit "$status"
}
trap cleanup EXIT
ditto -x -k "$archive" "$work/contents"
name=$(fact name)
[ "$(ls -A "$work/contents")" = "$name.app" ] || fail "the archive must hold $name.app and nothing else"
app="$work/contents/$name.app"
plist() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }
[ "$(plist CFBundleShortVersionString)" = "$(fact app_version)" ] || fail "the app has another version"
[ "$(plist CFBundleIdentifier)" = "$(fact bundle_id)" ] || fail "the app has another identifier"
# Tam dosya listesi: uygulama ile yardımcısı, başka program yok
# The exact file list: the app and its helper, no other program
python3 "$root/scripts/check_bundle.py" --stapled "$app" || fail "the bundle is not as expected"

# Apple'ın verdiği Developer ID sertifikası ve beklenen ekip; ad değil, sertifikanın alanları
# A Developer ID certificate issued by Apple and the expected team: fields of the certificate, not names
requirement="=anchor apple generic"
requirement+=" and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
requirement+=" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
requirement+=" and certificate leaf[subject.OU] = \"$team\""

codesign --verify --deep --strict "$app" || fail "the signature is broken"
python3 "$root/scripts/code_order.py" "$app" > "$work/order"
while IFS= read -r -d '' item; do
    shown=${item#"$work/contents/"}
    # Listede yalnızca uygulama ve yardımcısı kaldı / Only the app and its helper are left in the list
    identifier="$(fact bundle_id).helper"
    [ "$item" != "$app" ] || identifier=$(fact bundle_id)
    codesign --verify --strict --test-requirement="$requirement and identifier \"$identifier\"" "$item" ||
        fail "not signed with the expected Developer ID: $shown"
    codesign --display --verbose=2 "$item" 2> "$work/details"
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime[,)]' "$work/details" ||
        fail "no hardened runtime: $shown"
    grep -q '^Timestamp=' "$work/details" || fail "no secure timestamp: $shown"
    codesign --display --entitlements - --xml "$item" > "$work/entitlements" 2> /dev/null
    [ ! -s "$work/entitlements" ] || fail "unexpected entitlements: $shown"
done < "$work/order"

xcrun stapler validate --quiet "$app" || fail "no valid notarization ticket is stapled to the app"
echo "Signature, team, version and stapled ticket are as expected."
finished=yes
