# copilot-autopilot-skill

A **Copilot CLI + Claude Code skill** with shell wrappers that make `copilot`
and `claude` auto-approve tool commands by default — with an escape valve,
timestamped execution logging, automatic **recovery points**, and a self-service
**tool forge** — and extends auto-approve to **agentic editors** (VS Code,
Antigravity, Cursor, Windsurf).

Cross-platform: **Windows** (PowerShell 7 + Windows PowerShell 5.1) and
**Ubuntu/Linux + macOS** (bash + zsh). iOS cannot run a terminal/CLI, so the
macOS wrapper covers the Apple platform.

> Built and verified interactively with the GitHub Copilot CLI.

## ⚡ Quick start — VS Code in 3 steps

Want VS Code (or Insiders/VSCodium) to stop asking "Do you want to run this
command?" and just go? Copy-paste one block.

**Windows (PowerShell):**

```powershell
# 1. Get the skill and install it (one time)
git clone https://github.com/AllenS0104/copilot-autopilot-skill.git
cd copilot-autopilot-skill; ./install.ps1; . $PROFILE

# 2. Turn on autopilot for VS Code
Set-EditorAutopilot -Editor Code           # or add -Aggressive to approve EVERYTHING
```

**Ubuntu/Linux & macOS (bash/zsh):**

```bash
# 1. Get the skill and install it (one time)
git clone https://github.com/AllenS0104/copilot-autopilot-skill.git
cd copilot-autopilot-skill && bash ./install.sh && source ~/.bashrc

# 2. Turn on autopilot for VS Code
set_editor_autopilot Code                  # or add --aggressive to approve EVERYTHING
```

**3. In VS Code:** press `Ctrl/Cmd+Shift+P` → **Developer: Reload Window**. Open
Copilot Chat in **Agent** mode — the bar shows a yellow **⚡ Autopilot** and no
longer asks for confirmation. ✅

> Needs the **GitHub Copilot** + **GitHub Copilot Chat** extensions (signed in).
> Undo anytime with `Reset-EditorAutopilot -Editor Code` /
> `reset_editor_autopilot Code`. `-Aggressive` approves risky commands too — use
> only in trusted repos.

**Other editors:** `Set-EditorAutopilot` with no `-Editor` configures every
installed editor at once. Antigravity / Cursor / Windsurf need one extra in-app
click — see [Agentic editors](#agentic-editors-vs-code-antigravity-) below.


## Highlights

- **Autopilot by default** — `copilot "…"` auto-approves shell/tool commands
  instead of prompting for each one. Subcommands, help/version, and explicit
  modes (`--plan`, `-p`, `-i`, `--yolo`, …) are left untouched.
- **Escape valve** — `copilot --no-auto "…"` (one-off) or
  `COPILOT_NO_AUTOPILOT=1` (whole session) disables injection.
- **Execution log** — every invocation is timestamped to
  `~/.copilot-autopilot/autopilot.log` (`autopilot |` vs `manual |`), with the
  checkpoint id that protects each run.
- **Recovery points** — every autopilot run is preceded by a cheap,
  non-invasive checkpoint of the working directory, so a bad unattended run can
  be inspected (`autopilot-checkpoint diff`) and rolled back
  (`autopilot-checkpoint restore <id>`). See [Recovery points](#recovery-points).
- **Guardrail that never blocks** — destructive commands are *diverted* into
  reversible ones (force-push → `--force-with-lease` + backup ref, `rm` → trash,
  `reset --hard` → checkpoint first) instead of stopping a run you are not
  watching; anything truly irreversible is deferred to a pending-approval list.
  See [Guardrail](#guardrail-divert-never-block).
- **Tool forge** — `New-AutopilotTool` (PowerShell) / `new_autopilot_tool`
  (bash/zsh) lets an autonomous run invent a missing CLI tool on the fly,
  placed on `PATH` and tracked in a manifest.
- **Agentic editors** — `Set-EditorAutopilot` / `set_editor_autopilot`
  configures **VS Code / Insiders** (Copilot Chat Autopilot, fully automated)
  and ensures + guides autonomy for the VS Code forks **Antigravity** (Google),
  **Cursor** and **Windsurf**.
- **Model-agnostic** — works with any Copilot CLI model (Claude, GPT-5.x,
  Gemini) and BYOK providers; `--model` composes with autopilot.

## Install

### Windows (PowerShell)

```powershell
git clone https://github.com/AllenS0104/copilot-autopilot-skill.git
cd copilot-autopilot-skill
./install.ps1        # idempotent: updates both PS7 + WinPS5.1 profiles
. $PROFILE           # reload current session
```

### Ubuntu/Linux & macOS (bash/zsh)

```bash
git clone https://github.com/AllenS0104/copilot-autopilot-skill.git
cd copilot-autopilot-skill
bash ./install.sh          # idempotent: updates ~/.bashrc + ~/.zshrc
source ~/.bashrc           # or: source ~/.zshrc
```

To use it as a Copilot CLI **skill**, place (or symlink) this folder under
`~/.copilot/skills/autopilot/` so the CLI can load `SKILL.md`.

### Claude Code

The same installers also add a `claude` wrapper. Install Claude Code separately
and sign in first; both native and npm installations are supported. Existing
Copilot commands and editor helpers are unchanged.

To load the skill in Claude Code, clone this repository into
`~/.claude/skills/autopilot/` (personal) or `.claude/skills/autopilot/` in your
project, then invoke `/autopilot`. Keep the whole folder, including `assets/`.
Loading the skill does not install the shell wrappers: run `install.ps1` or
`install.sh` from that folder and reload your shell as above.

```powershell
# Windows (after installing the wrappers and reloading your profile)
claude "implement pagination and run the tests"
claude -p "summarize the changes"          # non-interactive output is preserved
claude --model sonnet "fix the failing test"
claude --no-auto "review this migration"  # do not inject bypass permissions
$env:CLAUDE_NO_AUTOPILOT = '1'            # disable injection for this session
```

```bash
# Ubuntu/Linux & macOS (after installing and reloading ~/.bashrc or ~/.zshrc)
claude "implement pagination and run the tests"
claude -p --output-format json "summarize the changes"
claude --no-auto "review this migration"
export CLAUDE_NO_AUTOPILOT=1
```

The wrapper injects Claude Code's documented
[`--dangerously-skip-permissions`](https://code.claude.com/docs/en/cli-reference)
flag, **not** Copilot's `--autopilot`. This bypasses permission prompts; it does
not add Copilot's keep-going behavior or bypass OS sandboxes, managed policies,
authentication, or billing. Use only in trusted, isolated environments.
The wrapper never edits `~/.claude/settings.json`.

Management subcommands (`auth`, `mcp`, `plugin`, `update`, `doctor`, etc.) and
help/version are passed through. Explicit `--permission-mode` (including
`--permission-mode=plan`), permission bypass flags, and tool permission lists
are respected without injecting another mode. Unlike Copilot's wrapper, `-p`
and `--print` **do** get default injection. `--no-auto` and
`CLAUDE_NO_AUTOPILOT=1` disable only automatic injection; they do not remove
explicit bypass flags or override an existing Claude permission configuration.
`COPILOT_NO_AUTOPILOT` still applies only to Copilot.

Claude runs share `~/.copilot-autopilot/` logs, tool forge, checkpoint settings
(`COPILOT_AUTOPILOT_CHECKPOINT`) and best-effort PATH guardrails with Copilot.
Explicit bypass invocations also get checkpoints and guardrails. Guardrail
summaries go to stderr, leaving `claude -p --output-format json` stdout clean.
The PATH shims are **not a security boundary**: absolute paths, built-in tools,
PowerShell aliases and remote side effects may not be intercepted.

## Usage

### Windows (PowerShell)

```powershell
copilot "add pagination to the users endpoint and run the tests"
copilot --no-auto "delete the prod bucket"     # ask me first
copilot --model gpt-5.4 "…"                    # model + autopilot together

New-AutopilotTool epochconv -Language python -Description 'unix epoch -> ISO' -Body @'
import sys, datetime
print(datetime.datetime.utcfromtimestamp(int(sys.argv[1])).isoformat())
'@
epochconv 1700000000
Get-AutopilotTool

# Configure agentic editors for auto-approve:
Set-EditorAutopilot                 # VS Code fully automated; Antigravity/Cursor/Windsurf guided
Set-EditorAutopilot -Aggressive     # also blanket-approve all tools + terminal
Get-EditorAutopilot                 # inspect what was applied
```

### Ubuntu/Linux & macOS (bash/zsh)

```bash
copilot "add pagination to the users endpoint and run the tests"
copilot --no-auto "delete the prod bucket"     # ask me first
copilot --model gpt-5.4 "…"                    # model + autopilot together

new_autopilot_tool epochconv --language python --description 'unix epoch -> ISO' --body '
import sys, datetime
print(datetime.datetime.utcfromtimestamp(int(sys.argv[1])).isoformat())
'
epochconv 1700000000
get_autopilot_tool

# Configure agentic editors for auto-approve:
set_editor_autopilot                 # VS Code fully automated; forks guided
set_editor_autopilot Code --aggressive
get_editor_autopilot
```

## Recovery points

Autopilot runs unattended, so a mistake is only noticed afterwards. Before every
autopilot run the wrapper takes a **checkpoint** of the working directory — a
real git commit object that never touches HEAD, your branch, the index or the
working tree. Inside a repo it is stored under `refs/autopilot/cp-<id>` (objects
are de-duplicated and `git push` ignores it); outside a repo a shadow repo under
`~/.copilot-autopilot/checkpoints/` is used with a sane exclude list.

```powershell
# Windows (PowerShell)
autopilot-checkpoint list                   # points for this directory
autopilot-checkpoint diff                   # what changed since the last one
autopilot-checkpoint restore <id> -DryRun   # preview the rollback
autopilot-checkpoint restore <id> -Clean    # roll back + delete files created since
autopilot-checkpoint new -Label "before the migration"
autopilot-checkpoint prune -Keep 50 -Days 14
```

```bash
# Ubuntu/Linux & macOS (bash/zsh)
autopilot-checkpoint list
autopilot-checkpoint diff
autopilot-checkpoint restore <id> --dry-run
autopilot-checkpoint restore <id> --clean
autopilot-checkpoint new --label "before the migration"
autopilot-checkpoint prune --keep 50 --days 14
```

`restore` first takes a safety checkpoint of the *current* state, so the
rollback is itself undoable. Control the automatic behaviour with
`COPILOT_AUTOPILOT_CHECKPOINT`: `git` (default, only inside repos), `all` (also
snapshot plain directories), `off`.

**Disk usage is negligible.** Cost scales with change, not repo size: on a
200-file repo, 20 checkpoints with no changes cost 4 KB, and 20 checkpoints each
touching one file cost 50 KB. Unchanged files are de-duplicated, `.gitignore`d
paths are never captured, and files over `COPILOT_CHECKPOINT_MAX_MB` (default
50, `0` = unlimited) are skipped — not captured and not touched by `restore`.
The wrapper also prunes once a day (`-Keep 50 -Days 14`).

> **Scope:** checkpoints cover **files only**. They cannot undo pushed commits,
> database migrations or deleted cloud resources — that is what the guardrail
> below is for.

## Guardrail (divert, never block)

A deny-list would stop an unattended run dead. This guardrail **diverts instead
of blocking** — during a wrapped `copilot` run, tiny `git` / `rm` shims are put
on `PATH` and rewrite dangerous commands into reversible ones:

| Command | What actually happens |
| --- | --- |
| `git push --force` | Downgraded to `--force-with-lease`, local backup ref saved, push proceeds. |
| `git push origin +main` | Local backup ref saved, push proceeds as typed (a `+refspec` cannot be leased). |
| `git reset --hard`, `git clean -f`, `git branch -D`, `filter-branch` | Checkpoint / backup ref taken first, then the command runs. |
| `rm -rf ./anything` | Moved to `~/.copilot-autopilot/trash/<id>` (restorable), not deleted. |
| `rm -rf $HOME`, `git push --delete` / `:branch` / `--mirror` | Skipped, recorded in `pending-approval.tsv`, the run continues. |
| everything else | Untouched, zero overhead. |

```powershell
Get-AutopilotGuardStatus     # policy, activity, counters
Get-AutopilotPending         # what was left for you to approve
Get-AutopilotTrash ; Restore-AutopilotTrash <id>
```

```bash
get_autopilot_guard_status
get_autopilot_pending
get_autopilot_trash ; restore_autopilot_trash <id>
```

The shims are active **only** while a wrapped `copilot` or `claude` autopilot run is in flight — your
own interactive commands are never intercepted. Policy via `COPILOT_GUARDRAIL`:
`divert` (default), `ask` (degrades to `divert` when unattended), `block`, `off`.
Each run ends with a one-line summary of what was diverted or deferred.

> On Windows, PowerShell's `rm` is an alias for `Remove-Item` and therefore does
> not pass through the shim; `cmd`/bash-style `rm` and all `git` calls do.

## Agentic editors (VS Code, Antigravity, …)

Editors are configured through their `User/settings.json`, so use the
`*-EditorAutopilot` helpers (installed with the wrapper) instead of a command
wrapper. Existing settings are merged (a `.autopilot.bak` backup is written),
re-running is idempotent, and `Reset-EditorAutopilot` cleanly reverts.

### VS Code / VS Code Insiders / VSCodium — fully automated

Prerequisite: the **GitHub Copilot** + **GitHub Copilot Chat** extensions
installed and signed in.

```powershell
# Windows (PowerShell)
. $PROFILE                          # reload so the functions are available
Set-EditorAutopilot -Editor Code    # write verified autopilot keys
# optional, trusted environments only — blanket-approve ALL tools + terminal:
Set-EditorAutopilot -Editor Code -Aggressive
Get-EditorAutopilot Code            # inspect
Reset-EditorAutopilot Code          # revert
```

```bash
# Ubuntu/Linux & macOS (bash/zsh)
source ~/.bashrc                    # or: source ~/.zshrc
set_editor_autopilot Code           # write verified autopilot keys
set_editor_autopilot Code --aggressive   # trusted environments only
get_editor_autopilot Code
reset_editor_autopilot Code
```

This writes to `settings.json`:

```jsonc
{
  "chat.agent.enabled": true,
  "chat.permissions.default": "autopilot"   // new sessions auto-approve + keep going
}
```

Then run **Developer: Reload Window** in VS Code. You can also skip the tool and
pick **Autopilot** from the permissions dropdown in the Chat view (per session),
or add the keys above by hand via **Preferences: Open User Settings (JSON)**.

### Antigravity (Google) — settings ensured + in-app Turbo

Antigravity's full autonomy lives behind an in-app toggle with no documented
`settings.json` key, so the tool ensures the settings file exists and prints the
exact steps rather than inventing keys.

```powershell
Set-EditorAutopilot -Editor Antigravity   # ensures settings.json + prints steps
```

Then in Antigravity: **Settings → Agent → "Terminal Command Auto Execution" →
Turbo**, and review the **Allow/Deny** lists (or set it via the Antigravity CLI
`/permissions`). Cursor and Windsurf work the same way (Auto-Run/YOLO and
Cascade Turbo respectively) — run `Set-EditorAutopilot` with no `-Editor` to
handle every installed editor at once.

> **Caution:** auto-approving every command reduces protection against prompt
> injection. Use these settings only in trusted environments.

## Uninstall

```powershell
./uninstall.ps1      # Windows: removes the block from both profiles
```

```bash
bash ./uninstall.sh  # Linux/macOS: removes the block from ~/.bashrc + ~/.zshrc
```

The `~/.copilot-autopilot/` folder (logs, forged tools, checkpoints, trash,
pending approvals) is preserved. Editor settings written to `settings.json` are
**not** touched by uninstall — run `Reset-EditorAutopilot` /
`reset_editor_autopilot` first if you want them gone.

## Layout

```
copilot-autopilot-skill/
├─ SKILL.md                      # Copilot CLI + Claude Code skill and guidance
├─ install.ps1 / uninstall.ps1   # idempotent Windows (un)installers
├─ install.sh  / uninstall.sh    # idempotent Linux/macOS (un)installers
├─ .gitattributes                # forces LF on *.sh (so they run on Linux/macOS)
├─ assets/
│  ├─ copilot-autopilot.ps1      # canonical PowerShell CLI wrapper block
│  ├─ copilot-autopilot.sh       # canonical bash/zsh CLI wrapper block
│  ├─ claude-autopilot.ps1       # Claude Code PowerShell wrapper block
│  ├─ claude-autopilot.sh        # Claude Code bash/zsh wrapper block
│  ├─ autopilot-checkpoint.ps1   # recovery-point engine (Windows)
│  ├─ autopilot-checkpoint.sh    # recovery-point engine (Linux/macOS)
│  ├─ autopilot-guard.ps1        # guardrail policy engine (Windows)
│  ├─ autopilot-guard.sh         # guardrail policy engine (Linux/macOS)
│  ├─ shims/                     # git/rm shim templates (installed to ~/.copilot-autopilot/shims)
│  ├─ editor-autopilot.ps1       # PowerShell editor configurator block
│  └─ editor-autopilot.sh        # bash/zsh editor configurator block
└─ README.md
```

## License

MIT — see [LICENSE](LICENSE).
