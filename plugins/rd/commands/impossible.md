---
description: IMPOSSIBLE 清单 - 记录模型能力不足而失败的任务，换模型后从原起点回放
argument-hint: "<list|add|replay|close> [IMP-XXX] [solved|dropped] [--all]"
allowed-tools: Read, Write, Edit, Glob, Grep, Bash, Agent
---

# IMPOSSIBLE 清单

把 agent 因**能力不足**没做成的任务留档；模型升级后用 `replay` 从同一起点重跑，看现在能不能做成。

> 不受仓库角色限制，readonly 也可执行（条目存本仓 `docs/impossible/`）。
>
> 存储位置、能力型失败的判定、条目格式与回放约束统一见 [`_impossible.md`](../shared/_impossible.md)，本命令不重复。

## 命令格式

```
/rd:impossible list [--all]                     列出 open 条目（--all 含已关闭）
/rd:impossible add                              手动记录一条
/rd:impossible replay <IMP-XXX>                 用当前模型从原起点回放一条
/rd:impossible close <IMP-XXX> solved|dropped   关闭条目
```

无参数等同 `list`。

---

## list

Glob `docs/impossible/IMP-*.md`，读各文件 frontmatter 与回放记录表，实时渲染：

```
IMPOSSIBLE 清单（open 3 / 共 5）

| ID | 标题 | 来源 | 状态 | 最近回放 | 当前模型 | 验收 |
|----|------|------|------|---------|---------|------|
| IMP-003 | <标题> | /rd:do | open | 2026-12-04 claude-opus-5-5 ❌ | 已试 | 可执行 |
| IMP-005 | <标题> | manual | open | 2026-11-20 <模型> ❌ | **未试** | ⚠️ 仅人工 |
```

- 「当前模型」：回放记录里出现过当前会话的模型 ID → 已试，否则 **未试**（只比较会话模型，不追踪 planner）
- 「验收」：验收标准含至少一条可执行命令 → 可执行；否则 `⚠️ 仅人工`（回放只能得出待人工判断）
- 默认只列 `open`；`--all` 含 `solved` / `dropped`
- 有「未试」条目时末尾提示：`当前模型未试过 N 条，可用 /rd:impossible replay <IMP-XXX> 回放`
- 目录不存在或为空 → `IMPOSSIBLE 清单为空`

## add

手动记录（命令之外踩到的坑）。依次向用户收集，一次问清缺的项：

1. 任务原文（逐字）
2. 验收标准（至少一条；尽量给可执行命令）
3. 失败表现
4. base：默认当前 `git rev-parse HEAD`（完整 SHA），用户可指定

按 `_impossible.md` 的失败分类复核一次：明显属于环境 / 需求类 → 提示「这类失败不建议记入」并让用户确认是否仍要记。随后按条目格式写文件（`origin: manual`），回放记录第一行写当前模型 ❌。

## replay

### 1. 前置检查

- 条目不存在或 `status` 不是 `open` → 报错结束
- `base` 在本仓不存在（`git cat-file -e <base>^{commit}` 失败）→ 报错结束，提示条目可能来自已重写的历史
- 回放记录里已有当前模型 → 询问「当前模型已试过，仍要回放？(y/n)」
- 无可执行验收 → 提示「结果只能是待人工判断」，询问是否继续
- 列出第 4 步将执行的全部验收命令，确认一次后才开跑（条目可能来自队友或手填，不在预授权下盲跑）

### 2. 建立隔离工作区

```
git worktree add .claude/worktrees/impossible-IMP-XXX -b impossible/IMP-XXX <base>
```

- 放在仓库内（会话工作目录以内，避免仓库外路径的权限确认）；`.git/info/exclude` 没有 `.claude/worktrees/` 时追加一行，不改 `.gitignore`
- 目标已存在：
  - 是上次 `⚠️ 环境阻塞` 留下的 → 询问是否复用（用户已在其中装好依赖）；复用时先 `git -C <worktree> reset --hard <base>` 再 `git -C <worktree> clean -fd`（不带 `-x`，保留被忽略的依赖）
  - 其他情况 → 报错并给出清理命令（`git worktree remove --force`、`git branch -D`），不自动删除
- worktree 不含被忽略的依赖与本地配置，回放不自动安装，跑不起来按第 4 步「环境阻塞」处理
- 后续所有读写、命令执行都限定在该 worktree 内；**主工作区只在第 5 步写回放记录**

### 3. 按原流程骨架执行（无人工闸门）

以条目的「任务原文」为输入，按 `origin` 选骨架，全程在 worktree 内：

| origin | 骨架 |
|--------|------|
| `/rd:fix` | [fix.md](./fix.md) 步骤 1.1–1.5（定位 → `planner` 根因 + 修复方案，用其中的方案骨架）→ 步骤 3 实施 |
| `/rd:do` · `manual` | [do.md](./do.md) 步骤 2（定位 → `planner` 方案，用其中的方案骨架）→ 步骤 3 实施 |

只取上表步骤的骨架与委派方式，其余步骤（意图确认、复现探针、分支、完成提示、issue）一律不执行。

- 派 `code-scout` / `planner` 时 prompt 写明工作目录为 worktree 路径；委派规则同 [`_delegate.md`](../shared/_delegate.md)，`planner` 失败按其降级规则由当前模型接手并在结果中注明
- 跳过：方案确认、分支创建、issue 交互、commit / push / PR、`--auto` 串联
- 不读失败表现去「针对性绕坑」：回放测的是模型从原文出发的能力，失败表现只在第 5 步对比时使用

### 4. 验收

逐条执行「验收标准」中的可执行命令（在 worktree 内，测试命令派 `test-runner`）。失败修复最多 2 轮，不得改断言迎合。

判定：

- `test-runner` 回 ERROR，或命令因依赖 / 服务 / 配置缺失无法运行 → `⚠️ 环境阻塞`：立即停下，**不写回放记录**、保留 worktree，报告缺什么，提示在 worktree 内准备好后重跑 `replay`（第 2 步可复用）
- 全部可执行验收通过 → `✅ PASS`
- 任一验收失败（修复 2 轮后） → `❌ FAIL`
- 无可执行验收 → `❓ 待人工判断`（列出可观察行为供用户在 worktree 里核对）

### 5. 记录与收尾

`⚠️ 环境阻塞` 不进本步。其余结果在**主工作区**的条目文件「回放记录」表追加一行：日期、当前模型 ID、结果、一句话证据（通过的命令 / 失败用例摘要）。

| 结果 | 收尾 |
|------|------|
| ✅ PASS | 保留 worktree 与分支，展示 `git -C <worktree> status --short` 与 `git -C <worktree> diff --stat`（前者含新建文件）；询问是否 `close solved`，并提示正式落地需在当前 HEAD 上重走 `/rd:do` / `/rd:fix`（base 已旧，不直接合并回放分支） |
| ❌ FAIL | `git worktree remove --force <路径>` 后 `git branch -D impossible/IMP-XXX`，条目保持 open |
| ❓ 待人工判断 | 保留 worktree，请用户核对后用 `close` 或下次回放决定 |

```
回放结果：IMP-003 ✅ PASS（claude-opus-5-5）
- 验收：2/2 通过（<命令>）
- worktree：<路径>（分支 impossible/IMP-003）
- 回放记录已写入：docs/impossible/IMP-003-<slug>.md

后续：
- /rd:impossible close IMP-003 solved
- 在当前 HEAD 上正式实施：/rd:do <任务原文>
- 清理：git worktree remove --force <路径> && git branch -D impossible/IMP-003
```

## close

- `solved`：回放记录里没有 `✅ PASS` 行 → 警告「无通过记录」并确认后才改
- `dropped`：询问一句关闭原因（任务已不需要 / 不再适合作为能力基准等），写入「失败表现」末尾 `关闭原因：…`
- 除 `dropped` 的关闭原因外，只改 frontmatter 的 `status`，文件保留（留作历史基准）；该条有残留的 `impossible/IMP-XXX` 分支或 worktree 时一并提示清理命令（`git worktree remove --force`）

---

## 用户输入

$ARGUMENTS
