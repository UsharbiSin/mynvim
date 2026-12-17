-- Offline integration: real Grip resolution, no-count/guard, data and view.
-- Only replace process boundaries, schema metadata and persistence.
-- nvim --headless -u NONE -i NONE -l tests/sql-runner-async.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local plugin = vim.env.DADBOD_GRIP_DIR or (vim.fn.stdpath("data") .. "/lazy/dadbod-grip.nvim")
assert(vim.fn.filereadable(plugin .. "/lua/dadbod-grip/init.lua") == 1, "dadbod-grip.nvim is required")
vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:append(plugin)
vim.o.swapfile, vim.o.hidden = false, true

local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch, "p")
local url = "mysql://fixture:__NVIM_SQL_CREDENTIAL_fixture__@fixture.invalid:3317/fixture_db"
local ro_url = "mysql://fixture:__NVIM_SQL_CREDENTIAL_fixture__@readonly.invalid:3317/fixture_db"
local connection_path = scratch .. "/connections.json"
vim.fn.writefile({ vim.json.encode({
  { name = "offline integration", url = url, mode = "rw" },
  { name = "offline readonly", url = ro_url, mode = "ro" },
}) }, connection_path)

local real_wait, real_notify = vim.wait, vim.notify
local real_confirm, real_system, real_fn_system = vim.fn.confirm, vim.system, vim.fn.system
local real_jobstart, real_executable = vim.fn.jobstart, vim.fn.executable
local requests, sync_calls, base_queries, histories, metadata, notifications, confirms = {}, {}, {}, {}, {}, {}, {}
local checks, passed, failures, source_serial, wait_calls = 0, 0, {}, 0, 0
local pk_hook
local function check(value, message)
  assert(value, message)
  checks = checks + 1
end
local function flush()
  -- The harness pumps the main loop; production code is forbidden to vim.wait.
  real_wait(20, function() return false end, 2)
end
vim.notify = function(message, level) notifications[#notifications + 1] = { message, level } end
vim.wait = function()
  wait_calls = wait_calls + 1
  error("production query path called vim.wait")
end
vim.fn.confirm = function(message, choices, default)
  confirms[#confirms + 1] = { message, choices, default }
  return 2 -- Exercise the real legacy mutation path and decline its UI confirmation.
end
vim.system = function() error("unexpected real process") end
vim.fn.system = function() error("unexpected real shell process") end
vim.fn.jobstart = function() error("unexpected real job") end
vim.fn.executable = function(name)
  if name == "mysql" then return 1 end -- No CLI is executed by this fixture.
  return real_executable(name)
end

local grip = require("dadbod-grip")
local adapters = require("dadbod-grip.adapters")
local db = require("dadbod-grip.db")
local view = require("dadbod-grip.view")
local query = require("dadbod-grip.query")
-- Observe the real db.query; never fabricate data here. Prefetched publication
-- and the dedicated script client must both bypass it.
local original_db_query = db.query
db.query = function(sql, connection)
  base_queries[#base_queries + 1] = { sql = sql, url = connection }
  return original_db_query(sql, connection)
end
adapters._nvim_sql_credentials = true
adapters.run_cmd = function(args, timeout, opts)
  sync_calls[#sync_calls + 1] = { args = args, timeout = timeout, opts = opts }
  error("offline synchronous transport stopped")
end
adapters.run_cmd_async = function(args, timeout, callback, opts)
  if opts.stdin:find("AS grip_pk_position", 1, true) then
    -- Force the legacy fallback to exercise its reentrant metadata hooks.
    callback("", "metadata unavailable", 1)
    return function() end
  end
  local request = { args = args, timeout = timeout, callback = callback, opts = opts, cancellations = 0 }
  requests[#requests + 1] = request
  local function cancel() request.cancellations = request.cancellations + 1 end
  opts._sql_result_guard.cancel = cancel
  return cancel
end
db.get_primary_keys = function(table_name, connection)
  metadata[#metadata + 1] = { kind = "keys", table_name = table_name, url = connection }
  local hook = pk_hook
  pk_hook = nil
  if hook then hook() end
  return { "id" }
end
db.get_column_info = function(table_name, connection)
  metadata[#metadata + 1] = { kind = "columns", table_name = table_name, url = connection }
  return {
    { column_name = "id", data_type = "int", is_nullable = "NO", constraints = "PRIMARY KEY" },
    { column_name = "status", data_type = "varchar", is_nullable = "YES", constraints = "" },
  }
end
require("dadbod-grip.history").record = function(entry) histories[#histories + 1] = vim.deepcopy(entry) end
require("dadbod-grip.query_pad").sync_query = function() end
grip.setup({
  limit = 1000, timeout = 300000, completion = false, discovery = false,
  ai = false, open_sidebar = false, connections_path = connection_path,
})
require("config.sql-no-count").install()
require("config.sql-result-guard").install()
local runner = require("config.sql-runner")
local prelude = "SET sql_mode='ANSI_QUOTES,NO_BACKSLASH_ESCAPES';\n"

local function source(sql, connection)
  vim.cmd("tabnew")
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  source_serial = source_serial + 1
  vim.api.nvim_buf_set_name(buf, scratch .. "/query-" .. source_serial .. ".sql")
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].filetype = "sql"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(sql, "\n", { plain = true }))
  vim.bo[buf].modified = false
  vim.b[buf].sql_connection_url = connection or url
  vim.b[buf].sql_connection_name = "offline integration"
  return buf, win
end
local function submit(sql, connection)
  local buf, win = source(sql, connection)
  local before = #requests
  runner.run(sql)
  check(#requests == before + 1, "expected one asynchronous request")
  return requests[#requests], buf, win
end
local function batch(count, status)
  local lines = { "id\tstatus" }
  for i = 1, count do lines[#lines + 1] = i .. "\t" .. (status or "open") end
  return table.concat(lines, "\n") .. "\n"
end
local function deliver(request, count, status)
  local output = batch(count or 1, status)
  local report = {
    kind = "exit", code = 0, elapsed_ms = 12, first_byte_ms = 7,
    stats = { rows = count or 1, columns = 2, cells = (count or 1) * 2, bytes = #output },
  }
  request.opts._sql_result_guard.on_finish(report)
  request.callback(output, "", 0, report)
  flush()
end
local function session_at(source_win)
  -- Normal queries retain the SQL editor and publish into a result split in
  -- its tab. Do not confuse the currently focused editor with the result.
  local tab = vim.api.nvim_win_get_tabpage(source_win)
  for _, result_win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    local buf = vim.api.nvim_win_get_buf(result_win)
    local session = view._sessions[buf]
    if session then return session, buf, result_win end
  end
  error("expected a real rendered Grip session in the source tab")
end
local function sessions_count()
  local count = 0
  for buf in pairs(view._sessions) do
    if vim.api.nvim_buf_is_valid(buf) then count = count + 1 end
  end
  return count
end
local function text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end
local function test(name, body)
  runner.cancel_pending()
  flush()
  pk_hook = nil
  local ok, err = xpcall(body, debug.traceback)
  if ok then passed = passed + 1 else failures[#failures + 1] = name .. "\n" .. tostring(err) end
end

test("complete original SQL, real 1005-row grid and editing metadata", function()
  local sql = "SELECT id, status\nFROM people\nWHERE status = 'open'\nORDER BY id;"
  local before_history, before_base, before_sync, before_sessions = #histories, #base_queries, #sync_calls, sessions_count()
  local request, buf, win = submit(sql)
  vim.bo[buf].modified = true
  local source_text, source_modified = text(buf), vim.bo[buf].modified
  check(runner.is_running() and runner.query_info().status == "running", "run must return before completion")
  check(vim.api.nvim_win_get_buf(win) == buf and sessions_count() == before_sessions, "no result before callback")
  check(#base_queries == before_base and #sync_calls == before_sync, "no old db.query or synchronous transport")
  check(wait_calls == 0, "run must not wait for its child process")
  check(request.opts.stdin == prelude .. sql, "exact SQL including comments/whitespace/semicolon must be sent")
  check(not request.opts.stdin:find("LIMIT", 1, true) and not request.opts.stdin:find("COUNT", 1, true), "no injected LIMIT/COUNT")
  check(vim.deep_equal(request.args, { "mysql", "--batch", "-h", "fixture.invalid", "-P", "3317", "-u", "fixture", "fixture_db" }),
    "async path must retain normal MySQL batch parameters")
  check(request.timeout == 300000 and request.opts._sql_result_guard.budget.max_rows == 10000, "retain timeout and bounded receive")
  check(request.opts.env.MYSQL_PWD == "__NVIM_SQL_CREDENTIAL_fixture__", "pass credential marker at transport boundary")
  flush() -- Simulate a pending process without sleeping or waiting in production.
  deliver(request, 1005)
  local session, result_buf, result_win = session_at(win)
  check(not runner.is_running() and runner.query_info().status == "complete", "query must complete after callback")
  check(vim.api.nvim_win_get_buf(win) == buf and text(buf) == source_text and vim.bo[buf].modified == source_modified,
    "normal completion must retain the source SQL buffer, text and modified state")
  check(vim.api.nvim_get_current_win() == result_win and vim.api.nvim_get_current_buf() == result_buf, "foreground completion must show and focus the result")
  check(result_win ~= win and vim.api.nvim_win_get_tabpage(result_win) == vim.api.nvim_win_get_tabpage(win),
    "normal result must appear in a separate window in the source tab")
  check(#session.state.rows == 1005 and session.state.rows[1005][1] == "1005", "all 1005 rows must survive")
  check(session.query_sql == sql:gsub(";%s*$", "") and session.query_spec.base_sql == session.query_sql, "retain raw SQL in result")
  check(session.query_spec.page_size == 1005 and session.total_rows == 1005, "full result has no 1000-row truncation")
  check(text(result_buf):find("1005", 1, true) ~= nil, "real view must render complete result")
  check(session.state.table_name == "people" and vim.deep_equal(session.state.pks, { "id" }) and not session.state.readonly,
    "safe plain SELECT must retain editable table and primary key")
  check(#base_queries == before_base and #sync_calls == before_sync and #requests == 1, "publication must not rerun SELECT or COUNT")
  check(#histories == before_history + 1 and histories[#histories].sql == session.query_sql, "record exactly one real query")
  check(session.elapsed_ms and session.elapsed_ms >= 10 and histories[#histories].elapsed_ms >= 10,
    "history and view must retain async execution time instead of near-zero replay time")
  check(vim.b[buf].sql_last_query.rows == 1005 and runner.query_info().first_byte_ms == 7, "publish diagnostic report")
end)

test("whitespace, literal semicolons and a trailing comment preserve exact SQL", function()
  local sql = " \nSELECT id, status FROM people WHERE status = 'open;still open'; -- trailing comment\n "
  local before_base, before_sync = #base_queries, #sync_calls
  local request, _, win = submit(sql)
  check(request.opts.stdin == prelude .. sql, "transport must preserve literal semicolons and the entire trailing comment")
  deliver(request, 2)
  local session = session_at(win)
  check(session.query_sql == sql and session.query_spec.base_sql == sql, "prefetched handoff must match the unchanged commented query")
  check(session.total_rows == 2 and #base_queries == before_base and #sync_calls == before_sync, "commented SQL must publish without replay")
end)

test("readonly session and CTE editing metadata", function()
  local request, _, win = submit("SELECT id, status FROM people;", ro_url)
  check(request.opts.stdin:find("SET SESSION TRANSACTION READ ONLY;\n", 1, true) ~= nil, "retain readonly server session")
  deliver(request, 2)
  local session = session_at(win)
  check(session.state.readonly and #session.state.pks == 0, "readonly connection must stay readonly")
  request, _, win = submit("WITH selected AS (SELECT id FROM people) SELECT id, status FROM people;")
  deliver(request, 3)
  session = session_at(win)
  check(session.state.table_name == "people" and vim.deep_equal(session.state.pks, { "id" }) and not session.state.readonly,
    "verified CTE projection must retain local editing metadata")
end)

test("SQLCancel preserves an existing grid and rejects late or duplicate success", function()
  local request, source_buf, win = submit("SELECT id, status FROM people WHERE id = 11;")
  deliver(request, 2, "retained")
  local session, buf, result_win = session_at(win)
  local state, before_history = session.state, #histories
  vim.api.nvim_set_current_win(win)
  check(vim.api.nvim_get_current_buf() == source_buf, "replacement must originate from the retained SQL editor")
  runner.run("SELECT id, status FROM people WHERE id = 12;")
  request = requests[#requests]
  vim.cmd("SQLCancel")
  check(not runner.is_running() and runner.query_info().status == "cancelled", "SQLCancel must invalidate immediately")
  check(request.cancellations == 1, "SQLCancel must cancel the underlying process once")
  deliver(request, 4, "late")
  request.callback(batch(4, "duplicate"), "", 0)
  flush()
  check(view._sessions[buf] == session and session.state == state and #session.state.rows == 2, "cancel must preserve old grid")
  check(#histories == before_history and vim.api.nvim_win_get_buf(result_win) == buf, "late callbacks must not publish or record")
  check(vim.api.nvim_win_get_buf(win) == source_buf and vim.api.nvim_get_current_win() == win,
    "cancellation must retain the source editor and focus")
end)

test("a successful rerun from SQL reuses the result split and preserves the editor", function()
  local request, source_buf, source_win = submit("SELECT id, status FROM people WHERE id = 15;")
  deliver(request, 2, "before rerun")
  local previous_session, previous_buf, result_win = session_at(source_win)
  local source_text = text(source_buf)
  local tab = vim.api.nvim_win_get_tabpage(source_win)
  local windows = #vim.api.nvim_tabpage_list_wins(tab)
  local next_sql = "SELECT id, status FROM people WHERE id = 16;"
  vim.api.nvim_set_current_win(source_win)
  runner.run(next_sql)
  request = requests[#requests]
  check(view._sessions[previous_buf] == previous_session and vim.api.nvim_win_get_buf(result_win) == previous_buf,
    "pending replacement must keep the existing visible result")
  deliver(request, 3, "after rerun")
  local session, result_buf, next_result_win = session_at(source_win)
  check(next_result_win == result_win and #vim.api.nvim_tabpage_list_wins(tab) == windows,
    "successful rerun must reuse the result window without creating extra splits")
  check(result_buf ~= previous_buf and session.query_sql == next_sql:gsub(";%s*$", "")
      and #session.state.rows == 3 and session.state.rows[1][2] == "after rerun",
    "successful rerun must replace only the result")
  check(vim.api.nvim_win_get_buf(source_win) == source_buf and text(source_buf) == source_text
      and vim.api.nvim_get_current_win() == next_result_win,
    "foreground rerun must preserve the SQL source and focus the refreshed grid")
end)

test("a newer query supersedes an older pending request", function()
  local old, _, win = submit("SELECT id, status FROM people WHERE id = 21;")
  local new_sql = "SELECT id, status FROM people WHERE id = 22;"
  runner.run(new_sql)
  local new = requests[#requests]
  check(old ~= new and old.cancellations == 1 and runner.is_running(), "new query must cancel old request")
  local before_history = #histories
  deliver(old, 9, "stale")
  check(runner.is_running() and #histories == before_history, "old success must not complete the new request")
  deliver(new, 3, "newest")
  local session = session_at(win)
  check(session.query_sql == new_sql:gsub(";%s*$", "") and session.state.rows[1][2] == "newest", "only latest result may publish")
  new.callback(batch(8, "duplicate"), "", 0)
  flush()
  check(#histories == before_history + 1 and #session.state.rows == 3, "duplicate completion must be ignored")
end)

test("closing the source buffer cancels and invalidates completion", function()
  local request, buf = submit("SELECT id, status FROM people WHERE id = 31;")
  local before = sessions_count()
  vim.api.nvim_buf_delete(buf, { force = true })
  check(not runner.is_running() and request.cancellations == 1, "source wipe must cancel pending query")
  deliver(request, 2)
  check(sessions_count() == before, "closed source must never receive a late grid")
end)

test("closing the source window cancels and invalidates completion", function()
  local request, _, win = submit("SELECT id, status FROM people WHERE id = 32;")
  local before = sessions_count()
  vim.api.nvim_win_close(win, true)
  check(not runner.is_running() and request.cancellations == 1, "source window close must cancel pending query")
  deliver(request, 2)
  check(sessions_count() == before, "closed window must never receive a late grid")
end)

test("switching the source window buffer opens a background result tab", function()
  local sql = "SELECT id, status FROM people WHERE id = 41;"
  local request, _, win = submit(sql)
  local editor = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(editor, scratch .. "/unsaved-note.txt")
  vim.api.nvim_buf_set_lines(editor, 0, -1, false, { "unsaved editing must survive", "second line" })
  vim.api.nvim_win_set_buf(win, editor)
  local original_text, modified, tabs = text(editor), vim.bo[editor].modified, #vim.api.nvim_list_tabpages()
  deliver(request, 4, "background")
  check(vim.api.nvim_get_current_win() == win and vim.api.nvim_get_current_buf() == editor, "restore user's active editing window")
  check(text(editor) == original_text and vim.bo[editor].modified == modified, "never replace or alter user's editing buffer")
  check(#vim.api.nvim_list_tabpages() == tabs + 1, "result must get a separate background tab")
  local found
  for buf, session in pairs(view._sessions) do
    if session.query_sql == sql:gsub(";%s*$", "") then found = { buf = buf, session = session } end
  end
  check(found and #found.session.state.rows == 4 and found.session.state.rows[1][2] == "background", "background result must render")
  check(found.buf ~= editor and #vim.fn.win_findbuf(found.buf) == 1, "result buffer must be visible in its own window")
end)

test("completion preserves focus when user visits another window", function()
  local request, _, win = submit("SELECT id, status FROM people WHERE id = 42;")
  local other_buf, other_win = source("-- unrelated editor")
  deliver(request, 1)
  check(vim.api.nvim_get_current_win() == other_win and vim.api.nvim_get_current_buf() == other_buf, "completion must not steal focus")
  check(#session_at(win).state.rows == 1, "result must publish to a result window in the initiating tab")
end)

test("changing the source connection rejects old connection result", function()
  local request, buf, win = submit("SELECT id, status FROM people WHERE id = 43;")
  local before = sessions_count()
  vim.b[buf].sql_connection_url = ro_url
  deliver(request, 1)
  check(sessions_count() == before and vim.api.nvim_win_get_buf(win) == buf, "connection mismatch must reject stale result")
end)

test("query failure and result budget preserve existing grid", function()
  local request, source_buf, win = submit("SELECT id, status FROM people WHERE id = 51;")
  deliver(request, 2, "retained")
  local session, buf, result_win = session_at(win)
  local state, before_history = session.state, #histories
  vim.api.nvim_set_current_win(win)
  check(vim.api.nvim_get_current_buf() == source_buf, "failed replacement must originate from the retained SQL editor")
  runner.run("SELECT id, status FROM people WHERE id = 52;")
  request = requests[#requests]
  request.callback("", "offline query error", 1)
  flush()
  check(runner.query_info().status == "failed" and view._sessions[buf].state == state, "query failure must preserve published grid")
  runner.run("SELECT id, status FROM people WHERE id = 53;")
  request = requests[#requests]
  deliver(request, 10001, "over budget")
  check(runner.query_info().status == "failed" and view._sessions[buf].state == state, "oversized result must never publish")
  check(#histories == before_history and vim.api.nvim_win_get_buf(result_win) == buf, "failure must not record a successful replacement")
  check(vim.api.nvim_win_get_buf(win) == source_buf and vim.api.nvim_get_current_win() == win,
    "failure must preserve the source editor and focus")
end)

test("reentrant query during metadata publication keeps the newest generation", function()
  local old, _, win = submit("SELECT id, status FROM people WHERE id = 61;")
  local new_sql = "SELECT id, status FROM people WHERE id = 62;"
  pk_hook = function() runner.run(new_sql) end
  local before_history = #histories
  deliver(old, 2, "old")
  local new = requests[#requests]
  check(new ~= old and runner.is_running() and runner.query_info().status == "running", "new query must retain ownership during old publication")
  check(#histories == before_history, "superseded publication must not record a result")
  deliver(new, 3, "new")
  local session = session_at(win)
  check(session.query_sql == new_sql:gsub(";%s*$", "") and session.state.rows[1][2] == "new", "new generation must be the displayed one")
  check(runner.query_info().status == "complete" and #histories == before_history + 1, "new completion diagnostics must survive")
end)

require("config.sql-session").setup()

test("multi SELECT goes intact to a persistent session without a grid or extra COUNT", function()
  local sql = "SELECT id FROM people; SELECT status FROM people;"
  local buf = source(sql)
  local client = require("config.sql-session-client")
  local create, sent, closed = client.new, {}, false
  client.new = function()
    return { id = "9", close = function() closed = true end,
      send = function(input, _, done)
        sent[#sent + 1] = input
        done({ { columns = { "id" }, rows = { { "12" } } }, { columns = { "status" }, rows = { { "ok" } } } }, "")
      end }
  end
  local before = #requests
  runner.run(sql)
  runner.run("SELECT @value;")
  client.new = create
  local session = assert(require("config.sql-session").get(buf))
  check(#requests == before and not runner.is_running(), "scripts must not enter the grid query channel")
  check(vim.deep_equal(sent, { sql, "SELECT @value;" }), "preserve both requests")
  check(text(session.result):find("12", 1, true) ~= nil, "render first result")
  require("config.sql-script-grid").switch(session, 2)
  check(text(session.result):find("status", 1, true) ~= nil and #sent == 2, "switch without executing")
  vim.cmd("GripClose")
  check(closed, "dedicated client must close")
end)

test("mutating CTE retains the real legacy confirmation route", function()
  local sql = "WITH selected AS (SELECT id FROM people) UPDATE people SET status = 'closed' WHERE id IN (SELECT id FROM selected);"
  source(sql)
  local before_async, before_sync, before_base, before_confirm = #requests, #sync_calls, #base_queries, #confirms
  runner.run(sql)
  check(#requests == before_async and not runner.is_running(), "mutating CTE must not enter async SELECT channel")
  check(#confirms == before_confirm + 1 and confirms[#confirms][1]:find("Execute WITH?", 1, true), "retain real mutation confirmation")
  check(#sync_calls == before_sync and #base_queries == before_base, "declining mutation confirmation must execute nothing")
end)

test("no asynchronous query performed automatic COUNT or blocking wait", function()
  check(wait_calls == 0, "production async path called vim.wait")
  for _, request in ipairs(requests) do
    check(not request.opts.stdin:find("COUNT", 1, true), "automatic COUNT reached asynchronous transport")
  end
  check(#base_queries == 0 and #sync_calls == 0, "no script may reach legacy transport")
end)

runner.cancel_pending()
flush()
vim.wait, vim.notify, vim.fn.confirm = real_wait, real_notify, real_confirm
vim.system, vim.fn.system, vim.fn.jobstart = real_system, real_fn_system, real_jobstart
vim.fn.executable = real_executable
vim.fn.delete(scratch, "rf")
if #failures > 0 then
  io.stderr:write(table.concat(failures, "\n\n") .. "\n")
  error(("%d/%d asynchronous runner integration scenarios failed"):format(#failures, passed + #failures), 0)
end
print(("PASS: %d asynchronous runner integration scenarios, %d checks (offline real Grip/no-count/guard)"):format(passed, checks))
