#!/bin/bash
# İmzalı uygulamanın, CI'ın derlediği imzasız uygulamayla aynı olduğunu gösterir.
# İki kopya aynı biçimde ad hoc yeniden imzalanır, Apple'ın zımbalanan bileti çıkarılır, kalan bayt bayt karşılaştırılır.
# Bir release'in iki ZIP'ini alır; hiçbir şeyi değiştirmez, kurmaz ve çalıştırmaz.
#
# Shows that the signed app is the unsigned app that CI built.
# Both copies are signed again ad hoc in the same way, Apple's stapled ticket is removed, and the rest is
# compared byte by byte. Takes the two ZIPs of a release; changes, installs and runs nothing.
#
#   scripts/verify-release.sh <signed zip> <unsigned zip>
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <signed zip> <unsigned zip>" >&2; exit 2; }
scripts=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "NOT the same: $1" >&2; exit 1; }

ditto -x -k "$1" "$work/signed"
ditto -x -k "$2" "$work/unsigned"

# İmzayla birlikte silinecek olanlar önce yazılır: yetkiler / What the new signature drops is noted first: entitlements
entitlements() {
    local file="$work/entitlements.plist"
    codesign --display --entitlements - --xml "$1" > "$file" 2> /dev/null || return 1
    if [ -s "$file" ]; then plutil -convert json -o - "$file"; else printf '{}'; fi
}

normalise() {
    local folder=$1 app item rights
    app=$(find "$folder" -mindepth 1 -maxdepth 1)
    [ -d "$app" ] && [ "${app%.app}" != "$app" ] || fail "each archive must hold one app and nothing else"
    # Zımbalanan bilet / The stapled ticket
    rm -f "$app/Contents/CodeResources"
    python3 "$scripts/code_order.py" "$app" > "$folder.order"
    while IFS= read -r -d '' item; do
        rights=$(entitlements "$item") || fail "code without a signature: ${item#"$folder/"}"
        printf '%s %s\n' "${item#"$folder/"}" "$rights" >> "$folder.entitlements"
        codesign --force --sign - --options runtime --timestamp=none --preserve-metadata=identifier \
            "$item" 2> /dev/null
    done < "$folder.order"
    # diff izinlere ve bağların hedefine bakmaz / diff does not look at permissions and targets of links
    (cd "$folder" && find . -exec stat -f '%Sp %N%SY' {} + | LC_ALL=C sort) > "$folder.modes"
}
normalise "$work/signed"
normalise "$work/unsigned"

cmp -s "$work/signed.entitlements" "$work/unsigned.entitlements" || fail "the entitlements differ"
cmp -s "$work/signed.modes" "$work/unsigned.modes" || fail "the file list, links or permissions differ"
result=0
diff -r "$work/signed" "$work/unsigned" || result=$?
[ "$result" -le 1 ] || { echo "Could not compare the archives." >&2; exit 2; }
[ "$result" -eq 0 ] || fail "the contents differ"
echo "Same app: apart from the signature and Apple's ticket, both archives hold the same files."
