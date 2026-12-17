-- 原始 MySQL 查询的异步接收边界；界面、查询分类与结果所有权由调用方管理。
-- 沿用既有凭据和有界接收器，不在这里等待、分页、统计或重写用户 SQL。
local M = {}

function M.query(sql, url, callback, export_write)
  if type(callback) ~= "function" then return nil, "SQL 查询缺少完成回调" end
  if type(sql) ~= "string" or sql:match("^%s*$") then return nil, "没有可执行的 SQL" end

  local db = require("dadbod-grip.db")
  local sql_util = require("dadbod-grip.sql")
  local adapters = require("dadbod-grip.adapters")
  local budget = require("config.sql-result-budget")
  local ok, resolved = pcall(db.resolved_url, url)
  if not ok or type(resolved) ~= "string" then return nil, "无法解析 SQL 数据库连接" end
  if not resolved:match("^mysql://") then return nil, "异步查询仅支持 MySQL 连接" end
  local parsed_ok, parsed = pcall(sql_util.parse_dadbod_url, resolved, "3306")
  if not parsed_ok or not parsed then return nil, "MySQL 连接格式无效" end
  if not adapters._nvim_sql_credentials or type(adapters.run_cmd_async) ~= "function" then
    return nil, "SQL 异步凭据适配尚未安装"
  end
  if vim.fn.executable("mysql") == 0 then return nil, "未找到 MySQL 客户端" end

  local ready, config = pcall(function()
    return {
      readonly = db.is_readonly(url),
      timeout = require("dadbod-grip").get_opts().timeout or 10000,
      limits = require("config.sql-result-guard").get_limits(),
    }
  end)
  if not ready then return nil, "无法读取 SQL 查询配置" end
  local limits, limits_err = budget.normalize_budget(config.limits)
  if not limits then return nil, limits_err end

  -- 与上游 mysql_args/mysql_stdin 保持相同的协议和会话语义。
  -- MYSQL_PWD 在受管理连接中仍只是占位标识，真正取密留在既有边界完成。
  local args = { "mysql", "--batch" }
  for _, entry in ipairs({ { "-h", parsed.host }, { "-P", parsed.port }, { "-u", parsed.user } }) do
    if entry[2] then args[#args + 1], args[#args + 2] = entry[1], entry[2] end
  end
  if parsed.dbname then args[#args + 1] = parsed.dbname end
  local prelude = "SET sql_mode='ANSI_QUOTES,NO_BACKSLASH_ESCAPES';\n"
  if config.readonly or export_write then prelude = prelude .. "SET SESSION TRANSACTION READ ONLY;\n" end
  local env = {}
  if parsed.pass and parsed.pass ~= "" then env.MYSQL_PWD = parsed.pass end

  local started = vim.uv.hrtime()
  local state = { delivered = false, cancelled = false, queued = false }
  local stream_report, stream_handle, stream_start_ms
  local handle = {}
  local password = parsed.pass

  local function safe_error(value)
    local message = type(value) == "string" and value or "SQL 查询失败"
    if password and password ~= "" then
      message = message:gsub(vim.pesc(password), function() return "***" end)
    end
    return sql_util.redact_url(message)
  end

  local function report_for(report, kind, code)
    -- 取密完成后才创建接收器；所有阶段统一到本次请求的起点。
    -- 已平移报告带 stream_start_ms，解析/额度错误再次包装时不能重复加偏移。
    if not report and stream_handle then report = stream_handle.get_timings() end
    local next_report = vim.tbl_extend("force", {}, report or {})
    if stream_start_ms ~= nil and next_report.stream_start_ms == nil then
      next_report.stream_start_ms = stream_start_ms
      next_report.stream_elapsed_ms = next_report.elapsed_ms
      for _, field in ipairs({ "first_byte_ms", "stdout_eof_ms", "process_exit_ms" }) do
        if next_report[field] ~= nil then next_report[field] = stream_start_ms + next_report[field] end
      end
    end
    next_report.elapsed_ms = math.floor((vim.uv.hrtime() - started) / 1e6)
    next_report.kind = kind or next_report.kind or "exit"
    if code then next_report.code = code end
    if next_report.message then next_report.message = safe_error(next_report.message) end
    return next_report
  end

  local function queue(result, err, report)
    if state.delivered then return end
    state.pending = { result = result, err = err, report = report }
    if state.queued then return end
    state.queued = true
    vim.schedule(function()
      if state.delivered then return end
      state.delivered = true
      local outcome = state.pending
      state.pending, state.cancel_process, password, stream_handle = nil, nil, nil, nil
      callback(outcome.result, outcome.err, outcome.report)
    end)
  end

  local context = {
    budget = limits,
    export_write = export_write,
    on_start = function(receiver)
      stream_handle = receiver
      local timing = receiver.get_timings()
      stream_start_ms = math.max(0, math.floor((vim.uv.hrtime() - started) / 1e6) - timing.elapsed_ms)
    end,
    on_finish = function(report)
      if not state.delivered and not state.cancelled then stream_report = report end
    end,
  }
  local function stop_process()
    if state.process_cancelled then return end
    local cancel = state.cancel_process or context.cancel
    if type(cancel) ~= "function" then return end
    state.process_cancelled = true
    pcall(cancel)
  end

  function handle.cancel()
    if state.delivered or state.cancelled then return false end
    -- 先使迟到成功失效；底层 cancel 也可能同步调用完成回调。
    state.cancelled = true
    queue(nil, "SQL 查询已取消，已停止本地结果读取",
      report_for(stream_report, "cancelled", 130))
    stop_process()
    return true
  end
  function handle.is_done() return state.delivered end

  local function completed(stdout, stderr, code, report)
    if state.delivered or state.cancelled or state.pending then return end
    report = report_for(report or stream_report, nil, code)
    if code ~= 0 then
      queue(nil, safe_error(stderr ~= "" and stderr
        or ("MySQL 客户端退出，状态码 " .. tostring(code))), report)
      return
    end

    if export_write then return queue(true, nil, report) end
    local parse_started = vim.uv.hrtime()
    local parsed_result, result = pcall(db.parse_batch, stdout)
    if not parsed_result or not result then
      queue(nil, "SQL 结果解析失败", report_for(report, "parse", 1))
      return
    end
    local fits, failure, stats = budget.check_result(result, limits)
    report.stats = report.stats or stats
    if not fits then
      queue(nil, safe_error(failure), report_for(report, "limit", 125))
      return
    end
    report = report_for(report)
    report.parse_ms = math.floor((vim.uv.hrtime() - parse_started) / 1e6)
    result.primary_keys, result.elapsed_ms = {}, report.elapsed_ms
    queue(result, nil, report)
  end

  local spawned, cancel = pcall(adapters.run_cmd_async, args, config.timeout, completed, {
    stdin = prelude .. sql,
    env = env,
    _sql_result_guard = context,
  })
  if not spawned then
    -- 底层异常可能包含 URL、密码或进程环境，不向调用方转发异常文本。
    if not state.pending and not state.cancelled then
      queue(nil, "无法启动 SQL 异步查询", report_for(nil, "spawn", 1))
      stop_process()
    end
  elseif type(cancel) == "function" then
    state.cancel_process = cancel
    if state.cancelled then stop_process() end
  end
  return handle
end

return M
