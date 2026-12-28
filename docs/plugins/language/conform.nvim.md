[返回项目使用说明](../../../README.md) · [返回插件分类索引](../../README.md)

# conform.nvim、SQL 排版与重构预览

**仓库：** `stevearc/conform.nvim`。按 `空格 fm` 或执行 `:ConformInfo` 时加载；配置在 [conform.lua](../../../lua/config/conform.lua)。

## 本项目格式化规则

| 文件类型 | 外部格式化器 |
| --- | --- |
| Python | 先 `isort` 排序导入，再 `black` |
| `sql`、`mysql` | `sqlfluff`（MySQL 方言；`空格 lf` 与 `空格 fm`） |
| JavaScript、HTML、CSS、JSON、Markdown | `prettier` |
| Lua | `stylua` |

`vimwiki`、`jsonc`、C/C++ 未在本表登记。扩展名为 .md 但实际 filetype 是 vimwiki 时，不会因为扩展名自动走 Markdown formatter。用 `:set filetype?` 检查。

`:w` 只写入文件，不触发 Conform 或 LSP 格式化。手动 `空格 fm` 支持普通/可视模式。
SQLFluff 不可用或被暂停时，SQL 不回退到 LSP。其他文件没有可用的外部格式化器时仍尝试 LSP。SQLFluff 在复杂查询
上可能需要数秒，因此 SQL 的 `空格 lf` 和 `空格 fm` 异步执行，不会受同步格式化超时限制；
其他格式化器同步执行，超时 3000ms。

## 安装与首次使用

```vim
:MasonInstall isort black prettier stylua sqlfluff
:ConformInfo
```

Conform 只调用工具，不负责安装。Mason 完成后确认 `:ConformInfo` 中当前文件的 formatter 可用。按空格 fm 测试整个文件；也可视选择若干行后尝试范围格式化，具体支持由 formatter 决定。

`空格 fm` 本身会加载插件。LSP 的 `空格 lf` 通常只使用当前文件已附着且声明支持相应格式化
方式的语言服务器；SQLS 不提供可靠的格式化结果，所以 SQL 的 `空格 lf` 会改用 SQLFluff。
普通模式格式化全文。SQL 可视模式按选中行排版，反向选择也使用本次选区。

## SQL 排版与重构

对于 `sql` 和 `mysql`，`空格 fm` 和已绑定的 `空格 lf` 只运行 `LT01–LT15` 布局规则和
`CP01` 关键字大小写一致性规则。它们整理空格、缩进、逗号和换行，保留标识符大小写、
别名、SELECT 列顺序、引号、分号以及 CASE 和 JOIN 结构。不会强制把所有关键字改成大写。

按 `空格 fr` 启动 [SQL 重构预览](../../../lua/config/sql-refactor.lua)，无需连接数据库。
普通模式处理当前缓冲区全文，可视模式只提交本次选中的整行，推荐选一条或多条完整 SQL。
原文通过标准输入送入 SQLFluff，候选结果只在内存里生成。预览使用统一差异格式，
`-` 为原文，`+` 为建议内容，`@@` 显示原文件中的行号范围。

| 预览按键 | 操作 |
| --- | --- |
| `[c` / `]c` | 跳到上一处 / 下一处差异 |
| `y` | 将本次预览的所有改动一次性应用到原缓冲区。按 `u` 可一次撤销，`:w` 才会保存 |
| `q`、`n`、`Esc` 或关闭窗口 | 丢弃本次预览，保留原文 |

例如对 `SELECT    t.id FROM orders t;` 执行排版会去掉多余空格。再按 `空格 fr` 时，
预览才会建议把 `orders t` 改成 `orders AS t`。重构不执行 SQL，也不自动追加一次排版。
原文改动、原窗口关闭、文件变成只读、SQLFluff 失败或超时（30 秒）时均不会写入候选内容。
没有差异时仅提示。若生成期间已切换窗口，可回到原窗口重新发起。

## 项目配置文件

Black、isort、Prettier、StyLua 仍可读取项目配置。SQLFluff 在 Windows 和 Arch Linux
共用 [sqlfluff.lua](../../../lua/config/sqlfluff.lua) 中的 MySQL 参数和 UTF-8 输入输出。
普通 SQL 使用 raw 模板引擎，忽略自动发现的配置（包括项目 `.sqlfluff`），关闭 Python 库加载。
遇到 `-- sqlfluff:` 或 `--sqlfluff:` 行内配置时，暂停该缓冲区的排版、重构和自动诊断。
移除指令后可重新使用。普通行注释和 `-- noqa` 可继续使用。含 Jinja 或 dbt 的模板需另用可信的项目环境处理。

诊断仍排除 `CP02,RF05,ST06`。排版和重构各自使用明确的规则列表，新版 SQLFluff 新增的规则
不会自动加入。SQLFluff 4.6.1 及部分旧版存在错误改写，预览也会避开已知风险写法。

| 规则 | 重构预览中的处理 |
| --- | --- |
| `AL01,AL02,AL09,AM03,AM05,ST01` | 明确 AS、清理同名列别名、补全混合排序方向和 JOIN 类型、移除冗余 ELSE NULL |
| `AL05,ST02,ST04` | 清理未用表别名、简化或展开嵌套 CASE。遇到注释标记时跳过 |
| `ST05` | 将适用的 JOIN 子查询提取成 CTE。遇到注释标记或疑似派生表列名列表时跳过 |
| `CV06,CV10,RF06` | 保留诊断，不改分号、字符串引号或标识符反引号 |

以上跳过条件按本次提交的文本判断。即使注释标记 `--`、`#` 或 `/*` 出现在字符串内，也会减少
本次重构建议。可单独选中其他完整语句重构。审核预览时请核对字段、关联条件和业务含义。

从仓库根目录运行以下测试。使用真实的 SQLFluff 和本地插件，样例不连接数据库。

```bash
nvim --headless -u NONE -i NONE -n -l tests/sql-format.lua
nvim --headless -u NONE -i NONE -n -l tests/sql-refactor.lua
nvim --headless -u NONE -i NONE -n -l tests/sql-lint.lua
```

## 排错与平台

用 `:ConformInfo` 查看程序和日志，用 `:lua print(vim.fn.exepath("prettier"))` 查 Neovim 的 PATH。手动格式化结果不同时，先用 `:verbose nmap <leader>lf` 与 `:verbose nmap <leader>fm` 确认调用的是 LSP 还是 Conform，再检查对应服务器或项目工具配置。Windows 实机可解析 black、isort 与 sqlfluff；prettier、stylua 仍需安装。[Conform 上游说明](https://github.com/stevearc/conform.nvim)
