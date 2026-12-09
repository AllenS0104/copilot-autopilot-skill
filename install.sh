#!/usr/bin/env bash
# Install/update Copilot and Claude Code wrappers into the bash and zsh rc files.
#
# Idempotently inserts the marker-delimited blocks from
# assets/copilot-autopilot.sh, assets/claude-autopilot.sh and assets/editor-autopilot.sh
# (the VS Code / Antigravity / fork configurator) into ~/.bashrc and ~/.zshrc.
# If a block already exists (between its markers) it is replaced; otherwise it
# is appended.
#
# Works on Ubuntu/Linux and macOS.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# "asset-file|begin-marker|end-marker" for every block this installer manages.
ASSETS='copilot-autopilot.sh|# >>> copilot-autopilot-default >>>|# <<< copilot-autopilot-default <<<
claude-autopilot.sh|# >>> claude-autopilot-default >>>|# <<< claude-autopilot-default <<<
editor-autopilot.sh|# >>> copilot-autopilot-editors >>>|# <<< copilot-autopilot-editors <<<'

for rc in "${HOME}/.bashrc" "${HOME}/.zshrc"; do
    touch "${rc}"
    printf '%s\n' "${ASSETS}" | while IFS='|' read -r asset_file begin_marker end_marker; do
        [ -n "${asset_file}" ] || continue
        asset="${SCRIPT_DIR}/assets/${asset_file}"
        [ -f "${asset}" ] || { echo "Missing asset: ${asset}" >&2; exit 1; }

        tmp="$(mktemp)"
        # Strip any existing block between the markers.
        awk -v b="${begin_marker}" -v e="${end_marker}" '
            index($0, b) { skip=1 }
            skip { if (index($0, e)) skip=0; next }
            { print }
        ' "${rc}" > "${tmp}"

        had_block=0
        grep -qF "${begin_marker}" "${rc}" && had_block=1

        # Drop trailing blank lines, then append a fresh copy of the block.
        awk 'NF{p=NR} {a[NR]=$0} END{for(i=1;i<=p;i++) print a[i]}' "${tmp}" > "${rc}"
        if [ -s "${rc}" ]; then printf '\n' >> "${rc}"; fi
        cat "${asset}" >> "${rc}"

        if [ "${had_block}" -eq 1 ]; then
            echo "Updated ${asset_file} block in ${rc}"
        else
            echo "Appended ${asset_file} block to ${rc}"
        fi
        rm -f "${tmp}"
    done
done

# The checkpoint engine ships as a standalone tool so it is callable from any
# shell - including the non-profile subshells the Copilot CLI itself spawns.
TOOLS_BIN="${HOME}/.copilot-autopilot/tools"
mkdir -p "${TOOLS_BIN}"
CP_SRC="${SCRIPT_DIR}/assets/autopilot-checkpoint.sh"
[ -f "${CP_SRC}" ] || { echo "Missing asset: ${CP_SRC}" >&2; exit 1; }
cp "${CP_SRC}" "${TOOLS_BIN}/autopilot-checkpoint"
sed -i 's/\r$//' "${TOOLS_BIN}/autopilot-checkpoint" 2>/dev/null || true
chmod +x "${TOOLS_BIN}/autopilot-checkpoint"
echo "Installed autopilot-checkpoint into ${TOOLS_BIN}"

# The guardrail engine + its PATH shims. The shims dir is deliberately NOT put
# on PATH here: the wrapper prepends it only while a `copilot` run is in flight,
# so interactive commands are never intercepted.
GUARD_SRC="${SCRIPT_DIR}/assets/autopilot-guard.sh"
[ -f "${GUARD_SRC}" ] || { echo "Missing asset: ${GUARD_SRC}" >&2; exit 1; }
cp "${GUARD_SRC}" "${TOOLS_BIN}/autopilot-guard"
sed -i 's/\r$//' "${TOOLS_BIN}/autopilot-guard" 2>/dev/null || true
chmod +x "${TOOLS_BIN}/autopilot-guard"

SHIMS_DIR="${HOME}/.copilot-autopilot/shims"
mkdir -p "${SHIMS_DIR}"
# Resolve the REAL binaries with our own wrapper dirs removed from PATH: the
# installer may itself be run from inside an autopilot session, and baking a
# shim path into a shim would recurse forever.
_clean_path="$(printf '%s' "${PATH}" | tr ':' '\n' \
    | grep -v -F -e "${SHIMS_DIR}" -e "${TOOLS_BIN}" | paste -sd: -)"
REAL_GIT="$(PATH="${_clean_path}" command -v git || echo /usr/bin/git)"
REAL_RM="$(PATH="${_clean_path}" command -v rm || echo /bin/rm)"
for shim in git rm; do
    tmpl="${SCRIPT_DIR}/assets/shims/${shim}.tmpl"
    [ -f "${tmpl}" ] || { echo "Missing asset: ${tmpl}" >&2; exit 1; }
    sed -e 's/\r$//' \
        -e "s#@@REAL_GIT@@#${REAL_GIT}#g" -e "s#@@REAL_RM@@#${REAL_RM}#g" \
        "${tmpl}" > "${SHIMS_DIR}/${shim}"
    chmod +x "${SHIMS_DIR}/${shim}"
done
echo "Installed guardrail shims (git, rm) into ${SHIMS_DIR}"

echo
echo "Done. Reload with:  source ~/.bashrc   (or)   source ~/.zshrc"
echo "CLI wrappers: copilot / claude (trusted environments only; --no-auto disables injection)"
echo "Then configure editors with:  set_editor_autopilot"
echo "Recovery points:  autopilot-checkpoint list  /  autopilot-checkpoint restore <id> --dry-run"
echo "Guardrail:        autopilot-guard status  /  autopilot-guard pending"
