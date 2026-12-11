#!/bin/sh
# Runs after `xcodegen generate` (postGenCommand in project.yml).
# XcodeGen writes the StoreKit configuration only into the scheme's LaunchAction.
# Copy that reference into the TestAction so UI tests see the same local products.
set -e
cd "$(dirname "$0")/.."
SCHEME="Curio.xcodeproj/xcshareddata/xcschemes/Curio.xcscheme"
[ -f "$SCHEME" ] || { echo "postgen: no scheme at $SCHEME" >&2; exit 1; }
/usr/bin/perl -0pi -e '
  my ($ref) = /(<StoreKitConfigurationFileReference[^>]*>\s*<\/StoreKitConfigurationFileReference>)/s;
  die "postgen: no StoreKit reference in LaunchAction\n" unless $ref;
  # Xcode only reads it as the last child of TestAction (same place it sits in LaunchAction).
  my ($test) = /(<TestAction\b.*?<\/TestAction>)/s;
  if ($test !~ /StoreKitConfigurationFileReference/) {
    s/(<TestAction\b.*?)(\n\s*<\/TestAction>)/$1\n      $ref$2/s;
  }
' "$SCHEME"
grep -c "StoreKitConfigurationFileReference" "$SCHEME" | xargs -I{} echo "postgen: StoreKit refs in scheme = {} (expect 4: open+close × 2)"
