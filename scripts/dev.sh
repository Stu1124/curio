#!/usr/bin/env bash
# Curio local dev.
#   scripts/dev.sh             API + build, install and launch the app on the simulator
#   scripts/dev.sh --api-only  just the API on http://0.0.0.0:8787
#
# Writes services/api/.dev.vars from KeyPocket (never printed), adds dev-only
# flags, then runs `wrangler dev` with local simulation of KV and Durable Objects.
# Nothing is deployed and no Cloudflare login is needed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
API="$ROOT/services/api"
VARS="$API/.dev.vars"
KEYPOCKET="${KEYPOCKET:-$HOME/.local/bin/keypocket}"
KEY_ID="${CURIO_KEY_ID:-anthropic-key}"

API_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --api-only) API_ONLY=1 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

# .dev.vars must never be committed.
if ! git -C "$ROOT" check-ignore -q "$VARS"; then
  echo "refusing to continue: $VARS is not gitignored" >&2
  exit 1
fi

# ---- secrets -----------------------------------------------------------------
# keypocket refuses to overwrite, so start from a clean file each time.
rm -f "$VARS"
"$KEYPOCKET" export "$KEY_ID" --file "$VARS" >/dev/null
chmod 600 "$VARS"
if ! cut -d= -f1 "$VARS" | grep -qx "ANTHROPIC_API_KEY"; then
  echo "KeyPocket export did not produce ANTHROPIC_API_KEY (key id: $KEY_ID)" >&2
  rm -f "$VARS"
  exit 1
fi
cat >> "$VARS" <<'EOF'
ALLOW_UNVERIFIED_ENTITLEMENTS=true
ALLOW_DEBUG_TIER=true
EOF
echo "wrote $(basename "$VARS") with: $(cut -d= -f1 "$VARS" | tr '\n' ' ')"

# ---- API -----------------------------------------------------------------------
cd "$API"
if [ ! -d node_modules ]; then npm install; fi

if [ "$API_ONLY" = 1 ]; then
  exec npx wrangler dev --port 8787 --ip 0.0.0.0
fi

npx wrangler dev --port 8787 --ip 0.0.0.0 &
WRANGLER_PID=$!
trap 'kill "$WRANGLER_PID" 2>/dev/null || true' EXIT INT TERM

# ---- iOS app -----------------------------------------------------------------------
# Generates the project, builds Debug, installs and launches Curio on the simulator.
# The simulator shares the Mac's network, so the Debug build's http://localhost:8787 reaches
# the wrangler above. Default DerivedData only: never pass -derivedDataPath inside
# ~/Documents (simulator UI tests hang on TCC).
IOS="$ROOT/apps/ios"
SIM="${CURIO_SIM:-F64F063A-68F8-4471-BD0F-EDFF726A3E26}"   # iPhone 18 Pro
BUNDLE_ID="com.aristu.curio"

(cd "$IOS" && xcodegen generate --quiet)
xcrun simctl boot "$SIM" 2>/dev/null || true   # already booted is fine
# Show the device window when Simulator.app is installed; without it the simulator runs headless.
open -b com.apple.iphonesimulator --args -CurrentDeviceUDID "$SIM" 2>/dev/null \
  || echo "Simulator.app not found; the simulator runs headless (screenshots: xcrun simctl io $SIM screenshot out.png)"
xcrun simctl bootstatus "$SIM" -b >/dev/null

echo "building Curio (Debug) for $SIM…"
xcodebuild build -project "$IOS/Curio.xcodeproj" -scheme Curio -configuration Debug \
  -destination "id=$SIM" -quiet
PRODUCTS="$(xcodebuild -project "$IOS/Curio.xcodeproj" -scheme Curio -configuration Debug \
  -destination "id=$SIM" -showBuildSettings 2>/dev/null | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')"
xcrun simctl install "$SIM" "$PRODUCTS/Curio.app"

# Launch once the API answers, so the first account call succeeds.
for _ in $(seq 1 60); do
  curl -fsS http://localhost:8787/health >/dev/null 2>&1 && break
  sleep 1
done
xcrun simctl launch --terminate-running-process "$SIM" "$BUNDLE_ID" >/dev/null
echo "Curio is running on the simulator; API on http://localhost:8787 (Ctrl-C stops both)"
# ------------------------------------------------------------------------------

wait "$WRANGLER_PID"
