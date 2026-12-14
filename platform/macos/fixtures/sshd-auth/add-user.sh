#!/bin/sh
# add-user.sh CONTEXT CONTAINER USER: adds a synthetic account to a running
# fixtures/sshd-auth container, with a password and a one-time code's secret
# made now, and prints the password. Nothing here is a real secret.
set -eu
context="$1" name="$2" user="$3"
pw="Synth-$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')"
secret="$(od -An -N20 -tx1 /dev/urandom | tr -d ' \n' | tr '0-9a-f' 'A-HJ-P' | cut -c1-32)"
docker --context "$context" exec "$name" adduser -D -s /bin/sh "$user" >/dev/null
printf '%s:%s\n' "$user" "$pw" | docker --context "$context" exec -i "$name" chpasswd >/dev/null 2>&1
printf '%s\n" TOTP_AUTH\n' "$secret" | docker --context "$context" exec -i "$name" sh -c \
  "cat > ~$user/.google_authenticator && chown $user ~$user/.google_authenticator && chmod 400 ~$user/.google_authenticator"
printf '%s\n' "$pw"
