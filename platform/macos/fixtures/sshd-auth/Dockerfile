# A disposable SSH server whose login methods a test switches: only keys,
# keyboard-interactive with one password prompt, a one-time code only, or a
# password and then a code (issue #94). Accounts, passwords, keys and the
# one-time code's secret are synthetic and added at run time.
FROM alpine@sha256:1829893486be257df5049ab3b7fc95afbd0fc09d89803cbc580bda1ba5386b29
RUN apk add --no-cache openssh-server-pam linux-pam google-authenticator \
 && apk list --installed 2>/dev/null | grep -i -e ssh -e pam -e google > /versions.txt \
 && ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key
COPY sshd_config /etc/ssh/sshd_config
COPY mode.sh /usr/local/bin/leyline-mode
RUN chmod 755 /usr/local/bin/leyline-mode && /usr/local/bin/leyline-mode keys
EXPOSE 22
# -e: log to stderr, which `docker logs` keeps. The PAM build of sshd.
CMD ["/usr/sbin/sshd.pam", "-D", "-e"]
