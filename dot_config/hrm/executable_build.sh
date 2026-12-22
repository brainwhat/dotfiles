#!/bin/sh
# Build hrm into ~/Applications/hrm.app and restart its launch agent.
#   build.sh       build, sign, restart
#   build.sh test  run the decision-logic tests only
#   build.sh secure-input
#                  build ~/.local/bin/hrm-secure-input and restart its agent;
#                  leaves hrm and its grants alone
#
# The app is signed ad hoc, so macOS ties Accessibility and Input Monitoring to
# this exact build. After a rebuild, turn hrm off and on again in
# System Settings > Privacy & Security > Accessibility and Input Monitoring.
set -eu

src="$HOME/.config/hrm/hrm.swift"
app="$HOME/Applications/hrm.app"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ "${1:-}" = test ]; then
    swiftc -swift-version 5 -D TEST -o "$work/hrm-test" "$src"
    "$work/hrm-test"
    exit
fi

if [ "${1:-}" = secure-input ]; then
    bin="$HOME/.local/bin/hrm-secure-input"
    swiftc -O -swift-version 5 -o "$work/hrm-secure-input" "$HOME/.config/hrm/secure-input.swift"
    mkdir -p "$HOME/.local/bin"
    install -m 755 "$work/hrm-secure-input" "$bin"
    if launchctl print "gui/$(id -u)/local.hrm-secure-input" >/dev/null 2>&1; then
        launchctl kickstart -k "gui/$(id -u)/local.hrm-secure-input"
    fi
    echo "built $bin"
    exit
fi

swiftc -O -swift-version 5 -o "$work/hrm" "$src"

mkdir -p "$app/Contents/MacOS"
cat >"$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>hrm</string>
    <key>CFBundleIdentifier</key>
    <string>local.hrm</string>
    <key>CFBundleName</key>
    <string>hrm</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF
install -m 755 "$work/hrm" "$app/Contents/MacOS/hrm"
codesign --force --sign - --identifier local.hrm "$app"

if launchctl print "gui/$(id -u)/local.hrm" >/dev/null 2>&1; then
    launchctl kickstart -k "gui/$(id -u)/local.hrm"
fi
echo "built $app"
