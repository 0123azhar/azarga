#!/usr/bin/env bash
# Connect the Apple Developer account once (verifies the App Store Connect API key, stores it for all release scripts). Usage: apple_auth <issuer-id> [AuthKey_X.p8] [team-id] | status
. "$(dirname "$0")/_lib.sh"
ENVF="${GAME_STUDIO_HOME:-$HOME/.game-studio}/apple.env"; KD="$HOME/.appstoreconnect/private_keys"
verify() { # key-id issuer key-path -> prints app count, or the reason Apple refused
python3 - "$1" "$2" "$3" <<'PY'
import base64, json, subprocess, sys, time, urllib.request, urllib.error
kid, iss, key = sys.argv[1:4]
b = lambda d: base64.urlsafe_b64encode(d).rstrip(b"=").decode()
msg = b(json.dumps({"alg": "ES256", "kid": kid, "typ": "JWT"}).encode()) + "." + b(json.dumps(
    {"iss": iss, "iat": int(time.time()), "exp": int(time.time()) + 600, "aud": "appstoreconnect-v1"}).encode())
p = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key], input=msg.encode(), capture_output=True)
if p.returncode: sys.exit("not a valid .p8 key: " + p.stderr.decode().strip()[:200])
d = p.stdout; i = 2 + (d[1] & 0x7F if d[1] & 0x80 else 0); out = b""          # DER signature -> raw r||s
for _ in range(2):
    n = d[i + 1]; out += d[i + 2:i + 2 + n].lstrip(b"\0").rjust(32, b"\0"); i += 2 + n
req = urllib.request.Request("https://api.appstoreconnect.apple.com/v1/apps?limit=200&fields%5Bapps%5D=bundleId",
                             headers={"Authorization": "Bearer " + msg + "." + b(out)})
try: print(len(json.load(urllib.request.urlopen(req, timeout=30))["data"]))
except urllib.error.HTTPError as e: sys.exit("Apple refused the key (%d): check issuer id, key not revoked, agreements accepted" % e.code)
except Exception as e: sys.exit("could not reach App Store Connect: %s" % e)
PY
}
if [ "${1:-}" = status ]; then
  [ -n "${ASC_KEY_ID:-}" ] && [ -f "${ASC_KEY_PATH:-}" ] || { echo "APPLE AUTH FAIL (not connected) -> gs run apple_auth <issuer-id>"; exit 1; }
  N="$(verify "$ASC_KEY_ID" "${ASC_ISSUER_ID:-}" "$ASC_KEY_PATH" 2>&1)" || { echo "APPLE AUTH FAIL ($N)"; exit 1; }
  echo "APPLE AUTH OK key $ASC_KEY_ID team ${APPLE_TEAM_ID:-unknown}, $N app(s) visible"; exit 0
fi
ISS="${1:?usage: apple_auth <issuer-id> [AuthKey_X.p8] [team-id] | status}"
KEY="${2:-$(ls -t "$HOME"/Downloads/AuthKey_*.p8 "$KD"/AuthKey_*.p8 2>/dev/null | head -1)}"
[ -f "$KEY" ] || { echo "APPLE AUTH FAIL (no AuthKey_*.p8 in ~/Downloads; pass its path)"; exit 1; }
ID="$(basename "$KEY" .p8)"; ID="${ID#AuthKey_}"
TEAM="${3:-$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p')}"
N="$(verify "$ID" "$ISS" "$KEY" 2>&1)" || { echo "APPLE AUTH FAIL ($N)"; exit 1; }
mkdir -p "$KD" "$(dirname "$ENVF")"; chmod 700 "$KD"
[ "$KEY" -ef "$KD/AuthKey_$ID.p8" ] || cp "$KEY" "$KD/AuthKey_$ID.p8"; chmod 600 "$KD/AuthKey_$ID.p8"
( umask 077; { echo "ASC_KEY_ID=$ID"; echo "ASC_ISSUER_ID=$ISS"; echo "ASC_KEY_PATH=$KD/AuthKey_$ID.p8"; [ -n "$TEAM" ] && echo "APPLE_TEAM_ID=$TEAM"; } >"$ENVF" )
echo "APPLE AUTH OK key $ID team ${TEAM:-unknown (pass team-id as 3rd argument)}, $N app(s) visible; saved for gs scripts and the Studio app"
