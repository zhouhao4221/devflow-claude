#!/bin/bash
# /rd:fix --auto 临时标记的回归测试：bash plugins/rd/tests/test_auto_marker.sh
# 覆盖：会话 / 工作树隔离、TTL、Hook 清理、异常会话 id、提交确认 Hook 的放行与拦截、预授权未放宽
set -u
RD="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1
unset CLAUDE_CODE_SESSION_ID
M="$RD/scripts/auto-marker.sh"; DIR="$HOME/.local/state/devflow/req-auto"; FAIL=0
mkdir -p "$HOME" "$T/a/sub" "$T/a/.claude"; git init -q "$T/a"
git -C "$T/a" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i
git -C "$T/a" worktree add -q "$T/b" -b b; mkdir -p "$T/b/.claude"
touch "$T/a/.claude/.req-confirm-commit" "$T/b/.claude/.req-confirm-commit"
A=$(git -C "$T/a" rev-parse --show-toplevel)

is() { if [ "$2" = "$3" ]; then echo "✅ $1"; else echo "❌ $1: got [$2] want [$3]"; FAIL=1; fi; }
start() { (cd "$1" && CLAUDE_CODE_SESSION_ID="$2" bash "$M" start >/dev/null 2>&1; echo $?); }
clear_() { printf '{"session_id":"%s"}' "$1" | bash "$M" clear; }
commit() {  # commit <cwd> <会话> → ask / pass
    local out
    out=$(jq -n --arg d "$1" --arg s "$2" '{cwd:$d,session_id:$s,tool_input:{command:"git commit -m x"}}' \
        | bash "$RD/scripts/confirm-before-commit.sh" 2>&1)
    case "$out" in "") echo pass ;; *'"ask"'*) echo ask ;; *) echo "error: $out" ;; esac
}

is "无标记时弹确认" "$(commit "$T/a" s1)" ask
touch "$T/a/.claude/.req-auto"
is "旧位置的标记不再放行" "$(commit "$T/a" s1)" ask
is "start 成功" "$(start "$T/a/sub" s1)" 0
is "本会话放行" "$(commit "$T/a" s1)" pass
is "子目录同样放行" "$(commit "$T/a/sub" s1)" pass
is "其他会话不放行" "$(commit "$T/a" s2)" ask
is "其他 worktree 不放行" "$(commit "$T/b" s1)" ask
is "缺会话 id 不放行" "$(commit "$T/a" "")" ask
start "$T/a" s2 >/dev/null; clear_ s1
is "clear 后恢复确认" "$(commit "$T/a" s1)" ask
is "clear 不影响其他会话" "$(commit "$T/a" s2)" pass
clear_ '*'; clear_ '../x'; clear_ ''
is "异常会话 id 不误删" "$(commit "$T/a" s2)" pass
touch -t 202001010000 "$DIR"/s2.*
is "过期后不放行" "$(commit "$T/a" s2)" ask
is "无会话 id 时 start 失败" "$(start "$T/a" "")" 1
is "会话 id 含路径时 start 失败" "$(start "$T/a" "../../x")" 1
is "非 git 目录 start 失败" "$(start "$T" s3)" 1
clear_ s2
is "清理后无残留" "$(ls -A "$DIR")" ""
is "Stop 与 UserPromptSubmit 都注册清理" "$(jq -r '[.hooks.Stop,.hooks.UserPromptSubmit|.[].hooks[].command|endswith("auto-marker.sh\" clear")]|all' "$RD/hooks/hooks.json")" true
is "清理脚本可执行" "$([ -x "$M" ] && echo y)" y
is "没有命令预授权 auto-marker.sh" "$(grep -lE '^allowed-tools:.*auto-marker' "$RD"/commands/*.md)" ""
exit $FAIL
