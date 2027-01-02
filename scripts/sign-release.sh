#!/bin/bash -p
# CI'ın derlediği imzasız uygulamayı imzalar, Apple'a onaylatır ve taslak release'e ekler.
# Sahip bunu etiketin yeni bir kopyasından, kendi terminalinde çalıştırır. Release'i yayınlamaz.
# Parola istemez, almaz ve görmez: anahtar zincirini `security` kendi sorusuyla açar.
#
# Signs the unsigned app built by CI, has Apple notarize it and adds it to the draft release.
# The owner runs it in their own terminal, from a fresh clone of the tag. It never publishes.
# It never asks for, takes or sees a password: `security` unlocks the keychain with its own prompt.
#
#   scripts/sign-release.sh <tag>
#
# Yerel ayar, depo dışında: ~/.config/release-signing/config (docs/releasing.md)
# Local settings, outside the repository: ~/.config/release-signing/config (docs/releasing.md)
set -euo pipefail

# Araçlar önce sistemden bulunur; kabuktan gelen değişkenler araçlara geçmez
# Tools are found in the system folders first; variables of the calling shell do not reach them
TOOL_PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
while IFS= read -r variable; do
    case "$variable" in
        HOME | USER | LOGNAME | TERM | TMPDIR | LANG) ;;
        *) unset "$variable" ;;
    esac
done < <(compgen -e)
export PATH="$TOOL_PATH"
# Hiçbir soru bir sayfalayıcının arkasında kalmasın / No question may wait behind a pager
export GIT_PAGER=cat

OWNER="wo1fi3ms"
settings="$HOME/.config/release-signing/config"
signed_record="$HOME/.config/release-signing/signed-commits"

fail() { echo "Stopped: $1" >&2; exit 1; }
step() { printf '\n== %s\n' "$1"; }
confirm() {
    local answer
    printf '%s\n> ' "$1"
    IFS= read -r answer || fail "not confirmed"
    [ "$answer" = "$2" ] || fail "not confirmed"
}

keychain=""
opened=no
search_list=()
work=""

# `codesign` yalnızca arama listesindeki zincirlere bakar. Zincir listede yalnızca açık olduğu sürece
# durur ki kilitliyken başka programlar onun için parola sormasın.
# `codesign` looks only at keychains on the search list. The keychain is on the list only while it is open,
# so that other programs do not ask for its password while it is locked.
extend_search_list() {
    local line text current=()
    text=$(security list-keychains -d user)
    while IFS= read -r line; do
        [[ "$line" =~ ^[[:space:]]*\"(/.+)\"$ ]] || fail "the keychain search list could not be read"
        # Zaten listedeyse dokunulmaz / Already on the list: nothing to change
        if [ "${BASH_REMATCH[1]}" = "$keychain" ]; then
            echo "Note: the signing keychain is on the keychain search list already and will stay there."
            return 0
        fi
        current+=("${BASH_REMATCH[1]}")
    done <<< "$text"
    # Geri yazılacak liste ancak tamamı okununca kaydedilir / The list to restore is kept only once all of it was read
    search_list=("${current[@]}")
    security list-keychains -d user -s "${search_list[@]}" "$keychain"
}
restore_search_list() {
    [ "${#search_list[@]}" -gt 0 ] || return 0
    security list-keychains -d user -s "${search_list[@]}" ||
        echo "WARNING: the signing keychain is still on the keychain search list." >&2
    search_list=()
}

# Ctrl+Z zinciri açık bırakırdı / Ctrl+Z would leave the keychain open
open_keychain() {
    trap '' TSTP
    opened=yes
    security unlock-keychain "$keychain"
}

# Her çıkışta önce zincir kilitlenir; ikinci bir Ctrl+C bunu kesemez
# On every way out the keychain is locked first; a second Ctrl+C cannot interrupt that
lock_keychain() {
    [ "$opened" = yes ] || return 0
    trap '' INT TERM HUP
    if security lock-keychain "$keychain"; then
        opened=no
        restore_search_list
        echo "The signing keychain is locked."
    else
        restore_search_list
        echo "WARNING: the signing keychain could NOT be locked. Lock it now in Keychain Access." >&2
        return 1
    fi
}
stop_on_signals() {
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
}
finish() {
    local status=$?
    trap '' INT TERM HUP
    lock_keychain || status=1
    restore_search_list
    # Kabuğa sorulur: sinyal, `&` ile `$!` okunması arasında da gelebilir
    # The shell is asked, because a signal can also arrive between `&` and reading `$!`
    local job
    for job in $(jobs -pr); do kill "$job" 2> /dev/null || true; done
    [ -z "$work" ] || rm -rf "$work"
    exit "$status"
}
trap finish EXIT
stop_on_signals

# Arka planda bekler ki TERM ve HUP da hemen işlensin / Waits in the background so that TERM and HUP act at once
run_waiting() {
    "$@" &
    wait "$!"
}

json_value() {
    python3 -I -c 'import json, sys
value = json.load(open(sys.argv[1])).get(sys.argv[2])
print("" if value is None else value)' "$1" "$2"
}

[ $# -eq 1 ] || { echo "usage: $0 <tag>" >&2; exit 2; }
[ -t 0 ] || fail "run this in a terminal"
tag=$1
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

step "Local settings"
[ -f "$settings" ] || fail "$settings is missing; see docs/releasing.md"
[ "$(stat -f %u "$settings")" = "$(id -u)" ] || fail "the settings file belongs to someone else"
[ $((8#$(stat -f %Lp "$settings") & 8#22)) -eq 0 ] || fail "others can write to the settings file"
identity="" team="" notary_profile=""
# Dosya çalıştırılmaz, satır satır okunur / The file is read line by line, never executed
while IFS='=' read -r key value || [ -n "$key" ]; do
    case "$key" in
        "" | \#*) ;;
        IDENTITY_SHA1) identity=$value ;;
        TEAM) team=$value ;;
        KEYCHAIN) keychain=$value ;;
        NOTARY_PROFILE) notary_profile=$value ;;
        *) fail "unknown line in the settings file; it must hold no password" ;;
    esac
done < "$settings"
[[ "$identity" =~ ^[A-F0-9]{40}$ ]] || fail "IDENTITY_SHA1 must be the 40 characters of the certificate's SHA-1"
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "TEAM must be the 10 characters of the team id"
[[ "$notary_profile" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail "NOTARY_PROFILE is missing or not valid"
[[ "$keychain" = /*.keychain-db ]] && [ -f "$keychain" ] || fail "KEYCHAIN must be the full path of a .keychain-db file"
[ "$(basename "$keychain")" != login.keychain-db ] || fail "use a separate keychain, not the login keychain"
echo "ok"

step "Tag and commit"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]] || fail "the tag must look like v1.2.3 or v1.2.3-rc.1"
[ -z "$(git status --porcelain --untracked-files=all --ignored)" ] ||
    fail "this copy has changed or extra files; use a fresh clone of the tag"
# Sahip bilerek burada sabit: etiketteki ayar dosyası denetimi başka bir depoya çeviremesin. İkisi
# ayrışırsa `release_info.py` durdurur.
# The owner is pinned here on purpose: the settings file of a tag cannot point the checks at another
# repository. `release_info.py` stops if the two differ.
repository="$OWNER/$(python3 -I scripts/release_info.py | sed -n 's/^slug=//p')"
url="https://github.com/$repository"
# Yerel etiket değil, GitHub'daki etiket ve `main` esastır / The tag and `main` on GitHub count, not local ones
remote_tag=$(git -c credential.helper= ls-remote "$url" "refs/tags/$tag" "refs/tags/$tag^{}" | tail -1 | cut -f1)
[ -n "$remote_tag" ] || fail "tag $tag is not on GitHub"
[ "$remote_tag" = "$(git rev-parse HEAD)" ] || fail "this copy is not at the commit of tag $tag on GitHub"
git -c credential.helper= fetch --quiet --no-tags "$url" refs/heads/main
main=$(git rev-parse FETCH_HEAD)
facts=$(python3 -I scripts/release_info.py --tag "$tag" --repository "$repository" --main "$main")
fact() { printf '%s\n' "$facts" | sed -n "s/^$1=//p"; }
commit=$(git rev-parse HEAD)
name=$(fact name)
unsigned=$(fact unsigned_archive)
signed=$(fact signed_archive)
echo "$tag is commit $commit, on main"

# Tam bir release, taslak ve henüz imzalı dosyasız olmalı
# There must be exactly one release: a draft, without the signed file so far
check_draft() {
    local releases assets
    releases=$(gh api --paginate "repos/$repository/releases?per_page=100" \
        --jq ".[] | select(.tag_name == \"$tag\") | \"\(.draft) \(.id)\"")
    [[ "$releases" =~ ^true\ [0-9]+$ ]] || fail "there must be exactly one release for $tag, and it must be a draft"
    assets=$(gh api "repos/$repository/releases/${releases#true }" --jq '.assets[].name')
    if printf '%s\n' "$assets" | grep -Fxq "$signed"; then
        fail "the draft already has $signed; delete it there first if you want to sign again"
    fi
}

step "Unsigned build"
work=$(mktemp -d)
check_draft
gh release download "$tag" --repo "$repository" --pattern "$unsigned" --dir "$work"
archive="$work/$unsigned"
[ -f "$archive" ] || fail "the draft has no $unsigned"
# Kanıt: dosya, bu deponun release.yml'inin bu etiket ve commit'teki koşusundan geldi. Derlemenin GitHub'ın
# makinesinde yapıldığını kanıt değil, o iş akışının kendi denetimi sağlar.
# Proof: the file came from a run of release.yml of this repository at this tag and commit. That the build ran
# on a machine of GitHub is not in the attestation; the workflow itself checks it.
gh attestation verify "$archive" --repo "$repository" \
    --cert-identity "$url/.github/workflows/release.yml@refs/tags/$tag" \
    --source-ref "refs/tags/$tag" --source-digest "$commit" --deny-self-hosted-runners > /dev/null ||
    fail "the attestation does not match"
echo "attestation ok: $repository, release.yml, $tag"

ditto -x -k "$archive" "$work/app"
app="$work/app/$name.app"
[ "$(ls -A "$work/app")" = "$name.app" ] || fail "the archive must hold $name.app and nothing else"
[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "$(fact bundle_id)" ] ||
    fail "the app has another identifier"
[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$(fact app_version)" ] ||
    fail "the app has another version"
python3 -I scripts/code_order.py "$app" > "$work/order"
while IFS= read -r -d '' item; do
    # Yetkiler imzada sessizce kaybolmasın: bugün hiç yok / Entitlements must not get lost in silence: there are none today
    codesign --display --entitlements - --xml "$item" > "$work/entitlements" 2> /dev/null ||
        fail "code without a signature from the build: ${item#"$work/app/"}"
    [ ! -s "$work/entitlements" ] || fail "entitlements this script does not know: ${item#"$work/app/"}"
done < "$work/order"
# Yalnızca bilinen dosyalar imzalanır: fazladan bir program Developer ID imzası alamaz
# Only known files are signed: an extra program cannot get a Developer ID signature
python3 -I scripts/check_bundle.py "$app" || fail "the bundle is not as expected"

step "Review"
# Bu bir hatırlatmadır: betiğin kendisi de incelenen kodun parçasıdır. Asıl inceleme, betik çalıştırılmadan
# önce elle yapılır (docs/releasing.md).
# This is a reminder: the script is itself part of the code under review. The review proper is done by hand,
# before the script is run (docs/releasing.md).
# Başlangıç, bu Mac'te en son imzalanan commit'tir; GitHub'daki etiketler sahipten habersiz atılmış olabilir
# The start is the last commit signed on this Mac; tags on GitHub may exist without the owner's knowledge
base=""
distance=""
if [ -f "$signed_record" ]; then
    while read -r recorded_tag recorded_commit; do
        [[ "$recorded_commit" =~ ^[0-9a-f]{40}$ ]] || continue
        git merge-base --is-ancestor "$recorded_commit" HEAD 2> /dev/null || continue
        ahead=$(git rev-list --count "$recorded_commit..HEAD")
        if [ -z "$distance" ] || [ "$ahead" -lt "$distance" ]; then
            base=$recorded_commit distance=$ahead base_tag=$recorded_tag
        fi
    done < "$signed_record"
fi
if [ -n "$base" ]; then
    echo "Last release signed on this Mac: $base_tag, commit $base"
    echo "Commits since then: $distance"
else
    echo "No earlier release was signed on this Mac, so the whole source is new."
    base=$(git hash-object -t tree /dev/null)
fi
git diff --no-ext-diff --shortstat "$base" HEAD
hidden=$(git diff --no-ext-diff --numstat "$base" HEAD | sed -n $'s/^-\t-\t//p')
[ -z "$hidden" ] || printf 'Files a diff does not show; open them one by one:\n%s\n' "$hidden"
echo "This is what you should have read BEFORE starting this script:"
# `less -+R` kaçış dizilerini gösterir; renkle gizlenen satır kalmaz
# `less -+R` shows escape sequences, so no line can hide behind a colour
echo "    git -c color.ui=never -c core.pager='less -+R' diff --no-ext-diff --no-textconv $base HEAD"
echo "Close every coding agent and every program you do not need before you go on."
confirm "If you have read ALL of it, type the tag ($tag):" "$tag"

step "Signing"
echo "macOS asks for the keychain password. When it asks about codesign, choose Allow, never Always Allow."
# Önce kilitlenir ki parola her seferinde sorulsun / Locked first, so that the password is asked every time
security lock-keychain "$keychain"
extend_search_list
open_keychain
while IFS= read -r -d '' item; do
    echo "signing ${item#"$work/app/"}"
    codesign --force --sign "$identity" --keychain "$keychain" --options runtime --timestamp \
        --preserve-metadata=identifier "$item"
done < "$work/order"
codesign --verify --deep --strict "$app"
# İmzalamanın işi bitti; karşılaştırma sürerken zincir kapalı durur
# Signing is done with the keychain; it is closed while the comparison runs
lock_keychain
stop_on_signals

# Fark, Apple'ın turundan sonra değil önce görülür / A difference shows before the round with Apple, not after it
step "Comparison with the attested build"
pack() { ditto -c -k --norsrc --noextattr --keepParent "$app" "$1"; }
pack "$work/submission.zip"
scripts/verify-release.sh "$work/submission.zip" "$archive"

step "Notarization"
echo "macOS asks for the keychain password again."
# Yanlış yazılan tek bir parola, atılan imzayı ve karşılaştırmayı boşa çıkarmasın; Ctrl+C hemen bitirir
# One mistyped password must not throw away the signing and the comparison; Ctrl+C ends it at once
attempt=1
until open_keychain; do
    lock_keychain
    stop_on_signals
    [ "$attempt" -lt 3 ] || fail "the keychain did not open in three attempts; nothing was sent to Apple"
    attempt=$((attempt + 1))
    echo "The keychain did not open. Try again, attempt $attempt of 3."
done
submitted=0
run_waiting xcrun notarytool submit "$work/submission.zip" --output-format json \
    --keychain-profile "$notary_profile" --keychain "$keychain" > "$work/submission.json" || submitted=$?
# Apple çalışırken zincir kapalı durur / The keychain is closed while Apple works
lock_keychain
stop_on_signals
submission=$(json_value "$work/submission.json" id 2> /dev/null || true)
[ "$submitted" -eq 0 ] && [[ "$submission" =~ ^[0-9a-fA-F-]{36}$ ]] ||
    fail "Apple did not take the submission (exit $submitted)"
echo "Submission: $submission"
answered=no
while [ "$answered" = no ]; do
    # Buraya yanlışlıkla yazılan parola ekrana çıkmaz, okunup atılır
    # A password typed here by mistake is not shown, and is thrown away
    printf 'Apple usually answers within 15 minutes. Press Return to ask, type nothing here.\nThe keychain password is asked for after that.\n> '
    IFS= read -rs _ || fail "stopped while waiting for Apple"
    # Günlük ancak iş bitince verilir; yanlış parola da yalnızca yeniden sordurur
    # The log exists only once the work is done; a wrong password just asks again, too
    if open_keychain && run_waiting xcrun notarytool log "$submission" "$work/log.json" \
        --keychain-profile "$notary_profile" --keychain "$keychain" > /dev/null &&
        [ -s "$work/log.json" ]; then
        answered=yes
    fi
    lock_keychain
    stop_on_signals
done

verdict=$(json_value "$work/log.json" status)
issues=$(json_value "$work/log.json" issues)
echo "Apple's answer: $verdict"
if [ "$verdict" != Accepted ] || { [ -n "$issues" ] && [ "$issues" != "[]" ]; }; then
    cat "$work/log.json"
fi
[ "$verdict" = Accepted ] || fail "the app was not notarized"
if [ -n "$issues" ] && [ "$issues" != "[]" ]; then
    confirm "Apple accepted the app with the remarks above. To go on, type: continue" continue
fi

step "Final archive"
xcrun stapler staple "$app"
pack "$work/$signed"
# Denetim, kullanıcıya gidecek ZIP'ten yapılır / The checks run on the ZIP that users will get
scripts/check-signed-zip.sh "$work/$signed" "$team"
ditto -x -k "$work/$signed" "$work/final"
assessment=$(spctl --assess --type execute --verbose=2 "$work/final/$name.app" 2>&1) ||
    fail "Gatekeeper refuses the app: $assessment"
printf '%s\n' "$assessment" | grep -Fxq "source=Notarized Developer ID" ||
    fail "Gatekeeper does not see a notarized app"
echo "Gatekeeper accepts the app."
# İmzalanan, kanıtı doğrulanan derlemenin kendisi mi / Is what was signed the very build that was attested
scripts/verify-release.sh "$work/$signed" "$archive"

step "Upload"
check_draft
digest=$(shasum -a 256 "$work/$signed" | cut -d ' ' -f 1)
gh release upload "$tag" "$work/$signed" --repo "$repository"
printf '%s %s\n' "$tag" "$commit" >> "$signed_record"
echo
echo "$signed is in the draft. Nothing was published."
echo "SHA-256: $digest"
echo "Compare this with the value on the release page, then publish the release there yourself:"
echo "    $url/releases"
