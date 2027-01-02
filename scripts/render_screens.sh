#!/bin/sh
# Ekranları uydurma veriyle pencere göstermeden çizer ve listenin süresini ölçer.
# Draws the screens from made-up data without showing a window, and times the list.
#
#   make build && scripts/render_screens.sh <output folder> [pictures|timing|clicks]
#
# `clicks` tıklar ve tuşlara basar: gerçek olay yolu, menü çubuğu ve erişilebilirlik ağacı
# `clicks` clicks and presses keys: the real event path, the menu bar and the accessibility tree
#
# Ekran görüntüsü almaz, hiçbir dosyayı taramaz ve izin istemez.
# Takes no screenshot, scans no files and asks for no permission.
set -eu
[ $# -ge 1 ] || { echo "usage: $0 <output folder> [pictures|timing|clicks]" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
output=$(mkdir -p "$1" && cd "$1" && pwd)
mode=${2:-pictures}
products="$root/build/DerivedData/Build/Products/Release"
bundle="$root/build/render/RenderScreens.app"
[ -f "$products/BrowseCore.o" ] || { echo "run 'make build' first" >&2; exit 1; }

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
xcrun xcstringstool compile "$root/App/Localizable.xcstrings" \
    --output-directory "$bundle/Contents/Resources"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>RenderScreens</string>
<key>CFBundleIdentifier</key><string>io.github.wo1fi3ms.disk-usage-app.render-screens</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>tr</string></array>
<key>LSBackgroundOnly</key><true/>
</dict></plist>
PLIST

# Uygulamanın `@main` dosyası dışındaki her kaynağı / Every source of the app but its `@main`
sources=$(find "$root/App" -name '*.swift' ! -name DiskUsageApp.swift)
# shellcheck disable=SC2086
xcrun swiftc -O -swift-version 6 -parse-as-library -package-name core -D UPDATE_CHECK \
    -target "$(uname -m)-apple-macos15.0" -I "$products" \
    -o "$bundle/Contents/MacOS/RenderScreens" \
    $sources "$root"/scripts/render/*.swift \
    "$products"/BrowseCore.o "$products"/ChartLayout.o "$products"/FileAccess.o \
    "$products"/LeasedAccess.o \
    "$products"/ScanCore.o "$products"/TrashCore.o "$products"/UpdateCheck.o "$products"/VolumeInfo.o

run() {
    "$bundle/Contents/MacOS/RenderScreens" "$mode" "$output" "$1" \
        -AppleLanguages "($1)" -AppleLocale "$2"
}
if [ "$mode" = clicks ]; then
    run en en_US
    # Menü çubuğu olan bir uygulama ister; kendi sürecinde / Needs an app with a menu bar, so a
    # process of its own
    mode=keys
    run en en_US
elif [ "$mode" != pictures ]; then
    run en en_US
else
    run en en_US
    run tr tr_TR
fi
