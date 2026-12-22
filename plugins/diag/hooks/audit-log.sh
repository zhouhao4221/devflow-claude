#!/bin/bash
# audit-log.sh — PostToolUse / PostToolUseFailure Bash Hook
# 将 SSH 命令的执行结果记录到 JSONL 审计日志（按日切分，保留 30 天）
# 只记录 ssh 命令，忽略本地 bash
# 退出码非 0 的命令只触发 PostToolUseFailure，两个事件都要注册，否则失败的 ssh 没有审计
# 缺口：运行中被用户取消的命令两个事件都不触发（2.1.355 实测），没有记录

INPUT=$(cat)
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/_common.sh"

CMD=$(diag_read_command "$INPUT")
[ -z "$CMD" ] && exit 0

PARSED=$(diag_parse_ssh "$CMD")
diag_is_ssh "$PARSED" || exit 0

HOST=$(diag_ssh_host "$PARSED")
# tool_response 没有退出码字段（Claude Code 2.1.355 实测），按事件推断；-1 = 未知，拿不准的一律不写 0
#   成功事件：有输出才记 0。转后台的命令此时还没有结果；带 returnCodeInterpretation 的是退出码非 0 但不算错（如 grep 无匹配）
#   没有任何输出 → unknown：2.1.352 起，因子代理消息转后台的命令也显示为空的成功，与真正的静默成功分不开
#   失败事件：error 首行 "Exit code N"，其余行是命令输出
RESULT=$(printf '%s' "$INPUT" | jq -c '
    (.tool_response | if type == "object" then . else null end) as $r
    | if .hook_event_name == "PostToolUseFailure" then
        ((.error // "") | tostring) as $e
        | ($e | capture("^Exit code (?<n>[0-9]+)(\n|$)") // null) as $m
        | {status: (if .is_interrupt == true then "interrupted" else "failed" end),
           exit: (if $m then ($m.n | tonumber) else -1 end),
           out: (if $m then ($e | sub("^Exit code [0-9]+\n?"; "")) else $e end)}
      else
        {out: ($r.stdout // "")} +
        if $r == null then {status: "unknown", exit: -1}
        elif $r.backgroundTaskId then {status: "background", exit: -1}
        elif $r.interrupted == true then {status: "interrupted", exit: -1}
        elif ($r.exit_code | type) == "number" then
            {status: (if $r.exit_code == 0 then "success" else "failed" end), exit: $r.exit_code}
        elif $r.returnCodeInterpretation then {status: "success", exit: -1}
        elif ($r.stdout // "") == "" and ($r.stderr // "") == "" then {status: "unknown", exit: -1}
        else {status: "success", exit: 0}
        end
      end')
STATUS=$(printf '%s' "$RESULT" | jq -r '.status')
EXIT_CODE=$(printf '%s' "$RESULT" | jq -r '.exit')
STDOUT=$(printf '%s' "$RESULT" | jq -r '.out')
SESSION=$(printf '%s' "$INPUT" | jq -r '.session_id // empty')

# stdout 不落全文，只留哈希（审计可追溯但无敏感泄漏）
if [ -n "$STDOUT" ]; then
    SNIPPET_HASH=$(printf '%s' "$STDOUT" | shasum -a 256 | awk '{print $1}')
    SNIPPET_LEN=${#STDOUT}
else
    SNIPPET_HASH=""
    SNIPPET_LEN=0
fi

AUDIT_DIR="${DIAG_HOME:-$HOME/.claude-diag}/audit"
mkdir -p "$AUDIT_DIR"

DATE=$(date '+%Y-%m-%d')
AUDIT_FILE="$AUDIT_DIR/command_audit-$DATE.jsonl"

# host → service 反查
SERVICE=""
if diag_config_exists; then
    SERVICE=$(_diag_yaml_to_json "$SERVICES_FILE" 2>/dev/null | \
        jq -r --arg h "$HOST" '(.services // []) | map(select(.host == $h)) | .[0].name // ""')
fi

# 读 tmp 白名单 marker（由 write-guard PreToolUse 落盘，以远端命令哈希为 key）
DIAG_SESSION=$(diag_read_session)
REMOTE=$(diag_parse_ssh "$CMD" | jq -r '.remote // empty')
TMP_PATHS="[]"
TMP_VERBS="[]"
DOCKER_CONTAINERS="[]"
DB_QUERIES="[]"
if [ -n "$REMOTE" ] && [ -n "$DIAG_SESSION" ]; then
    KEY=$(printf '%s' "$REMOTE" | shasum -a 256 | awk '{print $1}')
    MARKER="${DIAG_HOME:-$HOME/.claude-diag}/runtime/tmp-${KEY}.json"
    if [ -f "$MARKER" ]; then
        TMP_PATHS=$(jq -c '.tmp_paths // []' "$MARKER")
        TMP_VERBS=$(jq -c '.tmp_verbs // []' "$MARKER")
        DOCKER_CONTAINERS=$(jq -c '.docker_containers // []' "$MARKER")
        DB_QUERIES=$(jq -c '.db_queries // []' "$MARKER")
        rm -f "$MARKER" 2>/dev/null || true
    fi
fi

jq -cn \
    --arg ts "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    --arg host "$HOST" \
    --arg service "$SERVICE" \
    --arg cmd "$CMD" \
    --arg hash "$SNIPPET_HASH" \
    --arg op "$(whoami)" \
    --arg sid "${SESSION:-${CLAUDE_SESSION_ID:-}}" \
    --arg dsid "$DIAG_SESSION" \
    --arg status "$STATUS" \
    --argjson exit "$EXIT_CODE" \
    --argjson slen "$SNIPPET_LEN" \
    --argjson tpaths "$TMP_PATHS" \
    --argjson tverbs "$TMP_VERBS" \
    --argjson dcontainers "$DOCKER_CONTAINERS" \
    --argjson dqueries "$DB_QUERIES" \
    '{
        timestamp: $ts,
        session_id: $sid,
        diag_session_id: $dsid,
        operator: $op,
        host: $host,
        service: $service,
        command: $cmd,
        status: $status,
        exit_code: $exit,
        stdout_length: $slen,
        log_snippet_hash: $hash,
        tmp_write:     (if ($tpaths | length) > 0 then {paths: $tpaths, verbs: $tverbs} else null end),
        docker_exec:   (if ($dcontainers | length) > 0 then {containers: $dcontainers} else null end),
        db_readonly:   (if ($dqueries | length) > 0 then {queries: $dqueries} else null end),
        hooks_passed: ["validate-hooks", "host-whitelist", "command-whitelist", "write-guard"]
    }' >> "$AUDIT_FILE" 2>/dev/null

# 30 天清理
find "$AUDIT_DIR" -name 'command_audit-*.jsonl' -mtime +30 -delete 2>/dev/null

exit 0
