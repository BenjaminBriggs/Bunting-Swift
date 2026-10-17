#!/usr/bin/env bash
# Generates ExampleLocal's BuntingConfig.plist from a locally running bunting-admin
# stack. Reads the app's trusted signing keys straight from the admin's dockerized
# Postgres (the bootstrap API requires an OIDC session, so it is not scriptable),
# and points the endpoint at the admin's public MinIO bucket. The iOS simulator
# shares the Mac's localhost, so the default host just works.
#
# Usage: scripts/local-bootstrap.sh [app-identifier] [host] [output]
#   app-identifier  default: local-demo (create it in the admin dashboard first)
#   host            default: localhost (use your machine's IP for a physical device)
#   output          default: ExampleLocal/BuntingExampleLocal/BuntingConfig.plist
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:-local-demo}"
HOST="${2:-localhost}"
OUT="${3:-ExampleLocal/BuntingExampleLocal/BuntingConfig.plist}"

if ! docker ps --format '{{.Names}}' | grep -q '^bunting-postgres$'; then
  echo "error: bunting-postgres is not running — start the admin stack first (make setup && make dev in bunting-admin)" >&2
  exit 1
fi

# Every key the app trusts (active and standby), active first, exactly like the
# admin's bootstrap download.
KEYS=$(docker exec bunting-postgres psql -U admin -d bunting_admin -t -A -c \
  "select coalesce(json_agg(json_build_object('kid', sk.kid, 'pem', sk.public_key)
                            order by sk.status = 'active' desc, sk.created_at), '[]'::json)
   from signing_keys sk join apps a on a.id = sk.app_id
   where a.identifier = '$APP' and sk.status <> 'retired'")

if [ -z "$KEYS" ] || [ "$KEYS" = "[]" ]; then
  echo "error: no signing keys for app '$APP' — create the app in the admin dashboard (http://localhost:3000) first" >&2
  exit 1
fi

KEYS_JSON="$KEYS" APP="$APP" HOST="$HOST" OUT="$OUT" python3 - <<'PY'
import json, os, plistlib

keys = json.loads(os.environ["KEYS_JSON"])
document = {
    "endpoint_url": f"http://{os.environ['HOST']}:9000/bunting-configs/{os.environ['APP']}/config.json",
    "public_keys": keys,
    "fetch_policy": {"min_interval_seconds": 0, "hard_ttl_days": 7},
}
with open(os.environ["OUT"], "wb") as f:
    plistlib.dump(document, f)
PY

echo "wrote $OUT (app: $APP, endpoint host: $HOST)"
