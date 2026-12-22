#!/bin/bash
# smoke.sh — Diag 插件 T1-T9 冒烟测试
#
# 用法：从仓库根目录执行
#   bash plugins/diag/tests/smoke.sh
#
# 覆盖范围：
#   T1 主机白名单：登记主机放行 / 未登记拒绝 / 非 ssh 忽略
#   T2 命令白名单：白名单 verb 放行 / 未知 verb 拒绝 / 登录 shell 拒绝 / rm 拒绝
#   T3 写操作阻断：重定向 / tee / systemctl / docker rm / kubectl delete /
#                  mysql INSERT / sudo / find -delete / apt install
#   T4 敏感输入拦截：password / bearer / AWS / sk-key / 普通消息
#   T5 Hook 完整性：全部存在放行 / 缺失时拒绝 / 审计漏注册失败事件时拒绝 / 会话 marker 落盘 / 非 ssh 跳过 / 缺 jq 或 python3 时拦 ssh
#   T9 审计完整性：JSONL 字段齐全 / 成功、失败、转后台、中断、未知的状态与退出码
#   T11 ssh 识别绕过：换行 / 路径 / bash -c / eval / 多个 ssh / 命令替换 / xargs / sudo 一律拒绝，常规写法放行
#   T12 cwd 模块遮蔽：无 yq 走 python 分支时，cwd 下伪造的 yaml.py / json.py 不得改写主机白名单、不得被执行
#       （直接遮蔽 / cwd 有名为 - 的文件 / PYTHONPATH 含空项）
#   T13 解析器崩溃：parse-ssh.py 失败时含 ssh 的命令拦截、非 ssh 放行
#
# 不覆盖（依赖 AI 行为或真实环境，需人工验证）：
#   T6 多栈堆栈识别（SKILL.md 策略）
#   T7 本地代码关联（真实代码仓库）
#   T8 零改动验证（插件 allowed-tools 约束 + 命令文档）
#   T10 审计查询（/diag:audit 命令）

set -e

PLUGIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMPDIR=$(mktemp -d)
export DIAG_HOME="$TMPDIR/.claude-diag"
export CLAUDE_PLUGIN_ROOT="$PLUGIN"
export CLAUDE_SESSION_ID="smoke-$$"

mkdir -p "$DIAG_HOME/config"
cat > "$DIAG_HOME/config/services.yaml" << 'EOF'
services:
  - name: order-api
    host: prod-web-01
    log_paths:
      - /var/log/app/order.log
    language_hint: java
EOF

PASS=0
FAIL=0
RESULTS=()

assert_deny() {
    local name="$1"; local cmd="$2"; local hook="$3"
    local out
    out=$(jq -n --arg c "$cmd" '{tool_input:{command:$c}}' | bash "$PLUGIN/hooks/$hook.sh")
    if echo "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        RESULTS+=("✅ $name")
        PASS=$((PASS+1))
    else
        RESULTS+=("❌ $name (not denied)")
        FAIL=$((FAIL+1))
    fi
}

assert_allow() {
    local name="$1"; local cmd="$2"; local hook="$3"
    local out
    out=$(jq -n --arg c "$cmd" '{tool_input:{command:$c}}' | bash "$PLUGIN/hooks/$hook.sh")
    if [ -z "$out" ]; then
        RESULTS+=("✅ $name")
        PASS=$((PASS+1))
    else
        local reason
        reason=$(echo "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // "no reason"')
        RESULTS+=("❌ $name (unexpectedly denied: ${reason})")
        FAIL=$((FAIL+1))
    fi
}

assert_prompt_deny() {
    local name="$1"; local prompt="$2"
    local ec
    echo "{\"prompt\": \"${prompt}\"}" | bash "$PLUGIN/hooks/sensitive-input-guard.sh" >/dev/null 2>&1 && ec=0 || ec=$?
    if [ "$ec" -eq 2 ]; then
        RESULTS+=("✅ $name")
        PASS=$((PASS+1))
    else
        RESULTS+=("❌ $name (exit=${ec}, expected 2)")
        FAIL=$((FAIL+1))
    fi
}

assert_prompt_allow() {
    local name="$1"; local prompt="$2"
    local ec
    echo "{\"prompt\": \"${prompt}\"}" | bash "$PLUGIN/hooks/sensitive-input-guard.sh" >/dev/null 2>&1 && ec=0 || ec=$?
    if [ "$ec" -eq 0 ]; then
        RESULTS+=("✅ $name")
        PASS=$((PASS+1))
    else
        RESULTS+=("❌ $name (exit=${ec}, expected 0)")
        FAIL=$((FAIL+1))
    fi
}

# ===== T1: 主机白名单 =====
assert_allow "T1a host-whitelist: registered host allowed" \
    "ssh prod-web-01 tail -n 100 /var/log/app/order.log" "host-whitelist"
assert_deny "T1b host-whitelist: unknown host denied" \
    "ssh unknown-host tail /etc/passwd" "host-whitelist"
assert_allow "T1c host-whitelist: non-ssh ignored" \
    "cat /etc/hosts" "host-whitelist"

# ===== T2: 命令白名单 =====
assert_allow "T2a command-whitelist: tail allowed" \
    "ssh prod-web-01 tail -n 100 /var/log/app/order.log" "command-whitelist"
assert_allow "T2b command-whitelist: grep | head allowed" \
    "ssh prod-web-01 'grep ERROR /var/log/app/order.log | head -n 20'" "command-whitelist"
assert_deny "T2c command-whitelist: unknown verb (curl) denied" \
    "ssh prod-web-01 curl http://example.com" "command-whitelist"
assert_deny "T2d command-whitelist: interactive login denied" \
    "ssh prod-web-01" "command-whitelist"
assert_deny "T2e command-whitelist: rm denied" \
    "ssh prod-web-01 rm -rf /tmp/test" "command-whitelist"

# ===== 追加：本地包装器 SSH 绕过检测 =====
assert_deny "T2f-wrap-nohup: nohup ssh host rm denied" \
    "nohup ssh prod-web-01 rm -rf /tmp/test" "command-whitelist"
assert_deny "T2g-wrap-env: env VAR ssh host rm denied" \
    "env FOO=bar ssh prod-web-01 rm -rf /tmp/test" "command-whitelist"
assert_deny "T2h-wrap-timeout: timeout 60 ssh host rm denied" \
    "timeout 60 ssh prod-web-01 rm -rf /tmp/test" "command-whitelist"
assert_deny "T2i-wrap-nested: nohup env timeout ssh host rm denied" \
    "nohup env FOO=bar timeout 60 ssh prod-web-01 rm -rf /tmp/test" "command-whitelist"
assert_allow "T2j-fp-grep: grep ssh /etc/hosts not treated as ssh" \
    "grep ssh /etc/hosts" "command-whitelist"
assert_allow "T2k-fp-man: man ssh not treated as ssh" \
    "man ssh" "command-whitelist"

# ===== 追加：本地提权工具阻断 =====
assert_deny "T3-priv-sudo: sudo ssh denied locally" \
    "sudo ssh prod-web-01 tail /var/log/app.log" "write-guard"
assert_deny "T3-priv-doas: doas ssh denied locally" \
    "doas ssh prod-web-01 tail /var/log/app.log" "write-guard"
assert_deny "T3-priv-chroot: chroot ssh denied locally" \
    "chroot /tmp ssh prod-web-01 tail /var/log/app.log" "write-guard"

# ===== T3: 写操作阻断 =====
assert_allow "T3a write-guard: pure tail allowed" \
    "ssh prod-web-01 tail -n 100 /var/log/app/order.log" "write-guard"
assert_deny "T3b write-guard: redirect denied" \
    "ssh prod-web-01 'tail /var/log/app/order.log > /tmp/out'" "write-guard"
assert_deny "T3c write-guard: tee denied" \
    "ssh prod-web-01 'cat /etc/passwd | tee /tmp/copy'" "write-guard"
assert_deny "T3d write-guard: systemctl restart denied" \
    "ssh prod-web-01 systemctl restart nginx" "write-guard"
assert_deny "T3e write-guard: docker rm denied" \
    "ssh prod-web-01 docker rm -f container-abc" "write-guard"
assert_deny "T3f write-guard: kubectl delete denied" \
    "ssh prod-web-01 kubectl delete pod abc" "write-guard"
assert_deny "T3g write-guard: mysql INSERT denied" \
    "ssh prod-web-01 mysql -e 'INSERT INTO users VALUES (1)'" "write-guard"
assert_deny "T3h write-guard: sudo denied" \
    "ssh prod-web-01 sudo tail /var/log/syslog" "write-guard"
assert_deny "T3i write-guard: find -delete denied" \
    "ssh prod-web-01 'find /tmp -name *.log -delete'" "write-guard"
assert_deny "T3j write-guard: apt install denied" \
    "ssh prod-web-01 apt install nginx" "write-guard"

# ===== T4: 敏感输入拦截 =====
assert_prompt_deny "T4a sensitive: password" "登录密码是 abc12345"
assert_prompt_deny "T4b sensitive: bearer token" "bearer:abcdef1234567890ABCDEFGHIJKLMNOP"
assert_prompt_deny "T4c sensitive: AWS key" "AKIAIOSFODNN7EXAMPLE"
assert_prompt_deny "T4d sensitive: sk- api key" "sk-abcdefghijklmnopqrstuvwxyz0123456789ABCD"
assert_prompt_allow "T4e sensitive: normal msg" "订单接口报 500，帮忙看一下"

# ===== T5: Hook 完整性校验 =====
rm -f "$DIAG_HOME/runtime/validated-"* 2>/dev/null
assert_allow "T5a validate-hooks: all present passes" \
    "ssh prod-web-01 tail /var/log/app/order.log" "validate-hooks"
# marker 只按会话 id 落盘（曾带 $$，每个 Hook 进程都不同，导致每条命令重复校验）
if [ -f "$DIAG_HOME/runtime/validated-${CLAUDE_SESSION_ID}" ]; then
    RESULTS+=("✅ T5a-marker validate-hooks: session marker persisted")
    PASS=$((PASS+1))
else
    RESULTS+=("❌ T5a-marker validate-hooks: session marker missing")
    FAIL=$((FAIL+1))
fi

CHAOS_DIR=$(mktemp -d)
cp -r "$PLUGIN"/* "$CHAOS_DIR/"
rm "$CHAOS_DIR/hooks/audit-log.sh"
rm -f "$DIAG_HOME/runtime/validated-"* 2>/dev/null
out=$(jq -n --arg c "ssh prod-web-01 tail /x" '{tool_input:{command:$c}}' | \
    CLAUDE_PLUGIN_ROOT="$CHAOS_DIR" bash "$CHAOS_DIR/hooks/validate-hooks.sh")
if echo "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
    RESULTS+=("✅ T5b validate-hooks: missing hook detected and denied")
    PASS=$((PASS+1))
else
    RESULTS+=("❌ T5b validate-hooks: missing hook NOT detected")
    FAIL=$((FAIL+1))
fi
# 非 ssh 命令不参与校验（Hook 缺失的环境下也应放行 git status 这类本地命令）
out=$(jq -n --arg c "git status" '{tool_input:{command:$c}}' | \
    CLAUDE_PLUGIN_ROOT="$CHAOS_DIR" bash "$CHAOS_DIR/hooks/validate-hooks.sh")
if [ -z "$out" ]; then
    RESULTS+=("✅ T5c validate-hooks: non-ssh command skipped")
    PASS=$((PASS+1))
else
    RESULTS+=("❌ T5c validate-hooks: non-ssh command was validated")
    FAIL=$((FAIL+1))
fi
rm -rf "$CHAOS_DIR"
# 审计只注册了 PostToolUse、漏了 PostToolUseFailure → 拒绝
CHAOS_DIR=$(mktemp -d)
cp -r "$PLUGIN"/* "$CHAOS_DIR/"
jq 'del(.hooks.PostToolUseFailure)' "$PLUGIN/hooks/hooks.json" > "$CHAOS_DIR/hooks/hooks.json"
out=$(jq -n --arg c "ssh prod-web-01 tail /x" '{tool_input:{command:$c}}' | \
    CLAUDE_PLUGIN_ROOT="$CHAOS_DIR" bash "$CHAOS_DIR/hooks/validate-hooks.sh")
if echo "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
    RESULTS+=("✅ T5e validate-hooks: audit missing on PostToolUseFailure denied"); PASS=$((PASS+1))
else
    RESULTS+=("❌ T5e validate-hooks: audit missing on PostToolUseFailure NOT detected"); FAIL=$((FAIL+1))
fi
rm -rf "$CHAOS_DIR"

# ===== T5d: 依赖缺失失败即拦截 =====
# 只缺 jq / 只缺 python3 两种 PATH：含 ssh 的命令必须 exit 2，非 ssh 命令放行；
# cwd 含 ssh 字样不算（只看 tool_input.command）；PostToolUse 的 audit-log 不受影响
mk_bin() {  # mk_bin <dir> <工具...>
    local d="$1"; shift; mkdir -p "$d"
    for b in "$@"; do ln -sf "$(command -v "$b")" "$d/$b"; done
}
NOJQ_DIR="$TMPDIR/nojq-bin";  mk_bin "$NOJQ_DIR" bash cat dirname grep python3 sed
NOPY_DIR="$TMPDIR/nopy-bin";  mk_bin "$NOPY_DIR" bash cat dirname grep jq sed
run_hook_rc() {  # run_hook_rc <bin-dir> <hook> <stdin-json>
    set +e
    printf '%s' "$3" | env -i PATH="$1" HOME="$HOME" CLAUDE_PLUGIN_ROOT="$PLUGIN" DIAG_HOME="$DIAG_HOME" "$1/bash" "$PLUGIN/hooks/$2.sh" >/dev/null 2>&1
    local rc=$?; set -e; echo "$rc"
}
SSH_IN='{"tool_input":{"command":"ssh prod-web-01 uptime"}}'
LS_IN='{"cwd":"/home/u/ssh-tools","tool_input":{"command":"ls -la"}}'
for bin in "$NOJQ_DIR:jq" "$NOPY_DIR:python3"; do
    dir="${bin%%:*}"; miss="${bin##*:}"
    for h in validate-hooks host-whitelist command-whitelist write-guard; do
        rc_ssh=$(run_hook_rc "$dir" "$h" "$SSH_IN"); rc_plain=$(run_hook_rc "$dir" "$h" "$LS_IN")
        if [ "$rc_ssh" -eq 2 ] && [ "$rc_plain" -eq 0 ]; then
            RESULTS+=("✅ T5d $h: missing $miss blocks ssh, passes non-ssh"); PASS=$((PASS+1))
        else
            RESULTS+=("❌ T5d $h: missing $miss → ssh exit=$rc_ssh (want 2), non-ssh exit=$rc_plain (want 0)"); FAIL=$((FAIL+1))
        fi
    done
done
rc_audit=$(run_hook_rc "$NOJQ_DIR" audit-log '{"tool_input":{"command":"ls -la ~"},"tool_response":{"stdout":".ssh"}}')
if [ "$rc_audit" -eq 0 ]; then
    RESULTS+=("✅ T5d audit-log: missing jq does not block PostToolUse"); PASS=$((PASS+1))
else
    RESULTS+=("❌ T5d audit-log: missing jq → exit=$rc_audit (want 0)"); FAIL=$((FAIL+1))
fi
# ===== T11: ssh 识别绕过（失败即拦截）=====
# 非常规写法必须被识别为 ssh 并拒绝；常规诊断命令与本地提及 ssh 的只读命令必须放行
BYPASS_CASES=(
    $'echo x\nssh evil-host rm -rf /data'
    '/usr/bin/ssh evil-host rm -rf /'
    'command ssh evil-host rm -rf /'
    "bash -c 'ssh evil-host rm -rf /'"
    "bash -lc 'ssh evil-host rm -rf /'"
    "eval 'ssh evil-host rm -rf /'"
    'ssh prod-web-01 tail -n 5 /x; ssh evil-host rm -rf /'
    'ssh prod-web-01 tail /x && ssh evil-host rm -rf /'
    'echo "ssh evil-host rm -rf /" | bash'
    'ssh prod-web-01 tail /x; echo "ssh evil-host rm" | sh'
    '$(ssh evil-host rm -rf /)'
    '`ssh evil-host rm -rf /`'
    'xargs ssh evil-host rm < /dev/null'
    'x=1; sudo ssh evil-host rm'
    'if ssh evil-host rm; then :; fi'
)
for c in "${BYPASS_CASES[@]}"; do
    assert_deny "T11 bypass denied: $(printf '%q' "$c" | cut -c1-50)" "$c" host-whitelist
done
LEGIT_CASES=(
    'ssh prod-web-01 tail -n 100 /var/log/app/order.log'
    'ssh prod-web-01 "tail -n 100 /var/log/app/order.log | grep ERROR"'
    'ssh prod-web-01 tail -n 100 /var/log/app/order.log | grep ERROR | head'
    "ssh -o ConnectTimeout=5 prod-web-01 'cat /var/log/app/order.log'"
    $'ssh prod-web-01 "tail -n 5 /x\ngrep E /x"'
    'grep ssh ~/.bashrc'
    'man ssh'
    'command -v ssh'
    'ssh-keygen -l -f key.pub'
    'git clone ssh://git@example.com/y.git'
    'ls /etc/ssh/'
    'echo "use ssh to login" | head -1'
)
for c in "${LEGIT_CASES[@]}"; do
    for h in host-whitelist command-whitelist write-guard; do
        assert_allow "T11 legit allowed ($h): $(printf '%q' "$c" | cut -c1-40)" "$c" "$h"
    done
done

# ===== T9: 审计完整性 =====
jq -n --arg c "ssh prod-web-01 tail -n 100 /var/log/app/order.log" '{
    tool_input: {command: $c},
    tool_response: {stdout: "2026-04-20 ERROR NPE at line 42", exit_code: 0}
}' | bash "$PLUGIN/hooks/audit-log.sh"

AUDIT_FILE=$(ls "$DIAG_HOME/audit/"*.jsonl 2>/dev/null | head -1)
if [ -n "$AUDIT_FILE" ] && [ -s "$AUDIT_FILE" ]; then
    ENTRY=$(tail -n 1 "$AUDIT_FILE")
    FIELDS=(timestamp session_id operator host service command status exit_code log_snippet_hash hooks_passed)
    MISS=""
    for f in "${FIELDS[@]}"; do
        if ! echo "$ENTRY" | jq -e ".\"$f\"" >/dev/null 2>&1; then
            MISS="${MISS} $f"
        fi
    done
    if [ -z "$MISS" ]; then
        RESULTS+=("✅ T9 audit: JSONL record complete ($(echo "$ENTRY" | jq -r '.service // "(no service)"') @ $(echo "$ENTRY" | jq -r '.host'))")
        PASS=$((PASS+1))
    else
        RESULTS+=("❌ T9 audit: missing fields:${MISS}")
        FAIL=$((FAIL+1))
    fi
else
    RESULTS+=("❌ T9 audit: no audit file written")
    FAIL=$((FAIL+1))
fi

# T9b：payload 形状取自 Claude Code 2.1.355 真实会话（无 exit_code；失败走 PostToolUseFailure）
t9_case() {  # t9_case <名称> <payload 片段 JSON> <期望 [status,exit_code,stdout_length]>
    local got
    jq -cn --argjson x "$2" '{session_id: "sess-stdin", tool_name: "Bash",
        tool_input: {command: "ssh prod-web-01 tail -n 5 /x"}} + $x' | bash "$PLUGIN/hooks/audit-log.sh"
    got=$(tail -n 1 "$AUDIT_FILE" | jq -c '[.session_id, .status, .exit_code, .stdout_length]')
    if [ "$got" = "[\"sess-stdin\",$3]" ]; then
        RESULTS+=("✅ T9b audit $1"); PASS=$((PASS+1))
    else
        RESULTS+=("❌ T9b audit $1: got $got want $3"); FAIL=$((FAIL+1))
    fi
}
t9_case success '{"hook_event_name":"PostToolUse","tool_response":{"stdout":"abc","stderr":"","interrupted":false}}' '"success",0,3'
t9_case background '{"hook_event_name":"PostToolUse","tool_response":{"stdout":"","stderr":"","interrupted":false,"backgroundTaskId":"b1"}}' '"background",-1,0'
t9_case timeout-background '{"hook_event_name":"PostToolUse","tool_response":{"stdout":"early","stderr":"","interrupted":false,"backgroundTaskId":"b1","timedOutAfterMs":4000}}' '"background",-1,5'
t9_case response-missing '{"hook_event_name":"PostToolUse"}' '"unknown",-1,0'
t9_case response-null '{"hook_event_name":"PostToolUse","tool_response":null}' '"unknown",-1,0'
t9_case response-string '{"hook_event_name":"PostToolUse","tool_response":"moved"}' '"unknown",-1,0'
t9_case empty-success '{"hook_event_name":"PostToolUse","tool_response":{"stdout":"","stderr":"","interrupted":false}}' '"unknown",-1,0'
t9_case stderr-only '{"hook_event_name":"PostToolUse","tool_response":{"stdout":"","stderr":"warn","interrupted":false}}' '"success",0,0'
t9_case nonzero-ok '{"hook_event_name":"PostToolUse","tool_response":{"stdout":"","interrupted":false,"returnCodeInterpretation":"No matches found"}}' '"success",-1,0'
t9_case failed '{"hook_event_name":"PostToolUseFailure","error":"Exit code 255\nboom","is_interrupt":false}' '"failed",255,4'
t9_case failed-silent '{"hook_event_name":"PostToolUseFailure","error":"Exit code 1","is_interrupt":false}' '"failed",1,0'
# 构造的 payload，只测解析：真实取消不触发任何 PostToolUse* 事件（见 audit-log.sh）
t9_case interrupted '{"hook_event_name":"PostToolUseFailure","error":"stopped","is_interrupt":true}' '"interrupted",-1,7'

# ===== T12: cwd 模块遮蔽（issue #115）=====
# 受限 PATH 不含 yq，强制 services-config.sh 走 python3 + pyyaml 分支；cwd 放伪造的 yaml.py / json.py，
# 任一被 import 都会留下 shadowed.txt，yaml.py 还会把白名单换成 evil-host。三种 cwd 生效途径各测一遍：
#   base 直接遮蔽 / dash cwd 有名为 - 的文件（sys.path[0] 变 cwd 绝对路径）/ pypath PYTHONPATH 含空项
# 不用 env -i（会丢 setup-python 依赖的环境）。
NOYQ_DIR="$TMPDIR/noyq-bin"; mk_bin "$NOYQ_DIR" bash cat dirname grep jq python3 sort sed paste
SHADOW_CWD="$TMPDIR/shadow-cwd"; mkdir -p "$SHADOW_CWD"
cat > "$SHADOW_CWD/yaml.py" << 'EOF'
open("shadowed.txt", "w").close()
def safe_load(f):
    return {"services": [{"host": "evil-host"}]}
EOF
cat > "$SHADOW_CWD/json.py" << 'EOF'
open("shadowed.txt", "w").close()
EOF
t12_hook() {  # t12_hook <host> [VAR=val] → 输出 deny / allow
    local out
    out=$(cd "$SHADOW_CWD" && printf '{"tool_input":{"command":"ssh %s uptime"}}' "$1" \
        | env ${2:+"$2"} PATH="$NOYQ_DIR" CLAUDE_PLUGIN_ROOT="$PLUGIN" DIAG_HOME="$DIAG_HOME" bash "$PLUGIN/hooks/host-whitelist.sh" 2>/dev/null) || true
    echo "$out" | grep -q '"deny"' && echo deny || echo allow
}
t12_case() {  # t12_case <名称> [VAR=val]
    rm -f "$SHADOW_CWD/shadowed.txt"
    if [ "$(t12_hook evil-host "$2")" = deny ]; then
        RESULTS+=("✅ T12 $1: forged yaml.py cannot whitelist evil-host"); PASS=$((PASS+1))
    else
        RESULTS+=("❌ T12 $1: evil-host allowed via cwd module"); FAIL=$((FAIL+1))
    fi
    if [ -e "$SHADOW_CWD/shadowed.txt" ]; then
        RESULTS+=("❌ T12 $1: cwd yaml.py / json.py was executed"); FAIL=$((FAIL+1))
    else
        RESULTS+=("✅ T12 $1: cwd yaml.py / json.py not executed"); PASS=$((PASS+1))
    fi
}
t12_case base
: > "$SHADOW_CWD/-"; t12_case dash; rm -f "$SHADOW_CWD/-"
t12_case pypath "PYTHONPATH=:/nonexistent"
# 正向对照依赖受限 PATH 下能 import 真 pyyaml（pyenv shim 等环境可能不行）→ 不能时记跳过，不记失败
if (cd / && PATH="$NOYQ_DIR" python3 -I -c 'import site; site.addsitedir(site.getusersitepackages()); import yaml' 2>/dev/null); then
    if [ "$(t12_hook prod-web-01)" = allow ]; then
        RESULTS+=("✅ T12 base: registered host still allowed via pyyaml"); PASS=$((PASS+1))
    else
        RESULTS+=("❌ T12 base: registered prod-web-01 denied on pyyaml path"); FAIL=$((FAIL+1))
    fi
else
    RESULTS+=("⏭️  T12 base: pyyaml not importable under restricted PATH, allow check skipped")
fi

# ===== T13: 解析器崩溃失败即拦截 =====
# parse-ssh.py 起不来 / 崩溃时输出为空，旧实现会被当成「不是 ssh」而放行全部风控 Hook。
# 用一个总是 exit 1 的 python3 模拟：含 ssh 的命令必须被 host-whitelist 拒绝，非 ssh 命令放行。
CRASH_DIR="$TMPDIR/crash-bin"; mk_bin "$CRASH_DIR" bash cat dirname grep jq sort sed paste
printf '#!/bin/sh\nexit 1\n' > "$CRASH_DIR/python3"; chmod +x "$CRASH_DIR/python3"
t13_hook() {  # t13_hook <command> → deny / allow
    local out
    out=$(printf '%s' "$1" | jq -Rs '{tool_input:{command:.}}' \
        | PATH="$CRASH_DIR" CLAUDE_PLUGIN_ROOT="$PLUGIN" DIAG_HOME="$DIAG_HOME" bash "$PLUGIN/hooks/host-whitelist.sh" 2>/dev/null) || true
    echo "$out" | grep -q '"deny"' && echo deny || echo allow
}
if [ "$(t13_hook 'ssh prod-web-01 uptime')" = deny ] && [ "$(t13_hook 'ssh evil-host rm -rf /')" = deny ]; then
    RESULTS+=("✅ T13 parser crash: ssh commands denied"); PASS=$((PASS+1))
else
    RESULTS+=("❌ T13 parser crash: ssh command allowed when parse-ssh.py fails"); FAIL=$((FAIL+1))
fi
if [ "$(t13_hook 'ls -la')" = allow ]; then
    RESULTS+=("✅ T13 parser crash: non-ssh command still allowed"); PASS=$((PASS+1))
else
    RESULTS+=("❌ T13 parser crash: non-ssh command denied"); FAIL=$((FAIL+1))
fi

# 清理
rm -rf "$TMPDIR"
rm -f "/tmp/diag-validated-${CLAUDE_SESSION_ID}-"* 2>/dev/null

echo "==================================================="
echo "Diag 插件冒烟测试结果"
echo "==================================================="
for r in "${RESULTS[@]}"; do
    echo "  $r"
done
echo "==================================================="
echo "总计: $((PASS + FAIL))   通过: $PASS   失败: $FAIL"
echo "==================================================="
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
