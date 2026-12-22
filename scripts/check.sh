#!/bin/sh
# Every check that must pass before a task is finished. CI runs this file.
# Needs uv, Node.js and Rust (rustup), and on macOS Xcode for the shell. The
# linters are pinned here and nowhere else; the Rust version is pinned in
# core/rust-toolchain.toml.
#
#   scripts/check.sh                   the full check, what CI runs
#   scripts/check.sh --fast            only the quick steps, seconds
#   scripts/check.sh --changed <base>  the full check, but skip the Rust and
#                                      macOS shell steps when nothing they
#                                      build changed since <base>
#
# Each step is defined once below; the modes only choose which steps run.
set -eu
cd "$(dirname "$0")/.."

usage() {
  echo "usage: scripts/check.sh [--fast] [--changed <base>]" >&2
  exit 2
}

fast=0
base=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --fast) fast=1 ;;
    --changed)
      [ "$#" -ge 2 ] || usage
      base="$2"
      shift
      ;;
    *) usage ;;
  esac
  shift
done

# CI always runs everything.
if [ "${CI:-}" = true ]; then
  if [ "$fast" = 1 ] || [ -n "$base" ]; then
    echo "CI runs the full check: ignoring --fast and --changed" >&2
  fi
  fast=0
  base=""
fi

# Which files changed since <base>: committed, staged, unstaged and new.
changed=""
if [ -n "$base" ]; then
  mb="$(git merge-base "$base" HEAD)"
  changed="$(
    git diff --name-only "$mb" --
    git ls-files --others --exclude-standard
  )"
fi

# touched <extended regex>: true when something changed matches it.
touched() { printf '%s\n' "$changed" | grep -Eq "$1"; }

# A step is skipped by --fast, or by --changed when nothing it covers changed.
# skip <reason when fast> <regex of changed paths that need it>
skip() {
  if [ "$fast" = 1 ]; then
    echo "SKIPPED (--fast): $1"
    return 0
  fi
  if [ -n "$base" ] && ! touched "$2"; then
    echo "SKIPPED (--changed $base): no change in $3"
    return 0
  fi
  return 1
}

# full_only <reason>: true (and says so) when --fast leaves the step out.
full_only() {
  [ "$fast" = 1 ] || return 1
  echo "SKIPPED (--fast): $1"
}

# Paths that make a Rust step or the macOS shell step needed. A change to this
# script runs everything.
RUST_PATHS='^(core/|scripts/check\.sh$|(.*/)?Cargo\.(toml|lock)$)'
MACOS_PATHS='^(core/|platform/macos/|scripts/check\.sh$|(.*/)?Cargo\.(toml|lock)$)'

step() { printf '\n== %s\n' "$1"; }

step "Baseline: repository, documents and commits"
python3 -I .baseline/check_repo.py
python3 -I .baseline/docs_lint.py
if [ -n "${CHECK_COMMITS:-}" ]; then
  # CI on pull requests: every commit of the branch (origin/<base>..HEAD).
  python3 -I .baseline/commit_lint.py --range "$CHECK_COMMITS"
fi

step "Markdown"
npx --yes markdownlint-cli2@0.24.2
step "YAML"
uvx --quiet yamllint@1.38.0 --strict .
step "Shell"
git ls-files -z --cached --others --exclude-standard -- '*.sh' |
  xargs -0 uvx --quiet --from shellcheck-py==0.11.0.1 shellcheck
step "Python"
uvx --quiet ruff@0.17.6 check .
uvx --quiet ruff@0.17.6 format --check .
step "Spelling"
uvx --quiet codespell@2.4.3
# codespell skips hidden folders, so check the project skills by name. The
# vendored asd-ste100 skill is hash-protected and lists word endings.
git ls-files -z --cached --others --exclude-standard -- .claude/skills ':!.claude/skills/asd-ste100' |
  xargs -0 uvx --quiet codespell@2.4.3 --check-hidden
step "Neutrality, boundaries and links"
uv run --quiet scripts/test_check_repo.py
uv run --quiet scripts/check_repo.py
step "Glossary and interface strings"
uv run --quiet scripts/test_check_glossary.py
uv run --quiet scripts/check_glossary.py
step "Project skills and the optional HIG download"
uv run --quiet scripts/test_check_skills.py
uv run --quiet scripts/check_skills.py
if ! full_only "the download test takes seconds"; then
  uv run --quiet scripts/test_fetch_apple_hig.py
fi
step "Crates that serve Claude reach no secret"
if ! full_only "the test builds a crate"; then
  uv run --quiet scripts/test_check_boundaries.py
fi
uv run --quiet scripts/check_boundaries.py
step "Release version bump"
uv run --quiet scripts/test_release_bump.py
step "Schema examples"
uv run --quiet scripts/test_validate_schema.py
uv run --quiet scripts/validate_schema.py

# rustup reads core/rust-toolchain.toml in core/. Other installs must match it.
rust_checks() {
  want="$(sed -n 's/^channel = "\(.*\)"$/\1/p' core/rust-toolchain.toml)"
  have="$(cd core && rustc --version | cut -d ' ' -f 2)"
  if [ "$have" != "$want" ]; then
    echo "Rust $want is needed (core/rust-toolchain.toml), but rustc is $have." >&2
    echo "With rustup installed, the right version is chosen in core/ by itself." >&2
    exit 1
  fi
  (
    cd core
    cargo fmt --all --check
    cargo clippy --locked --workspace --all-targets -- -D warnings
    # leyline-core without feature `vault`, as a crate that serves Claude
    # uses it: it must build and pass on its own (docs/adr/0004-secrets.md).
    cargo clippy --locked -p leyline-core --no-default-features --all-targets -- -D warnings
    cargo test --locked --workspace
  )
}

step "Rust"
if ! skip "no Rust build, clippy or tests" "$RUST_PATHS" "core/ or the Cargo files"; then
  rust_checks
fi

# The macOS shell needs Swift, which Linux CI does not have.
step "macOS shell"
if skip "no Swift build or tests" "$MACOS_PATHS" "platform/macos/ or core/"; then
  :
elif [ "$(uname -s)" = Darwin ] && command -v swift >/dev/null 2>&1; then
  platform/macos/scripts/check-macos.sh
else
  echo "SKIPPED: the macOS shell is built only on macOS with Swift"
fi

# Licences of Rust dependencies must be compatible with GPL-3.0-or-later
# (ADR 0014). cargo-deny is a separate program. CI always runs it.
step "Rust dependency licences"
if skip "no cargo-deny" "$RUST_PATHS" "core/ or the Cargo files"; then
  :
elif command -v cargo-deny >/dev/null 2>&1; then
  (cd core && cargo-deny --locked check licenses bans sources)
elif [ "${CI:-}" = true ]; then
  echo "cargo-deny is required in CI" >&2
  exit 1
else
  echo "SKIPPED: cargo-deny is not installed"
fi

# The secret scan needs a separate program. CI always runs it.
step "Secrets"
if command -v gitleaks >/dev/null 2>&1; then
  # The folder scan also reads Git-ignored files. Its config skips only the
  # downloaded HIG copy; the history scan uses the default rules.
  gitleaks dir . --no-banner --redact --config scripts/gitleaks-dir.toml
  gitleaks git . --no-banner --redact --log-opts=HEAD
elif [ "${CI:-}" = true ]; then
  echo "gitleaks is required in CI" >&2
  exit 1
else
  echo "SKIPPED: gitleaks is not installed"
fi

printf '\nAll checks passed.\n'
