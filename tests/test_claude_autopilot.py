"""Isolated integration tests; no vendor CLI, credentials or profile changes.

Run: python -m unittest discover -s tests -v
Optional: AUTOPILOT_BASH / AUTOPILOT_ZSH select shell executables.
"""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("AUTOPILOT_BASH") or shutil.which("bash")
if os.name == "nt" and not os.environ.get("AUTOPILOT_BASH"):
    git_bash = Path(r"C:\Program Files\Git\bin\bash.exe")
    if git_bash.exists():
        BASH = str(git_bash)
ENGINES = {
    name: path
    for name, path in {
        "bash": BASH,
        "zsh": os.environ.get("AUTOPILOT_ZSH") or shutil.which("zsh"),
        "pwsh": shutil.which("pwsh"),
        "powershell": shutil.which("powershell") if os.name == "nt" else None,
    }.items()
    if path
}

SHELL_RUNNER = r'''
set -eu
source "${AUTOPILOT_REPO}/assets/copilot-autopilot.sh"
source "${AUTOPILOT_REPO}/assets/claude-autopilot.sh"
_copilot_autopilot_run_checkpoint() {
    printf 'checkpoint\n' >> "${AUTOPILOT_CHECKPOINT_CALLS}"
    printf 'test-checkpoint\n'
}
before_path="$PATH"
before_active="${COPILOT_AUTOPILOT_ACTIVE}"
rc=0
claude "$@" || rc=$?
[ "$PATH" = "$before_path" ]
[ "$COPILOT_AUTOPILOT_ACTIVE" = "$before_active" ]
exit "$rc"
'''

SHELL_MOCK = r'''#!/usr/bin/env bash
for arg in "$@"; do printf '%s\0' "$arg"; done > "${AUTOPILOT_RESULT}"
printf '%s\n%s\n' "${COPILOT_AUTOPILOT_ACTIVE:-}" "$PATH" > "${AUTOPILOT_STATE}"
if [ "${MOCK_PENDING:-0}" = 1 ]; then
    printf 'pending-command\n' >> "${HOME}/.copilot-autopilot/pending-approval.tsv"
fi
printf 'mock-output\n'
exit "${MOCK_EXIT:-0}"
'''

PS_RUNNER = r'''
$ErrorActionPreference = 'Stop'
. (Join-Path $env:AUTOPILOT_REPO 'assets\copilot-autopilot.ps1')
. (Join-Path $env:AUTOPILOT_REPO 'assets\claude-autopilot.ps1')
function New-AutopilotRunCheckpoint {
    param([string]$Prompt)
    Add-Content -LiteralPath $env:AUTOPILOT_CHECKPOINT_CALLS -Value 'checkpoint'
    'test-checkpoint'
}
$beforePath = $env:PATH
$beforeActive = $env:COPILOT_AUTOPILOT_ACTIVE
$sentinel = [pscustomobject]@{ Pending = 99; Trash = 99 }
$script:GuardBefore = $sentinel
$invokeArgs = (Get-Content -LiteralPath $env:AUTOPILOT_ARGS -Raw | ConvertFrom-Json).arguments
claude @invokeArgs
$code = $LASTEXITCODE
if ($env:PATH -cne $beforePath) { throw 'PATH leaked' }
if ($env:COPILOT_AUTOPILOT_ACTIVE -cne $beforeActive) { throw 'activation leaked' }
if ($script:GuardBefore -ne $sentinel) { throw 'guard counters leaked' }
exit $code
'''

PS_MOCK = r'''
$values = @($args)
$json = ConvertTo-Json -InputObject $values -Compress
[IO.File]::WriteAllText($env:AUTOPILOT_RESULT, $json)
[IO.File]::WriteAllLines($env:AUTOPILOT_STATE, @($env:COPILOT_AUTOPILOT_ACTIVE, $env:PATH))
if ($env:MOCK_PENDING -eq '1') {
    Add-Content -LiteralPath (Join-Path $env:USERPROFILE '.copilot-autopilot\pending-approval.tsv') -Value 'pending-command'
}
'mock-output'
exit ([int]$env:MOCK_EXIT)
'''


class ClaudeIntegration(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="autopilot-tests-")
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.home = self.work / "home with spaces"
        self.home.mkdir()
        self.bin = self.work / "bin"
        self.bin.mkdir()
        self.env = os.environ.copy()
        for key in ("CLAUDE_NO_AUTOPILOT", "COPILOT_NO_AUTOPILOT"):
            self.env.pop(key, None)
        self.env.update(
            HOME=self.home.as_posix(),
            USERPROFILE=str(self.home),
            PATH=str(self.bin) + os.pathsep + os.environ["PATH"],
            AUTOPILOT_REPO=ROOT.as_posix(),
            AUTOPILOT_RESULT=(self.work / "result").as_posix(),
            AUTOPILOT_STATE=(self.work / "state").as_posix(),
            AUTOPILOT_ARGS=str(self.work / "args.json"),
            AUTOPILOT_CHECKPOINT_CALLS=(self.work / "checkpoints").as_posix(),
            COPILOT_AUTOPILOT_ACTIVE="outer",
            MOCK_EXIT="0",
            MOCK_PENDING="0",
        )
        (self.home / ".copilot-autopilot" / "shims").mkdir(parents=True)

    def run_wrapper(self, engine, args, extra=None, npm=False):
        shell = engine in ("bash", "zsh")
        (self.work / "args.json").write_text(json.dumps({"arguments": args}), encoding="utf-8")
        for name in ("result", "state", "checkpoints"):
            (self.work / name).unlink(missing_ok=True)
        env = self.env | (extra or {})
        if shell:
            mock = self.bin / "claude"
            mock.write_text(SHELL_MOCK, encoding="utf-8", newline="\n")
            mock.chmod(0o755)
            runner = self.work / "runner.sh"
            runner.write_text(SHELL_RUNNER, encoding="utf-8", newline="\n")
            command = [ENGINES[engine], str(runner), *args]
        else:
            mock = self.bin / "claude.ps1"
            mock.write_text(PS_MOCK, encoding="utf-8")
            if npm:
                mock.replace(self.bin / "mock.ps1")
                (self.bin / "claude.cmd").write_text(
                    '@echo off\r\npowershell.exe -NoProfile -File "%~dp0mock.ps1" %*\r\n',
                    encoding="ascii",
                )
            runner = self.work / "runner.ps1"
            runner.write_text(PS_RUNNER, encoding="utf-8")
            command = [ENGINES[engine], "-NoProfile", "-File", str(runner)]
        result = subprocess.run(command, env=env, capture_output=True, timeout=30)
        self.assertTrue((self.work / "result").exists(), result.stderr.decode(errors="replace"))
        raw = (self.work / "result").read_bytes()
        forwarded = (
            [a.decode() for a in raw.split(b"\0")[:-1]]
            if shell else json.loads(raw.decode("utf-8-sig"))
        )
        return result, forwarded

    def test_arguments_modes_and_escape_valves(self):
        cases = [
            ([], {}, True),
            (["implement pagination"], {}, True),
            (["-p", "--output-format", "json", "a prompt with spaces"], {}, True),
            (["--print", "summary"], {}, True),
            (["--model", "sonnet", "--continue"], {}, True),
            (["--resume", "session-id", "finish"], {}, True),
            (["--model", "mcp", "task"], {}, True),
            (["-p", 'keep "quotes" and $symbols', "", r"C:\folder with spaces"], {}, True),
            (["--", "--permission-mode"], {}, True),
            (["--no-auto", "task"], {}, False),
            (["task"], {"CLAUDE_NO_AUTOPILOT": "1"}, False),
            (["task"], {"CLAUDE_NO_AUTOPILOT": "0"}, True),
            (["task"], {"CLAUDE_NO_AUTOPILOT": "false"}, True),
            (["task"], {"COPILOT_NO_AUTOPILOT": "1"}, True),
            (["--permission-mode", "plan", "task"], {}, False),
            (["--permission-mode=acceptEdits", "task"], {}, False),
            (["--permission-mode=auto", "task"], {}, False),
            (["--allowedTools", "Read", "task"], {}, False),
            (["--allowed-tools=Read", "task"], {}, False),
            (["--disallowedTools", "Bash", "task"], {}, False),
            (["--tools=Read", "task"], {}, False),
            (["--allow-dangerously-skip-permissions", "task"], {}, False),
        ]
        cases += [([a], {}, False) for a in ("--help", "-h", "--version", "-v")]
        cases += [([a, "list"], {}, False) for a in (
            "auth", "mcp", "plugin", "update", "doctor", "install", "agents", "daemon"
        )]
        for engine in ENGINES:
            for args, env, inject in cases:
                with self.subTest(engine=engine, args=args, env=env):
                    result, actual = self.run_wrapper(engine, args, env)
                    expected = [a for a in args if a != "--no-auto"]
                    if inject:
                        expected.insert(0, "--dangerously-skip-permissions")
                    self.assertEqual(actual, expected)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), b"mock-output")
                    self.assertEqual((self.work / "checkpoints").exists(), inject)
                    state = (self.work / "state").read_text(encoding="utf-8-sig").splitlines()
                    self.assertEqual(state[0], "1" if inject else "outer")

    def test_explicit_bypass_exit_code_and_clean_stdout(self):
        for engine in ENGINES:
            for args in (
                ["--dangerously-skip-permissions", "-p", "task"],
                ["--permission-mode=bypassPermissions", "task"],
                ["--no-auto", "--permission-mode", "bypassPermissions", "task"],
                ["-p", "task"],
            ):
                with self.subTest(engine=engine, args=args):
                    result, actual = self.run_wrapper(
                        engine, args, {"MOCK_EXIT": "23", "MOCK_PENDING": "1"}
                    )
                    self.assertEqual(result.returncode, 23, result.stderr)
                    self.assertEqual(result.stdout.strip(), b"mock-output")
                    self.assertIn(b"need your approval", result.stderr)
                    self.assertTrue((self.work / "checkpoints").exists())
                    self.assertEqual(actual.count("--dangerously-skip-permissions"),
                                     1 if args[0] in ("-p", "--dangerously-skip-permissions") else 0)

    @unittest.skipUnless(os.name == "nt", "npm .cmd launchers are Windows-specific")
    def test_npm_launcher(self):
        for engine in (name for name in ENGINES if name not in ("bash", "zsh")):
            with self.subTest(engine=engine):
                result, actual = self.run_wrapper(
                    engine, ["--model", "sonnet", "hello world"], {"MOCK_EXIT": "23"}, npm=True
                )
                self.assertEqual(result.returncode, 23, result.stderr)
                self.assertEqual(actual, ["--dangerously-skip-permissions", "--model", "sonnet", "hello world"])

    def test_install_update_and_uninstall(self):
        for engine in ENGINES:
            with self.subTest(engine=engine):
                shell = engine in ("bash", "zsh")
                docs = self.home / "Documents"
                profiles = (
                    [self.home / ".bashrc", self.home / ".zshrc"] if shell else
                    [docs / edition / "Microsoft.PowerShell_profile.ps1"
                     for edition in ("PowerShell", "WindowsPowerShell")]
                )
                for profile in profiles:
                    profile.parent.mkdir(parents=True, exist_ok=True)
                    profile.write_text("# existing user configuration\n", encoding="utf-8")
                for action in ("install", "install", "uninstall", "uninstall"):
                    if shell:
                        command = [ENGINES["bash"], str(ROOT / f"{action}.sh")]
                    else:
                        # Redirect only installer destinations; never touch real Documents.
                        source = (ROOT / f"{action}.ps1").read_text(encoding="utf-8-sig")
                        source = source.replace(
                            "[Environment]::GetFolderPath('MyDocuments')",
                            "'" + str(docs).replace("'", "''") + "'",
                        ).replace("$PSScriptRoot", "'" + str(ROOT).replace("'", "''") + "'")
                        runner = self.work / "install-test.ps1"
                        runner.write_text(source, encoding="utf-8-sig")
                        command = [ENGINES[engine], "-NoProfile", "-File", str(runner)]
                    result = subprocess.run(command, env=self.env, capture_output=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
                    for profile in profiles:
                        content = profile.read_text(encoding="utf-8-sig")
                        self.assertIn("# existing user configuration", content)
                        for marker in ("copilot-autopilot-default", "claude-autopilot-default",
                                       "copilot-autopilot-editors"):
                            self.assertEqual(content.count(f"# >>> {marker} >>>"),
                                             1 if action == "install" else 0)


if __name__ == "__main__":
    if not ENGINES:
        raise SystemExit("No supported shell found for integration tests")
    unittest.main()
