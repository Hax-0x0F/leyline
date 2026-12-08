#!/bin/sh
# Read-only check from the client machine: is TCP 443 open, and which
# certificate does the gateway serve? No RDP login, no credentials.
#
# Usage: check-from-client.sh <gateway address> [gateway name]
set -eu
ADDR=$1
NAME=${2:-rdgw.lab.example.com}
nc -z -w 5 "$ADDR" 443 && echo "TCP 443 open on $ADDR"
CERT=$(openssl s_client -connect "$ADDR:443" -servername "$NAME" </dev/null 2>/dev/null \
  | openssl x509)
printf '%s\n' "$CERT" | openssl x509 -noout -subject -ext subjectAltName -enddate
printf '%s\n' "$CERT" | openssl x509 -noout -fingerprint -sha256
