#!/bin/sh
# Builds MorningDashboard.app, runs the self-test, installs to ~/Applications.
set -eu
cd "$(dirname "$0")"

APP=build/MorningDashboard.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
xcrun swiftc -O -parse-as-library -o "$APP/Contents/MacOS/MorningDashboard" Sources/*.swift
cp Info.plist "$APP/Contents/"
codesign --force -s - "$APP"
"$APP/Contents/MacOS/MorningDashboard" --selftest

mkdir -p ~/Applications
rm -rf ~/Applications/MorningDashboard.app
cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/MorningDashboard.app"
