#!/usr/bin/env bash
# autopilot-guard - non-blocking guardrail for unattended Copilot autopilot runs.
#
# POSIX-shell counterpart of assets/autopilot-guard.ps1 (Linux/macOS).
#
# A deny-list that waits for a human would stall an unattended run, which
# defeats the point of autopilot. This guardrail never blocks: it DIVERTS
# irreversible operations into reversible ones and lets the run continue.
#
#   rm -rf <path>        -> moved to ~/.copilot-autopilot/trash (restorable)
#   git push --force     -> local backup ref + downgraded to --force-with-lease
#   git reset --hard     -> checkpoint first, then run
#   git clean -fd[x]     -> checkpoint first, then run
#   git branch -D        -> backup ref first, then run
#   genuinely unsafe ops -> recorded in pending-approval.tsv and skipped, with
#                           an instruction to continue with the rest of the work
#
# Active only while the wrapper exports COPILOT_AUTOPILOT_ACTIVE=1.
# Policy: COPILOT_GUARDRAIL = divert (default) | ask | block | off
set -u

G_HOME="${HOME}/.copilot-autopilot"
G_TRASH="${G_HOME}/trash"
G_TRASH_INDEX="${G_TRASH}/index.tsv"
G_PENDING="${G_HOME}/pending-approval.tsv"
G_LOG="${G_HOME}/autopilot.log"
G_CHECKPOINT="${G_HOME}/tools/autopilot-checkpoint"

# Never let the guard's own helpers re-enter the shims.
export COPILOT_GUARD_BYPASS=1

_glog() {
    printf '%s  guard     | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "${G_LOG}" 2>/dev/null || true
}

_policy() {
    local p
    p="$(printf '%s' "${COPILOT_GUARDRAIL:-divert}" | tr 'A-Z' 'a-z')"
    case "${p}" in divert|ask|block|off) : ;; *) p="divert" ;; esac
    # Unattended runs must never wait for input: 'ask' degrades to 'divert'.
    if [ "${p}" = "ask" ]; then
        if [ -n "${COPILOT_UNATTENDED:-}" ] && [ "${COPILOT_UNATTENDED}" != "0" ]; then p="divert"
        elif [ ! -t 0 ]; then p="divert"; fi
    fi
    printf '%s' "${p}"
}

_pending() {
    mkdir -p "${G_HOME}"
    printf '%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${PWD}" \
        "$(printf '%s' "$1" | tr '\t\r\n' '   ')" "$(printf '%s' "$2" | tr '\t\r\n' '   ')" \
        >> "${G_PENDING}"
    _glog "pending   | $1 :: $2"
}

_checkpoint() {
    [ -x "${G_CHECKPOINT}" ] || return 0
    "${G_CHECKPOINT}" new --label "$1" --path "${2:-.}" --quiet 2>/dev/null || true
}

_real_git() {
    if [ -n "${COPILOT_GUARD_REAL_GIT:-}" ] && [ -x "${COPILOT_GUARD_REAL_GIT}" ]; then
        printf '%s' "${COPILOT_GUARD_REAL_GIT}"; return 0
    fi
    local c
    for c in /usr/bin/git /usr/local/bin/git /opt/homebrew/bin/git; do
        [ -x "$c" ] && { printf '%s' "$c"; return 0; }
    done
    # Last resort: first git on PATH that is not one of our own wrappers.
    local p
    p="$(PATH="$(printf '%s' "${PATH}" | tr ':' '\n' \
            | grep -v -F -e "${G_HOME}/tools" -e "${G_HOME}/shims" | paste -sd: -)" \
        command -v git 2>/dev/null || true)"
    printf '%s' "${p:-git}"
}

# --- protected paths ----------------------------------------------------------
# Resolve to an absolute path without producing a doubled leading slash (which
# MSYS/Git-Bash would otherwise turn into a UNC-style path and break matching).
_abspath() {
    local t="${1%/}" d b
    [ -n "${t}" ] || { printf '/'; return 0; }
    d="$(dirname "${t}")"; b="$(basename "${t}")"
    d="$(cd "${d}" 2>/dev/null && pwd)" || d="$(dirname "${t}")"
    case "${d}" in
        */) printf '%s%s' "${d}" "${b}" ;;
        *)  printf '%s/%s' "${d}" "${b}" ;;
    esac
}

_is_protected() {
    local full
    full="$(_abspath "$1")"
    case "${full%/}" in
        ""|"/"|"/home"|"/Users"|"/usr"|"/etc"|"/var"|"/bin"|"/sbin"|"/lib"|"/opt"|"/root"|"${HOME%/}")
            return 0 ;;
    esac
    return 1
}

cmd_trash() {
    local policy exit_code=0 t full id dest seq=0 base
    policy="$(_policy)"
    for t in "$@"; do
        [ -e "$t" ] || continue
        full="$(_abspath "$t")"

        if _is_protected "$full"; then
            _pending "rm -rf \"$full\"" "refused: protected system/home path"
            printf "autopilot-guard: refused to delete protected path '%s' (recorded for approval; continue with the rest of the work).\n" "$full" >&2
            exit_code=1; continue
        fi

        case "$full" in
            /tmp/*|/var/tmp/*|"${TMPDIR:-/tmp}"*) rm -rf -- "$full"; continue ;;
        esac

        if [ "${policy}" = "block" ]; then
            _pending "rm -rf \"$full\"" "blocked by COPILOT_GUARDRAIL=block"
            printf "autopilot-guard: delete blocked (recorded for approval).\n" >&2
            exit_code=1; continue
        fi

        # One directory per target: `rm a/x b/x` must not overwrite the first
        # `x` with the second. mkdir without -p is atomic, so it also settles a
        # race between two runs started in the same second.
        while :; do
            seq=$((seq + 1))
            id="$(date '+%Y%m%d-%H%M%S')-$$-${seq}"
            dest="${G_TRASH}/${id}"
            mkdir -p "${G_TRASH}"
            mkdir "${dest}" 2>/dev/null && break
        done
        base="$(basename "$full")"
        if ! mv -f -- "$full" "${dest}/${base}" 2>/dev/null; then
            rmdir "${dest}" 2>/dev/null || true
            _pending "rm -rf \"$full\"" "could not be moved to trash"
            printf "autopilot-guard: could not move '%s' to trash (recorded for approval; nothing was deleted).\n" "$full" >&2
            exit_code=1; continue
        fi
        # Tabs/newlines are legal in POSIX file names but would corrupt the index.
        printf '%s\t%s\t%s\t%s\n' "${id}" "$(date '+%Y-%m-%d %H:%M:%S')" \
            "$(printf '%s' "${full}" | tr '\t\r\n' '   ')" \
            "$(printf '%s' "${dest}/${base}" | tr '\t\r\n' '   ')" >> "${G_TRASH_INDEX}"
        _glog "trash     | ${full} -> ${id}"
        printf "autopilot-guard: '%s' moved to trash (%s) instead of being deleted - restore with: autopilot-guard trash-restore %s\n" \
            "$full" "$id" "$id" >&2
    done
    exit "${exit_code}"
}

# --- git policy ---------------------------------------------------------------
# Hand the command back to the shim instead of re-running it here, so the
# original argv is preserved exactly.
_run_as_is() {
    local real="$1"; shift
    [ "${COPILOT_GUARD_SHIM:-}" != "1" ] || exit 99
    exec "${real}" "$@"
}

cmd_exec_git() {
    local policy real sub a i n cpdir="." has_force=0 has_delete=0 has_hard=0 has_cleanforce=0 has_bigD=0 has_mirror=0 has_lease=0
    policy="$(_policy)"
    real="$(_real_git)"
    [ "${policy}" != "off" ] || _run_as_is "${real}" "$@"
    [ $# -gt 0 ] || _run_as_is "${real}" "$@"

    # Skip git's global options (and their values) to find the real subcommand:
    # `git -C dir push --force` must still be seen as a push.
    local -a argv=("$@")
    n=${#argv[@]}; i=0; sub=""
    while [ "${i}" -lt "${n}" ]; do
        a="${argv[$i]}"
        case "${a}" in
            -C|--git-dir|--work-tree|--namespace|--exec-path|--config-env|-c)
                if [ "${a}" = "-C" ] && [ $((i + 1)) -lt "${n}" ]; then cpdir="${argv[$((i + 1))]}"; fi
                i=$((i + 2)) ;;
            -*) i=$((i + 1)) ;;
            *)  sub="${a}"; i=$((i + 1)); break ;;
        esac
    done

    # Only inspect the arguments AFTER the subcommand, so a commit message or a
    # --grep pattern containing "--force" can never trigger a divert.
    while [ "${i}" -lt "${n}" ]; do
        a="${argv[$i]}"
        case "${a}" in
            --force|-f)              has_force=1 ;;
            --force-with-lease|--force-with-lease=*) has_lease=1 ;;
            --delete|-d)             has_delete=1 ;;
            --mirror)                has_mirror=1 ;;
            --hard)                  has_hard=1 ;;
            -D|-[a-zA-Z]*D)          has_bigD=1 ;;
            :?*)                     has_delete=1 ;;
            +?*)                     has_force=1 ;;
            --force=*)               has_cleanforce=1 ;;
            -*f*|-*x*)               has_cleanforce=1 ;;
        esac
        i=$((i + 1))
    done

    case "${sub}" in
        push)
            if [ "${has_delete}" -eq 1 ]; then
                _pending "git $*" "remote branch deletion needs human approval"
                printf "autopilot-guard: skipped remote deletion (recorded in pending-approval.tsv). Continue with the rest of the work.\n" >&2
                exit 1
            fi
            if [ "${has_mirror}" -eq 1 ]; then
                _pending "git $*" "push --mirror can delete remote refs"
                printf "autopilot-guard: skipped push --mirror (recorded in pending-approval.tsv). Continue with the rest of the work.\n" >&2
                exit 1
            fi
            if [ "${has_force}" -eq 1 ]; then
                if [ "${policy}" = "block" ]; then
                    _pending "git $*" "force push blocked by policy"
                    printf "autopilot-guard: force push blocked (recorded for approval).\n" >&2
                    exit 1
                fi
                local branch backup args=()
                branch="$("${real}" --no-pager rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
                if [ -n "${branch}" ]; then
                    backup="refs/autopilot/backup/$(printf '%s' "${branch}" | tr '/' '-')-$(date '+%Y%m%d-%H%M%S')"
                    "${real}" update-ref "${backup}" HEAD 2>/dev/null || true
                    _glog "backup    | ${branch} -> ${backup}"
                fi
                if [ "${has_lease}" -eq 1 ]; then
                    printf "autopilot-guard: force push kept as typed (a local backup ref was saved).\n" >&2
                    _run_as_is "${real}" "$@"
                fi
                local rewrote=0
                for a in "$@"; do
                    case "$a" in
                        --force|-f) args+=("--force-with-lease"); rewrote=1 ;;
                        *) args+=("$a") ;;
                    esac
                done
                if [ "${rewrote}" -eq 0 ]; then
                    # A `+refspec` force push cannot be leased - allow it, the
                    # backup ref above is the recovery path.
                    printf "autopilot-guard: force refspec allowed with a local backup ref saved.\n" >&2
                    _run_as_is "${real}" "$@"
                fi
                printf "autopilot-guard: '--force' downgraded to '--force-with-lease' (local backup ref saved).\n" >&2
                _glog "divert    | git push --force -> --force-with-lease"
                exec "${real}" "${args[@]}"
            fi
            ;;
        reset)
            if [ "${has_hard}" -eq 1 ]; then
                local id; id="$(_checkpoint 'before git reset --hard' "${cpdir}")"
                [ -z "${id}" ] || printf "autopilot-guard: checkpoint %s taken before 'git reset --hard'.\n" "${id}" >&2
            fi
            ;;
        clean)
            if [ "${has_cleanforce}" -eq 1 ] || [ "${has_force}" -eq 1 ]; then
                local id; id="$(_checkpoint 'before git clean' "${cpdir}")"
                [ -z "${id}" ] || printf "autopilot-guard: checkpoint %s taken before 'git clean'.\n" "${id}" >&2
            fi
            ;;
        branch)
            if [ "${has_bigD}" -eq 1 ]; then
                local name="" backup
                for a in "$@"; do
                    case "$a" in -*|branch) ;; *) [ -n "${name}" ] || name="$a" ;; esac
                done
                if [ -n "${name}" ]; then
                    backup="refs/autopilot/backup/$(printf '%s' "${name}" | tr '/' '-')-$(date '+%Y%m%d-%H%M%S')"
                    "${real}" update-ref "${backup}" "${name}" 2>/dev/null || true
                    printf "autopilot-guard: saved '%s' to %s before deleting it.\n" "${name}" "${backup}" >&2
                fi
            fi
            ;;
        filter-branch|filter-repo)
            local id; id="$(_checkpoint "before git ${sub}" "${cpdir}")"
            [ -z "${id}" ] || printf "autopilot-guard: checkpoint %s taken before 'git %s'.\n" "${id}" "${sub}" >&2
            ;;
    esac

    _run_as_is "${real}" "$@"
}

# --- reporting ----------------------------------------------------------------
cmd_pending() {
    [ -s "${G_PENDING}" ] || { echo "Nothing waiting for approval."; return 0; }
    { printf 'WHEN\tWHERE\tCOMMAND\tWHY\n'; cat "${G_PENDING}"; } | column -t -s "$(printf '\t')" 2>/dev/null || cat "${G_PENDING}"
}

cmd_trash_list() {
    [ -s "${G_TRASH_INDEX}" ] || { echo "Trash is empty."; return 0; }
    { printf 'ID\tWHEN\tORIGINAL\n'
      awk -F'\t' '{printf "%s\t%s\t%s\n",$1,$2,$3}' "${G_TRASH_INDEX}"
    } | column -t -s "$(printf '\t')" 2>/dev/null || cat "${G_TRASH_INDEX}"
}

cmd_trash_restore() {
    local wanted="${1:-}" line id origin stored keep
    [ -n "${wanted}" ] || { echo "autopilot-guard: an id is required." >&2; exit 2; }
    [ -s "${G_TRASH_INDEX}" ] || { echo "Trash is empty." >&2; exit 1; }
    keep="$(mktemp)"
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        id="$(printf '%s' "${line}" | cut -f1)"
        case "${id}" in
            "${wanted}"|"${wanted}"*)
                origin="$(printf '%s' "${line}" | cut -f3)"
                stored="$(printf '%s' "${line}" | cut -f4)"
                if [ -e "${stored}" ]; then
                    mkdir -p "$(dirname "${origin}")"
                    mv -f -- "${stored}" "${origin}"
                    printf 'Restored %s\n' "${origin}"
                    _glog "untrash   | ${origin} <- ${id}"
                else
                    printf 'Missing payload for %s\n' "${id}" >&2
                    printf '%s\n' "${line}" >> "${keep}"
                fi ;;
            *) printf '%s\n' "${line}" >> "${keep}" ;;
        esac
    done < "${G_TRASH_INDEX}"
    mv -f "${keep}" "${G_TRASH_INDEX}"
}

cmd_status() {
    printf 'policy        : %s\n' "$(_policy)"
    if [ "${COPILOT_AUTOPILOT_ACTIVE:-}" = "1" ]; then
        printf 'active now    : yes (autopilot run)\n'
    else
        printf 'active now    : no (interactive shell - shims pass through)\n'
    fi
    printf 'pending items : %s   (autopilot-guard pending)\n' "$(grep -c . "${G_PENDING}" 2>/dev/null || echo 0)"
    printf 'trashed items : %s   (autopilot-guard trash-list)\n' "$(grep -c . "${G_TRASH_INDEX}" 2>/dev/null || echo 0)"
    printf 'real git      : %s\n' "$(_real_git)"
}

cmd_help() {
    cat <<'EOF'
autopilot-guard - non-blocking guardrail for unattended autopilot runs

  status                    policy, activity and counters
  pending                   irreversible commands that were skipped for approval
  trash-list                soft-deleted paths
  trash-restore <id>        put a soft-deleted path back
  trash <path>...           quarantine a path (what the `rm` shim calls)
  exec-git <args>...        run git through the policy (what the `git` shim calls)

Policy: COPILOT_GUARDRAIL = divert (default) | ask | block | off
Active only while COPILOT_AUTOPILOT_ACTIVE=1, i.e. during a wrapped `copilot`
run - your own interactive commands are never touched.
EOF
}

mkdir -p "${G_HOME}" "${G_TRASH}"

CMD="${1:-help}"; [ $# -eq 0 ] || shift
case "${CMD}" in
    exec-git)      cmd_exec_git "$@" ;;
    trash)         cmd_trash "$@" ;;
    pending)       cmd_pending ;;
    trash-list)    cmd_trash_list ;;
    trash-restore) cmd_trash_restore "$@" ;;
    status)        cmd_status ;;
    *)             cmd_help ;;
esac
