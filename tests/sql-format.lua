-- nvim --headless -u NONE -i NONE -n -l tests/sql-format.lua
-- 使用真实 Conform 和 SQLFluff 处理内存中的 MySQL 示例，不启动 sqls 或连接数据库。
local api = vim.api
local lazy = vim.fn.stdpath("data") .. "/lazy/"
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.opt.rtp:append(vim.env.CONFORM_DIR or (lazy .. "conform.nvim"))
vim.opt.rtp:append(vim.env.NVIM_LINT_DIR or (lazy .. "nvim-lint"))
require("config.conform")
local conform = require("conform")
local function set(sql)
  api.nvim_buf_set_lines(0, 0, -1, false, vim.split(sql, "\n", { plain = true }))
end
local function format(ft, sql)
  vim.bo.filetype = ft
  set(sql)
  local done, err
  assert(conform.format({ async = true, lsp_format = "never" }, function(e)
    err, done = e, true
  end), "missing SQL formatter for " .. ft)
  assert(vim.wait(15000, function() return done end), "format timed out")
  assert(not err, vim.inspect(err))
  return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

local join = format("sql", [[SELECT customers.id
FROM customers
INNER JOIN orders -- 订单表
    AS o ON customer_id = customers.id]])
assert(join:find("订单表\n%s*AS o%s+ON customer_id = customers.id"), join)
local where = format("mysql", "SELECT id\nFROM orders # all orders\n    AS o WHERE id > 5")
assert(where:find("# all orders\n%s*AS o%s+WHERE id > 5"), where)
local nested = format("sql", [[SELECT
    CASE
        WHEN a = 1 THEN 'x'
        ELSE CASE WHEN a = 2 THEN 'y' ELSE 'z' -- the rest
        END END AS b
FROM t]])
assert(nested:find("the rest\n%s*END%s+END AS b"), nested)
local semi = format("sql", "-- note\n;;SELECT 1;")
assert(semi:find("%-%- note\n%s*;*%s*SELECT 1;"), semi)
local quotes = format("sql", [[SELECT 'a' AS x, """aaa""" AS y, """" AS z;]])
assert(quotes:find('"""aaa"""', 1, true) and quotes:find('""""', 1, true), quotes)
local simple = format("sql", "SELECT CASE -- keep me\n  WHEN a IS NULL THEN FALSE ELSE TRUE END AS b FROM t;")
assert(simple:find("keep me\n%s*WHEN"), simple)
local derived = format("sql", "SELECT a.x, s.w FROM a JOIN (SELECT x, z FROM src) AS s(x, w) ON a.x = s.x;")
assert(derived:find("AS s%s*%(x,%s*w%)"), derived)
local key = format("mysql", "SELECT    `$a$b` FROM t;")
assert(key:find("SELECT `$a$b`", 1, true), key)

require("config.nvim-lint")
local lint = require("lint")
local policy = require("config.sqlfluff")
for _, directive in ipairs({ "-- sqlfluff:dialect:ansi", "--sqlfluff:dialect:ansi",
    "SELECT 1;\r-- sqlfluff:dialect:ansi" }) do
  set(directive .. "\nSELECT 1;")
  assert(not conform.get_formatter_info("sqlfluff").available, "inline directive allowed")
  api.nvim_exec_autocmds("InsertLeave", {})
  assert(#lint.get_running(0) == 0, "lint started for an inline directive")
end
set("SELECT id FROM orders AS o; -- noqa: LT01")
assert(policy.allowed(0) and conform.get_formatter_info("sqlfluff").available)
api.nvim_exec_autocmds("InsertLeave", {})
assert(vim.wait(15000, function()
  return vim.iter(vim.diagnostic.get(0)):any(function(d) return d.code == "AL05" end)
end), "AL05 diagnostic missing after removing directive")
print("SQL format, inline config guard and lint recovery: passed")
