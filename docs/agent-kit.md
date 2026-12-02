# Agent kit

The repo ships project skills for Claude Code in `.claude/skills/`. Each name
starts with `leyline-`, because a personal skill with the same name would hide a
project skill ([Claude Code skills](https://code.claude.com/docs/en/skills),
checked 2026-12-02). `scripts/check_skills.py` checks their frontmatter and
layout.

| Skill | Use |
|---|---|
| `leyline-ui-macos` | designing, building or reviewing the macOS shell's UI |
| `leyline-herdr` | coordinating task work with herdr, and working as a task agent |
| `leyline-apple-hig` | optional local copy of Apple HIG references, see below |

GNOME and KDE have no skills. For their UI, the source is always the official
[GNOME HIG](https://developer.gnome.org/hig) or
[KDE HIG](https://develop.kde.org/hig).

## Optional Apple HIG copy

`scripts/fetch_apple_hig.py` downloads Apple HIG references made by a third
party. Started by a person in a terminal, it asks first:

```sh
uv run scripts/fetch_apple_hig.py
uv run scripts/fetch_apple_hig.py --yes
uv run scripts/fetch_apple_hig.py --yes --root <worktree path>
```

With `--yes` it does not ask and needs no terminal. Claude Code uses it that
way: `leyline-ui-macos` runs it when the copy is missing, and a herdr
coordinator runs it with `--root` for each new task worktree. **This
downloads third-party data from GitHub without a person confirming it.** The
protections below do not depend on a person, and nothing downloaded runs.

It writes `.claude/skills/leyline-apple-hig/`, which Git ignores and the
checks skip. Without it, `leyline-ui-macos` uses an installed `apple-hig`
skill or Apple's own pages, and says why.

### Pinned source

Checked 2026-12-02. Everything at this commit was read before it was pinned.

- **Repository:** <https://github.com/justinwetch/HIGAgentSkills>
- **Commit:** `2206ff935b4affa9ad249a5399a3e8e29f5f6edd`, the head of `main` on 2026-12-02.
- **Release:** 2026-09-27, made from Apple's pages captured on 2026-09-12.
- **Licence:** MIT for the project's own code and material. Its `NOTICE` says the licence does not extend to Apple's material, which the references are distilled from. The project is not affiliated with Apple. The copy is for local use only. It is not part of Leyline and is never committed or distributed.
- **What it contains:** a `SKILL.md`, 157 Markdown reference files, a routing index, a `/duo` command, 20 Python scripts and 2 tests. The scripts route requests, score reviews, build releases, crawl Apple's site and read agent session logs. None run by themselves.
- **Why not install it as it is:** its `SKILL.md` tells the agent to run a bundled script and to copy a command into the user's own configuration.

### What the script does

- Fetches only that commit with Git, into a new temporary folder, without the person's Git configuration, credentials or hooks, and checks every object. It checks out nothing.
- Refuses links, submodules and unsafe paths anywhere in the commit.
- Keeps `LICENSE`, `NOTICE`, `routing-index.md` and `references/hig/*.md` unchanged (160 files), and checks one SHA-256 digest of them.
- Leaves out the upstream `SKILL.md`, README, commands, scripts and tests, so nothing in the copy runs. It writes its own `SKILL.md` instead, which names the source, commit and release and lists what was left out.
- Refuses if the target is a link or is not ignored by Git, and never writes outside it.
- If the target already holds the pinned copy, with Leyline's `SKILL.md` for the pinned commit and the same digest, it changes nothing and reports "already present". If it holds anything else, it refuses, changes nothing and says how to remove it. A second run is therefore safe in scripts.
- `--root` accepts only the top level of a worktree of the same repository, with the same common Git directory, and never a link. The default is the checkout that holds the script.
- Always refuses in CI, so CI never downloads anything. Without `--yes`, it also refuses without an interactive terminal.

### Update or remove

- **Remove:** delete `.claude/skills/leyline-apple-hig/`.
- **Update:** a maintainer reads everything at the new commit, as above, then changes `COMMIT`, `RELEASE`, `SNAPSHOT` and `CONTENT_SHA256` in the script, and this page, in one reviewed change. Each person then deletes their copy and runs the script again.
- Each worktree has its own copy, because the folder is ignored by Git.
