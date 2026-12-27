[返回项目使用说明](../../../README.md) · [返回插件分类索引](../../README.md)

# conform.nvim：手动调用外部格式化器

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
普通模式格式化全文，可视模式只格式化选中范围。

## 项目配置文件

Black、isort、Prettier、StyLua 仍可读取项目配置。SQLFluff 在 Windows 和 Arch Linux
共用 [sqlfluff.lua](../../../lua/config/sqlfluff.lua) 中的 MySQL 参数和 UTF-8 输入输出。
普通 SQL 使用 raw 模板引擎，忽略自动发现的配置（包括项目 `.sqlfluff`），关闭 Python 库加载。
遇到 `-- sqlfluff:` 或 `--sqlfluff:` 行内配置时，暂停该缓冲区的格式化和自动诊断。
移除指令后可再次格式化。普通行注释和 `-- noqa` 可继续使用。含 Jinja 或 dbt 的模板需另用可信的项目环境处理。

格式化与检查都排除 `CP02,RF05,ST06`，保留表名大小写、展示型别名和 SELECT 列顺序。
为规避 SQLFluff 4.6.1 及部分旧版中的改写问题，以下规则只报告诊断，不自动修复。

| 规则 | 保留的内容 |
| --- | --- |
| `AL05`、`ST04`、`CV06` | 行注释后的关联条件、CASE 结束符和后续语句 |
| `CV10`、`ST02` | 字符串中的引号、CASE 中的注释 |
| `ST05`、`RF06` | 派生表列名列表和特殊标识符的反引号 |

升级后先核对上游补丁，再逐项调整 `fix_only`。从仓库根目录运行
`nvim --headless -u NONE -i NONE -n -l tests/sql-format.lua` 和
`nvim --headless -u NONE -i NONE -n -l tests/sql-lint.lua`。测试只处理样例文本，不连接数据库。

## 排错与平台

用 `:ConformInfo` 查看程序和日志，用 `:lua print(vim.fn.exepath("prettier"))` 查 Neovim 的 PATH。手动格式化结果不同时，先用 `:verbose nmap <leader>lf` 与 `:verbose nmap <leader>fm` 确认调用的是 LSP 还是 Conform，再检查对应服务器或项目工具配置。Windows 实机可解析 black、isort 与 sqlfluff；prettier、stylua 仍需安装。[Conform 上游说明](https://github.com/stevearc/conform.nvim)
