#!/usr/bin/env bash
# Asks Apple for the Mac app's development provisioning profile with iCloud key-value
# storage (the shared groups). Needed once, and again when it expires. SwiftPM can't do
# this, so a throwaway Xcode project does. Xcode must be signed in (Settings > Accounts).
# A Developer ID release needs a Developer ID profile instead, made at
# developer.apple.com and opened once in Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="$(mktemp -d)"; trap 'rm -rf "$DIR"' EXIT
sed 's/__TEAM__/$(TeamIdentifierPrefix)/' > "$DIR/app.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.developer.ubiquity-kvstore-identifier</key><string>__TEAM__com.pluginslab.smartterminal</string></dict></plist>
PLIST
echo 'print("profile")' > "$DIR/main.swift"
cat > "$DIR/project.yml" <<'YML'
name: Profile
targets:
  Profile:
    type: application
    platform: macOS
    deploymentTarget: "26.0"
    sources: [main.swift]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.pluginslab.smartterminal
        GENERATE_INFOPLIST_FILE: YES
        CODE_SIGN_ENTITLEMENTS: app.entitlements
        CODE_SIGN_STYLE: Automatic
        DEVELOPMENT_TEAM: MUDZ38WC7Q
YML
(cd "$DIR" && xcodegen -q && xcodebuild -project Profile.xcodeproj -target Profile -allowProvisioningUpdates \
    SYMROOT="$DIR/b" OBJROOT="$DIR/o" build 2>&1 | grep -E 'error:|BUILD' | sort -u)
