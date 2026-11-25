-- nvim --headless -u NONE -i NONE -l tests/sql-query-async.lua
-- 全程模拟异步执行边界；不连接数据库、不获取真实凭据、不等待真实慢查询。
local config_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local plugin_root = vim.env.DADBOD_GRIP_DIR or (vim.fn.stdpath("data") .. "/lazy/dadbod-grip.nvim")
vim.opt.runtimepath:prepend(config_root)
vim.opt.runtimepath:append(plugin_root)
local db = require("dadbod-grip.db")
local adapters = require("dadbod-grip.adapters")
local budget = require("config.sql-result-budget")
local real_parse = db.parse_batch
local real_schedule, real_wait, real_executable = vim.schedule, vim.wait, vim.fn.executable
local real_hrtime, clock_ms = vim.uv.hrtime, nil
local checks, calls, scheduled = 0, {}, {}
local readonly, mode, timeout, available = false, "hold", 300000, true
local resolve_failure = false
local limits = vim.deepcopy(budget.DEFAULTS)
local marker = "__NVIM_SQL_CREDENTIAL_fixture__"
local resolved = "mysql://fixture:" .. marker .. "@fixture.invalid:3317/fixture_db"
local template = "mysql://fixture:${DB_PASSWORD_FIXTURE}@fixture.invalid:3317/fixture_db"
local read_urls, resolve_urls = {}, {}

local function check(ok, message)
  assert(ok, message)
  checks = checks + 1
end
local function flush()
  while #scheduled > 0 do
    local batch = scheduled
    scheduled = {}
    for _, fn in ipairs(batch) do fn() end
  end
end

vim.schedule = function(fn) scheduled[#scheduled + 1] = fn end
vim.uv.hrtime = function() return clock_ms and clock_ms * 1e6 or real_hrtime() end
vim.wait = function() error("async query must not enter vim.wait") end
vim.fn.executable = function(name)
  if name == "mysql" then return available and 1 or 0 end
  return real_executable(name)
end
db.resolved_url = function(url)
  resolve_urls[#resolve_urls + 1] = url
  if resolve_failure then error("resolve secret: " .. resolved) end
  return resolved
end
db.is_readonly = function(url)
  read_urls[#read_urls + 1] = url
  return readonly
end
package.loaded["dadbod-grip"] = { get_opts = function() return { timeout = timeout } end }
package.loaded["config.sql-result-guard"] = { get_limits = function() return vim.deepcopy(limits) end }
adapters._nvim_sql_credentials = true
adapters.run_cmd = function() error("async query must not use synchronous adapter") end
adapters.run_cmd_async = function(args, ms, callback, opts)
  local call = { args = args, timeout = ms, opts = opts, callback = callback, cancels = 0 }
  calls[#calls + 1] = call
  local cancel = function()
    call.cancels = call.cancels + 1
    if mode == "cancel-callback" then callback("", "cancelled", 130) end
  end
  opts._sql_result_guard.cancel = cancel
  if mode == "throw" then error("spawn leaked detail " .. resolved) end
  if mode == "immediate" then callback("id\n1\n", "", 0) end
  return cancel
end

local query = require("config.sql-query-async")
local function request(sql, url)
  local received = { count = 0 }
  local handle, err = query.query(sql or "SELECT 1", url or template, function(result, failure, report)
    check(not vim.in_fast_event(), "consumer callback must run on main thread")
    received.count = received.count + 1
    received.result, received.err, received.report = result, failure, report
  end)
  return handle, received, calls[#calls], err
end
local function complete(call, stdout, stderr, code, report)
  if report then call.opts._sql_result_guard.on_finish(report) end
  call.callback(stdout or "", stderr or "", code or 0)
end
local function start_stream(call, timings)
  call.stream_timings = timings or { elapsed_ms = 0 }
  call.opts._sql_result_guard.on_start({
    get_timings = function() return vim.deepcopy(call.stream_timings) end,
  })
end

local function test()
  local sql = "SELECT\n id, name FROM fixture_table\n-- preserve comment and semicolon\nWHERE id = 1;"
  local h, received, call = request(sql)
  check(type(h.cancel) == "function" and type(h.is_done) == "function", "query must return cancellable handle")
  check(received.count == 0 and #scheduled == 0, "query must return immediately while execution is pending")
  check(vim.deep_equal(call.args, {
    "mysql", "--batch", "-h", "fixture.invalid", "-P", "3317", "-u", "fixture", "fixture_db",
  }), "mysql arguments must match existing adapter without SQL or password in argv")
  check(call.timeout == 300000, "configured 300 second timeout must pass through unchanged")
  check(call.opts.stdin == "SET sql_mode='ANSI_QUOTES,NO_BACKSLASH_ESCAPES';\n" .. sql,
    "original SQL, whitespace, comments and semicolon must be preserved without LIMIT or COUNT")
  check(call.opts.env.MYSQL_PWD == marker, "managed password must remain an opaque credential marker")
  check(vim.deep_equal(call.opts._sql_result_guard.budget, limits), "bounded stream must receive configured budgets")
  check(resolve_urls[#resolve_urls] == template and read_urls[#read_urls] == template,
    "resolution and read-only lookup must use the original template URL")
  complete(call, "id\tname\n1\t例子\n", "", 0, {
    kind = "exit", code = 0, stats = { rows = 1, columns = 2, bytes = 21 }, first_byte_ms = 20,
  })
  check(received.count == 0, "adapter completion must not invoke consumer inline")
  flush()
  check(received.count == 1 and received.err == nil, "successful query must finish once")
  check(vim.deep_equal(received.result.columns, { "id", "name" })
    and vim.deep_equal(received.result.rows, { { "1", "例子" } }), "real batch parser must produce exact result")
  check(vim.deep_equal(received.result.primary_keys, {}), "fetch must not invent primary keys")
  check(type(received.result.elapsed_ms) == "number" and received.report.first_byte_ms == 20,
    "request timing and stream instrumentation must survive")
  check(received.report.stats.bytes == 21, "wire statistics must not be replaced by parsed value bytes")
  check(h.is_done() and not h.cancel(), "finished query cannot be cancelled again")
  complete(call, "id\n99\n")
  flush()
  check(received.count == 1, "duplicate adapter completion must be ignored")

  readonly, timeout = true, 456789
  h, received, call = request("WITH v AS (SELECT 1 AS id) SELECT id FROM v")
  check(call.opts.stdin == "SET sql_mode='ANSI_QUOTES,NO_BACKSLASH_ESCAPES';\n"
    .. "SET SESSION TRANSACTION READ ONLY;\nWITH v AS (SELECT 1 AS id) SELECT id FROM v",
    "read-only restriction and WITH SQL must retain native adapter semantics")
  check(call.timeout == 456789, "timeout must be read anew for each query")
  complete(call, "id\n1\n")
  flush()
  readonly, timeout = false, 300000

  h, received, call = request()
  check(h.cancel() and not h.cancel(), "cancel must invalidate a pending query exactly once")
  check(call.cancels == 1 and received.count == 0, "cancel must call underlying cancellation without inline delivery")
  complete(call, "id\n2\n", "", 0, { kind = "exit", code = 0 })
  flush()
  check(received.count == 1 and received.result == nil and received.report.kind == "cancelled"
    and received.report.code == 130, "late success after cancel must never be published")
  check(h.is_done(), "cancelled query must reach completed state")

  h, received, call = request()
  complete(call, "id\n3\n")
  check(h.cancel(), "cancel before scheduled publication must still take effect")
  flush()
  check(received.count == 1 and received.result == nil and received.report.kind == "cancelled",
    "already queued success must be replaced by cancellation")

  mode = "cancel-callback"
  h, received, call = request()
  h.cancel()
  flush()
  check(received.count == 1 and call.cancels == 1, "synchronous callback inside cancel must not cause duplicate delivery")
  mode = "hold"

  h, received, call = request()
  complete(call, "partial result", "fixture credentials unavailable", 1)
  flush()
  check(received.result == nil and received.err == "fixture credentials unavailable",
    "credential/client failures must discard partial output and preserve safe explanation")

  h, received, call = request()
  complete(call, "", "", 124, { kind = "timeout", code = 124 })
  flush()
  check(received.result == nil and received.report.kind == "timeout" and received.err:find("124", 1, true),
    "timeout status must not be converted into successful empty result")

  h, received, call = request()
  complete(call, "")
  flush()
  check(#received.result.rows == 0 and #received.result.columns == 0, "empty success must remain a valid empty result")

  h, received, call = request()
  complete(call, "id\tname\n")
  flush()
  check(#received.result.rows == 0 and #received.result.columns == 2, "header-only success must preserve known columns")

  limits.max_rows = 1
  h, received, call = request()
  complete(call, "id\n1\n2\n")
  flush()
  check(received.result == nil and received.report.kind == "limit" and received.report.code == 125,
    "parsed results must independently enforce the row budget")
  limits = vim.deepcopy(budget.DEFAULTS)

  db.parse_batch = function() return nil, "untrusted parse " .. resolved end
  h, received, call = request()
  complete(call, "bad")
  flush()
  check(received.result == nil and received.report.kind == "parse"
    and not received.err:find(marker, 1, true), "parse failures must not disclose connection details")
  db.parse_batch = function() error("untrusted parser exception " .. resolved) end
  h, received, call = request()
  complete(call, "bad")
  flush()
  check(received.result == nil and received.report.kind == "parse", "parser exceptions must settle the request")
  db.parse_batch = real_parse

  resolved = "mysql://fixture:fixture-secret@fixture.invalid/fixture_db"
  h, received, call = request()
  complete(call, "", "error for " .. resolved .. "; password fixture-secret", 1)
  flush()
  check(not received.err:find("fixture-secret", 1, true), "literal URL passwords must be redacted from client errors")
  mode = "throw"
  h, received = request()
  flush()
  check(received.count == 1 and received.report.kind == "spawn"
    and not received.err:find("fixture-secret", 1, true), "spawn exceptions must return one sanitized error")
  mode = "hold"

  local before = #calls
  resolved = "postgresql://fixture:fixture-secret@fixture.invalid/fixture_db"
  local unsupported, no_callback, _, err = request()
  check(unsupported == nil and type(err) == "string" and no_callback.count == 0 and #calls == before,
    "unsupported schemes must fail before any execution")
  resolve_failure = true
  local bad, _, _, bad_err = request()
  check(bad == nil and not bad_err:find("fixture-secret", 1, true), "resolution exceptions must not leak URL credentials")
  resolve_failure = false
  resolved = "mysql://fixture:" .. marker .. "@fixture.invalid:3317/fixture_db"
  available = false
  check(request() == nil and #calls == before, "missing mysql executable must fail before spawn")
  available = true
  adapters._nvim_sql_credentials = nil
  check(request() == nil and #calls == before, "uninstalled guard/credential boundary must not use unbounded execution")
  adapters._nvim_sql_credentials = true

  mode = "immediate"
  h, received = request()
  check(received.count == 0, "synchronously completing adapters must still deliver asynchronously")
  flush()
  check(received.count == 1 and #received.result.rows == 1, "immediate completion must not be lost")
  mode = "hold"

  local statements = require("config.sql-statements")
  for _, case in ipairs({
    { "normal query", "SELECT 1;", true },
    { "quoted backslash", [[SELECT '\g' AS value;]], true },
    { "quoted identifier backslash", "SELECT " .. string.char(96) .. "a\\b" .. string.char(96) .. " FROM fixture;", true },
    { "backslash in line comment", "SELECT 1 -- \\g\n;", true },
    { "backslash in block comment", "SELECT 1 /* \\g */;", true },
    { "mysql go command", "SELECT 1\\g\nSELECT 2", false },
    { "mysql vertical command", "SELECT 1\\G\nSELECT 2", false },
    { "mysql clear command", "SELECT 1\\c\nSELECT 2", false },
    { "trailing mysql command", "SELECT 1; \\g", false },
    { "nested comment", "SELECT 1 /* outer /* inner */ */", false },
    { "bare CR line comment", "SELECT 1 -- comment\rSELECT 2", false },
    { "bare CR hash comment", "SELECT 1 # comment\rSELECT 2", false },
    { "CRLF line comment", "SELECT 1 -- comment\r\n;", true },
    { "executable comment", "SELECT 1 /*!; SELECT 2 */", false },
    { "multiple statements", "SELECT 1; SELECT 2", false },
  }) do
    check(statements.is_single_mysql_query(case[2]) == case[3], "statement classification: " .. case[1])
  end

  -- 两个时钟起点不同：取密耗时 80ms，接收器初始化 2ms，
  -- 客户端段 40ms，随后解析 7ms。成功路径会包装报告两次。
  clock_ms = 1000
  h, received, call = request()
  clock_ms = 1082
  start_stream(call, { elapsed_ms = 2 })
  local raw_timing = {
    kind = "exit", elapsed_ms = 40, first_byte_ms = 5,
    stdout_eof_ms = 35, process_exit_ms = 40,
  }
  clock_ms = 1120
  db.parse_batch = function(raw)
    clock_ms = clock_ms + 7
    return real_parse(raw)
  end
  complete(call, "id\n1\n", "", 0, raw_timing)
  flush()
  db.parse_batch = real_parse
  check(received.report.stream_start_ms == 80 and received.report.stream_elapsed_ms == 40,
    "receiver origin and duration must exclude credential preparation and parsing")
  check(received.report.first_byte_ms == 85 and received.report.stdout_eof_ms == 115
    and received.report.process_exit_ms == 120, "every observed phase must use request origin exactly once")
  check(received.report.elapsed_ms == 127 and received.report.parse_ms == 7
    and received.result.elapsed_ms == 127, "request elapsed time must include credentials, receiver and parsing")
  check(raw_timing.first_byte_ms == 5 and raw_timing.elapsed_ms == 40 and raw_timing.stream_start_ms == nil,
    "normalization must not mutate the receiver report")

  clock_ms = 2000
  h, received, call = request()
  clock_ms = 2050
  h.cancel()
  flush()
  check(received.report.elapsed_ms == 50 and received.report.stream_start_ms == nil
    and received.report.stream_elapsed_ms == nil, "cancel before receiver start must retain only request timing")
  check(received.report.first_byte_ms == nil and received.report.stdout_eof_ms == nil
    and received.report.process_exit_ms == nil, "pre-receiver cancellation must not invent I/O observations")

  clock_ms = 3000
  h, received, call = request()
  clock_ms = 3103
  start_stream(call, { elapsed_ms = 3 })
  call.stream_timings = { elapsed_ms = 200, first_byte_ms = 0 }
  clock_ms = 3300
  h.cancel()
  flush()
  check(received.report.stream_start_ms == 100 and received.report.stream_elapsed_ms == 200
    and received.report.elapsed_ms == 300, "active cancellation must retain a receiver timing snapshot")
  check(received.report.first_byte_ms == 100 and received.report.stdout_eof_ms == nil
    and received.report.process_exit_ms == nil, "zero-time first byte is real; later unobserved stages stay nil")

  clock_ms = 4000
  h, received, call = request()
  clock_ms = 4071
  start_stream(call, { elapsed_ms = 1 })
  clock_ms = 4100
  complete(call, "", "fixture timeout", 124, { kind = "timeout", elapsed_ms = 30 })
  flush()
  check(received.report.kind == "timeout" and received.report.elapsed_ms == 100
    and received.report.stream_start_ms == 70 and received.report.stream_elapsed_ms == 30,
    "timeout duration must use request origin while retaining receiver-only duration")
  check(received.report.first_byte_ms == nil and received.report.stdout_eof_ms == nil
    and received.report.process_exit_ms == nil, "timeout must not invent missing first-byte or exit observations")

  clock_ms = 5000
  h, received, call = request()
  clock_ms = 5025
  complete(call, "", "fixture credential failure", 1)
  flush()
  check(received.report.elapsed_ms == 25 and received.report.stream_start_ms == nil
    and received.report.stream_elapsed_ms == nil and received.report.first_byte_ms == nil
    and received.report.stdout_eof_ms == nil and received.report.process_exit_ms == nil,
    "credential failure before start has no receiver or I/O stages")

  clock_ms = 6000
  h, received, call = request()
  clock_ms = 6080
  start_stream(call)
  clock_ms = 6120
  db.parse_batch = function() error("fixture parser failure") end
  complete(call, "invalid", "", 0, raw_timing)
  flush()
  db.parse_batch = real_parse
  check(received.report.kind == "parse" and received.report.elapsed_ms == 120
    and received.report.stream_start_ms == 80 and received.report.stream_elapsed_ms == 40
    and received.report.first_byte_ms == 85 and received.report.stdout_eof_ms == 115
    and received.report.process_exit_ms == 120, "parse failure must not translate already-normalized phases twice")
  clock_ms = nil

  -- 真实 fast-event 回调仍须经过 vim.schedule 才能交付给界面调用方。
  vim.schedule = real_schedule
  h, received, call = request()
  local timer = vim.uv.new_timer()
  timer:start(0, 0, function()
    timer:stop()
    timer:close()
    complete(call, "id\n1\n")
  end)
  check(real_wait(1000, function() return received.count == 1 end, 1),
    "fast-event adapter completion must schedule a main-thread callback")
end

local ok, err = xpcall(test, debug.traceback)
vim.schedule, vim.wait, vim.fn.executable, vim.uv.hrtime = real_schedule, real_wait, real_executable, real_hrtime
if not ok then error(err) end
print(("PASS: %d offline asynchronous SQL query checks"):format(checks))
