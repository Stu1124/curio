#!/usr/bin/env bash
# Curio local dev.
#   scripts/dev.sh             API (+ iOS app, once that section is filled in)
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

# ---- iOS app (TODO: owned by the iOS side) ------------------------------------
# Build, install and launch Curio on the simulator here, pointing it at
# http://<this Mac's LAN IP>:8787. Sim: iPhone 18 Pro F64F063A-68F8-4471-BD0F-EDFF726A3E26.
# Never pass -derivedDataPath inside ~/Documents (TCC hang).
# ------------------------------------------------------------------------------

wait "$WRANGLER_PID"
