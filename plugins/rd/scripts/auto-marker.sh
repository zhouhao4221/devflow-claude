#!/bin/bash
# auto-marker.sh — /rd:fix --auto 的临时豁免标记（让 confirm-before-commit.sh 放行本流程的 git commit 弹框）
#
#   start                 由 /rd:fix --auto 执行；会话 id 取环境变量 CLAUDE_CODE_SESSION_ID，仓库取 cwd
#   check <会话id> <仓库根>  由 confirm-before-commit.sh 调用；有效返回 0
#   clear                 由 Stop / UserPromptSubmit Hook 调用（stdin 为 Hook JSON），删除该会话的全部标记
#
# 标记不放 .claude/：那里受 Claude Code 保护，删除会被拒，预授权也放不开。
# 文件名 = <会话id>.<仓库根哈希>：别的会话、别的 worktree 用不到。清理由 Hook 完成，不需要任何 Bash 预授权；
# 中断或崩溃没触发 Stop 时，下一次用户输入会清理，最迟 10 分钟过期。

DIR="$HOME/.local/state/devflow/req-auto"
TTL=600

marker_path() {  # marker_path <会话id> <仓库根>；会话 id 不合法则失败（防路径穿越与通配）
    [[ "$1" =~ ^[A-Za-z0-9_-]+$ ]] && [ -n "$2" ] || return 1
    printf '%s/%s.%s' "$DIR" "$1" "$(printf '%s' "$2" | git hash-object --stdin)"
}

case "$1" in
    start)
        ROOT=$(git rev-parse --show-toplevel 2>/dev/null)
        if ! M=$(marker_path "${CLAUDE_CODE_SESSION_ID:-}" "$ROOT"); then
            echo "未建立 auto 标记：取不到会话 id 或不在 git 仓库内，提交确认保持开启" >&2
            exit 1
        fi
        (umask 077; mkdir -p "$DIR" && : > "$M") || exit 1
        echo "auto 标记已建立（仅本会话、本工作树，10 分钟内有效，回合结束自动清理）"
        ;;
    check)
        M=$(marker_path "$2" "$3") && [ -f "$M" ] || exit 1
        # 先试 GNU 写法：Linux 上 stat -f 是查文件系统，会往 stdout 打印无关内容
        MTIME=$(stat -c %Y "$M" 2>/dev/null || stat -f %m "$M" 2>/dev/null)
        [[ "$MTIME" =~ ^[0-9]+$ ]] || exit 1
        AGE=$(( $(date +%s) - MTIME ))
        [ "$AGE" -ge 0 ] && [ "$AGE" -lt "$TTL" ]
        ;;
    clear)
        [ -d "$DIR" ] || exit 0
        SID=$(jq -r '.session_id // empty' 2>/dev/null)
        [[ "$SID" =~ ^[A-Za-z0-9_-]+$ ]] && rm -f "$DIR/$SID".*
        exit 0
        ;;
    *)
        echo "用法：auto-marker.sh start|check|clear" >&2
        exit 2
        ;;
esac
