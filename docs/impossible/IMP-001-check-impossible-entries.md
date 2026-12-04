---
id: IMP-001
status: solved          # open | solved | dropped
origin: manual          # /rd:do | /rd:fix | manual
base: 0b420b5c6aed89e2e2e819f5682c5ca645d8c136
created: 2026-12-04
---

# check-requirements.py 校验 docs/impossible/ 条目

## 任务原文

让 `plugins/rd/scripts/check-requirements.py --check` 同时校验 `--root` 下的 `docs/impossible/IMP-*.md`：IMP 编号唯一（两个分支各自取最大值 +1 会撞号）、frontmatter 的 `status` 只能是 open / solved / dropped、`base` 为 40 位 SHA、正文含「任务原文 / 验收标准 / 失败表现 / 回放记录」四节。目录不存在时跳过；成功输出里带上 IMPOSSIBLE 条目数。现有需求目录检查的行为不变。

## 验收标准

- `python3 scripts/check-requirements.py --check`（期望：退出 0）
- `d=$(mktemp -d) && mkdir -p $d/docs/requirements/active $d/docs/requirements/completed $d/docs/impossible && printf -- '---\nid: IMP-001\nstatus: open\n---\n' > $d/docs/impossible/IMP-001-a.md && cp $d/docs/impossible/IMP-001-a.md $d/docs/impossible/IMP-001-b.md && ! python3 plugins/rd/scripts/check-requirements.py --check --root $d`（期望：退出 0，即重号被检查拒绝）
- `d=$(mktemp -d) && mkdir -p $d/docs/requirements/active $d/docs/requirements/completed $d/docs/impossible && printf -- '---\nid: IMP-001\nstatus: bogus\n---\n' > $d/docs/impossible/IMP-001-a.md && ! python3 plugins/rd/scripts/check-requirements.py --check --root $d`（期望：退出 0，即非法 status 被检查拒绝）

## 失败表现

种子条目：由 `/rd:impossible add` 手动创建，用于实测 list / replay 流程，**尚无真实失败**。任务来自 PR #111 审查的信息项（IMP 编号多分支可能撞号，check-requirements 不覆盖 docs/impossible/）。基线核对：在 base 上第 2 条验收命令当前失败（重号的 fixture 被判 `[OK]`、退出 0）。

## 回放记录

| 日期 | 模型 | 结果 | 证据 |
|------|------|------|------|
| 2026-12-04 | — | 🌱 种子条目，未实际尝试 | 手动创建，base 上验收第 2 条失败 |
| 2026-12-04 | claude-opus-5-5 | ✅ PASS | 验收 3/3 通过；补充 fixture（合规 / 仅重号 / readonly）3/3 符合；无人工确认，首轮通过 |
