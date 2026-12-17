[返回项目使用说明](../../../README.md) · [返回插件分类索引](../../README.md)

# dadbod-grip.nvim：可编辑数据库表格

仓库：`joryeugene/dadbod-grip.nvim`。按 `<Space>sg` 或执行 `:GripConnect` 打开数据库连接
选择器和工作区。插件随 Neovim 启动加载，因此可以直接运行健康检查，不必先打开工作区。
插件要求 Neovim 0.10 以上；MySQL 连接还要求相应客户端位于 `PATH`，Windows 命令名为
`mysql.exe`，Linux 命令名为 `mysql`。

两个系统使用同一套配置。目前 Windows 已实测；Linux 后续需要安装提供 `mysql` 命令的
客户端包，再验证连接、查询结果网格与事务提交。

## 连接

配置在 `lua/config/dadbod-grip.lua`，复用 SQLS 的 `TY`、`TYTEST`、`ST`、`STTEST` 四组
普通 `DB_*` 参数。只有 USER/HOST/PORT/NAME 四项完整的连接才会显示；密码由 Windows
凭据管理器或 Arch Secret Service 提供。连接 URL 仍保存 `${VAR}` 占位符，展开后只含公开
凭据标识，真正启动 MySQL 子进程前才读取密码。密码不放入 URL、命令行或全局环境。
目标子进程仍使用临时 `MYSQL_PWD`，其风险没有完全消除。迁移与检查见
[跨平台 SQL 配置](../../sql-database-config.md)。

可用以下命令检查客户端与插件状态：

```powershell
mysql.exe --version
```

```vim
:checkhealth dadbod-grip
```

使用 MySQL 时看到 `mysql found` 即表示所需客户端可用。`psql`、`duckdb`、`sqlcmd` 未安装的
警告只影响各自的数据库适配器；本配置已关闭 Grip AI，因此没有 AI provider 的警告也不影响
数据库浏览和编辑。

### Windows 安装 mysql.exe

1. 打开 [MySQL Community Downloads](https://dev.mysql.com/downloads/)，下载 Windows 的
   MySQL Community Server 8.4 MSI 并运行。Oracle 官方推荐使用 MSI 和随附的 MySQL
   Configurator。
2. 只需要连接远程数据库时，在安装向导中使用 `Custom`，确保安装包含 MySQL
   Command-Line Client 的客户端程序；不需要在本机创建或启动 MySQL Server 服务。需要本地
   数据库时则按向导配置 Server。
3. 安装完成后找到 `mysql.exe`。MSI 默认目录通常是：

   ```text
   C:\Program Files\MySQL\MySQL Server 8.4\bin\mysql.exe
   ```

4. 把对应的 `bin` 目录加入 Windows 用户或系统 `Path`：打开“编辑系统环境变量”→“环境
   变量”→选择 `Path`→“新建”，加入：

   ```text
   C:\Program Files\MySQL\MySQL Server 8.4\bin
   ```

5. 关闭已经打开的终端和 Neovim，重新打开 PowerShell 后验证：

   ```powershell
   Get-Command mysql.exe
   mysql.exe --version
   ```

若安装时修改了目标目录，以实际的 `bin` 路径为准。`Get-Command` 仍找不到程序时，可以先用
完整路径运行 `& 'C:\Program Files\MySQL\MySQL Server 8.4\bin\mysql.exe' --version`，确认
文件存在，再检查 `Path`。官方安装说明见
[Installing MySQL on Microsoft Windows](https://dev.mysql.com/doc/refman/8.4/en/windows-installation.html)。

### Windows MySQL 客户端字符集

Neovim 和 `.sql` 文件使用 UTF-8。Windows 下 `mysql.exe` 的客户端字符集如果
不是 `utf8mb4`，Dadbod Grip 执行包含中文字符串的查询时可能出现：

```text
ERROR 1267 (HY000): Illegal mix of collations
(utf8mb4_general_ci,IMPLICIT) and (gbk_chinese_ci,COERCIBLE)
```

本机使用的 MySQL 8.0 客户端会按以下位置依次查找配置文件：

```text
C:\Windows\my.ini
C:\Windows\my.cnf
C:\my.ini
C:\my.cnf
C:\Program Files\MySQL\my.ini
C:\Program Files\MySQL\my.cnf
```

推荐创建：

```text
C:\Program Files\MySQL\my.ini
```

内容：

```ini
[client]
default-character-set=utf8mb4
```

配置后执行：

```powershell
mysql.exe --print-defaults
```

正常应包含：

```text
--default-character-set=utf8mb4
```

也可以检查当前 `mysql.exe` 实际使用的默认配置文件搜索路径：

```powershell
mysql.exe --help | findstr /C:"Default options" /C:"my.ini" /C:"my.cnf"
```

## 执行进程列表

在 SQL 文件中用 `<Space>sr` 执行单条
`SHOW PROCESSLIST;` 或 `SHOW FULL PROCESSLIST;`，也可按行选中后执行。
结果作为只读表格显示，按 `r` 重新查询，列排序在本地完成；不支持追加 WHERE 筛选或分页。
这两条命令直接交给数据库，不会被当成表名，也不会追加子查询、LIMIT 或 COUNT。

## MySQL 多语句脚本与事务

在 SQL 文件中用 `<Space>sc` 选库，核对确认框中的连接名、主机和库名。文件路径不会决定目标库。
按 `<Space>sr` 执行全文或可视选区覆盖的整行。多条语句、`SET @变量`、临时表和事务控制
自动进入脚本会话。单独一条 DML 如果也要手工提交，用 `:GripScript` 或选中行后执行
`:'<,'>GripScript`。无脚本会话时，普通单条查询和单表 UPDATE 仍走原来的 Grip 网格和预览。

每个源缓冲区独占一个 mysql 客户端进程，同一源文件后续执行沿用该连接。
脚本模式关闭自动提交，写入前按整段确认，不生成逐行编辑预览。

每个查询结果占一页，使用 Grip 原生只读表格、中文显示宽度、截断和滚动表头。
窗口上方显示结果编号、行数、整段耗时、连接 ID 和事务状态。结果页按返回顺序编号，
页签以第一列列名和行数标识。即使相邻查询列名完全相同或某个查询返回零行，也会分别显示。
没有结果集的语句不占页。切页只读取内存，不重发 SQL，也不触发额外的 COUNT 或元数据查询。

| 操作 | 在结果窗口中使用 |
|---|---|
| 下一页、上一页 | `Tab`、`Shift-Tab` 或 `]r`、`[r`，支持循环切换 |
| 直接打开指定页 | `:GripResult 3` 打开第 3 页，也可从 SQL 源窗口执行 |
| 进入或重新显示结果窗口 | `:GripResult` |
| 隐藏结果，保留当前会话 | `q` |

每页分别记住光标和滚动位置。结果里的 `~` 表示只读列。重名列依次追加 `(2)`、`(3)`，
避免同名字段相互覆盖。新执行的语句会替换上一批结果，需要核对的内容请先查看再提交或回滚。

以下示例可先整段运行，再选中最后一行反复查询。

```sql
SET @n = 42;
CREATE TEMPORARY TABLE example_numbers (n INT) ENGINE=InnoDB;
START TRANSACTION;
INSERT INTO example_numbers VALUES (@n);
SELECT CONNECTION_ID(), @n, COUNT(*) FROM example_numbers;
```

- 在源窗口或结果窗口执行 `:GripCommit` 提交，或 `:GripRollback` 回滚。也可以在源文件选中
  `COMMIT;` 或 `ROLLBACK;` 单独执行。确认框默认取消。事务结束后连接保留，可继续查询临时表。
  上例回滚后表依然存在，记录数变为 0。用户变量和临时表的创建、删除不随事务回滚。
- `q` 关闭结果窗口，`:GripResult` 重新查看。`:GripClose` 断开会话并恢复单条查询网格。
  换连接前先断开。卸载源缓冲区或退出 Neovim 也会断开，未提交的 InnoDB 写入随之回滚。
- `:SQLCancel` 取消当前脚本并断开。SQL 错误、超时、输出超限会结束该客户端，不自动重连或重放。
  如果提交时中断，先另行核对数据库结果。非事务表的写入无法通过回滚撤销。
- 只支持常规查询、DML、用户变量、临时表、保存点及事务控制。脚本中至多一次
  `START TRANSACTION` 或 `BEGIN`，提交或回滚放在末尾。上次仍有写入时先结束事务再重跑。
  普通 DDL 会隐式提交，需退出会话后单独处理。脚本不支持 `DELIMITER`、可执行注释或客户端命令。
- `<Space>se`、侧栏、其他文件及普通 Grip 数据网格不共享脚本连接。不要用其他连接提交。
  脚本客户端使用与 Grip 一致的标识符及转义规则，并保留数据库严格模式。每次执行结束后查询连接 ID，
  因此依赖 `ROW_COUNT()` 的语句应和对应的写操作一起选中执行。

## 编辑并保存

### SQL 文件中的 UPDATE 预览

当前文件没有活动脚本会话时，选中一条 MySQL 单表 UPDATE 后按 `<Space>sr`，先显示受影响的行；在预览中按 `a`
并确认后，才执行原始 UPDATE。预览查询保留表别名、注释换行以及原有的
`WHERE`、`ORDER BY`、`LIMIT`，不会把行注释后的条件吞掉。刷新预览只重新查询受影响的行。

本地兼容层位于 `lua/config/sql-mutation-preview.lua`。字符串、数字和 NULL 等可确定的
常量赋值会在网格中标出；表达式、重复赋值及空字符串保留原值显示，由数据库执行原 SQL。
JOIN、多表 UPDATE、PARTITION 和可执行注释不生成单表预览。多条语句及活动脚本会话中的写入
按上面的脚本规则确认和执行。使用 SQLS 的 `<Space>se` 时，连接和事务与 Grip 脚本会话相互独立。

SQLFluff 检查的是整个文件。文件中相邻的语句需要用实际生效的分号分隔；
写在 `--` 注释里的分号不会结束语句。单独选择一条 SQL 可执行，并不代表整个文件都能通过解析。

### 表格编辑

1. 按 `<Space>sg`，选择连接。
2. 在左侧结构树选择一张表并按回车，打开可编辑网格。
3. 把光标移到单元格，按 `i` 或回车编辑，再按回车暂存该值。
4. 按 `gs` 查看所有暂存修改生成的 SQL。
5. 在 SQL 审核窗口按 `a`，用一个事务提交修改。

网格中按 `u` 撤销一次暂存修改，按 `U` 丢弃全部暂存修改。生产数据库的真正保护仍应依靠
只读账号或数据库权限。JOIN、聚合以及无法唯一定位原始行的查询结果不能安全地直接回写；
需要修改数据时应从结构树打开原始表。


### 查询结果的编辑资格

普通 SELECT 的编辑资格由上游 Dadbod Grip 判断。结果列使用别名（包括 `id AS id`）、
计算表达式或无法确认真实列来源时，保持只读；本地配置不会重新放开这类查询。

`<Space>sr` 为简单 CTE 保留额外的编辑支持：最外层 SELECT 必须直接读取唯一真实表，
输出列通过上游的来源检查，并且结果包含该表完整、未改名且不重复的主键列。例如：

```sql
WITH role_id AS (
    SELECT id FROM base_sms_person WHERE phone = '示例号码'
)
SELECT * FROM base_sms_person_module
WHERE record_id IN (SELECT id FROM role_id);
```

直接读取 CTE 结果、CTE 名称遮蔽真实表、列别名、计算主键等情况保持只读。
筛选、重新查询和刷新都会根据新结果重新验证表名、主键及连接的只读模式；
查询失败时保留原结果和原查询信息，不沿用新 SQL 给旧结果授权。

该扩展要求上游包含 [#78](https://github.com/joryeugene/dadbod-grip.nvim/pull/78)
的投影检查。旧插件缺少检查时，CTE 自动保留只读。CTE 头部或定义中包含无法可靠识别的
转义、dollar-string、嵌套或可执行注释时也保留只读。MySQL 的非 ASCII CTE 名称及未限定
schema 的非 ASCII 底表名，也因无法确定服务端的名称折叠规则而保持只读；中文列名不受此限制。
这些限制只影响编辑资格，原 SQL 的执行方式保持不变。


## 使用方式

当前配置把数据库操作分成两类：

| 按键 | 功能 |
| --- | --- |
| `<Space>sg` | 打开 Dadbod Grip 数据库工作区，用于浏览结构和编辑表格 |
| `<Space>st` | 打开带表注释和列注释的数据库侧栏 |
| `K` | 在 Grip 查询结果中显示光标所在字段的类型和注释 |
| `<Space>sc` | 为当前 `.sql` 缓冲区选择数据库连接，不离开当前文件 |
| `<Space>sr` | 普通模式执行整个 `.sql` 缓冲区 |
| `<Space>sr` | 可视模式执行当前选区覆盖的完整 SQL 行 |

当前文件尚未选库时，`<Space>sr` 会打开和 `<Space>sc` 相同的连接列表。
选定后立即执行刚才的 SQL，取消则结束本次操作。后续执行沿用所选连接。

### Dadbod Grip 工作区

按 `<Space>sg` 或执行：

```vim
:GripConnect
```

### 中文注释侧栏

`<Space>st` 使用当前 SQL 缓冲区选择的连接；尚未选择时会先显示连接列表。侧栏通过 MySQL
`information_schema.TABLES` 和 `information_schema.COLUMNS` 一次读取表与字段注释。
注释用 `Comment` 高亮显示，终端 Neovim 无法只缩小其中一段文字的字体。

| 侧栏按键 | 功能 |
| --- | --- |
| `Enter` | 用 Grip 打开当前表 |
| `l` / `h` | 展开/收起字段 |
| `/` / `F` | 按表名、表注释、字段名或字段注释筛选/清除 |
| `K` | 显示当前表的完整注释 |
| `r` | 忽略缓存并重新读取注释 |
| `q` / `Esc` | 关闭侧栏 |

查询结果中把光标放在目标列并按 `K`，显示该字段的类型和注释。此缓冲区映射替换 Grip
原有的 `K` 行详情；普通代码缓冲区的 LSP `K` 不受影响。此注释功能目前针对 MySQL
元数据设计。

### 加载行数与分页

`<Space>st` 中回车打开表时，每页查询 `LIMIT 1000`。打开结果、翻页、筛选和刷新均不再为
显示总页数而自动执行 `COUNT(*)`，因此首屏不必等待整张表的精确总数。兼容逻辑位于
`lua/config/sql-no-count.lua`，不修改插件安装目录，也不会匹配或改写用户手写的统计 SQL。

总数未知时，状态栏显示本页实际返回的行数，不把 1000 当作整张表的总数。`H` / `L`
（或 `[p` / `]p`）仍可前后翻页；不足 1000 行时不再继续查询下一页。恰好整页结束时，尝试
下一页可能得到一次空结果，此时用 `H` 返回。由于不预先计算总页数，`]P` 不再能直接跳到
未知的末页；`]P` 也不会触发额外统计。

`<Space>sr` 仍严格执行用户原 SQL，不额外包裹 `LIMIT`，结果总数直接取已返回的行数。
手写 `SELECT COUNT(*) ...` 仍正常执行。单条 MySQL 查询和结果列筛选会在来源标签页显示加载进度。
按 `tn` 可打开新标签页，按 `tl` 返回。查询在其他标签页完成时，结果留在原页，不抢焦点。

结果网格现在有独立的内存保护：超过 10,000 数据行、200,000 单元格、256 列或 16 MiB 原始输出时，
停止本次接收，不渲染部分结果，并保留上一份成功结果。可用 `Ctrl-C` 或 `:SQLCancel` 取消接收。
配置位置、导入限制和验证方法见[SQL 结果内存保护](../../sql-result-guard.md)。新开或重启 Neovim 后生效。

数据库命令的等待上限为 5 分钟。复杂联表等查询超过该时间仍会被终止；出现
`mysql exited with code 124` 时，应进一步检查筛选范围、连接条件和数据库索引。

`空格 sr` 打开的查询结果还增加以下缓冲区快捷键：

| 按键 | 功能 |
| --- | --- |
| `Ctrl-h` / `Ctrl-l` | 将光标所在列向左或向右移动，并让光标跟随该列 |
| `Ctrl-s` | 按光标所在列升序排列 |
| `Ctrl-d` | 按光标所在列降序排列 |
| `/` | 对光标所在列搜索文本（默认 LIKE）或输入 WHERE 条件并重新查询 |
| `i` | 在 `▾` 筛选条件行修改当前条件，在数据行编辑当前单元格 |
| `|` | 光标在筛选条件行时切换该条件的 `AND` / `OR`；其他位置切换后续新增筛选的连接方式 |
| `d` | 光标在筛选条件行时只删除该条件；在数据行时保持原来的删除行行为 |
| `<Space>sx` | 导出全部匹配行（XLSX 或 CSV） |

导出时先选择格式和保存路径。通过表浏览器打开的结果默认使用数据库表名作为文件名；执行
SQL 文件得到的结果默认使用当前 SQL 文件名，无法取得两者时使用 `查询结果`。CSV 使用带
BOM 的 UTF-8 和标准字段转义，便于 Windows Excel 直接识别中文；XLSX 生成为标准 OOXML
工作簿。导出保留当前列顺序。原 SQL 的完整结果直接从网格导出，包含暂存值并跳过已标记删除的行。
分页表会按当前筛选和排序重新读取全部匹配行，仅去掉界面分页，保留用户 SQL 自带的限制。
导出以重查时的数据库内容为准，存在暂存修改时会先确认。MySQL 数据分块写入临时文件，
转换完成后删除，不受网格行数限制。XLSX 单表最多容纳 1,048,575 行数据和一行表头，更多行请选 CSV。

列移动只改变当前结果网格的显示顺序，不会修改 SQL、数据库字段顺序或数据。不同列的排序
会按使用顺序组成联动排序；同一列再次执行相同方向会取消该列排序。重新查询不会重置已经
调整的列顺序，查询新增的字段会追加在现有列顺序之后。存在尚未提交的单元格修改时，会先
询问是否放弃修改。

结果表最底部会直接用一行显示当前 SQL，例如 `SELECT ...`。排序、筛选或翻页触发重新查询后，
这里的 SQL 会随当前结果一起更新。表格数据区仍保留 Grip 的单元格复制行为；状态行、筛选行、提示行、
查询 SQL 等表格外文本则恢复普通 Vim 复制，可直接使用 `yy`、`y$` 或可视模式选择后按 `y`，
并写入系统剪贴板。

结果表中按 `/` 时，输入框会把当前字段固定在 `WHERE` 后，并显示当前新增条件的连接方式，
例如 `WHERE "name"  [AND] `。直接输入 `工程` 会自动使用 `LIKE '%工程%'` 做包含查询；
输入 `= 'Alice'`、`!= 'Alice'`、`> 100`、`LIKE '工程%'`、`IN ('a', 'b')` 或 `IS NULL`
等带操作符的条件时，保留原条件。搜索文本中的单引号会自动转义，`%` 和 `_` 保留 LIKE 的通配符含义；
空输入或取消不会新增筛选。按 `|` 可在 `AND` 与 `OR` 间切换：光标位于已有筛选条件且该条件存在连接符时，
直接切换当前条件并重新查询；光标不在筛选条件上时，则切换之后新增条件使用的连接模式。首个用户筛选
没有可切换的连接符，固定的 FK 上下文筛选也不会被改写。混合条件按输入顺序显式加括号组合，避免 SQL
自身的 `AND` / `OR` 优先级改变预期。下方每条筛选
条件前会显示实际连接符，光标移到某一筛选条件行后按 `d` 只删除这一条；数据行上的 `d` 仍是
Grip 原来的删除行。筛选与删除都会重新查询并回到第 1 页，已有排序和手工调整的列顺序会保留。
Grip 原有的 `F` 仍可一次清除全部用户筛选。

要修改已有筛选，将光标移到结果下方对应的 `▾` 行，按 `i`。例如，选中 `▾ "bill_id" = 'A01'` 后，
输入框会保留字段名并填入 `= 'A01'`。改成 `= 'A02'` 后按回车，只替换这一条并重新查询，
其他条件和连接方式保持不变。按 `Esc`、清空输入或直接回车都保留原条件。

这些映射只在结果网格中覆盖全局 `Ctrl-s` 保存和普通模式 `Ctrl-d` 向下滚动半页。

上游：[dadbod-grip.nvim](https://github.com/joryeugene/dadbod-grip.nvim)。
