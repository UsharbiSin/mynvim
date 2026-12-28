[返回项目使用说明](../../../README.md) · [返回插件分类索引](../../README.md)

# nvim-lint：SQLFluff 异步诊断

**仓库：** `mfussenegger/nvim-lint`。在 `BufReadPre` 或 `BufNewFile` 时加载；配置见 [nvim-lint.lua](../../../lua/config/nvim-lint.lua)。

## 当前只检查 SQL

项目的 `linters_by_ft` 仅为 `sql` 和 `mysql` 配置 `sqlfluff`。虽上游可适配多种检查器，本项目没有通过它检查 Python、JavaScript 等语言。

调用参数为：

```text
sqlfluff lint --dialect=mysql --templater=raw --library-path=none --ignore-local-config --format=json --exclude-rules=CP02,RF05,ST06 -
```

SQL 内容经标准输入传递，方言固定为 MySQL。进入缓冲区、保存后、退出插入模式分别通过 `BufEnter`、`BufWritePost`、`InsertLeave` 自动触发；结果转为 Neovim 诊断。

配置关闭两条不会影响 SQL 执行的主观风格规则：`RF05` 允许反引号包裹的展示型中文别名，
`ST06` 不再强制调整 SELECT 字段顺序。`AM05` 继续要求明确写出 `INNER JOIN`、`LEFT JOIN`
等连接类型；语法错误、歧义字段、引用错误和文件格式等诊断也继续保留。

SQLFluff 4.3.0 尚不能解析 MySQL `SHOW [FULL] PROCESSLIST`；仅当整个缓冲区是这一条合法命令时忽略其 `PRS` 误报，其他诊断和多语句中的解析错误仍保留。

## 首次使用

```vim
:MasonInstall sqlfluff
:lua print(vim.fn.exepath("sqlfluff"))
```

打开 .sql 文件后检查 `:set filetype?`，输入带格式/语法问题的 MySQL 查询，离开插入模式，查看符号和下划线。可用以下命令手动检查与查看诊断：

```vim
:lua require("config.nvim-lint").check()
:lua vim.diagnostic.open_float()
:lua vim.diagnostic.setqflist()
```

项目 `[g`、`]g` 映射是在 LspAttach 才创建；若 SQL LSP 没有成功附着，不能假设这两个键仍已定义，即使 lint 本身能运行。

## 方言、格式化与排错

检查、[SQL 排版与重构预览](conform.nvim.md) 共用 [SQLFluff 输入配置](../../../lua/config/sqlfluff.lua)，各自选择规则。
上面的手动检查和自动检查都会跳过含 SQLFluff 内嵌配置指令的缓冲区，并清除该检查器的旧提示。
移除指令后，退出插入模式或保存即可恢复。直接调用上游 `lint.try_lint()` 会绕过启动前检查。
普通 SQL 仍保留 `AL05`、`ST04`、`CV06`、`CV10`、`ST02`、`ST05`、`RF06` 的诊断。
排版后仍看到别名或 CASE 建议是正常现象。按 `空格 fr` 可审核适用的重构建议。

若没有诊断，确认 sqlfluff 的 PATH 和 filetype，检查 `:messages`。如果产生重复消息，检查用户额外启用的 SQL LSP 检查器；本项目已经关闭 sqls 自身诊断。Windows 实机已确认配置可加载且能解析到 sqlfluff。[上游使用说明](https://github.com/mfussenegger/nvim-lint)
