#!/bin/sh
# Installs the tools that scripts/check.sh needs in CI:
#   scripts/ci-install.sh uv|gitleaks|rust|cargo-deny|user
# The versions and SHA-256 sums are pinned here and nowhere else. On Linux,
# programs go to /usr/local/bin and run as root, and rustup goes to
# $HOME/.cargo/bin. On macOS only uv is installed, to $HOME/.local/bin. The CI
# wrapper adds those folders to PATH for later steps, because only the wrapper
# knows how its CI does that. The Rust version comes from
# core/rust-toolchain.toml.
#
# `user` (Linux) creates the unprivileged account `ci` that runs the checks,
# with the uid that owns the checkout, and gives it the checkout and its home.
# A desktop app never runs as root, and some tests need that: the vault refuses
# a program that is owned by neither the user who runs it nor root, and a
# read-only folder stops nobody who is root. In a GitHub container job the
# checkout belongs to the runner's user while the process is root.
# Run it again after a step that restores files as root, such as a cache.
# Not for a workstation.
set -eu
cd "$(dirname "$0")/.."

UV_VERSION=0.13.11
GITLEAKS_VERSION=8.30.1
RUSTUP_VERSION=1.29.3
CARGO_DENY_VERSION=0.22.2

os="$(uname -s)"
# macOS CI needs uv only: the other tools are preinstalled or Linux-only.
if [ "$os" != Linux ] && { [ "$os" != Darwin ] || [ "$*" != uv ]; }; then
  echo "ci-install.sh is for Linux CI containers; on macOS it installs only uv" >&2
  exit 1
fi
if [ "$#" -eq 0 ]; then
  echo "usage: scripts/ci-install.sh uv|gitleaks|rust|cargo-deny|user ..." >&2
  exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

machine="$(uname -m)"
case "$machine" in
  x86_64 | aarch64 | arm64) ;;
  *)
    echo "unsupported architecture: $machine" >&2
    exit 1
    ;;
esac

install_uv() {
  # The installer of this uv release checks the binary against sums it holds.
  dir=/usr/local/bin
  [ "$os" = Darwin ] && dir="$HOME/.local/bin"
  curl -fsSL "https://astral.sh/uv/$UV_VERSION/install.sh" -o "$tmp/uv-install.sh"
  UV_INSTALL_DIR="$dir" UV_NO_MODIFY_PATH=1 sh "$tmp/uv-install.sh"
}

CI_USER=ci
CI_HOME=/var/lib/ci

install_user() {
  if ! id "$CI_USER" >/dev/null 2>&1; then
    # The uid of the checkout's owner: in a GitHub container job the checkout
    # belongs to the runner's user, not to root, and the vault refuses a
    # program that a user other than its process or root owns. Root-owned: any.
    uid="$(stat -c %u .)"
    if [ "$uid" = 0 ]; then
      useradd --create-home --home-dir "$CI_HOME" --shell /bin/sh "$CI_USER"
    else
      useradd --uid "$uid" --create-home --home-dir "$CI_HOME" --shell /bin/sh "$CI_USER"
    fi
  fi
  mkdir -p "$CI_HOME"
  chown -R "$CI_USER" "$CI_HOME" "$PWD"
}

install_gitleaks() {
  case "$machine" in
    x86_64)
      arch=x64
      sum=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
      ;;
    aarch64)
      arch=arm64
      sum=e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080
      ;;
  esac
  file="gitleaks_${GITLEAKS_VERSION}_linux_${arch}.tar.gz"
  curl -fsSL -o "$tmp/$file" \
    "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/$file"
  echo "$sum  $tmp/$file" | sha256sum -c -
  tar -xzf "$tmp/$file" -C /usr/local/bin gitleaks
}

install_rust() {
  case "$machine" in
    x86_64)
      target=x86_64-unknown-linux-gnu
      sum=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
      ;;
    aarch64)
      target=aarch64-unknown-linux-gnu
      sum=9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282
      ;;
  esac
  curl -fsSL -o "$tmp/rustup-init" \
    "https://static.rust-lang.org/rustup/archive/$RUSTUP_VERSION/$target/rustup-init"
  echo "$sum  $tmp/rustup-init" | sha256sum -c -
  chmod +x "$tmp/rustup-init"
  "$tmp/rustup-init" -y --no-modify-path --profile minimal --default-toolchain none
  # Installs the version that core/rust-toolchain.toml names.
  (cd core && "$HOME/.cargo/bin/rustup" toolchain install)
}

install_cargo_deny() {
  case "$machine" in
    x86_64)
      sum=9f831cfb5d03a5093c0810091a7bd3b5e4724a1288cbe5718d8ce8cef2590adf
      ;;
    aarch64)
      sum=e35a08517fd126a360361b316af76fbbbb55e608ce765010a9b5a537851b80fd
      ;;
  esac
  name="cargo-deny-${CARGO_DENY_VERSION}-${machine}-unknown-linux-musl"
  curl -fsSL -o "$tmp/$name.tar.gz" \
    "https://github.com/EmbarkStudios/cargo-deny/releases/download/${CARGO_DENY_VERSION}/$name.tar.gz"
  echo "$sum  $tmp/$name.tar.gz" | sha256sum -c -
  tar -xzf "$tmp/$name.tar.gz" -C /usr/local/bin --strip-components=1 "$name/cargo-deny"
}

for tool in "$@"; do
  case "$tool" in
    uv) install_uv ;;
    gitleaks) install_gitleaks ;;
    rust) install_rust ;;
    cargo-deny) install_cargo_deny ;;
    user) install_user ;;
    *)
      echo "unknown tool: $tool" >&2
      exit 2
      ;;
  esac
done
