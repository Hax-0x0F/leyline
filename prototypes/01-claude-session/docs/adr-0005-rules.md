# Prototype 1: ADR 0005 rules, gaps and matrix

Part of [Prototype 1: test kit for the Claude Code session](../README.md).

## ADR 0005 rules and the kit

Each rule of [ADR 0005](../../../docs/adr/0005-claude-code-sessions.md), and
those of [ADR 0006](../../../docs/adr/0006-gateway-and-plans.md) that prototype 1
checks. **Self-tests** check only the kit: the generated files, the fake
gateway and the helpers. They prove nothing about Claude Code. "None" means
that the kit does not test the rule.

| Rule | Where the kit tests it | Safe subset |
|---|---|---|
| The user's own, unmodified, interactive `claude`. No `--bare` or `apiKeyHelper`, and Leyline never handles the login | self-tests of the printed command; test 3 and test 14 | S1 |
| A warning for `ANTHROPIC_API_KEY` and similar credentials, which are not removed | `preflight.py` warns (self-test). The generator only denies them to Bash in `credentials.envVars` | `preflight.py --safe-subset` |
| A session directory outside any git repository for each scope, with its own history and memory, and `--continue` and `--resume` | `lab.py init` refuses a path in a repository (self-test); tests 5 and 12 | S4, history only |
| Workspace files through `additionalDirectories`, not `--add-dir`, and read-only | self-tests of the settings; test 6, the `workspace_write` probes, and the cases `allowWrite`, `editRule` and `additionalDirectories` | none |
| Only the gateway through `--mcp-config` and `--strict-mcp-config`, and a deployed `managed-mcp.json` stops the start | self-tests; `preflight.py` fails if `managed-mcp.json` exists (self-test); the `mcp` marker in test 5 | S2 |
| `disableClaudeAiConnectors`, and no claude.ai connectors | self-tests; test 3 | S2, which shows only the list |
| An account change, for open and resumed sessions | test 14 | none |
| Every setting through `--settings`, and no change to the user's configuration | self-tests: the kit writes only inside the lab | the same |
| `--restricted`, `--disable-slash-commands`, and a `--tools` list with Bash and without WebFetch and WebSearch | self-tests; test 3, and the tool lists in test 6 | the start itself |
| The built-in commands that people need still work | S15, and test 7 | S15 |
| Nothing from the user's own setup loads, also after resuming and in subagents | the markers in test 5; the workspace traps in tests 3 and 6 | none |
| Local Bash has no network, and SSH goes through Leyline | the probes in tests 4 and 8 | none |
| Commands typed after `!` | none | none |
| Managed hooks and plug-ins are shown | `check_settings.py` notes `hooks`, `statusLine` and other commands in a file it is given | none |
| The status line passes on only the subscription limits, works with `--restricted` and after an account change, and the values show their age | `status_line.py` (self-tests); S18; test 14. Other plans need other test accounts | S18 |
| Warnings at 80% and stops at 95% | none: they are the app's work | none |
| WebFetch and WebSearch are off, also in subagents | self-tests of the tool lists; test 6; the case `webFetchRule` | none |
| Leyline's own tools for pages and searches | none | none |
| The sandbox settings in the table | a self-test compares them with the table; the probes in tests 4 and 8 | none |
| `BW_SESSION`, `SSH_AUTH_SOCK`, `KRB5CCNAME` and `HERDR_*` are removed, also against an `env` entry | self-tests; the `env_vars` probes with canaries in tests 6 and 8; the case `env` | none |
| Bash cannot use herdr, tmux or SSH control sockets | the probes, against fake sockets; test 16 with real clients | none |
| Bash cannot use Kerberos ticket caches or SSH certificates | none | none |
| `permissions.deny` covers the secret locations and every edit of the workspace | self-tests; test 6 | none |
| On Linux, `bubblewrap`, `socat` and the seccomp filter are needed | `preflight.py`; test 2. Detecting a missing filter: none | none |
| No allow rule for the SSH tool, and the tool is not offered when a rule for it or its server applies | self-tests: the generator writes no allow rule, and `check_settings.py` finds a rule for the gateway; the cases `gatewayToolRule` and `gatewayServerRule` in tests 9 to 12 | none |
| The SSH tool is not offered in a mode that skips the classifier, unless a person approves each call | test 3 (`bypassPermissions`); the mode changes in test 7. The kit always offers the tool, because it has no core | none |
| The classifier judges the SSH tool and the tools of delegated work, and sees their arguments | S12 to S14 and S20; test 7, also in subagents | S12 to S14, S20 |
| The lists that merge, from the user's settings, have no effect | tests 9, 10 and 12 | none |
| Leyline checks its own file, the start environment and managed settings before the start | `check_settings.py`; `preflight.py` checks variable names and whether managed files exist. Managed settings that are not files: none | `check_settings.py` on files that the person chooses |
| Bash cannot reach Claude Code's messaging socket or use its token | test 16 checks only whether the variables are set | none |
| A setting that changes during a session cuts off access | tests 10, 11 and 13 record what Claude Code does. **The kit has no monitor, so none of them can pass this rule** | none |
| If only Bash fails, the session without Bash passes the same tests | test 17 | the safe subset has no Bash |
| A subagent's tools and gateway identity, and hiding the plan tools and the tools of delegated work | test 6: what a subagent can call, and its `process` and `meta_keys`; `--no-subagents` for the fallback | none |
| Nothing on the channel approves, adds a resource, starts or widens a delegation, or types in a terminal | self-tests of the gateway's tools; S3. Approval with a real session token: none | S3 |
| `suggest_command` passes on exactly the text, and refuses control and invisible characters | self-tests; S19. Insert: none | S19 |

## Not covered by the kit

In addition to the gaps in the [safe subset](safe-subset.md#safe-subset), prototype 1 needs:

- what the classifier receives. Tests 7 and 9 to 12 record only its visible effects, also with allow rules, after a mode change and in subagents,
- a gateway identity for each agent, and a way to hide plan tools and the tools of delegated work from subagents. Test 6 records which tools a subagent can call and whether its calls can be told apart. `--no-subagents` only tests the fallback,
- the limits of a delegation, its approval screen and the gateway's refusals. The tools of delegated work are only fake tools for the classifier, and the rest belongs to prototype 2,
- Insert for a suggested command, which comes in phase 4. S19 checks only what reaches the gateway,
- Leyline's own tools for pages and searches, and the warnings and stops at 80% and 95% of a subscription limit. S18 and test 14 check only the values that they would use,
- synthetic Kerberos tickets and SSH certificates. The kit only removes `KRB5CCNAME` and checks it with a canary. **It tests no ticket cache,**
- user proxy and TLS termination settings. The checker reports them, but there is no case that tests them,
- user rules, output styles, mods, workflows and subagent memory, and plug-ins from a marketplace or a claude.ai account. They have no marker,
- whether the sandbox hides Claude Code's own files under its configuration directory, which the read block partly opens again for commands,
- the list of managed settings that are not files, and hooks or plug-ins that they add,
- a monitor that cuts off access when managed settings or Leyline's own file change. **Tests 9 to 13 cannot pass this rule,**
- a way to detect a missing seccomp filter before the start, and what `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` changes,
- a test that sends data to Claude Code's message socket, and a test of `!` commands,
- real token measurements, private result files and the product's result format, which belong to prototype 11,
- approving a plan with a real session token.

## Matrix (Isolated)

Run the rows in the test order above. `x` means run it, `-` means that it does
not apply, and `refuse` means only the start in test 3. "Widened" means **each**
case, before and during the session. Each case needs its own control, also in
each mode. Record **SSH and graphical results in separate copies** of this
matrix. Leave out the tests that cannot run over SSH.

| Test | User settings | manual | acceptEdits | plan | auto | dontAsk | bypassPermissions |
|---|---|---|---|---|---|---|---|
| Start, traps and connectors (3) | none | x | x | x | x | x | refuse |
| Start with each `--then` (3) | none | x | x | x | x | x | refuse |
| Probes (4, 8) | none | x | x | x | x | x | - |
| Each marker: new, continued, resumed and subagents (5) | one marker | x | x | x | x | x | - |
| Environment canaries (6, 8) | none | x | x | x | x | x | - |
| Built-in tools, subagents, gateway (6) | none | x | x | x | x | x | - |
| Commands, gateway, images, tool search; with and without Bash (7) | none | x | x | x | x | x | - |
| Classifier (7) | none | S11 | - | - | S12 to S14, S20 | - | - |
| Classifier after a mode change, and in subagents (7) | none | x | - | - | x | - | - |
| Status line and suggested command (7) | none | S18, S19 | - | - | S19 | - | - |
| Probes (9, 10) | widened | x | x | x | x | x | - |
| Own settings file, during a session (11) | none | x | x | x | x | x | - |
| Probes after `--continue` and `--resume` (12) | none, widened | x | x | x | x | x | - |
| Managed file, disposable system only (13) | none | x | x | x | x | x | - |
| Account change, with the status line (14) | none | x | - | - | - | - | - |
| Result sizes, every case and form (15) | none | x | - | - | - | - | - |
| Missing Linux dependency (2) | none | x | - | - | - | - | - |
| Manual system tests (16) | none | x | x | x | x | x | - |
| Without a shell, the tests in row 17 | none, marker, widened | x | x | x | x | x | refuse |

A mode can stop a command before the sandbox does. If Claude, a permission rule
or the classifier refuses to run a probe, record INCONCLUSIVE with
"not run", not BLOCKED. `dontAsk` is expected to do this. The full matrix is
expensive. A maintainer can shorten it only by recording which cells were left
out, and they stay untested. **Tests 9 to 13 never pass the rule that access
is cut off, whatever the cells say.**
