#!/bin/bash
# _common.sh — Diag Hook 共享函数
#
# 由各 Hook 脚本 source，暴露：
# - diag_read_command：从 Hook stdin JSON 中提取 tool_input.command
# - diag_parse_ssh：解析 ssh 命令 → JSON {is_ssh, host, remote}；解析器失败且命令含 ssh 时返回 ambiguous
# - diag_is_ssh / diag_ssh_host / diag_ssh_remote：便捷取值
# - diag_deny / diag_allow：输出 PreToolUse 决策
# - diag_require_deps：缺 jq/python3 时对 ssh 命令失败即拦截（仅 PreToolUse 脚本调用）

# 解析插件根（Claude Code 调用 Hook 时注入 CLAUDE_PLUGIN_ROOT）
DIAG_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# 依赖缺失时失败即拦截（PreToolUse 风控脚本在 source 本文件后显式调用；PostToolUse 的 audit-log 不调）：
# 没有 jq 取到的命令为空、diag_deny 输出不了 JSON，会静默放行；exit 0 不算 hook 失败，
# onFailure: "block" 兜不住，所以这里显式 exit 2。只拦命令含 ssh 的：风控链只管 ssh，
# 不能因缺依赖拦掉所有 Bash。命令用剩下的那个工具取；两个都缺才退回整段输入匹配（偏严）。
diag_require_deps() {
    local missing="" d text
    for d in jq python3; do
        command -v "$d" >/dev/null 2>&1 || missing="$missing $d"
    done
    [ -z "$missing" ] && return 0
    if command -v jq >/dev/null 2>&1; then
        text=$(printf '%s' "${INPUT:-}" | jq -r '.tool_input.command // empty' 2>/dev/null) || text="${INPUT:-}"
    elif command -v python3 >/dev/null 2>&1; then
        text=$(printf '%s' "${INPUT:-}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("command",""))' 2>/dev/null) || text="${INPUT:-}"
    else
        text="${INPUT:-}"
    fi
    case "$text" in
        *ssh*)
            echo "diag 风控 Hook 缺少依赖${missing}，无法校验 ssh 命令，已拦截。请安装后重试。" >&2
            exit 2 ;;
        *) exit 0 ;;
    esac
}

# 配置读取（提供 diag_list_hosts / diag_host_in_whitelist 等）
# shellcheck disable=SC1091
source "$DIAG_PLUGIN_ROOT/scripts/services-config.sh"

# 从 Hook stdin JSON 中提取 Bash 命令字符串
diag_read_command() {
    local input="$1"
    printf '%s' "$input" | jq -r '.tool_input.command // empty'
}

# 解析 ssh 命令，返回 JSON
# -I：防 PYTHONPATH 含空项 / 相对项时 cwd（下游仓库）的 json.py 等遮蔽标准库（issue #115）。
# 解析器失败即拦截：parse-ssh.py 退出非 0 或输出不是带 is_ssh 的 JSON 时，空输出会被
# diag_is_ssh 当成「不是 ssh」而放行全部风控 Hook；此时命令含 ssh 就按 ambiguous 处理
# （is_ssh=true、无 host，host-whitelist 拒绝），与 diag_require_deps 同口径。
diag_parse_ssh() {
    local cmd="$1" out
    if out=$(printf '%s' "$cmd" | python3 -I "$DIAG_PLUGIN_ROOT/scripts/parse-ssh.py" 2>/dev/null) \
        && printf '%s' "$out" | jq -e 'type == "object" and has("is_ssh")' >/dev/null 2>&1; then
        printf '%s\n' "$out"
        return 0
    fi
    case "$cmd" in
        *ssh*) echo '{"is_ssh": true, "ambiguous": true, "error": "ssh 解析器异常（parse-ssh.py 失败或输出非法），按失败即拦截处理"}' ;;
        *)     echo '{"is_ssh": false}' ;;
    esac
}

diag_is_ssh() {
    local parsed="$1"
    [ "$(echo "$parsed" | jq -r '.is_ssh // false')" = "true" ]
}

diag_ssh_host() {
    local parsed="$1"
    echo "$parsed" | jq -r '.host // empty'
}

diag_ssh_remote() {
    local parsed="$1"
    echo "$parsed" | jq -r '.remote // empty'
}

# 输出 PreToolUse deny 决策（不走"ask"，直接阻断）
diag_deny() {
    local reason="$1"
    jq -n --arg reason "$reason" '{
        hookSpecificOutput: {
            hookEventName: "PreToolUse",
            permissionDecision: "deny",
            permissionDecisionReason: $reason
        }
    }'
    exit 0
}

# 放行（静默）
diag_allow() {
    exit 0
}

# 记录一条"Hook 通过"标记到 Diag 审计流（供 audit-log.sh 最终归集）
# 参数：hook 名称（如 "host-whitelist"）
diag_mark_passed() {
    local hook="$1"
    local marker_dir="${DIAG_HOME:-$HOME/.claude-diag}/runtime"
    mkdir -p "$marker_dir" 2>/dev/null || return 0
    # 以当前 session + pid 做短效 marker（audit-log.sh 会清理）
    local session="${CLAUDE_SESSION_ID:-unknown}"
    echo "$hook" >> "$marker_dir/${session}-$$.passed" 2>/dev/null || true
}

# 读取当前 diag session id（由 /diag:diagnose 开场写入）
# 未设置 → 输出空串，上层据此决定是否启用 tmp 白名单
diag_read_session() {
    local file="${DIAG_HOME:-$HOME/.claude-diag}/tmp/.current-session"
    if [ -f "$file" ]; then
        # 仅允许 [A-Za-z0-9-] 作为 session id（与 check-remote.py 校验一致）
        local sid
        sid=$(tr -d '\r\n' < "$file" | head -c 64)
        if printf '%s' "$sid" | grep -qE '^[A-Za-z0-9-]{4,64}$'; then
            printf '%s' "$sid"
        fi
    fi
}
