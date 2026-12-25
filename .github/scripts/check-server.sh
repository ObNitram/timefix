#!/usr/bin/env bash
# Checks that a TimeFix server answers and asks for a password.
#   TIMEFIX_ADMIN_PASSWORD=… check-server.sh <url>
set -euo pipefail
url=$1

# --insecure: the certificate of a test server is not signed by an authority.
curl=(curl --silent --show-error --insecure --max-time 10)

for _ in $(seq 60); do
  if [ "$("${curl[@]}" "$url/health" 2>/dev/null)" = ok ]; then break; fi
  sleep 1
done
"${curl[@]}" --fail "$url/health"
echo

# Status of a PROPFIND on the root of the calendars, as sent by the application.
propfind() {
  "${curl[@]}" --output /dev/null --write-out '%{http_code}' --request PROPFIND --header 'Depth: 0' "$@" "$url/dav/"
}

expect() {
  echo "$1: $3"
  if [ "$3" != "$2" ]; then echo "expected $2"; exit 1; fi
}

expect 'without a password' 401 "$(propfind)"
expect 'with a wrong password' 401 "$(propfind --user 'admin:wrong-password')"
expect 'with the password' 207 "$(propfind --user "admin:$TIMEFIX_ADMIN_PASSWORD")"
