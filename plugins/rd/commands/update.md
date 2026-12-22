---
description: 更新插件 - 拉取并安装最新版本，重新加载后生效
argument-hint: "[--check]"
allowed-tools: Read, Bash(claude plugin list:*), Bash(claude plugin marketplace list:*), Bash(claude plugin marketplace update:*), Bash(claude plugin update:*), Bash(git:*), Bash(jq:*)
---

# 更新 rd 插件

把已安装的 rd 更新到市场最新版本。Claude Code 从按版本号分目录的缓存加载插件，**只拉取市场仓库不会改变正在用的版本**，必须再执行 `claude plugin update`；更新后重新加载才生效。

`--check`：只检查是否有更新，不更新市场与插件。

## 执行流程

### 1. 定位安装记录

```bash
claude plugin list --json | jq -c '[.[] | select(.id | startswith("rd@"))] | (map(select(.enabled)) + .)[0] // empty'
claude plugin marketplace list --json | jq -c '.[] | select(.name == "<MARKETPLACE>")'
```

- 第一条取 `id`（`rd@<MARKETPLACE>`）、`version`（已安装版本）、`scope`；第二条取 `source` 与 `installLocation`（下称 `SOURCE_PATH`，directory 源没有该字段时取 `path`）
- 任一条为空时输出并退出：

```
❌ 未找到 rd 插件的安装记录或所属市场。
   请用 /plugin 确认安装状态（--plugin-dir 临时加载的插件不支持本命令）。
```

### 2. 检查远程更新

```bash
git -C "<SOURCE_PATH>" fetch origin --quiet
git -C "<SOURCE_PATH>" show "@{u}:plugins/rd/.claude-plugin/plugin.json" | jq -r .version
git -C "<SOURCE_PATH>" log "HEAD..@{u}" --oneline --no-merges
```

三条**逐条单独执行**，引号照抄：并成一行或给 `@{u}` 去掉引号会命中不了预授权。拿第二条的**远程版本**与第 1 步的**已安装版本**比较，不用市场仓库里的版本代替已安装版本（市场可能已拉取而插件未更新）。directory 源直接从源目录加载，按第三条有无待拉取提交判断。

已是最新时（版本相同但仍有待拉取提交，注明「有未发版的提交，发版后才能更新到」）：
```
✅ 已是最新版本（v<已安装版本>）
   市场目录：<SOURCE_PATH>
```

有更新时：
```
发现更新：v<已安装版本> → v<远程版本>
  <待拉取提交列表，没有则省略>
```

fetch 失败、没有上游分支或不是 git 仓库 → 如实报告查不到远程版本，不要说「已是最新」。

**`--check` 模式**：跳过步骤 3，继续步骤 4。

### 3. 执行更新

| 市场源 | 命令 |
|--------|------|
| git / github | `claude plugin marketplace update <MARKETPLACE>`，成功后 `claude plugin update rd@<MARKETPLACE> --scope <scope>` |
| directory | `git -C "<SOURCE_PATH>" pull --ff-only origin` |

git / github 源更新后**重跑第 1 步的第一条命令**，确认 `version` 已变成远程版本；没变就按失败报告，附命令原始输出。

成功：
```
✅ rd 已更新：v<旧版本> → v<新版本>
   当前会话执行 /reload-plugins 后生效；其他已打开的会话同样需要重新加载或重启。
```

失败：
```
❌ 更新失败：<命令的错误输出>
   市场目录有本地修改或分歧提交时，先处理：cd <SOURCE_PATH> && git status
```

> 只更新 rd。同一市场的其他插件各自执行 `claude plugin update <插件>@<MARKETPLACE>`。

### 4. 检查项目 prompt 文件

**触发条件**：当前目录存在 `docs/prompt/`（说明项目已创建架构文档）。`--check` 模式同样执行此步骤。

读取 `<SOURCE_PATH>/plugins/rd/schemas/prompt-schema.md`，对 schema 中每个文件逐项检查：

1. 文件是否存在
2. 文件存在时，必需关键词是否在标题或正文中出现

按结果分级输出：

```
Prompt 文件检查（schema v<VERSION>）：

  docs/prompt/architecture.md
    ✅ 技术栈      ✅ 分层      ✅ 目录      ❌ 命名规范（必需，/rd:dev 依赖）
    ⚠️  错误处理（推荐，/rd:dev 可能生成不一致的错误返回）

  docs/prompt/testing.md
    ⚠️  文件不存在（可选，/rd:test 将使用内置默认值）

建议：补充 1 个必需章节，详见 plugins/rd/schemas/prompt-schema.md
```

全部覆盖时：
```
✅ Prompt 文件结构完整
```

`docs/prompt/` 不存在时跳过，不输出任何内容（项目尚未初始化架构文档，属正常状态）。

## 用户输入

$ARGUMENTS
