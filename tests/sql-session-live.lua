-- Only run against an isolated, socket-only local test instance with a scratch database.
-- MYSQL_UNIX_PORT=/.../db.sock nvim --headless -u NONE -i NONE -l tests/sql-session-live.lua
local socket = assert(vim.env.MYSQL_UNIX_PORT, "set MYSQL_UNIX_PORT to an isolated test socket")
assert(vim.uv.fs_stat(socket).type == "socket")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.opt.rtp:append(vim.env.DADBOD_GRIP_DIR or (vim.fn.stdpath("data") .. "/lazy/dadbod-grip.nvim"))
vim.o.swapfile, vim.o.hidden = false, true
local api = vim.api
local function observer(sql)
  local result = vim.system({ "mysql", "--no-defaults", "--protocol=SOCKET", "--socket=" .. socket,
    "-u", "root", "--batch", "-N", "scratch" }, { stdin = sql }):wait(5000)
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end
local tbl = "grip_test_" .. vim.fn.sha256(tostring(vim.uv.hrtime())):sub(1, 16)
local function count() return tonumber(observer("SELECT COUNT(*) FROM " .. tbl)) end
local session = require("config.sql-session")
local runner = require("config.sql-runner")
local notes, confirm = {}, 1
vim.fn.confirm = function() return confirm end
vim.notify = function(msg) notes[#notes + 1] = msg end
require("dadbod-grip").setup({ timeout = 5000, ai = false, completion = false, discovery = false })
require("config.sql-result-guard").install({ max_rows = 30 })
session.setup()
-- Use the same mysql binary, forcing a local socket even if ~/.my.cnf sets a TCP host.
local system = vim.system
vim.system = function(args, opts, cb)
  if args[1] == "mysql" and args[2] ~= "--no-defaults" then
    table.insert(args, 2, "--socket=" .. socket)
    table.insert(args, 2, "--protocol=SOCKET")
    table.insert(args, 2, "--no-defaults")
  end
  return system(args, opts, cb)
end
local function source()
  vim.cmd("enew")
  vim.bo.ft = "sql"
  vim.b.sql_connection_name = "local test"
  vim.b.sql_connection_url = "mysql://root@localhost:3306/scratch"
  return api.nvim_get_current_buf()
end
local function execute(sql, want_failure)
  if sql:sub(1, 1) == ":" then vim.cmd(sql:sub(2)) else runner.run(sql) end
  assert(vim.wait(7000, function() return not session.get() or not session.get().busy end, 5), "hung: " .. sql)
  if want_failure then assert(not session.get(), sql); return end
  local s = assert(session.get(), notes[#notes])
  return table.concat(api.nvim_buf_get_lines(s.result, 0, -1, false), "\n"), s.client.id
end
local function run()
  local buf = source()
  local setup = [[-- a.b no table expansion
SET @n = '甲;乙';
CREATE TEMPORARY TABLE tmp AS SELECT @n AS n;
START TRANSACTION;
INSERT INTO ]] .. tbl .. [[ VALUES (1);
SET @added = ROW_COUNT();
SELECT @added AS added;
SELECT n FROM tmp;
-- COMMIT;]]
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(setup, "\n"))
  local output, id = execute(":GripScript")
  local s = session.get()
  local function text()
    return table.concat(api.nvim_buf_get_lines(s.result, 0, -1, false), "\n")
  end
  local function keys(k) api.nvim_feedkeys(api.nvim_replace_termcodes(k, true, false, true), "xt", false) end
  assert(output:find("~added") and not output:find("甲;乙") and count() == 0, output)
  assert(#s.pages == 2 and s.pages[1].rows[1][1] == "1")
  vim.cmd("GripResult")
  keys("<Tab>")
  assert(s.index == 2 and text():find("甲;乙"), text())
  keys("<S-Tab>")
  assert(s.index == 1 and text():find("~added"))
  keys("[r")
  assert(s.index == 2)
  keys("]r")
  assert(s.index == 1)
  keys("q")
  assert(api.nvim_get_current_buf() == buf and session.get().pending)
  vim.cmd("GripResult 2")
  assert(s.index == 2 and text():find("甲;乙"))
  keys("q")
  local again, same = execute("SELECT n, @n FROM tmp")
  assert(id == same and again:find("甲;乙%s+│%s+甲;乙"), again)
  execute([[
    SELECT '中文列' AS 姓名, 'ABC' AS 部门 UNION ALL SELECT 'Li', '技术中心';
    SELECT '二' AS 姓名, 'X' AS 部门;
    SELECT 1 AS 空列 WHERE FALSE;
    SELECT '<TD>&amp;</TABLE>' AS x, '重复' AS x, '空' AS x;
  ]])
  assert(#s.pages == 4 and s.pages[2].rows[1][1] == "二")
  local grid = api.nvim_buf_get_lines(s.result, 2, 8, false)
  for _, row in ipairs(grid) do
    assert(vim.fn.strdisplaywidth(row) == vim.fn.strdisplaywidth(grid[1]), text())
    if row:find("│") then
      assert(vim.fn.strdisplaywidth(row:match("^(.-)│")) == vim.fn.strdisplaywidth(grid[2]:match("^(.-)│")), row)
    end
  end
  assert(not vim.bo[s.result].modifiable and not require("dadbod-grip.view")._sessions[s.result])
  vim.cmd("GripResult 3")
  assert(text():find("空列") and #s.pages[3].rows == 0)
  keys("]r")
  assert(text():find("<TD>&amp;</TABLE>", 1, true) and text():find("重复") and text():find("x (3)", 1, true))
  assert(s.client.id == id and s.pending and count() == 0)
  keys("q")
  runner.run(setup)
  assert(notes[#notes]:find("隐式提交") and count() == 0)
  confirm = 2
  vim.cmd("GripCommit")
  assert(count() == 0 and session.get().pending)
  confirm = 1
  assert(execute(":GripRollback"):find("已回滚"))
  assert(count() == 0)
  assert(execute("SELECT @n, n FROM tmp;"):find("甲;乙"))
  execute("START TRANSACTION; INSERT INTO " .. tbl .. " VALUES (2);")
  assert(count() == 0)
  assert(execute(":GripCommit"):find("已提交") and count() == 1)
  assert(execute(":Grip SELECT n FROM tmp;"):find("甲;乙"))
  execute("INSERT INTO " .. tbl .. " VALUES (3);")
  execute("ROLLBACK;")
  assert(count() == 1)
  execute("INSERT INTO " .. tbl .. " VALUES (4); SELECT * FROM " .. tbl .. "_absent; COMMIT;", true)
  assert(notes[#notes]:find("1146") and count() == 1, vim.inspect(notes))
  vim.cmd("GripCommit")
  assert(not session.get() and notes[#notes]:find("没有活动会话"))
  execute(":Grip SET @x = 30; SELECT @x;")
  execute("START TRANSACTION; INSERT INTO " .. tbl .. " VALUES (5);")
  runner.run("SELECT SLEEP(1);")
  assert(session.get().busy)
  vim.cmd("SQLCancel")
  assert(not session.get() and count() == 1)
  execute("SET @x=1; SELECT @x;")
  execute("SELECT 1 FROM information_schema.columns LIMIT 100;", true)
  assert(notes[#notes]:find("上限"), vim.inspect(notes))
  execute("START TRANSACTION; INSERT INTO " .. tbl .. " VALUES (6);")
  local other = api.nvim_create_buf(true, false)
  api.nvim_set_current_buf(other)
  vim.bo.ft = "sql"
  vim.b.sql_connection_name = "other"
  vim.b.sql_connection_url = "mysql://root@localhost:3306/scratch"
  local _, other_id = execute("SET @n=42; SELECT @n;")
  assert(other_id ~= session.get(buf).client.id)
  vim.cmd("GripClose")
  api.nvim_buf_delete(buf, { force = true })
  assert(not session.get(buf) and count() == 1)
  execute("BEGIN; INSERT INTO " .. tbl .. " VALUES (7); COMMIT;")
  assert(count() == 2)
  vim.cmd("GripClose")
end
observer("CREATE TABLE " .. tbl .. " (id INT PRIMARY KEY) ENGINE=InnoDB")
local ok, err = xpcall(run, debug.traceback)
if session.get() then session.get().client.close() end
observer("SET lock_wait_timeout=2; DROP TABLE " .. tbl)
assert(ok, err)
print("PASS: MySQL persistent Grip sessions, isolation, commit, rollback, cancellation and failure")
