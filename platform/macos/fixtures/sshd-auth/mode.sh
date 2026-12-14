#!/bin/sh
# leyline-mode MODE: which login methods the server lists, and what its
# keyboard-interactive asks. Then a running sshd rereads its configuration.
#   keys          publickey only
#   kbd           publickey, keyboard-interactive: one "Password:" prompt
#   otp           publickey, keyboard-interactive: one "Verification code:"
#   password-otp  publickey, keyboard-interactive: "Password:", then a code
#   password      publickey, password (PAM's password check)
set -eu
case "${1:-}" in
  keys) methods="PasswordAuthentication no
KbdInteractiveAuthentication no" ;;
  password) methods="PasswordAuthentication yes
KbdInteractiveAuthentication no" ;;
  kbd | otp | password-otp) methods="PasswordAuthentication no
KbdInteractiveAuthentication yes" ;;
  *) echo "usage: leyline-mode keys|kbd|otp|password-otp|password" >&2; exit 2 ;;
esac
case "$1" in
  otp) auth="auth required pam_google_authenticator.so" ;;
  password-otp) auth="auth required pam_unix.so
auth required pam_google_authenticator.so" ;;
  *) auth="auth required pam_unix.so" ;;
esac
printf '%s\n' "$methods" >/etc/ssh/methods.conf
printf '%s\naccount include base-account\nsession include base-session\n' "$auth" >/etc/pam.d/sshd
if [ -f /run/sshd.pid ]; then
  kill -HUP "$(cat /run/sshd.pid)"
elif pid="$(pidof sshd.pam 2>/dev/null)"; then
  # One or more ids, one word each.
  # shellcheck disable=SC2086
  kill -HUP $pid
fi
echo "mode $1"
