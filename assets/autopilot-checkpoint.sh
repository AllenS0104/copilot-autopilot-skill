#!/usr/bin/env bash
# autopilot-checkpoint - recovery points for unattended Copilot autopilot runs.
#
# POSIX-shell counterpart of assets/autopilot-checkpoint.ps1 (Linux/macOS).
#
# A checkpoint is a real git commit object that NEVER touches the branch, HEAD,
# the index or the working tree:
#   * inside a git repo  -> stored under refs/autopilot/cp-<id> of that repo
#                           (objects are de-duplicated; refs/autopilot/* is not
#                           pushed by `git push`).
#   * outside a git repo -> a shadow repo under
#                           ~/.copilot-autopilot/checkpoints/shadow/ is used,
#                           with a built-in exclude list (node_modules, .venv,
#                           build output, ...).
#
# Metadata: ~/.copilot-autopilot/checkpoints/index.tsv
#   id \t created \t mode \t root \t branch \t head \t commit \t label
#
# LIMITS: files only. It cannot undo pushed commits, DB migrations, deleted
# cloud resources or any other network side effect.
set -u

CP_HOME="${HOME}/.copilot-autopilot"
CP_ROOT="${CP_HOME}/checkpoints"
CP_INDEX="${CP_ROOT}/index.tsv"
CP_SHADOW="${CP_ROOT}/shadow"
CP_EXCLUDES="${CP_ROOT}/excludes.txt"
CP_PRUNE_STAMP="${CP_ROOT}/last-prune.txt"
CP_SKIPDIR="${CP_ROOT}/skipped"
CP_LOG="${CP_HOME}/autopilot.log"

export GIT_AUTHOR_NAME="copilot-autopilot"
export GIT_AUTHOR_EMAIL="autopilot@localhost"
export GIT_COMMITTER_NAME="copilot-autopilot"
export GIT_COMMITTER_EMAIL="autopilot@localhost"
# The guardrail puts a `git` shim on PATH during autopilot runs; tell it to get
# out of the way so our own plumbing calls are never intercepted.
export COPILOT_GUARD_BYPASS=1

CMD="help"; CP_ID=""; CP_LABEL=""; CP_PATH="."; CP_KEEP=50; CP_DAYS=14
CP_CLEAN=0; CP_DRYRUN=0; CP_ALL=0; CP_QUIET=0

_log() { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "${CP_LOG}" 2>/dev/null || true; }
_say() { [ "${CP_QUIET}" -eq 1 ] || printf '%s\n' "$1"; }
_die() { printf 'autopilot-checkpoint: %s\n' "$1" >&2; exit 1; }

_init_home() {
    mkdir -p "${CP_ROOT}" "${CP_SHADOW}" "${CP_SKIPDIR}"
    [ -f "${CP_EXCLUDES}" ] || cat > "${CP_EXCLUDES}" <<'EOF'
# Paths never captured by a shadow-repo checkpoint.
node_modules/
.venv/
venv/
__pycache__/
.mypy_cache/
.pytest_cache/
.gradle/
target/
dist/
build/
bin/
obj/
.next/
.nuxt/
.terraform/
*.log
*.tmp
.DS_Store
EOF
}

# --- context resolution -------------------------------------------------------
CTX_MODE=""; CTX_ROOT=""; CTX_GITDIR=""; CTX_BRANCH=""; CTX_HEAD=""

_resolve_ctx() {
    local target="$1" full
    full="$(cd "${target}" 2>/dev/null && pwd)" || _die "no such directory: ${target}"

    if ( cd "${full}" && git rev-parse --show-toplevel >/dev/null 2>&1 ); then
        CTX_MODE="repo"
        CTX_ROOT="$(cd "${full}" && git rev-parse --show-toplevel)"
        CTX_GITDIR="$(cd "${full}" && git rev-parse --absolute-git-dir)"
        CTX_BRANCH="$(cd "${full}" && git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
        CTX_HEAD="$(cd "${full}" && git rev-parse --short HEAD 2>/dev/null || true)"
        return 0
    fi

    local key
    if command -v shasum >/dev/null 2>&1; then
        key="$(printf '%s' "${full}" | shasum | cut -c1-12)"
    else
        key="$(printf '%s' "${full}" | sha1sum | cut -c1-12)"
    fi
    CTX_MODE="shadow"; CTX_ROOT="${full}"; CTX_BRANCH=""; CTX_HEAD=""
    CTX_GITDIR="${CP_SHADOW}/${key}.git"
    if [ ! -d "${CTX_GITDIR}" ]; then
        git init --bare --quiet -- "${CTX_GITDIR}"
        printf '%s\n' "${full}" > "${CTX_GITDIR}/autopilot-source.txt"
    fi
    git --git-dir="${CTX_GITDIR}" config core.excludesFile "${CP_EXCLUDES}"
}

# Run git against the resolved context. Use _gi to supply a temp index file.
_g()  { ( cd "${CTX_ROOT}" && git --no-pager --git-dir="${CTX_GITDIR}" --work-tree="${CTX_ROOT}" "$@" ); }
_gi() { local idx="$1"; shift
        ( cd "${CTX_ROOT}" && GIT_INDEX_FILE="${idx}" git --no-pager --git-dir="${CTX_GITDIR}" --work-tree="${CTX_ROOT}" "$@" ); }

# --- index helpers ------------------------------------------------------------
_index_rows() { [ -f "${CP_INDEX}" ] && cat "${CP_INDEX}" || true; }

_field() { printf '%s' "$1" | cut -d"$(printf '\t')" -f"$2"; }

# On Windows the same directory reaches the index as `C:\x` (PowerShell) or
# `C:/x` (Git Bash); fold those to one key so both shells see the same
# checkpoints. POSIX paths are left untouched (they are case sensitive).
_rootkey() {
    local p="${1%/}"
    case "${p}" in
        [A-Za-z]:*) printf '%s' "$(printf '%s' "${p}" | tr '\\' '/' | tr 'A-Z' 'a-z')" ;;
        *)          printf '%s' "${p}" ;;
    esac
}

# awk twin of _rootkey.
_AWK_ROOTKEY='function rk(p){ sub(/\/$/,"",p); if (p ~ /^[A-Za-z]:/) { gsub(/\\/,"/",p); p=tolower(p) } return p }'

# Echo the matching index line (exact id, then prefix, then newest for root).
_find_entry() {
    local wanted="$1" root="$2" rows line hit="" rkey
    rkey="$(_rootkey "${root}")"
    rows="$(_index_rows)"
    [ -n "${rows}" ] || _die "no checkpoints recorded yet."
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        [ "$(_rootkey "$(_field "${line}" 4)")" = "${rkey}" ] || continue
        if [ -z "${wanted}" ]; then
            hit="${line}"
        else
            case "$(_field "${line}" 1)" in
                "${wanted}"|"${wanted}"*) hit="${line}" ;;
            esac
        fi
    done <<EOF
${rows}
EOF
    [ -n "${hit}" ] || _die "no checkpoint matches id '${wanted:-<latest>}' in ${root}"
    printf '%s' "${hit}"
}

# --- commands -----------------------------------------------------------------

# Per-file size cap for snapshots; COPILOT_CHECKPOINT_MAX_MB=0 disables it.
_cp_max_bytes() {
    local mb="${COPILOT_CHECKPOINT_MAX_MB:-50}"
    case "${mb}" in (*[!0-9]*|'') mb=50 ;; esac
    printf '%s' "$(( mb * 1024 * 1024 ))"
}

# Files that are new or modified are the only ones that can cost disk space
# (unchanged blobs are de-duplicated), so that is the only set worth measuring.
# Prints one relative path per line.
_oversized_paths() {
    local limit sz
    limit="$(_cp_max_bytes)"
    [ "${limit}" -gt 0 ] || return 0
    _g ls-files -o -m --exclude-standard -- . 2>/dev/null | while IFS= read -r rel; do
        [ -n "${rel}" ] || continue
        [ -f "${CTX_ROOT}/${rel}" ] || continue
        sz="$(wc -c < "${CTX_ROOT}/${rel}" 2>/dev/null | tr -d ' ')"
        [ -n "${sz}" ] || continue
        if [ "${sz}" -gt "${limit}" ]; then printf '%s\n' "${rel}"; fi
    done
    return 0
}

cp_new() {
    local label="${1:-${CP_LABEL}}"
    _init_home
    _resolve_ctx "${CP_PATH}"

    local id ref tmp tree parent prev commit msg safe
    id="$(date '+%Y%m%d-%H%M%S')-$(od -An -N2 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n' | cut -c1-4)"
    [ -n "${id##*-}" ] || id="${id}$$"
    ref="refs/autopilot/cp-${id}"
    safe="$(printf '%s' "${label}" | tr '\t\r\n' '   ')"
    tmp="$(mktemp "${TMPDIR:-/tmp}/autopilot-cp-XXXXXX.index")"
    rm -f "${tmp}"

    _gi "${tmp}" read-tree HEAD >/dev/null 2>&1 || true

    # Oversized files are skipped entirely: not captured, and dropped from the
    # tree so `restore` leaves them alone instead of reverting them to a stale
    # version.
    local skipped nskip
    skipped="$(_oversized_paths)"
    if [ -n "${skipped}" ]; then
        set --
        while IFS= read -r rel; do
            [ -n "${rel}" ] || continue
            set -- "$@" ":(exclude)${rel}"
        done <<EOF
${skipped}
EOF
        _gi "${tmp}" add -A -- . "$@" >/dev/null 2>&1 || \
            _say "checkpoint: some paths could not be staged (continuing)."
        while IFS= read -r rel; do
            [ -n "${rel}" ] || continue
            _gi "${tmp}" update-index --force-remove -- "${rel}" >/dev/null 2>&1 || true
        done <<EOF
${skipped}
EOF
        nskip="$(printf '%s\n' "${skipped}" | grep -c . || true)"
        printf '%s\n' "${skipped}" > "${CP_SKIPDIR}/${id}.txt" 2>/dev/null || true
        _say "checkpoint: skipped ${nskip} file(s) over $(( $(_cp_max_bytes) / 1024 / 1024 )) MB (not captured, left untouched by restore)."
    else
        _gi "${tmp}" add -A -- . >/dev/null 2>&1 || \
            _say "checkpoint: some paths could not be staged (continuing)."
    fi
    tree="$(_gi "${tmp}" write-tree 2>/dev/null)" || tree=""
    rm -f "${tmp}"
    [ -n "${tree}" ] || _die "git write-tree failed in ${CTX_ROOT}"

    # Parent chain: previous checkpoint for this root, else HEAD.
    parent=""
    prev="$(_index_rows | awk -F'\t' -v r="${CTX_ROOT}" "${_AWK_ROOTKEY}"' rk($4)==rk(r) {c=$7} END{print c}')"
    if [ -n "${prev}" ] && _g cat-file -e "${prev}^{commit}" 2>/dev/null; then
        parent="${prev}"
    fi
    if [ -z "${parent}" ] && [ "${CTX_MODE}" = "repo" ]; then
        parent="$(_g rev-parse --verify -q HEAD 2>/dev/null || true)"
    fi

    msg="autopilot checkpoint ${id}"
    [ -z "${safe}" ] || msg="${msg} - ${safe}"
    if [ -n "${parent}" ]; then
        commit="$(_g commit-tree "${tree}" -p "${parent}" -m "${msg}")"
    else
        commit="$(_g commit-tree "${tree}" -m "${msg}")"
    fi
    [ -n "${commit}" ] || _die "git commit-tree failed"
    _g update-ref "${ref}" "${commit}"

    mkdir -p "${CP_ROOT}"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "${id}" "$(date '+%Y-%m-%d %H:%M:%S')" "${CTX_MODE}" "${CTX_ROOT}" \
        "${CTX_BRANCH}" "${CTX_HEAD}" "${commit}" "${safe}" >> "${CP_INDEX}"

    _log "checkpoint| ${id} ${CTX_MODE} ${CTX_ROOT} ${safe}"
    if [ "${CP_QUIET}" -eq 1 ]; then
        printf '%s\n' "${id}"
    else
        _say "checkpoint ${id}  [${CTX_MODE}]  ${CTX_ROOT}${safe:+  (${safe})}"
    fi
    CP_LAST_ID="${id}"
}

cp_list() {
    _init_home
    local filter=""
    if [ "${CP_ALL}" -eq 0 ]; then _resolve_ctx "${CP_PATH}"; filter="${CTX_ROOT}"; fi
    if [ ! -s "${CP_INDEX}" ]; then _say "No checkpoints yet."; return 0; fi
    { printf 'ID\tCREATED\tMODE\tBRANCH\tHEAD\tLABEL\tROOT\n'
      awk -F'\t' -v r="${filter}" "${_AWK_ROOTKEY}"' r=="" || rk($4)==rk(r) {printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n",$1,$2,$3,$5,$6,$8,$4}' "${CP_INDEX}"
    } | column -t -s "$(printf '\t')" 2>/dev/null || \
      awk -F'\t' -v r="${filter}" "${_AWK_ROOTKEY}"' r=="" || rk($4)==rk(r)' "${CP_INDEX}"
}

cp_show() {
    _init_home; _resolve_ctx "${CP_PATH}"
    local e; e="$(_find_entry "${CP_ID}" "${CTX_ROOT}")"
    printf 'id      : %s\n' "$(_field "${e}" 1)"
    printf 'created : %s\n' "$(_field "${e}" 2)"
    printf 'mode    : %s\n' "$(_field "${e}" 3)"
    printf 'root    : %s\n' "$(_field "${e}" 4)"
    printf 'branch  : %s @ %s\n' "$(_field "${e}" 5)" "$(_field "${e}" 6)"
    printf 'commit  : %s\n' "$(_field "${e}" 7)"
    printf 'label   : %s\n\n' "$(_field "${e}" 8)"
    _g show --stat --oneline "$(_field "${e}" 7)"
}

cp_diff() {
    _init_home; _resolve_ctx "${CP_PATH}"
    local e commit tmp tree out id skipfile rel
    e="$(_find_entry "${CP_ID}" "${CTX_ROOT}")"; commit="$(_field "${e}" 7)"
    id="$(_field "${e}" 1)"; skipfile="${CP_SKIPDIR}/${id}.txt"
    tmp="$(mktemp "${TMPDIR:-/tmp}/autopilot-cpdiff-XXXXXX.index")"; rm -f "${tmp}"
    _gi "${tmp}" read-tree "${commit}" >/dev/null 2>&1 || true

    # Oversized files were never captured: staging them here would write the
    # very objects the checkpoint avoided, and show them as "added".
    set --
    if [ -f "${skipfile}" ]; then
        while IFS= read -r rel; do
            [ -n "${rel}" ] && set -- "$@" ":(exclude)${rel}"
        done < "${skipfile}"
    fi
    while IFS= read -r rel; do
        [ -n "${rel}" ] && set -- "$@" ":(exclude)${rel}"
    done <<EOF
$(_oversized_paths)
EOF
    _gi "${tmp}" add -A -- . "$@" >/dev/null 2>&1 || true
    tree="$(_gi "${tmp}" write-tree 2>/dev/null)"
    rm -f "${tmp}"
    out="$(_g diff --stat "${commit}" "${tree}" 2>/dev/null || true)"
    if [ -z "${out}" ]; then _say "No differences since checkpoint $(_field "${e}" 1)."
    else printf 'Changes since checkpoint %s:\n%s\n' "$(_field "${e}" 1)" "${out}"; fi
}

cp_restore() {
    _init_home; _resolve_ctx "${CP_PATH}"
    local e commit id extra n safety skipfile nskipped
    e="$(_find_entry "${CP_ID}" "${CTX_ROOT}")"
    commit="$(_field "${e}" 7)"; id="$(_field "${e}" 1)"
    skipfile="${CP_SKIPDIR}/${id}.txt"
    [ -f "${skipfile}" ] || skipfile=""

    # Files that exist now but not in the checkpoint (created since). Files that
    # were skipped at capture time are not "new" - they were never captured.
    extra="$(comm -23 \
        <(_g ls-files -co --exclude-standard | sort) \
        <( { _g ls-tree -r --name-only "${commit}"; [ -n "${skipfile}" ] && cat "${skipfile}"; } | sort))"
    n="$(printf '%s' "${extra}" | grep -c . || true)"

    if [ "${CP_DRYRUN}" -eq 1 ]; then
        _say "DRY RUN - would restore working tree of ${CTX_ROOT} to checkpoint ${id}"
        cp_diff
        if [ "${n}" -gt 0 ]; then
            if [ "${CP_CLEAN}" -eq 1 ]; then
                _say "Created since the checkpoint (${n} file(s)) - would be DELETED by --clean:"
            else
                _say "Created since the checkpoint (${n} file(s)) - would be kept:"
            fi
            printf '%s\n' "${extra}" | head -50 | sed 's/^/  /'
        fi
        return 0
    fi

    # A safety checkpoint of the current state, so a restore is itself undoable.
    CP_LAST_ID=""
    cp_new "pre-restore of ${id}"
    safety="${CP_LAST_ID}"

    # Files skipped at capture time (too large) were never in the tree; without
    # excluding them `git restore --source` would DELETE them from the worktree.
    set --
    nskipped=0
    if [ -n "${skipfile}" ]; then
        while IFS= read -r rel; do
            [ -n "${rel}" ] || continue
            set -- "$@" ":(exclude)${rel}"
            nskipped=$((nskipped+1))
        done < "${skipfile}"
    fi

    if ! _g restore --source "${commit}" --worktree -- . "$@" 2>/dev/null; then
        _g checkout "${commit}" -- . "$@" || _die "restore failed"
    fi
    [ "${nskipped}" -gt 0 ] && _say "Left ${nskipped} oversized file(s) untouched (never captured)."

    if [ "${CP_CLEAN}" -eq 1 ] && [ "${n}" -gt 0 ]; then
        printf '%s\n' "${extra}" | while IFS= read -r rel; do
            [ -n "${rel}" ] && rm -rf -- "${CTX_ROOT}/${rel}"
        done
        _say "Deleted ${n} file(s) created after the checkpoint."
    elif [ "${n}" -gt 0 ]; then
        _say "Kept ${n} file(s) created after the checkpoint (use --clean to delete them)."
    fi

    _log "restore   | ${CTX_ROOT} -> ${id} (safety ${safety})"
    _say "Restored ${CTX_ROOT} to checkpoint ${id}. Undo with: autopilot-checkpoint restore ${safety}"
}

cp_prune() {
    _init_home
    [ -s "${CP_INDEX}" ] || {
        _say "No checkpoints to prune."
        date '+%Y-%m-%d %H:%M:%S' > "${CP_PRUNE_STAMP}" 2>/dev/null || true
        return 0
    }
    local cutoff keep_tmp drop_tmp line root id kept dropped shadow_dirs
    if date -d '@0' >/dev/null 2>&1; then
        cutoff="$(date -d "-${CP_DAYS} days" '+%Y-%m-%d %H:%M:%S')"     # GNU
    else
        cutoff="$(date -v-"${CP_DAYS}"d '+%Y-%m-%d %H:%M:%S')"          # BSD/macOS
    fi
    keep_tmp="$(mktemp)"; drop_tmp="$(mktemp)"

    # Keep the newest CP_KEEP per root, and only if newer than the cutoff.
    awk -F'\t' -v keep="${CP_KEEP}" -v cutoff="${cutoff}" \
        -v keepf="${keep_tmp}" -v dropf="${drop_tmp}" '
        { rows[NR]=$0; root[NR]=$4; created[NR]=$2; n=NR; count[$4]++ }
        END {
            for (i=n; i>=1; i--) {
                r=root[i]; seen[r]++
                if (seen[r] <= keep && created[i] >= cutoff) print rows[i] > keepf
                else print rows[i] > dropf
            }
        }' "${CP_INDEX}"

    dropped=0
    shadow_dirs="$(mktemp)"
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        dropped=$((dropped+1))
        root="$(_field "${line}" 4)"; id="$(_field "${line}" 1)"
        if [ -d "${root}" ]; then
            _resolve_ctx "${root}" && _g update-ref -d "refs/autopilot/cp-${id}" 2>/dev/null || true
            [ "${CTX_MODE}" = "shadow" ] && printf '%s\n' "${CTX_GITDIR}" >> "${shadow_dirs}"
        fi
        rm -f "${CP_SKIPDIR}/${id}.txt" 2>/dev/null || true
    done < "${drop_tmp}"

    sort "${keep_tmp}" > "${CP_INDEX}"
    kept="$(grep -c . "${CP_INDEX}" || true)"
    rm -f "${keep_tmp}" "${drop_tmp}"

    # Deleting the ref only makes the objects unreachable. Shadow repos are ours,
    # so reclaim them now; inside a user repo we leave that to their own `git gc`.
    sort -u "${shadow_dirs}" 2>/dev/null | while IFS= read -r d; do
        [ -n "${d}" ] && git --git-dir="${d}" gc --prune=now --quiet >/dev/null 2>&1 || true
    done
    rm -f "${shadow_dirs}"

    _log "prune     | removed ${dropped}, kept ${kept}"
    _say "Pruned ${dropped} checkpoint(s); ${kept} kept."
    date '+%Y-%m-%d %H:%M:%S' > "${CP_PRUNE_STAMP}" 2>/dev/null || true
}

# Called by the wrapper: prune at most once a day, quietly, never fatally.
cp_auto_prune() {
    _init_home
    if [ -f "${CP_PRUNE_STAMP}" ]; then
        local last now
        last="$(cat "${CP_PRUNE_STAMP}" 2>/dev/null || true)"
        now="$(date '+%Y-%m-%d %H:%M:%S')"
        # Same calendar day -> nothing to do.
        [ "${last%% *}" = "${now%% *}" ] && return 0
    fi
    CP_QUIET=1
    cp_prune || true
}

cp_help() {
    cat <<'EOF'
autopilot-checkpoint - recovery points for unattended Copilot autopilot runs

  new     [--label "..."] [--path DIR]      create a checkpoint (cheap, non-invasive)
  list    [--all] [--path DIR]              list checkpoints (default: this directory)
  show    <id> [--path DIR]                 metadata + stat of one checkpoint
  diff    [<id>] [--path DIR]               what changed since a checkpoint
  restore <id> [--dry-run] [--clean]        roll the working tree back
  prune   [--keep 50] [--days 14]           drop old checkpoints (frees git objects)

Notes
  * Snapshots are git commit objects under refs/autopilot/* (or a shadow repo
    outside git). HEAD, the branch and the index are never modified.
  * `restore` first takes a safety checkpoint, so a restore is itself undoable.
  * Ignored files (.gitignore) are NOT captured.
  * Unchanged files cost nothing (git de-duplicates); files larger than
    COPILOT_CHECKPOINT_MAX_MB (default 50, 0 = no limit) are skipped.
  * The wrapper prunes automatically once a day (--keep 50 --days 14).
  * Files only. It cannot undo pushed commits, DB migrations or cloud changes.
EOF
}

# --- arg parsing --------------------------------------------------------------
if [ $# -gt 0 ]; then
    case "$1" in
        new|list|show|diff|restore|prune|auto-prune|help) CMD="$1"; shift ;;
        -h|--help) CMD="help"; shift ;;
        *) CMD="help" ;;
    esac
fi
while [ $# -gt 0 ]; do
    case "$1" in
        --label|-l) CP_LABEL="$2"; shift 2 ;;
        --path|-C)  CP_PATH="$2"; shift 2 ;;
        --keep)     CP_KEEP="$2"; shift 2 ;;
        --days)     CP_DAYS="$2"; shift 2 ;;
        --clean)    CP_CLEAN=1; shift ;;
        --dry-run|-n) CP_DRYRUN=1; shift ;;
        --all|-a)   CP_ALL=1; shift ;;
        --quiet|-q) CP_QUIET=1; shift ;;
        -*)         _die "unknown option: $1" ;;
        *)          CP_ID="$1"; shift ;;
    esac
done

command -v git >/dev/null 2>&1 || _die "git is required."

case "${CMD}" in
    new)     cp_new ;;
    list)    cp_list ;;
    show)    cp_show ;;
    diff)    cp_diff ;;
    restore) cp_restore ;;
    prune)   cp_prune ;;
    auto-prune) cp_auto_prune ;;
    *)       cp_help ;;
esac
