---
name: autopilot
description: Set up autopilot wrappers for GitHub Copilot CLI and Claude Code on Windows (PowerShell), Linux and macOS (bash/zsh). Auto-approve tool commands with --no-auto escape valves, timestamped logs, recovery checkpoints, best-effort destructive-command guardrails, and a tool forge. Also configure VS Code, Antigravity, Cursor and Windsurf auto-approve. Use for unattended Copilot or Claude Code runs, dangerously-skip-permissions, auto-approve, installing/updating wrappers, checkpoints, rollback, pending approvals or trash restore.
license: MIT
---

# Copilot + Claude Code Autopilot (CLI + agentic editors)

Drop-in wrappers that make **GitHub Copilot CLI** and **Claude Code** auto-approve
tool commands by default and give an autonomous run four extra powers: an escape valve, an
execution log, **recovery points**, and an on-the-fly **tool forge**. It also
extends "autopilot" (auto-approve agent actions by default) to **agentic GUI
editors** — VS Code and its forks Antigravity, Cursor and Windsurf.

Assets that ship in this skill:

| Platform | Shell | CLI wrapper | Editor configurator | Checkpoint engine | Installer |
| --- | --- | --- | --- | --- | --- |
| Windows | PowerShell 7 + Windows PowerShell 5.1 | `assets/copilot-autopilot.ps1` | `assets/editor-autopilot.ps1` | `assets/autopilot-checkpoint.ps1` | `install.ps1` |
| Ubuntu/Linux, macOS | bash + zsh | `assets/copilot-autopilot.sh` | `assets/editor-autopilot.sh` | `assets/autopilot-checkpoint.sh` | `install.sh` |

Claude Code wrappers: `assets/claude-autopilot.ps1` and
`assets/claude-autopilot.sh`, installed after the Copilot block to reuse its
shared helpers.

## When to use this skill

- The user wants Copilot CLI or Claude Code to run **unattended** without stopping at every
  "Do you want to run this command?" prompt.
- An unattended run **went wrong** and the user wants to roll the working tree
  back — see [Recovery points](#recovery-points-checkpoints).
- The user wants an **agentic editor** (VS Code, Antigravity, Cursor, Windsurf)
  configured to **auto-approve / auto-run** agent actions by default.
- The user asks to **install / update** the autopilot wrapper in their profile.
- During an autopilot session, a required CLI tool is **missing** and neither a
  package manager nor a web search yields a ready one — forge a purpose-built
  tool with `New-AutopilotTool` instead of giving up.
- The user asks how autopilot relates to **model selection** or BYOK.

## What it installs

Marker-delimited blocks (`# >>> copilot-autopilot-default >>>` for Copilot,
`# >>> claude-autopilot-default >>>` for Claude Code, and
`# >>> copilot-autopilot-editors >>>` for the editor configurator)
are inserted into the shell startup files for your platform.

### Windows (PowerShell)

All three blocks go into **both** PowerShell profiles (PowerShell 7 and Windows
PowerShell 5.1). They define:

| Function | Purpose |
| --- | --- |
| `copilot` | Wraps `copilot.cmd`, injecting `--autopilot` by default. |
| `claude` | Wraps native/npm Claude Code, injecting `--dangerously-skip-permissions` by default. |
| `New-AutopilotCheckpoint` | Take a recovery point of the current directory. |
| `Get-AutopilotCheckpoint` | List recovery points (`-All` for every directory). |
| `Show-AutopilotCheckpointDiff` | What changed since a recovery point. |
| `Restore-AutopilotCheckpoint` | Roll the working tree back (`-DryRun`, `-Clean`). |
| `Remove-AutopilotCheckpoint` | Prune old recovery points. |
| `Get-AutopilotGuardStatus` | Guardrail policy, activity and counters. |
| `Get-AutopilotPending` | Irreversible commands skipped for human approval. |
| `Get-AutopilotTrash` | Soft-deleted paths. |
| `Restore-AutopilotTrash` | Put a soft-deleted path back. |
| `New-AutopilotTool` | Forge a new tool (ps1 / python / batch) onto PATH. |
| `Get-AutopilotTool` | List forged tools from the manifest. |
| `Remove-AutopilotTool` | Delete a forged tool + manifest entry. |
| `Write-CopilotAutopilotLog` | Append a timestamped line to the log. |
| `Set-EditorAutopilot` | Apply auto-approve settings to detected agentic editors. |
| `Get-EditorAutopilot` | Show the current autopilot-related editor settings. |
| `Reset-EditorAutopilot` | Remove the editor settings this tool added. |

### Ubuntu/Linux & macOS (bash/zsh)

All three blocks go into **both** `~/.bashrc` and `~/.zshrc`. They define:

| Function | Purpose |
| --- | --- |
| `copilot` | Wraps the real `copilot` binary, injecting `--autopilot` by default. |
| `claude` | Wraps the real `claude` binary, injecting `--dangerously-skip-permissions` by default. |
| `new_autopilot_checkpoint` | Take a recovery point of the current directory. |
| `get_autopilot_checkpoint` | List recovery points (`--all` for every directory). |
| `diff_autopilot_checkpoint` | What changed since a recovery point. |
| `restore_autopilot_checkpoint` | Roll the working tree back (`--dry-run`, `--clean`). |
| `prune_autopilot_checkpoint` | Prune old recovery points. |
| `get_autopilot_guard_status` | Guardrail policy, activity and counters. |
| `get_autopilot_pending` | Irreversible commands skipped for human approval. |
| `get_autopilot_trash` | Soft-deleted paths. |
| `restore_autopilot_trash` | Put a soft-deleted path back. |
| `new_autopilot_tool` | Forge a new tool (bash / python) onto PATH. |
| `get_autopilot_tool` | List forged tools from the manifest. |
| `remove_autopilot_tool` | Delete a forged tool + manifest entry. |
| `set_editor_autopilot` | Apply auto-approve settings to detected agentic editors. |
| `get_editor_autopilot` | Show the current autopilot-related editor settings. |
| `reset_editor_autopilot` | Remove the editor settings this tool added. |

> iOS itself cannot run a terminal/CLI; use the macOS wrapper for the
> Apple platform.

Shared home (all platforms): `~/.copilot-autopilot/`
- `tools/`  — forged tools (plus `.cmd` launchers on Windows), added to `PATH`.
  Also holds the `autopilot-checkpoint` and `autopilot-guard` engines, so they
  are callable by bare name from any shell — including the subshells the Copilot
  CLI itself spawns.
- `tools/manifest.json` — registry of forged tools.
- `autopilot.log` — timestamped record of every `copilot` and `claude` invocation, including
  the checkpoint id taken before each autopilot run.
- `checkpoints/index.tsv` — recovery point registry (id, time, mode, root,
  branch, head, commit, label).
- `checkpoints/shadow/` — shadow git repos used to snapshot non-git directories.
- `checkpoints/excludes.txt` — paths never captured by a shadow snapshot.
- `shims/` — guardrail shims (`git`, `rm`), on `PATH` **only during** a wrapped
  autopilot run.
- `pending-approval.tsv` — irreversible commands the guardrail skipped.
- `trash/` + `trash/index.tsv` — soft-deleted paths, restorable by id.

## Install

For skill discovery, keep this entire folder under `~/.copilot/skills/autopilot/`
for Copilot, or `~/.claude/skills/autopilot/` (personal) /
`.claude/skills/autopilot/` (project) for Claude Code. In Claude Code invoke
`/autopilot`. Skill discovery alone does not install the shell wrappers.
Run the matching installer below from this skill's directory, not from an
unrelated working directory. Install and authenticate each vendor's CLI
separately. Do not change Claude settings files to enable the wrapper.

### Windows (PowerShell)

```powershell
# From a clone of this repo:
./install.ps1
# then reload:
. $PROFILE
```

`install.ps1` is **idempotent**: it replaces the existing marker block if
present, otherwise appends it, for both profile paths.

### Ubuntu/Linux & macOS (bash/zsh)

```bash
# From a clone of this repo:
bash ./install.sh
# then reload:
source ~/.bashrc   # or: source ~/.zshrc
```

`install.sh` is likewise **idempotent** across `~/.bashrc` and `~/.zshrc`.

## Usage

### Windows (PowerShell)

```powershell
copilot "refactor the auth module and run the tests"   # autopilot (default)
copilot --no-auto "risky migration, ask me first"      # escape valve (one-off)
$env:COPILOT_NO_AUTOPILOT = 1                           # escape valve (session)
copilot --model gpt-5.4 "..."                           # model + autopilot combined
```

### Ubuntu/Linux & macOS (bash/zsh)

```bash
copilot "refactor the auth module and run the tests"   # autopilot (default)
copilot --no-auto "risky migration, ask me first"      # escape valve (one-off)
export COPILOT_NO_AUTOPILOT=1                           # escape valve (session)
copilot --model gpt-5.4 "..."                           # model + autopilot combined
```

The wrapper **skips** autopilot injection automatically for subcommands
(`config`, `billing`, `providers`, …), help/version, and when a mode/prompt is
already specified (`--plan`, `--mode`, `-p`, `-i`, `--yolo`, …).

### Claude Code (all supported platforms)

```text
claude "implement pagination and run the tests"
claude -p --output-format json "summarize the changes"
claude --model sonnet "fix the failing test"
claude --no-auto "review this migration"
claude --permission-mode plan "plan the refactor"
```

Disable injection for the session with `$env:CLAUDE_NO_AUTOPILOT = '1'`
(PowerShell) or `export CLAUDE_NO_AUTOPILOT=1` (bash/zsh).
`COPILOT_NO_AUTOPILOT` only controls Copilot.

Claude uses its documented `--dangerously-skip-permissions`, not `--autopilot`.
This bypasses approval prompts, not OS sandboxes or organization policies, and
does not add Copilot's autonomous keep-going loop. Only use in trusted,
isolated environments. Never work around managed restrictions or pending
approvals. See the [Claude CLI reference](https://code.claude.com/docs/en/cli-reference).

Management subcommands (`auth`, `mcp`, `plugin`, `install`, `update`, `doctor`,
etc.), help/version, explicit permission modes (separate or `=` syntax),
bypass flags and tool permission lists are passed through without another
mode. `-p` / `--print`, `--model`, `--continue` and `--resume` remain compatible
with injection. `--no-auto` only prevents injection: it does not strip explicit
bypass flags or override a user's configured permissions.

Both CLIs share tool forge, logs, checkpoint controls and best-effort PATH
guardrails in `~/.copilot-autopilot/`. Explicit Claude bypass runs also use
checkpoints and guardrails. Claude guard summaries go to stderr to keep
machine-readable stdout intact. PATH shims are not a security boundary:
absolute binary paths, built-in tools and remote effects may bypass them.

## Recovery points (checkpoints)

Autopilot runs unattended, so "it went wrong" is only discovered afterwards.
Every autopilot invocation therefore takes a **checkpoint of the working
directory first**, and the agent can take more at any risky milestone.

A checkpoint is a real git commit object that **never touches HEAD, the branch,
the index or the working tree**:

| Situation | Where the snapshot goes |
| --- | --- |
| Inside a git repo | `refs/autopilot/cp-<id>` of that same repo — objects are de-duplicated, so an unchanged tree costs ~nothing, and `git push` never pushes `refs/autopilot/*`. |
| Outside a git repo | A shadow repo in `~/.copilot-autopilot/checkpoints/shadow/`, using `checkpoints/excludes.txt` (node_modules, .venv, build output, …). The user's directory stays pristine. |

### Automatic checkpointing

| `COPILOT_AUTOPILOT_CHECKPOINT` | Behaviour |
| --- | --- |
| unset / `git` (default) | Checkpoint before each autopilot run **when the cwd is a git repo**. |
| `all` | Also snapshot non-git directories (exclude list applied). |
| `off` / `0` | Never checkpoint automatically. |

The checkpoint id is written into `autopilot.log` next to the run it protects,
so "which run broke this?" maps directly to "which point to go back to". A
failing checkpoint never blocks the run.

### The `autopilot-checkpoint` tool

Installed into `~/.copilot-autopilot/tools`, so it works from **any** shell.

```powershell
# Windows (PowerShell)
autopilot-checkpoint new -Label "before the migration"
autopilot-checkpoint list                 # this directory ( -All for every one )
autopilot-checkpoint diff                 # what changed since the last point
autopilot-checkpoint restore <id> -DryRun # preview the rollback
autopilot-checkpoint restore <id> -Clean  # roll back + delete files created since
autopilot-checkpoint prune -Keep 50 -Days 14
```

```bash
# Ubuntu/Linux & macOS (bash/zsh)
autopilot-checkpoint new --label "before the migration"
autopilot-checkpoint list                    # --all for every directory
autopilot-checkpoint diff
autopilot-checkpoint restore <id> --dry-run
autopilot-checkpoint restore <id> --clean
autopilot-checkpoint prune --keep 50 --days 14
```

Shell functions (`New-AutopilotCheckpoint`, `Restore-AutopilotCheckpoint`, …
and their `snake_case` twins) wrap the same engine.

`restore` always takes a **safety checkpoint of the current state first**, so a
rollback is itself undoable — the id to undo it is printed.

### Guidance for the agent

- Take an explicit checkpoint **before any hard-to-reverse local change**:
  schema/data migrations, mass rename or codemod, dependency upgrades,
  generated-code regeneration, deleting directories.
  `autopilot-checkpoint new --label "before <what>"` costs milliseconds.
- After a bad run: `autopilot-checkpoint list` → `diff <id>` →
  `restore <id> --dry-run` → `restore <id>`. Never restore without showing the
  dry run first when a human is present.
- **Checkpoints cover files only.** They cannot undo pushed commits, database
  migrations, deleted cloud resources, sent mail or any other network side
  effect. For those the *guardrail* below is the control, and anything it
  cannot make reversible must be left for the human.
- Ignored files (`.gitignore`) are **not** captured, so build output and
  secrets stay out of checkpoints.

### Disk usage

Checkpoints are git objects, so cost scales with *change*, not with repo size:
measured on a 200-file repo, 20 checkpoints with no changes cost **4 KB**, and
20 checkpoints each touching one file cost **50 KB**. Three things keep it that
way:

- Unchanged files are de-duplicated — an unchanged tree is one ~150-byte commit.
- `.gitignore` (and the shadow-repo exclude list) keeps `node_modules/`,
  `dist/`, `target/` and friends out entirely.
- Files larger than `COPILOT_CHECKPOINT_MAX_MB` (default **50**, `0` = no limit)
  are skipped: never captured, and explicitly left untouched by `restore` and
  `restore --clean`, so a large dataset or model file is neither copied nor
  clobbered.

The wrapper runs `prune -Keep 50 -Days 14` **once a day** before a run, so an
unattended machine cannot grow the store without bound. Pruning a shadow repo
also runs `git gc --prune=now` to actually return the disk; inside a user repo
the unreachable objects are left to the user's own `git gc`.

## Guardrail (divert, never block)

A classic deny-list would stop an unattended run dead — exactly what must not
happen when nobody is at the keyboard. This guardrail therefore **diverts
instead of blocking**: a dangerous command is rewritten into a reversible
equivalent so the run keeps going.

| Tier | Example | What happens |
| --- | --- | --- |
| Reversible | `git status`, `git commit`, `npm test` | Runs untouched, zero overhead. |
| Risky but recoverable | `git reset --hard`, `git clean -f`, `git branch -D`, `git filter-branch` | A checkpoint (or backup ref) is taken first, **then the command runs**. |
| Irreversible | `git push --force` | Downgraded to `--force-with-lease` plus a local backup ref, then runs. |
| Irreversible | `git push origin +main` (force refspec) | Local backup ref saved, then runs as typed (a `+refspec` cannot be leased). |
| Irreversible, no safe form | `git push --delete` / `:branch` / `--mirror`, `rm -rf` of `$HOME` / a system path | **Skipped**, recorded in `pending-approval.tsv`, run continues with the rest of the work. |
| Deletes | `rm -rf ./whatever` | Moved to `~/.copilot-autopilot/trash/<id>` instead of being deleted (temp paths are deleted for real). |

It works through tiny shims (`git`, `rm`) in `~/.copilot-autopilot/shims`, which
are prepended to `PATH` **only for the duration of a wrapped `copilot` or `claude` autopilot run**
(together with `COPILOT_AUTOPILOT_ACTIVE=1`). Your own interactive commands
never go through them, and when inactive the shim `exec`s the real binary
immediately.

| `COPILOT_GUARDRAIL` | Behaviour |
| --- | --- |
| unset / `divert` (default) | Rewrite into a reversible form as above. |
| `ask` | Prompt — but silently degrades to `divert` when unattended (no TTY, `COPILOT_UNATTENDED`), so a run can never stall. |
| `block` | Refuse and record in pending-approval instead of diverting. |
| `off` | No interception at all. |

```powershell
# Windows (PowerShell)
Get-AutopilotGuardStatus                  # policy, activity, counters
Get-AutopilotPending                      # what was skipped for approval
Get-AutopilotTrash                        # soft-deleted paths
Restore-AutopilotTrash <id>
```

```bash
# Ubuntu/Linux & macOS (bash/zsh)
get_autopilot_guard_status
get_autopilot_pending
get_autopilot_trash
restore_autopilot_trash <id>
# or the tool directly, from any shell:
autopilot-guard status | pending | trash-list | trash-restore <id>
```

After each run the wrapper prints a one-line summary if anything was diverted,
trashed or deferred, so the first thing seen on returning to the machine is
"here is what I did *not* do".

### Guidance for the agent

- The guardrail is a **safety net, not permission**. Still prefer the reversible
  command yourself (`git revert` over `git push --force`, moving to a scratch
  dir over `rm -rf`).
- If a command lands in pending-approval, **do not try to work around it** (no
  `\git`, no absolute path to the binary, no `COPILOT_GUARD_BYPASS=1`). Finish
  the rest of the task and report the pending item.
- Check `autopilot-guard pending` before declaring a task complete, and tell the
  user exactly which steps still need their hand.
- **Known limitation:** in PowerShell `rm` is an alias for `Remove-Item` and does
  not go through the PATH shim; only `cmd`/bash-style `rm` invocations are
  intercepted. `git` is an external binary and is intercepted everywhere.
- The guardrail covers files and git. Databases, cloud APIs and mail have no
  shim — for those, take a checkpoint of the migration files, and leave the
  irreversible action to the user.

## Agentic editors (VS Code, Antigravity, Cursor, Windsurf)

The same "auto-approve by default" idea extends from the CLI to agentic GUI
editors. Because editors are configured through their `User/settings.json` (not
a shell profile), this ships as helper functions rather than a wrapper.

Supported editors and how each is handled:

| Editor | Agent | How autopilot is applied |
| --- | --- | --- |
| VS Code / VS Code Insiders / VSCodium | Copilot Chat | **Fully automated** via verified settings keys. |
| Antigravity (Google) | Gemini agent (Cascade) | settings file ensured + printed in-app **Turbo** steps. |
| Cursor | Cursor agent | settings file ensured + printed **Auto-Run/YOLO** steps. |
| Windsurf | Cascade | settings file ensured + printed **Turbo** steps. |

For the VS Code family the tool writes these **verified** keys (see
`chat.permissions.default` and terminal auto-approve in the
[VS Code approvals docs](https://code.visualstudio.com/docs/agents/approvals)):

```jsonc
{
  "chat.agent.enabled": true,
  "chat.permissions.default": "autopilot",   // new sessions auto-approve + keep going
  // added only with -Aggressive / --aggressive (approve *everything*):
  "chat.tools.autoApprove": true,
  "chat.tools.terminal.autoApprove": { "/.*/": true }
}
```

The forks (Antigravity/Cursor/Windsurf) gate full autonomy behind an **in-app
toggle** that has no publicly documented `settings.json` key, so the tool does
**not** invent keys — it ensures the settings file exists and prints the exact
in-app steps (e.g. Antigravity: *Settings → Agent → "Terminal Command Auto
Execution" → Turbo*, then review the Allow/Deny lists).

### Step-by-step: VS Code (agent guidance)

1. Prerequisite: **GitHub Copilot** + **GitHub Copilot Chat** extensions
   installed and signed in.
2. Reload the shell so the helpers exist: `. $PROFILE` (PowerShell) or
   `source ~/.bashrc` (bash/zsh).
3. Apply: `Set-EditorAutopilot -Editor Code` (add `-Aggressive` / `--aggressive`
   only in trusted environments to blanket-approve all tools + terminal).
4. In VS Code run **Developer: Reload Window**. New Agent-mode sessions now start
   at the **Autopilot** permission level.
5. Verify with `Get-EditorAutopilot Code`; revert with `Reset-EditorAutopilot Code`.
   Manual alternative: pick **Autopilot** from the Chat permissions dropdown, or
   add the keys via **Preferences: Open User Settings (JSON)**.

### Step-by-step: Antigravity (agent guidance)

1. Run `Set-EditorAutopilot -Editor Antigravity` — this ensures
   `%APPDATA%\Antigravity\User\settings.json` (or the platform equivalent) exists
   and prints the in-app steps.
2. In Antigravity open **Settings → Agent → "Terminal Command Auto Execution"**
   and set it to **Turbo**; review the **Allow/Deny** lists (or use the
   Antigravity CLI `/permissions`).
3. Cursor and Windsurf follow the same pattern (Auto-Run/YOLO and Cascade Turbo).
   Do not fabricate `settings.json` keys for these forks.

### Windows (PowerShell)

```powershell
Set-EditorAutopilot                 # configure every detected editor
Set-EditorAutopilot -Editor Code    # just VS Code (name/dir substring match)
Set-EditorAutopilot -Aggressive     # also blanket-approve all tools + terminal
Get-EditorAutopilot                 # show current autopilot-related settings
Reset-EditorAutopilot               # remove the keys this tool added
```

### Ubuntu/Linux & macOS (bash/zsh)

```bash
set_editor_autopilot                 # configure every detected editor
set_editor_autopilot Code            # just VS Code (substring match)
set_editor_autopilot Code --aggressive
get_editor_autopilot                 # show current settings
reset_editor_autopilot               # remove the keys this tool added
```

Existing settings are preserved (the file is merged, not overwritten), a
`.autopilot.bak` backup is written before any change, and re-running is
idempotent. Reload each editor window (**Developer: Reload Window**) afterward.
On Linux/macOS the JSON merge uses `python3`. **Caution:** auto-approving every
command reduces protection against prompt injection — use only in trusted
environments.

## Tool forge

When autopilot hits a missing tool and no ready solution exists:

**Windows (PowerShell):**

```powershell
New-AutopilotTool epochconv -Language python -Description 'unix epoch -> ISO' -Body @'
import sys, datetime
print(datetime.datetime.utcfromtimestamp(int(sys.argv[1])).isoformat())
'@
epochconv 1700000000          # callable by bare name in any shell
```

Languages: `powershell` (default), `python`, `batch`. Each non-batch tool gets a
`.cmd` launcher so a bare `toolname` resolves from any shell via PATH.

**Ubuntu/Linux & macOS (bash/zsh):**

```bash
new_autopilot_tool epochconv --language python --description 'unix epoch -> ISO' --body '
import sys, datetime
print(datetime.datetime.utcfromtimestamp(int(sys.argv[1])).isoformat())
'
epochconv 1700000000          # callable by bare name (chmod +x, on PATH)
# body may also be piped on stdin:
printf "echo hi\n" | new_autopilot_tool greet --language bash
```

Languages: `bash` (default), `python`. Each tool is made executable and dropped
into `~/.copilot-autopilot/tools` (already on PATH).

**Guidance for the agent:** only forge a tool after (1) confirming it isn't
already installed, (2) checking the platform package managers, and (3) a web
search found no maintained equivalent. Keep forged tools small, single-purpose,
and dependency-light. Record what it does in `-Description`.

## Model support

`--autopilot` controls **approval/execution behavior, not the model**. It works
with every model the Copilot CLI exposes (Claude, GPT-5.x, Gemini) and with
`providers` BYOK custom models. `--model` is intentionally *not* in the skip
list, so `copilot --model <m> "..."` still gets autopilot. Claude Code uses a
separate wrapper; `claude --model <m> "..."` also keeps default injection.
Choosing a Claude model in Copilot is not the same as running Claude Code.

## Uninstall

- **Windows:** remove the marker block from both profiles (or run
  `./uninstall.ps1`).
- **Ubuntu/Linux & macOS:** remove the block from `~/.bashrc` and `~/.zshrc`
  (or run `bash ./uninstall.sh`).

Then optionally delete `~/.copilot-autopilot/`.

## Files

- `assets/copilot-autopilot.ps1` — canonical PowerShell CLI wrapper block (Windows).
- `assets/copilot-autopilot.sh` — canonical bash/zsh CLI wrapper block (Linux/macOS).
- `assets/claude-autopilot.ps1` — Claude Code PowerShell wrapper block (Windows).
- `assets/claude-autopilot.sh` — Claude Code bash/zsh wrapper block (Linux/macOS).
- `assets/editor-autopilot.ps1` — PowerShell editor configurator block (Windows).
- `assets/editor-autopilot.sh` — bash/zsh editor configurator block (Linux/macOS).
- `assets/autopilot-checkpoint.ps1` — standalone recovery-point engine (Windows).
- `assets/autopilot-checkpoint.sh` — standalone recovery-point engine (Linux/macOS).
- `assets/autopilot-guard.ps1` — guardrail policy engine (Windows).
- `assets/autopilot-guard.sh` — guardrail policy engine (Linux/macOS).
- `assets/shims/*.tmpl` — templates for the `git` / `rm` guardrail shims; the
  installer bakes in the real binary paths.
- `install.ps1` / `uninstall.ps1` — idempotent Windows (un)installers (all three blocks).
- `install.sh` / `uninstall.sh` — idempotent Linux/macOS (un)installers (all three blocks).
- `.gitattributes` — forces LF on `.sh` files so they run on Linux/macOS.
