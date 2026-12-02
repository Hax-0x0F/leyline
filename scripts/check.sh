#!/bin/sh
# Every check that must pass before a task is finished. CI runs this file.
# Needs uv and Node.js. The linters are pinned here and nowhere else.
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
step "Project skills and the optional HIG download"
uv run --quiet scripts/test_check_skills.py
uv run --quiet scripts/check_skills.py
uv run --quiet scripts/test_fetch_apple_hig.py
step "Schema examples"
uv run --quiet scripts/validate_schema.py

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
