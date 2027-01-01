#!/bin/bash
# İmzalı uygulamanın, CI'ın derlediği imzasız uygulamayla aynı olduğunu gösterir.
# İki kopyanın imzaları kaldırılır ve ikisi aynı biçimde ad hoc imzalanır, Apple'ın zımbalanan bileti çıkarılır,
# kalan bayt bayt karşılaştırılır. İmzaların söyledikleri (kimlik, bayraklar, yetkiler) önceden karşılaştırılır.
# Genişletilmiş öznitelikler ve erişim listeleri karşılaştırılmaz; bu yüzden hiçbiri kabul edilmez.
# Bir release'in iki ZIP'ini alır; hiçbir şeyi değiştirmez, kurmaz ve çalıştırmaz.
# Çıkış kodu: 0 aynı, 1 aynı değil, 2 karşılaştırılamadı.
#
# Shows that the signed app is the unsigned app that CI built.
# The signatures of both copies are removed and both are signed ad hoc in the same way, Apple's stapled ticket
# is removed, and the rest is compared byte by byte. What the signatures say (identifier, flags, entitlements)
# is compared beforehand. Extended attributes and access control lists are not compared, so none is accepted.
# Takes the two ZIPs of a release; changes, installs and runs nothing.
# Exit code: 0 the same, 1 not the same, 2 could not compare.
#
#   scripts/verify-release.sh <signed zip> <unsigned zip>
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <signed zip> <unsigned zip>" >&2; exit 2; }
verdict=no
fail() { verdict=yes; echo "NOT the same: $1" >&2; exit 1; }
broken() { echo "Could not compare the archives: $1" >&2; exit 2; }
# Tuzak kurulmadan önceki hatalar da 2 ile biter / Errors before the trap is set end in 2 as well
scripts=$(cd "$(dirname "$0")" && pwd) || broken "the folder of this script could not be found"
work=$(mktemp -d) || broken "no temporary folder could be made"
finished=no
# 1 yalnızca "aynı değil" kararıdır; yarıda kalan her koşu 2 olur, sinyaller kendi kodunu korur. macOS'un bash'i,
# EXIT tuzağı varken tanımsız bir değişkende 0 ile de çıkabilir.
# 1 is only the verdict "not the same"; every other run that stops early ends in 2, and signals keep their own
# codes. The bash of macOS can even exit with 0 on an unset variable when there is an EXIT trap.
cleanup() {
    local status=$?
    if [ "$finished" != yes ]; then
        case "$verdict:$status" in
            yes:1 | no:129 | no:130 | no:143) ;;
            *) status=2 ;;
        esac
    fi
    # Arşivden gelen bir erişim listesi silmeyi engelleyebilir. Her klasörün içindekiler, `find` onlara bakmadan
    # önce temizlenir, çünkü kendini gizleyen bir listeye bakılamaz. `chmod -h` bağ izlemez; `chmod -R` izlerdi.
    # An access control list from an archive can stop the removal. What is in a folder is cleared before `find`
    # looks at it, because a list that hides itself cannot be looked at. `chmod -h` follows no link; `-R` would.
    find "$work" -type d -exec sh -c 'chmod -h -N "$1"/* "$1"/.[!.]* "$1"/..?*' sh {} \; 2> /dev/null || true
    rm -rf "$work" || true
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

ditto -x -k "$1" "$work/signed" || broken "the signed archive could not be unpacked"
ditto -x -k "$2" "$work/unsigned" || broken "the unsigned archive could not be unpacked"

# Kopyalar henüz değiştirilmeden bakılır. Kod olmayan dosyaların imzası özniteliklerde durur; `--noextattr` ile
# yapılmış bir arşivde onlar da yoktur.
# Looked at before anything changes the copies. The signature of a file that is not code lives in attributes; an
# archive packed with `--noextattr` has none of those either.
found=$(python3 "$scripts/check_attributes.py" "$work/signed" "$work/unsigned") ||
    broken "the extended attributes could not be listed"
[ -z "$found" ] || fail "extended attributes, which an archive of a release does not have: $found"
found=$(cd "$work" && find signed unsigned -acl) || broken "the access control lists could not be listed"
[ -z "$found" ] || fail "access control lists, which an archive of a release does not have: $found"
# Okunmasını da yasaklayan bir listeyi `find -acl` göremez; öyle bir öğede `stat` hata verir
# `find -acl` cannot see a list that also forbids reading it; `stat` fails on such an item
(cd "$work" && find signed unsigned -exec stat -f '' {} + > /dev/null) ||
    broken "an item cannot be examined; an access control list may be hiding"

# İmzayla birlikte silinecek olanlar önce yazılır: kimlik, bayraklar, yetkiler. `codesign --display` evrensel bir
# dosyada tek mimariyi gösterir, bu yüzden her mimari ayrı sorulur. `identifier` yeni imza için kalır.
# What goes away with the signature is noted first: identifier, flags, entitlements. `codesign --display` shows one
# architecture of a universal file, so each is asked for on its own. `identifier` is kept for the new signature.
note() {
    local folder=$1 item=$2 name details architectures architecture selected flags rights der first=""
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
        # Satır sonu taşıyan bir kimliğin yalnızca ilk satırı okunurdu. Ardından tek `Format=` satırı gelmelidir.
        # Of an identifier with a line break only the first line would be read. The one `Format=` line must follow.
        [[ "$(sed -n '/^Identifier=/{n;p;}' <<< "$details")" = Format=* ]] &&
            [ "$(grep -c '^Format=' <<< "$details")" = 1 ] && [[ "$identifier" =~ ^[A-Za-z0-9._-]+$ ]] ||
            broken "the identifier of $name has characters that are not accepted"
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
        # İmzadaki DER biçimi de olduğu gibi: XML görünümünde kaybolan farklar kalmasın
        # The DER form in the signature as it is, too: no difference gets lost in the XML view
        codesign --display ${selected:+--architecture "$selected"} --entitlements - --der "$item" \
            > "$work/rights.der" 2> /dev/null || broken "the entitlements of $name could not be read"
        der=$(base64 < "$work/rights.der") || broken "the entitlements of $name could not be read"
        printf '%s %s %s\n' "$name" "$architecture" "$identifier" >> "$folder.identifiers"
        printf '%s %s %s\n' "$name" "$architecture" "$flags" >> "$folder.flags"
        printf '%s %s %s\n%s\n' "$name" "$architecture" "$rights" "$der" >> "$folder.entitlements"
    done
    identifier=$first
}

normalise() {
    local folder=$1 app item output identifier result
    app=$(find "$folder" -mindepth 1 -maxdepth 1)
    [ -d "$app" ] && [ "${app%.app}" != "$app" ] || fail "each archive must hold one app and nothing else"
    python3 "$scripts/code_order.py" "$app" > "$folder.order" || broken "the code in the app could not be listed"
    # Zımbalanan bilet; yalnızca imzalı kopyada olabilir. Uygulamadan dışarı çıkan bağlar yukarıda reddedildi.
    # The stapled ticket; only the signed copy may have one. Links that leave the app were refused above.
    [ "$folder" != "$work/signed" ] || rm -f "$app/Contents/CodeResources"
    # İmzayı kaldırmak, sonuna eklenen veriyi, mimariler arasındaki baytları ve `_CodeSignature` içine konan
    # dosyaları da sessizce atar. Bunları ve imzasız kodu sıkı denetim reddeder; bu yüzden her şeyden önce yapılır.
    # Removing a signature also drops, in silence, data appended after it, bytes between the architectures and
    # files put into `_CodeSignature`. The strict check refuses those, and unsigned code, so it comes first.
    # Başarısız denetimi `codesign` 1 ile bildirir; yalnızca bu bir karardır. Bilmediği bir seçenek de 1 döndürür.
    # `codesign` reports a failed check with 1; only that is a verdict. An option it does not know gives 1 as well.
    while IFS= read -r -d '' item; do
        result=0
        output=$(codesign --verify --strict "$item" 2>&1) || result=$?
        case "$result:$output" in
            0:*) ;;
            1:"codesign: unrecognized option"* | 1:"invalid strict option"*)
                broken "codesign does not know how it was asked: $output" ;;
            1:*) fail "code without a valid signature: ${item#"$work/"}: $output" ;;
            *) broken "${item#"$work/"} could not be checked (codesign ended with $result): $output" ;;
        esac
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

# Farklı satırlar da yazılır. `diff` yalnızca 1 ile "farklı" der, daha büyüğü hatadır.
# The lines that differ are shown as well. Only 1 of `diff` means "differ"; anything above is an error.
same() {
    local message=$1 result=0
    shift
    diff "$@" || result=$?
    [ "$result" -le 1 ] || broken "diff failed"
    [ "$result" -eq 0 ] || fail "$message"
}
for kind in modes identifiers flags entitlements; do
    case "$kind" in
        modes) message="the file list, links or permissions differ" ;;
        flags) message="the signature flags differ" ;;
        *) message="the $kind differ" ;;
    esac
    same "$message" "$work/signed.$kind" "$work/unsigned.$kind"
done
same "the contents differ" -r "$work/signed" "$work/unsigned"
echo "Same app: apart from the signature and Apple's ticket, both archives hold the same files."
finished=yes
