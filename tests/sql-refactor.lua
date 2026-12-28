-- nvim --headless -u NONE -i NONE -n -l tests/sql-refactor.lua
-- 真实 SQLFluff 与按键，全部使用内存缓冲区，不启动 sqls、不连接数据库。
local api = vim.api
vim.g.mapleader = " "
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.opt.rtp:append(vim.env.CONFORM_DIR or (vim.fn.stdpath("data") .. "/lazy/conform.nvim"))
require("core.keymaps")
require("config.conform")
local messages = {}
vim.notify = function(msg) messages[#messages + 1] = msg end
local function feed(keys)
  api.nvim_feedkeys(vim.keycode(keys), "xt", false)
end
local function text(buf)
  return table.concat(api.nvim_buf_get_lines(buf or 0, 0, -1, false), "\n")
end
local function set(buf, sql)
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(sql, "\n", { plain = true }))
end
local function wait_for(fn, why)
  assert(vim.wait(15000, fn, 10), why .. ": " .. vim.inspect(messages))
end
local function preview(keys)
  messages = {}
  feed(keys or " fr")
  wait_for(function() return vim.bo.filetype == "diff" end, "missing preview")
  assert(not vim.bo.modifiable and vim.bo.readonly and vim.bo.buftype == "nofile")
end
local src = api.nvim_get_current_buf()
assert(vim.fn.maparg("<leader>fr", "n") == "")
vim.bo.filetype = "sql"
for _, spec in ipairs(require("plugins.plugin-list")) do
  if spec[1] == "stevearc/conform.nvim" then
    for _, key in ipairs(spec.keys) do
      if key[1] == "<leader>fm" then vim.keymap.set(key.mode, key[1], key[2]) end
    end
  end
end

-- 排版只作用于这次选中的行，即使上一次选区在文件开头。
set(src, "SELECT   1;\n\nSELECT   a, b FROM t x;\n\nSELECT   2;")
feed("ggV<Esc>3GV fm")
wait_for(function() return text():find("FROM t x;", 1, true) and not text():find("SELECT   a") end,
  "visual fm did not format")
feed("<Esc>")
assert(text():find("^SELECT   1;") and text():find("SELECT   2;$"), text())

local original = "SELECT    t.id AS id, t.name title FROM Users t JOIN orders o ON t.id = o.id;"
set(src, original)
feed(" fm")
wait_for(function() return text() ~= original end, "fm did not format")
local formatted = text()
assert(formatted:find("t.id AS id", 1, true) and formatted:find("t.name title", 1, true)
  and formatted:find("FROM Users t", 1, true) and not formatted:find("INNER JOIN"), formatted)
local tick = api.nvim_buf_get_changedtick(src)
preview()
assert(text():find("-") and text():find("+") and text():find("INNER JOIN") and text():find("AS title"))
assert(api.nvim_buf_get_changedtick(src) == tick and text(src) == formatted, "preview changed SQL")
feed("q")
assert(api.nvim_get_current_buf() == src and api.nvim_buf_get_changedtick(src) == tick)
preview()
feed("y")
assert(text():find("FROM Users AS t", 1, true) and text():find("INNER JOIN"), text())
feed("u")
assert(text() == formatted, "undo did not restore original")

-- 可视模式按完整行反选，上一次选区不能泄漏。
vim.bo.filetype = "mysql"
local first, last = "SELECT id a FROM a;", "SELECT id z FROM z;"
local body = "SELECT CASE WHEN a IS NULL THEN 0 ELSE a END AS b FROM t;\nSELECT name FROM people AS unused;"
local multi = first .. "\n" .. body .. "\n" .. last
set(src, multi)
feed("ggV<Esc>")
preview("3GVk fr")
assert(text():find("@@ %-2") and text():lower():find("coalesce") and text(src) == multi, text())
feed("y")
assert(text():sub(1, #first) == first and text():sub(-#last) == last and not text():find("unused"), text())
feed("u")
assert(text() == multi)
preview("2GV fr")
set(src, "-- newer version\n" .. multi)
feed("y")
assert(text() == "-- newer version\n" .. multi, "stale preview overwrote newer edits")
set(src, "SELECT a.x, s.z FROM a JOIN (SELECT x, z FROM src) AS s ON a.x = s.x;")
preview()
assert(text():find("+WITH s AS", 1, true), text())
feed("<Esc>")
assert(api.nvim_get_current_buf() == src and not text():find("WITH"), "Esc must cancel")
local protected = "SELECT a.x, s.w FROM a JOIN (SELECT x, z FROM src) AS s(x, w) ON a.x = s.x;"
set(src, protected)
preview()
assert(not text():find("+WITH") and text():find("AS s(x, w)", 1, true), text())
feed("n")
assert(text() == protected)
set(src, "SELECT customers.id FROM customers JOIN orders -- 订单表\n    AS o ON customers.id = 5")
preview()
feed("y")
assert(text():find("订单表\n%s*AS o ON customers.id = 5"), text())

local function no_change(sql, expected)
  set(src, sql)
  messages = {}
  feed(" fr")
  wait_for(function() return #messages > 0 end, expected)
  assert(text() == sql and messages[1]:find(expected, 1, true), vim.inspect(messages))
end
no_change("SELECT 1;", "没有可应用")
no_change("SELECT a AS a FROM ;", "失败")
no_change("-- sqlfluff:dialect:ansi\nSELECT a AS a FROM t;", "内嵌")

-- 生成过程中发生编辑时不打开过期的预览。
set(src, original)
messages = {}
feed(" fr")
set(src, "SELECT 42;")
wait_for(function() return #messages > 0 end, "no stale result notice")
assert(text() == "SELECT 42;" and api.nvim_get_current_buf() == src and messages[1]:find("丢弃"))

-- 跨平台模拟 Mason 的 Windows 启动器。真实 SQL 内容不拼进 shell 命令。
local has, exepath, executable = vim.fn.has, vim.fn.exepath, vim.fn.executable
vim.fn.has = function(name) return name == "win32" and 1 or has(name) end
vim.fn.exepath = function() return "C:/User Files/mason/bin/sqlfluff.cmd" end
local native = "C:/User Files/mason/packages/sqlfluff/venv/Scripts/sqlfluff.exe"
vim.fn.executable = function(path) return path == native and 1 or 0 end
local resolved = require("config.sqlfluff").command()
vim.fn.has, vim.fn.exepath, vim.fn.executable = has, exepath, executable
assert(resolved == native, resolved)
print("SQL format / refactor preview, cancel, apply, undo and guards: passed")
