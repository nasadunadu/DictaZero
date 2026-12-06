#!/usr/bin/env bash
# Push all sitemap URLs to IndexNow (Bing / Yandex / Seznam / Naver -> powers ChatGPT Search & Copilot)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HOST="dictazero.mykkai.com"
KEY="typezero2026a9f3e7b1c4d8920f6b1a"
KEY_LOC="https://${HOST}/${KEY}.txt"

PAYLOAD="$(python3 - "$ROOT_DIR/site/sitemap.xml" "$HOST" "$KEY" "$KEY_LOC" <<'PY'
import json, sys, xml.etree.ElementTree as ET
tree = ET.parse(sys.argv[1])
ns = {"sm": "http://www.sitemaps.org/schemas/sitemap/0.9"}
urls = [el.text.strip() for el in tree.findall(".//sm:url/sm:loc", ns) if el.text]
print(json.dumps({
    "host": sys.argv[2],
    "key": sys.argv[3],
    "keyLocation": sys.argv[4],
    "urlList": urls,
}, ensure_ascii=False))
PY
)"

HTTP_CODE="$(curl -sS -o /tmp/indexnow_resp.txt -w "%{http_code}" \
  -X POST "https://api.indexnow.org/indexnow" \
  -H "Content-Type: application/json; charset=utf-8" \
  -d "$PAYLOAD")"

echo "==> IndexNow push to api.indexnow.org -> HTTP ${HTTP_CODE}"
if [ "$HTTP_CODE" != "200" ] && [ "$HTTP_CODE" != "202" ]; then
  cat /tmp/indexnow_resp.txt >&2 || true
  exit 1
fi
echo "  ✓ All sitemap URLs submitted to IndexNow."
