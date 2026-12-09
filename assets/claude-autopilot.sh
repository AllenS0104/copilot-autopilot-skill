# >>> claude-autopilot-default >>>
# Loaded after copilot-autopilot.sh to reuse logging, checkpoints and guardrails.
# A subshell keeps PATH and guard activation local, even with errexit enabled.
claude() (
    local forwarded=() inject=1 explicit_bypass=0 a previous=''
    for a in "$@"; do
        if [ "$a" = "--no-auto" ]; then inject=0; continue; fi
        forwarded+=("$a")
    done
    case "${CLAUDE_NO_AUTOPILOT:-}" in
        ''|0|false|False|FALSE) ;;
        *) inject=0 ;;
    esac
    for a in "${forwarded[@]}"; do
        case "$a" in
            auth|mcp|plugin|plugins|install|update|upgrade|doctor|setup-token|help|\
agents|attach|auto-mode|daemon|gateway|import|logs|purge|remote-control|rc|\
respawn|rm|self-hosted-runner|stop|kill|ultrareview) inject=0 ;;
        esac
        break
    done
    for a in "${forwarded[@]}"; do
        [ "$a" = "--" ] && break
        case "$a" in
            --help|-h|--version|-v|-V|--dangerously-skip-permissions|\
--allow-dangerously-skip-permissions|--permission-mode|--permission-mode=*|\
--allowedTools|--allowedTools=*|--allowed-tools|--allowed-tools=*|\
--disallowedTools|--disallowedTools=*|--disallowed-tools|--disallowed-tools=*|\
--tools|--tools=*) inject=0 ;;
        esac
        if [ "$a" = "--dangerously-skip-permissions" ] || \
           [ "$a" = "--permission-mode=bypassPermissions" ] || \
           { [ "$previous" = "--permission-mode" ] && [ "$a" = "bypassPermissions" ]; }; then
            explicit_bypass=1
        fi
        previous="$a"
    done
    if [ "$inject" -eq 0 ] && [ "$explicit_bypass" -eq 0 ]; then
        _copilot_autopilot_log "manual    | claude ${forwarded[*]}"
        command claude "${forwarded[@]}"
        return $?
    fi

    local cp_id pending_before trash_before rc
    cp_id="$(_copilot_autopilot_run_checkpoint "${forwarded[*]}")"
    _copilot_autopilot_log "autopilot | claude ${forwarded[*]}${cp_id:+ [checkpoint ${cp_id}]}"
    pending_before="$(_copilot_autopilot_guard_count "${COPILOT_PENDING}")"
    trash_before="$(_copilot_autopilot_guard_count "${COPILOT_AUTOPILOT_HOME}/trash/index.tsv")"
    [ "$inject" -eq 0 ] || forwarded=(--dangerously-skip-permissions "${forwarded[@]}")
    [ ! -d "${COPILOT_SHIMS}" ] || PATH="${COPILOT_SHIMS}:${PATH}"
    export PATH
    if COPILOT_AUTOPILOT_ACTIVE=1 command claude "${forwarded[@]}"; then
        rc=0
    else
        rc=$?
    fi
    _copilot_autopilot_guard_summary "${pending_before}" "${trash_before}" >&2
    return "$rc"
)
# <<< claude-autopilot-default <<<
