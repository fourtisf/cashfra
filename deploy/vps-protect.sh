#!/usr/bin/env bash
# Put the whole site behind a username and password (HTTP Basic Auth), so a
# stranger who finds cashfra.com sees a browser login box instead of the app.
#
#     sudo bash /opt/cashfra/deploy/vps-protect.sh [user]     # turn on / change password
#     sudo bash /opt/cashfra/deploy/vps-protect.sh --off      # turn it off again
#
# user defaults to "alfa". The password is asked for twice and never echoed;
# set CASHFRA_PASS to give it non-interactively. Run it again to change it.
#
# What stays open, and why:
#   /sync                 has its own key and a 20-guesses-an-hour limit, and an
#                         installed phone must keep syncing even if the browser
#                         forgot the site password — a 401 here would read as
#                         "wrong code" in the app.
#   manifest.json, icons, favicon.ico, robots.txt
#                         Chrome fetches the manifest and its icons WITHOUT the
#                         password, so locking them breaks "Add to Home screen".
#                         None of them says anything about the ledger.
#   /.well-known/         certbot renewals.
#
# Needs deploy/vps-setup.sh to have run first. Safe to re-run.
set -euo pipefail

SITE=/etc/nginx/sites-available/cashfra
MAP=/etc/nginx/conf.d/cashfra-auth-map.conf
SNIP=/etc/nginx/snippets/cashfra-auth.conf
PASSWD=/etc/nginx/cashfra.htpasswd
LINE='include snippets/cashfra-auth.conf;'

[ "$(id -u)" = 0 ] || { echo "run this with sudo" >&2; exit 1; }
[ -f "$SITE" ] || { echo "$SITE is missing — run deploy/vps-setup.sh first" >&2; exit 1; }
command -v openssl >/dev/null || { echo "openssl is missing: apt-get install -y openssl" >&2; exit 1; }

reload() {
  if ! nginx -t; then
    echo "!!  nginx rejected the config — restoring the previous site file" >&2
    cp "$BAK" "$SITE"; nginx -t && systemctl reload nginx
    exit 1
  fi
  systemctl reload nginx
}

BAK="$SITE.bak.$(date +%s)"
cp "$SITE" "$BAK"

# ── off ─────────────────────────────────────────────────────────────────────
if [ "${1:-}" = "--off" ]; then
  sed -i '/include snippets\/cashfra-auth\.conf;/d' "$SITE"
  reload
  rm -f "$SNIP" "$MAP"
  echo "==> password protection removed; $PASSWD kept (delete it if you like)"
  exit 0
fi

USER_NAME=${1:-alfa}
case "$USER_NAME" in *:*|"") echo "user name must not be empty or contain ':'" >&2; exit 1;; esac

PASS=${CASHFRA_PASS:-}
if [ -z "$PASS" ]; then
  [ -r /dev/tty ] || { echo "no terminal to ask on — set CASHFRA_PASS" >&2; exit 1; }
  read -r -s -p "Password for $USER_NAME: " PASS </dev/tty; echo
  read -r -s -p "Same again: " AGAIN </dev/tty; echo
  [ "$PASS" = "$AGAIN" ] || { echo "the two did not match — nothing changed" >&2; exit 1; }
fi
[ ${#PASS} -ge 8 ] || { echo "use at least 8 characters — nothing changed" >&2; exit 1; }

# ── the password file: one user, apr1 hash, readable by nginx only ─────────
HASH=$(printf '%s' "$PASS" | openssl passwd -apr1 -stdin)
printf '%s:%s\n' "$USER_NAME" "$HASH" > "$PASSWD.new"
chown root:www-data "$PASSWD.new"
chmod 640 "$PASSWD.new"
mv "$PASSWD.new" "$PASSWD"

# ── which paths ask (http context, so conf.d) ──────────────────────────────
cat > "$MAP" <<'EOF'
# Cashfra: which paths ask for the site password. Written by deploy/vps-protect.sh.
map $uri $cashfra_auth {
    default                                              "Cashfra";
    /sync                                                off;
    /manifest.json                                       off;
    /favicon.ico                                         off;
    /robots.txt                                          off;
    ~^/icons/                                            off;
    ~^/\.well-known/                                     off;
}
EOF

install -d -m 755 /etc/nginx/snippets
cat > "$SNIP" <<EOF
# Cashfra: site password. Written by deploy/vps-protect.sh.
auth_basic           \$cashfra_auth;
auth_basic_user_file $PASSWD;
EOF

# ── hook it into every server block that serves the app (http and, after ──
#    certbot, https) — they are the ones with a root line
if grep -qF "$LINE" "$SITE"; then
  echo "==> the site already asks for the password; updated it"
else
  awk -v line="    $LINE" '{ print } /^[[:space:]]*root[[:space:]]/ { print line }' \
      "$SITE" > "$SITE.new" && mv "$SITE.new" "$SITE"
  grep -qF "$LINE" "$SITE" || { echo "!!  no 'root' line found in $SITE — nothing hooked in" >&2; cp "$BAK" "$SITE"; exit 1; }
  echo "==> the site now asks for a password"
fi
reload

# ── did it work? ────────────────────────────────────────────────────────────
DOMAIN=$(awk '/server_name/ { gsub(";",""); print $2; exit }' "$SITE")
say() { printf '    %-30s %s\n' "$1" "$2"; }
echo
echo "==> checking https://$DOMAIN"
c=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "https://$DOMAIN/" 2>/dev/null || echo 000)
say "no password"      "$c$([ "$c" = 401 ] && echo '  ok, locked' || echo '  EXPECTED 401')"
c=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 -u "$USER_NAME:$PASS" "https://$DOMAIN/" 2>/dev/null || echo 000)
say "with the password" "$c$([ "$c" = 200 ] && echo '  ok' || echo '  EXPECTED 200')"
c=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "https://$DOMAIN/manifest.json" 2>/dev/null || echo 000)
say "manifest (install)" "$c$([ "$c" = 200 ] && echo '  ok' || echo '  EXPECTED 200')"
echo
echo "    Each phone and browser asks once for $USER_NAME + the password, then remembers it."
echo "    Change it: run this again.   Remove it: $0 --off"
