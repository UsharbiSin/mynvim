-- Offline MySQL process fixture, real Grip, stream, conversion and files.
-- nvim --headless -u NONE -i NONE -l tests/sql-full-export.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:append(vim.env.DADBOD_GRIP_DIR or vim.fn.stdpath("data") .. "/lazy/dadbod-grip.nvim")
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
vim.env.PATH = tmp .. ":" .. vim.env.PATH
vim.env.SQL_TEST_DIR = tmp
vim.fn.writefile(vim.split([[#!/usr/bin/env python3
import sys, os, time
sql = sys.stdin.read()
with open(os.environ["SQL_TEST_DIR"] + "/calls", "a") as log:
    print(sql.replace("\n", " "), file=log)
if "AS grip_pk_position" in sql:
    print("name\ttype\tnullable\tdefault\tkey\tpos")
    print("id\tint\tNO\t\tPRI\t1")
    print("name\tvarchar(32)\tYES\t\t\t0")
elif "KEY_COLUMN_USAGE" in sql:
    print("column_name\nid")
elif "information_schema" in sql.lower():
    pass
else:
    time.sleep(0.15)
    print("id\tname")
    if "failed_export" in sql:
        print("1\tpartial")
        sys.exit(1)
    n = 1000 if "LIMIT 1000" in sql else 12005
    if "raw_test" in sql: n = 1 if "WHERE" in sql else 3
    for i in range(n):
        print(str(i) + "\t中文,测试\\t值" + str(i))
]], "\n"), tmp .. "/mysql")
vim.fn.setfperm(tmp .. "/mysql", "rwx------")
assert(vim.fn.exepath("mysql") == tmp .. "/mysql")
local url = "mysql://fixture@fixture.invalid:3306/offline"
local grip = require("dadbod-grip")
local view = require("dadbod-grip.view")
local runner = require("config.sql-runner")
local browser = require("config.sql-browser")
require("config.sql-credentials.grip").install()
grip.setup({ limit = 1000, timeout = 10000, ai = false, completion = false, discovery = false,
  open_sidebar = false, connections_path = tmp .. "/connections.json" })
require("dadbod-grip.history").record = function() end
require("dadbod-grip.query_pad").sync_query = function() end
browser.setup()
require("config.sql-no-count").install()
require("config.sql-result-guard").install()
local notices = {}
vim.notify = function(msg) notices[#notices + 1] = msg end
local function wait(check)
  assert(vim.wait(8000, check, 10), vim.inspect(notices))
end
local function progress()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(w).relative ~= "" then
      local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)
      if table.concat(lines):find("SQLCancel") then return w end
    end
  end
end
local source = vim.api.nvim_get_current_win()
vim.b.sql_connection_url = url
runner.run("SELECT * FROM raw_test;")
local spinner = assert(progress())
vim.cmd("tabnew")
assert(not progress())
vim.cmd("tabprevious")
assert(progress() == spinner)
wait(function() return not runner.is_running() end)
assert(not progress())
local raw = assert(view._sessions[vim.api.nvim_get_current_buf()], vim.inspect(notices))
assert(#raw.state.rows == 3 and raw.state.pks[1] == "id" and #raw._column_info == 2)
assert(#vim.fn.readfile(tmp .. "/calls") == 2)
wait(function() return raw._sql_browser_requery_wrapped end)
local rawbuf = vim.api.nvim_get_current_buf()
vim.api.nvim_win_set_cursor(0, { raw._render.data_start, 4 })
vim.ui.input = function(_, cb) cb("= 0") end
browser.filter_result_column()
assert(progress())
wait(function() return not runner.is_running() end)
assert(#raw.state.rows == 1 and raw.total_rows == 1 and not raw.query_sql:find("LIMIT"))
raw.on_requery(rawbuf, require("dadbod-grip.query").clear_filters(raw.query_spec))
assert(#raw.state.rows == 3 and raw.total_rows == 3 and raw.query_sql == "SELECT * FROM raw_test")
local before = #vim.fn.readfile(tmp .. "/calls")
vim.ui.select = function(_, _, cb) cb("csv") end
vim.ui.input = function(_, cb) cb(tmp .. "/raw.csv") end
browser.export_result()
wait(function() return notices[#notices]:find("raw.csv", 1, true) end)
assert(#vim.fn.readfile(tmp .. "/raw.csv") == 4 and #vim.fn.readfile(tmp .. "/calls") == before)
vim.api.nvim_set_current_win(source)
grip.open("people", url)
local buf = vim.api.nvim_get_current_buf()
local session = assert(view._sessions[buf], vim.inspect(notices))
wait(function() return session._sql_browser_requery_wrapped end)
assert(#session.state.rows == 1000)
vim.api.nvim_win_set_cursor(0, { session._render.data_start, 4 })
vim.ui.input = function(_, cb) cb(">= 0") end
browser.filter_result_column()
assert(progress(), vim.inspect(notices))
vim.cmd("tabnew")
local other = vim.api.nvim_get_current_win()
wait(function() return not runner.is_running() end)
assert(vim.api.nvim_get_current_win() == other)
vim.cmd("tabprevious")
assert(not progress() and #session.query_spec.filters == 1, vim.inspect(notices))
assert(session.query_sql:find(">= 0") and session.query_sql:find("LIMIT 1000"))
vim.api.nvim_win_set_cursor(0, { session._render.data_start, 4 })
browser.reorder_result_column(1)
assert(session.state.columns[1] == "name")
session.query_spec.sorts = { { column = "id", dir = "ASC" } }
session.query_spec.page = 3
for _, fmt in ipairs({ "csv", "xlsx" }) do
  local target = tmp .. "/result." .. fmt
  vim.ui.select = function(_, _, cb) cb(fmt) end
  vim.ui.input = function(_, cb) cb(target) end
  browser.export_result()
  wait(function() return (notices[#notices] or ""):find(target, 1, true) end)
  assert(notices[#notices]:find("12005"))
  local sql = vim.fn.readfile(tmp .. "/calls")[#vim.fn.readfile(tmp .. "/calls")]
  assert(sql:find(">= 0") and not sql:find("LIMIT") and not sql:find("OFFSET") and sql:find("READ ONLY") and sql:find('ORDER BY "id" ASC'), sql)
  assert(#session.state.rows == 1000)
end
local verify = vim.system({ "python3", "-c", [[
import csv,zipfile,sys
with open(sys.argv[1]+"/result.csv", encoding="utf-8-sig") as f:
    rows=list(csv.reader(f))
    assert len(rows)==12006 and rows[0]==["name","id"] and rows[-1]==["中文,测试\t值12004","12004"]
with zipfile.ZipFile(sys.argv[1]+"/result.xlsx") as z:
    data=z.read("xl/worksheets/sheet1.xml")
    assert data.count(b"<row ")==12006 and b"12004" in data
]], tmp }, { text = true }):wait()
assert(verify.code == 0, verify.stderr)
local calls = vim.fn.readfile(tmp .. "/calls")
local filtered = 0
for _, line in ipairs(calls) do
  if line:find(">= 0") and line:find("LIMIT") then filtered = filtered + 1 end
end
assert(filtered == 1, vim.inspect(calls))
local target = tmp .. "/existing.csv"
vim.fn.writefile({ "original" }, target)
local done = false
require("config.sql-export").run("python3", root .. "/scripts/sql_export.py", {
  columns = { "id", "name" }, path = target, format = "csv",
}, "SELECT * FROM failed_export", url, function(count, err)
  assert(not count and err)
  done = true
end)
wait(function() return done end)
assert(vim.fn.readfile(target)[1] == "original")
vim.fn.delete(tmp, "rf")
print("PASS: tab-local progress, async filter, 12005 matching rows in CSV and XLSX")
