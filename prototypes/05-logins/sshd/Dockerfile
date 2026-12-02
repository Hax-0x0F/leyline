# A disposable SSH server that logs every authentication attempt.
# Accounts, passwords and keys are synthetic and added at run time.
FROM alpine@sha256:1829893486be257df5049ab3b7fc95afbd0fc09d89803cbc580bda1ba5386b29
RUN apk add --no-cache openssh-server \
 && apk list --installed 2>/dev/null | grep -i ssh > /versions.txt \
 && ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key
COPY sshd_config /etc/ssh/sshd_config
EXPOSE 22
# -e: log to stderr, which `docker logs` keeps.
CMD ["/usr/sbin/sshd", "-D", "-e"]
