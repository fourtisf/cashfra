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
#   sw.js                 a browser that cached the app before the gate went up
#                         must be able to fetch the new worker, because it is
#                         the worker that notices the 404 and drops the cache.
#                         Hidden, an old cached copy would open forever.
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

DOMAIN=${DOMAIN:-$(awk '/server_name/ { gsub(";",""); print $2; exit }' "$SITE")}
[ -n "$DOMAIN" ] || { echo "could not read the domain from $SITE — run with DOMAIN=cashfra.com" >&2; exit 1; }

# Every enabled nginx file whose server_name lists this domain — certbot (or a
# hand edit) may have put the https block in a different file, or in a block
# with no root line, and that block is the one the world actually reaches.
FILES=()
while IFS= read -r f; do
  f=$(readlink -f "$f")
  [ -f "$f" ] || continue
  case " ${FILES[*]} " in *" $f "*) continue;; esac
  grep -qE "^[[:space:]]*server_name[[:space:]].*(^|[[:space:]])(www\.)?${DOMAIN//./\\.}([[:space:];]|$)" "$f" && FILES+=("$f")
done < <(nginx -T 2>/dev/null | sed -n 's/^# configuration file \(.*\):$/\1/p')
[ -f "$SITE" ] && case " ${FILES[*]} " in *" $(readlink -f "$SITE") "*) ;; *) FILES+=("$(readlink -f "$SITE")");; esac

# backups go outside sites-enabled, where nginx would load them as live config
BAKDIR=/etc/nginx/cashfra-backups/$(date +%Y%m%d-%H%M%S)
mkdir -p "$BAKDIR"
i=0; for f in "${FILES[@]}"; do cp -p "$f" "$BAKDIR/$i"; echo "$f" > "$BAKDIR/$i.path"; i=$((i+1)); done
restore() { for b in "$BAKDIR"/*.path; do [ -e "$b" ] && cp -p "${b%.path}" "$(cat "$b")"; done; }
reload() {
  if ! nginx -t; then
    echo "!!  nginx rejected the config — restoring the previous files" >&2
    restore; rm -f "$MAP"; nginx -t && systemctl reload nginx
    exit 1
  fi
  systemctl reload nginx
}
unhook() { for f in "${FILES[@]}"; do sed -i "/$1/d" "$f"; done; }

# an earlier version of this script used a password box; take it out
unhook 'include snippets\/cashfra-auth\.conf;'
rm -f /etc/nginx/snippets/cashfra-auth.conf /etc/nginx/conf.d/cashfra-auth-map.conf

# ── off ─────────────────────────────────────────────────────────────────────
if [ "${1:-}" = "--off" ]; then
  unhook 'include snippets\/cashfra-gate\.conf;'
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
    /sw.js             1;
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

# ── hook it into every server block that answers for the domain: right ──
#    after its server_name line, in whichever file it lives
unhook 'include snippets\/cashfra-gate\.conf;'
for f in "${FILES[@]}"; do
  awk -v d="$DOMAIN" -v line="    $LINE" '
    { print }
    /^[[:space:]]*server_name[[:space:]]/ {
      n = split($0, w, /[[:space:];]+/); hit = 0
      for (i = 1; i <= n; i++) if (w[i] == d || w[i] == "www." d) hit = 1
      if (hit) print line
    }' "$f" > "$f.cashfra-new" && cat "$f.cashfra-new" > "$f" && rm -f "$f.cashfra-new"
done
hooked=$(cat "${FILES[@]}" | grep -cF "$LINE" || true)
[ "$hooked" -gt 0 ] || { echo "!!  no server block names $DOMAIN — nothing hooked in" >&2; restore; exit 1; }
echo "==> hooked into $hooked server block(s):"
for f in "${FILES[@]}"; do grep -qF "$LINE" "$f" && echo "      $f"; done
reload

# ── did it work? ────────────────────────────────────────────────────────────
BASE=${CASHFRA_CHECK_BASE:-https://$DOMAIN}
say() { printf '    %-30s %s\n' "$1" "$2"; }
get() { curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "$@" 2>/dev/null || echo 000; }
bad=0
want() { local got=$1 exp=$2 label=$3 note=$4
  if [ "$got" = "$exp" ]; then say "$label" "$got  ok$note"; else say "$label" "$got  EXPECTED $exp"; bad=1; fi; }
# a reload is not instant: for a moment the old workers still answer, with the
# old key. Checking straight away reads that as a failure and withholds the
# link from a site that is in fact fine — so wait until the new key is live.
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  [ "$(get "$BASE/k/$KEY")" = 302 ] && break
  sleep 1
done
echo
echo "==> checking $BASE"
want "$(get "$BASE/")"                        404 "typed in, no link"  ", hidden"
want "$(get "$BASE/k/$KEY")"                  302 "the secret link"    ", lets in"
want "$(get -b "cashfra_key=$KEY" "$BASE/")"  200 "after the link"     ""
want "$(get "$BASE/manifest.json")"           200 "manifest (install)" ""
echo
if [ "$bad" = 1 ]; then
  echo "!!  the site is NOT hidden yet. Something other than these blocks answers"
  echo "    for $DOMAIN. Send this output to whoever is helping you:"
  echo
  nginx -T 2>/dev/null | grep -E '^# configuration file|listen |server_name |root |proxy_pass |return |include snippets/cashfra' | grep -v mime.types | sed 's/^/      /'
  echo
  echo "      ip: $(getent ahostsv4 "$DOMAIN" | awk '{print $1; exit}')   this server: $(hostname -I | awk '{print $1}')"
  curl -sSI --max-time 15 "$BASE/" 2>/dev/null | grep -iE '^(server|cf-ray|via|x-served-by):' | sed 's/^/      /'
  exit 1
fi
echo "    Your secret link — open it once on each phone and laptop, keep it private:"
echo
echo "        https://$DOMAIN/k/$KEY"
echo
echo "    Show it again: run this again.   New link: --new.   Open to all: --off"
