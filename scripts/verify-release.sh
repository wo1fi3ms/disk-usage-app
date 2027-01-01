#!/bin/bash
# İmzalı uygulamanın, CI'ın derlediği imzasız uygulamayla aynı olduğunu gösterir.
# İki kopyanın imzaları kaldırılır ve ikisi aynı biçimde ad hoc imzalanır, Apple'ın zımbalanan bileti çıkarılır,
# kalan bayt bayt karşılaştırılır. İmzaların söyledikleri (kimlik, bayraklar, yetkiler) önceden karşılaştırılır.
# Bir release'in iki ZIP'ini alır; hiçbir şeyi değiştirmez, kurmaz ve çalıştırmaz.
# Çıkış kodu: 0 aynı, 1 aynı değil, 2 karşılaştırılamadı.
#
# Shows that the signed app is the unsigned app that CI built.
# The signatures of both copies are removed and both are signed ad hoc in the same way, Apple's stapled ticket
# is removed, and the rest is compared byte by byte. What the signatures say (identifier, flags, entitlements)
# is compared beforehand. Takes the two ZIPs of a release; changes, installs and runs nothing.
# Exit code: 0 the same, 1 not the same, 2 could not compare.
#
#   scripts/verify-release.sh <signed zip> <unsigned zip>
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <signed zip> <unsigned zip>" >&2; exit 2; }
scripts=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
finished=no
# macOS'un bash'i, EXIT tuzağı varken tanımsız bir değişkende 0 ile çıkabilir; sona varmayan koşu başarılı sayılmaz
# The bash of macOS can exit with 0 on an unset variable when there is an EXIT trap; a run that did not reach
# the end never counts as a success
cleanup() {
    local status=$?
    rm -rf "$work"
    [ "$finished" = yes ] || [ "$status" -ne 0 ] || status=2
    exit "$status"
}
trap cleanup EXIT
fail() { echo "NOT the same: $1" >&2; exit 1; }
broken() { echo "Could not compare the archives: $1" >&2; exit 2; }

ditto -x -k "$1" "$work/signed" || broken "the signed archive could not be unpacked"
ditto -x -k "$2" "$work/unsigned" || broken "the unsigned archive could not be unpacked"
# Zımbalanan bilet; yalnızca imzalı kopyada olabilir / The stapled ticket; only the signed copy may have one
rm -f "$work/signed/"*.app/Contents/CodeResources

# İmzayla birlikte silinecek olanlar önce yazılır: kimlik, bayraklar, yetkiler. `codesign --display` evrensel bir
# dosyada tek mimariyi gösterir, bu yüzden her mimari ayrı sorulur. `identifier` yeni imza için kalır.
# What goes away with the signature is noted first: identifier, flags, entitlements. `codesign --display` shows one
# architecture of a universal file, so each is asked for on its own. `identifier` is kept for the new signature.
note() {
    local folder=$1 item=$2 name details architectures architecture selected flags rights first=""
    name=${item#"$folder/"}
    details=$(codesign --display --verbose=2 "$item" 2>&1) || broken "no signature details of $name: $details"
    architectures=$(sed -n 's/^Format=.*Mach-O [a-z]* (\(.*\))$/\1/p' <<< "$details")
    [ -n "$architectures" ] || ! grep -q '^Format=.*Mach-O' <<< "$details" || broken "unknown architectures: $name"
    # Ana ikilisi olmayan paketin mimarisi yoktur / A bundle without a main executable has no architecture
    for architecture in ${architectures:--}; do
        selected=${architecture#-}
        details=$(codesign --display --verbose=2 ${selected:+--architecture "$selected"} "$item" 2>&1) ||
            broken "no signature details of $name ($architecture): $details"
        identifier=$(sed -n 's/^Identifier=//p' <<< "$details")
        flags=$(sed -n 's/^CodeDirectory .* flags=0x[0-9a-f]*(\([^)]*\)).*/\1/p' <<< "$details")
        [ -n "$identifier" ] && [ -n "$flags" ] || broken "the signature of $name could not be read"
        first=${first:-$identifier}
        # Bu ikisi kimin imzaladığını söyler; kalan bayraklar, çalışma koruması dahil, aynı olmalıdır
        # These two say who signed; all other flags, the hardened runtime among them, must be the same
        flags=",$flags,"
        flags=${flags//,adhoc,/,}
        flags=${flags//,linker-signed,/,}
        codesign --display ${selected:+--architecture "$selected"} --entitlements - --xml "$item" \
            > "$work/rights.plist" 2> /dev/null || broken "the entitlements of $name could not be read"
        rights=""
        if [ -s "$work/rights.plist" ]; then
            rights=$(plutil -convert xml1 -o - "$work/rights.plist") || broken "unreadable entitlements: $name"
        fi
        printf '%s %s %s\n' "$name" "$architecture" "$identifier" >> "$folder.identifiers"
        printf '%s %s %s\n' "$name" "$architecture" "$flags" >> "$folder.flags"
        printf '%s %s %s\n' "$name" "$architecture" "$rights" >> "$folder.entitlements"
    done
    identifier=$first
}

normalise() {
    local folder=$1 app item output identifier
    app=$(find "$folder" -mindepth 1 -maxdepth 1)
    [ -d "$app" ] && [ "${app%.app}" != "$app" ] || fail "each archive must hold one app and nothing else"
    python3 "$scripts/code_order.py" "$app" > "$folder.order" || broken "the code in the app could not be listed"
    # İmzayı kaldırmak, sonuna eklenen veriyi, mimariler arasındaki baytları ve `_CodeSignature` içine konan
    # dosyaları da sessizce atar. Bunları ve imzasız kodu sıkı denetim reddeder; bu yüzden her şeyden önce yapılır.
    # Removing a signature also drops, in silence, data appended after it, bytes between the architectures and
    # files put into `_CodeSignature`. The strict check refuses those, and unsigned code, so it comes first.
    while IFS= read -r -d '' item; do
        output=$(codesign --verify --strict "$item" 2>&1) ||
            fail "code without a valid signature: ${item#"$work/"}: $output"
    done < "$folder.order"
    # Yeni imza eskisinin üzerine yazılmaz: büyük bir imzadan küçüğün sonunda artık kalır
    # The new signature is not written over the old one: a large one leaves remains at the end of a smaller one
    while IFS= read -r -d '' item; do
        note "$folder" "$item"
        output=$(codesign --remove-signature "$item" 2>&1) ||
            broken "the signature of ${item#"$work/"} could not be removed: $output"
        output=$(codesign --sign - --identifier "$identifier" --options runtime --timestamp=none "$item" 2>&1) ||
            broken "${item#"$work/"} could not be signed again: $output"
    done < "$folder.order"
    # diff izinlere ve bağların hedefine bakmaz / diff does not look at permissions and targets of links
    (cd "$folder" && find . -exec stat -f '%Sp %N%SY' {} + | LC_ALL=C sort) > "$folder.modes" ||
        broken "the file list could not be read"
}
normalise "$work/signed"
normalise "$work/unsigned"

# Farklı satırlar da yazılır / The lines that differ are shown as well
same() { diff "$work/signed.$1" "$work/unsigned.$1" >&2 || fail "$2"; }
same modes "the file list, links or permissions differ"
same identifiers "the identifiers differ"
same flags "the signature flags differ"
same entitlements "the entitlements differ"
result=0
diff -r "$work/signed" "$work/unsigned" || result=$?
[ "$result" -le 1 ] || broken "diff failed"
[ "$result" -eq 0 ] || fail "the contents differ"
finished=yes
echo "Same app: apart from the signature and Apple's ticket, both archives hold the same files."
