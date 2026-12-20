#!/usr/bin/env bash
# Hide the site behind a secret link. Typing cashfra.com gets "404 Not Found";
# opening the secret link once lets that browser in, and it stays in.
#
#     sudo bash /opt/cashfra/deploy/vps-protect.sh          # turn on (or show the link again)
#     sudo bash /opt/cashfra/deploy/vps-protect.sh --new    # new link: every device is locked out
#     sudo bash /opt/cashfra/deploy/vps-protect.sh --off    # open the site to everyone again
#
# How it works: the link is https://cashfra.com/k/<random key>. Opening it sets
# a cookie holding the key (Secure, HttpOnly, ~400 days — the most Chrome
# keeps) and redirects to /. Every request without that cookie gets a 404.
# An installed app shares the browser's cookies, so it keeps working. When a
# cookie runs out or the browser's data is cleared, open the link again.
#
# What stays open, and why:
#   /sync                 has its own key and a 20-guesses-an-hour limit; a
#                         404 here would read as "can't reach the server".
#   manifest.json, icons, favicon.ico, robots.txt
#                         Chrome fetches the manifest and its icons without
#                         cookies, so hiding them breaks "Add to Home screen".
#                         None of them says anything about the ledger.
#   /.well-known/         certbot renewals.
#
# Needs deploy/vps-setup.sh to have run first. Safe to re-run.
set -euo pipefail

SITE=/etc/nginx/sites-available/cashfra
MAP=/etc/nginx/conf.d/cashfra-gate.conf
SNIP=/etc/nginx/snippets/cashfra-gate.conf
KEYFILE=/etc/nginx/cashfra-secret
LINE='include snippets/cashfra-gate.conf;'

[ "$(id -u)" = 0 ] || { echo "run this with sudo" >&2; exit 1; }
[ -f "$SITE" ] || { echo "$SITE is missing — run deploy/vps-setup.sh first" >&2; exit 1; }

BAK="$SITE.bak.$(date +%s)"
cp "$SITE" "$BAK"
reload() {
  if ! nginx -t; then
    echo "!!  nginx rejected the config — restoring the previous site file" >&2
    cp "$BAK" "$SITE"; rm -f "$MAP"; nginx -t && systemctl reload nginx
    exit 1
  fi
  systemctl reload nginx
}

# an earlier version of this script used a password box; take it out
sed -i '/include snippets\/cashfra-auth\.conf;/d' "$SITE"
rm -f /etc/nginx/snippets/cashfra-auth.conf /etc/nginx/conf.d/cashfra-auth-map.conf

# ── off ─────────────────────────────────────────────────────────────────────
if [ "${1:-}" = "--off" ]; then
  sed -i '/include snippets\/cashfra-gate\.conf;/d' "$SITE"
  rm -f "$MAP" "$SNIP"
  reload
  echo "==> the site is open to everyone again ($KEYFILE kept for next time)"
  exit 0
fi

# ── the key: kept across runs, so the link does not change unless asked ────
if [ "${1:-}" = "--new" ] || [ ! -s "$KEYFILE" ]; then
  [ "${1:-}" = "--new" ] && echo "==> making a new link — every device must open it again"
  ( umask 077; openssl rand -hex 16 > "$KEYFILE" )
fi
KEY=$(tr -dc 'a-f0-9' < "$KEYFILE")
[ ${#KEY} -eq 32 ] || { echo "!!  $KEYFILE does not hold a 32-hex key" >&2; exit 1; }

# ── who may in (http context, so conf.d; root-only, it holds the key) ──────
( umask 077; cat > "$MAP" <<EOF
# Cashfra: secret-link gate. Written by deploy/vps-protect.sh.
map \$cookie_cashfra_key \$cashfra_has_key {
    default 0;
    "$KEY"  1;
}
map \$uri \$cashfra_public {
    default            0;
    /k/$KEY            1;
    /sync              1;
    /manifest.json     1;
    /favicon.ico       1;
    /robots.txt        1;
    ~^/icons/          1;
    ~^/\\.well-known/   1;
}
map "\$cashfra_has_key\$cashfra_public" \$cashfra_hide {
    default 1;
    ~1      0;
}
EOF
)

install -d -m 755 /etc/nginx/snippets
( umask 077; cat > "$SNIP" <<EOF
# Cashfra: secret-link gate. Written by deploy/vps-protect.sh.
if (\$cashfra_hide) { return 404; }
location = /k/$KEY {
    add_header Set-Cookie "cashfra_key=$KEY; Path=/; Max-Age=34560000; Secure; HttpOnly; SameSite=Lax" always;
    add_header Cache-Control "no-store" always;
    add_header Referrer-Policy "no-referrer" always;
    return 302 /;
}
EOF
)

# ── hook it into every server block that serves the app (http and, after ──
#    certbot, https) — they are the ones with a root line
if ! grep -qF "$LINE" "$SITE"; then
  awk -v line="    $LINE" '{ print } /^[[:space:]]*root[[:space:]]/ { print line }' \
      "$SITE" > "$SITE.new" && mv "$SITE.new" "$SITE"
  grep -qF "$LINE" "$SITE" || { echo "!!  no 'root' line found in $SITE — nothing hooked in" >&2; cp "$BAK" "$SITE"; exit 1; }
fi
reload

# ── did it work? ────────────────────────────────────────────────────────────
DOMAIN=$(awk '/server_name/ { gsub(";",""); print $2; exit }' "$SITE")
BASE=${CASHFRA_CHECK_BASE:-https://$DOMAIN}
say() { printf '    %-30s %s\n' "$1" "$2"; }
get() { curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "$@" 2>/dev/null || echo 000; }
echo
echo "==> checking $BASE"
c=$(get "$BASE/");                               say "typed in, no link"  "$c$([ "$c" = 404 ] && echo '  ok, hidden' || echo '  EXPECTED 404')"
c=$(get "$BASE/k/$KEY");                         say "the secret link"    "$c$([ "$c" = 302 ] && echo '  ok, lets in' || echo '  EXPECTED 302')"
c=$(get -b "cashfra_key=$KEY" "$BASE/");         say "after the link"     "$c$([ "$c" = 200 ] && echo '  ok' || echo '  EXPECTED 200')"
c=$(get "$BASE/manifest.json");                  say "manifest (install)" "$c$([ "$c" = 200 ] && echo '  ok' || echo '  EXPECTED 200')"
echo
echo "    Your secret link — open it once on each phone and laptop, keep it private:"
echo
echo "        https://$DOMAIN/k/$KEY"
echo
echo "    Show it again: run this again.   New link: --new.   Open to all: --off"
