#!/bin/bash
# Yardımcının launchd listesini derleme ayarlarından yazar; Xcode derlerken çağırır. Adların hepsi uygulamanın
# paket kimliğinden türer (Config/App.xcconfig), bu yüzden listenin elle yazılmış bir hâli yoktur.
# `RunAtLoad` ve `KeepAlive` bilerek yoktur: yardımcı yalnızca istenince başlar.
#
# Writes the helper's launchd list from the build settings; Xcode calls it while building. Every name is derived
# from the app's bundle identifier (Config/App.xcconfig), so there is no list written by hand.
# `RunAtLoad` and `KeepAlive` are left out on purpose: the helper starts only when it is asked for.
set -euo pipefail

output=$SCRIPT_OUTPUT_FILE_0
rm -f "$output"
# Mağaza derlemesinde yönetici taraması yoktur / A store build has no administrator scan
case "$ADMIN_SCAN" in
    YES) ;;
    NO) exit 0 ;;
    *) echo "error: ADMIN_SCAN must be YES or NO" >&2; exit 1 ;;
esac

app=$PRODUCT_BUNDLE_IDENTIFIER
label="$app.helper"
[ "$(basename "$output")" = "$label.plist" ] || { echo "error: unexpected name of the launchd list" >&2; exit 1; }
cat > "$output" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AssociatedBundleIdentifiers</key>
	<string>$app</string>
	<key>BundleProgram</key>
	<string>Contents/MacOS/${PRODUCT_NAME}Helper</string>
	<key>Label</key>
	<string>$label</string>
	<key>MachServices</key>
	<dict>
		<key>$label</key>
		<true/>
	</dict>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
PLIST
