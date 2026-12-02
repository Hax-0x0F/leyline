#!/bin/sh
# Every check that must pass before a task is finished. CI runs this file.
# Needs uv, Node.js and Rust (rustup), and on macOS Xcode for the shell. The
# linters are pinned here and nowhere else; the Rust version is pinned in
# core/rust-toolchain.toml.
set -eu
cd "$(dirname "$0")/.."

step() { printf '\n== %s\n' "$1"; }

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
# codespell skips hidden folders, so check the project skills by name.
git ls-files -z --cached --others --exclude-standard -- .claude/skills |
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
uv run --quiet scripts/test_fetch_apple_hig.py
step "Crates that serve Claude reach no secret"
uv run --quiet scripts/test_check_boundaries.py
uv run --quiet scripts/check_boundaries.py
step "Schema examples"
uv run --quiet scripts/test_validate_schema.py
uv run --quiet scripts/validate_schema.py

step "Rust"
# rustup reads core/rust-toolchain.toml in core/. Other installs must match it.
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

# The macOS shell needs Swift, which Linux CI does not have.
step "macOS shell"
if [ "$(uname -s)" = Darwin ] && command -v swift >/dev/null 2>&1; then
  platform/macos/scripts/build-core.sh
  platform/macos/scripts/build-vt.sh
  (
    cd platform/macos
    swift build
    swift test
    # A release build must not contain the Debug automation (DebugBridge).
    swift build -c release
    if grep -aq LeylineDebugChannel "$(swift build -c release --show-bin-path)/Leyline"; then
      echo "The release build contains the Debug automation" >&2
      exit 1
    fi
  )
else
  echo "SKIPPED: the macOS shell is built only on macOS with Swift"
fi

# Licences of Rust dependencies must be compatible with GPL-3.0-or-later
# (ADR 0014). cargo-deny is a separate program. CI always runs it.
step "Rust dependency licences"
if command -v cargo-deny >/dev/null 2>&1; then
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
