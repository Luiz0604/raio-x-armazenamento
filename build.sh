#!/bin/zsh
# Compila e monta "Raio-X Armazenamento.app" ao lado deste script.
set -e
cd "$(dirname "$0")"
NAME="Raio-X Armazenamento"
APP="$NAME.app"
DEV=$(xcode-select -p 2>/dev/null) || { echo "Falta instalar as ferramentas da Apple. Rode: xcode-select --install"; exit 1 }
# Sem o Xcode, o SDK do macOS 27 não traz as macros do SwiftUI. O do 26, que vem junto, não precisa delas.
SDK=()
[[ "$DEV" == */CommandLineTools* && -d "$DEV/SDKs/MacOSX26.sdk" ]] && SDK=(-sdk "$DEV/SDKs/MacOSX26.sdk")
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/$APP/Contents/MacOS" "$TMP/$APP/Contents/Resources"
swiftc $SDK -O -wmo -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o "$TMP/$APP/Contents/MacOS/$NAME" &
SWIFT=$!
swift icone.swift "$TMP/icon.iconset" && iconutil -c icns "$TMP/icon.iconset" -o "$TMP/$APP/Contents/Resources/icon.icns"
wait $SWIFT
strip -x "$TMP/$APP/Contents/MacOS/$NAME"
cat > "$TMP/$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Raio-X Armazenamento</string>
<key>CFBundleDisplayName</key><string>Raio-X Armazenamento</string>
<key>CFBundleExecutable</key><string>Raio-X Armazenamento</string>
<key>CFBundleIdentifier</key><string>local.raiox.mac</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>CFBundleDevelopmentRegion</key><string>pt-BR</string>
<key>CFBundleLocalizations</key><array><string>pt-BR</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDesktopFolderUsageDescription</key><string>Para medir o espaço usado pela Mesa.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Para medir o espaço usado por Documentos.</string>
<key>NSDownloadsFolderUsageDescription</key><string>Para medir o espaço usado por Downloads.</string>
<key>NSRemovableVolumesUsageDescription</key><string>Para medir o espaço usado em discos externos.</string>
<key>NSNetworkVolumesUsageDescription</key><string>Para medir o espaço usado em discos de rede.</string>
</dict></plist>
P
codesign --force -s - "$TMP/$APP"
[ -d "$APP" ] && rm -rf "$APP"
mv "$TMP/$APP" "$APP"
echo "Pronto: $PWD/$APP"
