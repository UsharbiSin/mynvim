-- 每个 SQL 源缓冲区独占一条 MySQL 连接。结果窗口只负责显示，不拥有事务。
local M = {}
local api = vim.api
local sessions = {}
local function owner()
  return vim.b.grip_script_source or api.nvim_get_current_buf()
end

local function warn(message)
  vim.notify("Grip · " .. message, vim.log.levels.WARN)
end

local function discard(s)
  sessions[s.buf] = nil
  s.client.close()
  if s.result and api.nvim_buf_is_valid(s.result) then
    vim.b[s.result].grip_script_source = nil
    require("config.sql-script-grid").detach(s)
    pcall(function()
      vim.bo[s.result].modifiable = true
      api.nvim_buf_set_lines(s.result, 0, 2, false, {
        s.label .. " · 已断开", "以下是断开前的历史结果，不代表提交成功。按 q 关闭。",
      })
      vim.bo[s.result].modifiable = false
    end)
    if vim.fn.bufwinid(s.result) == -1 then
      pcall(api.nvim_buf_delete, s.result, { force = true })
    else
      vim.bo[s.result].bufhidden = "wipe"
    end
  end
end

local function failure(s, reason)
  if sessions[s.buf] ~= s then return end
  discard(s)
  local suffix = s.committing and "提交结果未确认，请查库核对，勿直接重跑" or "已断开，未提交的事务性写入将回滚"
  vim.notify("Grip · " .. s.label .. " · " .. suffix .. "\n" .. reason, vim.log.levels.ERROR)
end

local function run(buf, conn, sql, plan)
  local s = sessions[buf]
  if s and s.busy then warn("正在执行，请等待或用 :SQLCancel 断开"); return end
  if not s and plan.finish and plan.count == 1 then warn("当前文件没有活动会话，不会新建连接提交或回滚"); return end
  if s and s.pending and plan.begin then warn("再次 START 会隐式提交，请先 :GripCommit 或 :GripRollback"); return end
  local db = require("dadbod-grip.db")
  local resolved = db.resolved_url(conn.url)
  local parsed = resolved and require("dadbod-grip.sql").parse_dadbod_url(resolved, "3306")
  if not parsed or resolved:find("${", 1, true) or not parsed.user or not parsed.dbname then warn("请先选择完整的 MySQL 连接和库"); return end
  local ro = db.is_readonly(conn.url)
  if s and (s.url ~= conn.url or s.target ~= resolved or s.readonly ~= ro
      or (vim.b[buf].sql_connection_url and vim.b[buf].sql_connection_url ~= s.url)) then
    warn("连接或模式已变化，请先 :GripClose 断开原会话"); return
  end
  if ro and (plan.write or plan.temporary) then warn("只读连接拒绝写入和临时表操作"); return end
  local label = ("%s · %s@%s:%s/%s"):format(conn.name, parsed.user, parsed.host, parsed.port, parsed.dbname)
  if plan.write or plan.temporary or plan.finish then
    local action = plan.finish == "COMMIT" and "提交事务" or plan.finish == "ROLLBACK" and "回滚事务"
      or "执行脚本，等待手动提交或回滚"
    local action_label = plan.count > 1 and plan.finish and ("执行整段并" .. action) or action
    if vim.fn.confirm(("%s\n%d 条 SQL · %s？"):format(label, plan.count, action_label),
        "&Yes\n&No", 2) ~= 1 then return end
  end
  if not api.nvim_buf_is_valid(buf) or sessions[buf] ~= s then warn("原会话已变化，取消执行"); return end
  if not s then
    s = { buf = buf, name = conn.name, label = label, url = conn.url, target = resolved, readonly = ro }
    s.client = require("config.sql-session-client").new(parsed, function(reason) failure(s, reason) end)
    sessions[buf] = s
  end
  s.busy, s.committing = true, plan.finish == "COMMIT"
  vim.defer_fn(function()
    if sessions[buf] == s and s.busy then vim.notify("Grip · " .. label .. " 正在执行，可用 :SQLCancel 取消") end
  end, 800)
  local started = vim.uv.hrtime()
  local ok = pcall(s.client.send, sql, ro, function(pages, warnings)
    if sessions[buf] ~= s then return end
    s.busy, s.committing = false, false
    s.pending = not plan.finish and (s.pending or plan.begin or plan.write or plan.savepoint)
    local status = plan.finish == "COMMIT" and "已提交" or plan.finish == "ROLLBACK" and "已回滚"
      or s.pending and "待提交或回滚" or "会话已连接"
    local elapsed = math.floor((vim.uv.hrtime() - started) / 1e6 + 0.5)
    local shown = pcall(require("config.sql-script-grid").show, s, pages, warnings, status, elapsed)
    if not shown then warn(s.label .. " · " .. status .. "。结果窗口打开失败，请用 :GripResult 查看") end
  end)
  if not ok then failure(s, "启动会话失败，请检查客户端和连接配置") end
end

function M.route(buf, conn, sql, force)
  if not conn.url:match("^mysql://") then
    if force or sessions[buf] then warn("脚本会话仅支持 MySQL，请检查连接"); return true end
    return false
  end
  local active = sessions[buf] ~= nil
  if not force and not active and require("config.sql-statements").is_single_mysql_query(sql) then return false end
  local plan, err = require("config.sql-script-plan").classify(sql, active or force)
  if err then warn(err); return true end
  if not plan then return false end
  run(buf, conn, sql, plan)
  return true
end

function M.get(buf) return sessions[buf or owner()] end

function M.cancel()
  local s = M.get()
  if not s or not s.busy then return false end
  failure(s, "用户取消了脚本")
  return true
end

function M.setup()
  local function command(name, fn)
    api.nvim_create_user_command("Grip" .. name, fn, {})
  end
  for _, action in ipairs({ "Commit", "Rollback" }) do
    command(action, function()
      local s = M.get()
      if not s then warn("当前文件没有活动会话"); return end
      local sql = action:upper()
      run(s.buf, { name = s.name or vim.b[s.buf].sql_connection_name or "当前连接", url = s.url },
        sql, { count = 1, finish = sql })
    end)
  end
  command("Close", function()
    local s = M.get()
    if not s then warn("当前文件没有活动会话"); return end
    if s.busy then warn("执行中，请先等待或用 :SQLCancel 取消"); return end
    if s.pending and vim.fn.confirm(s.label .. "\n断开并放弃未提交事务？", "&Yes\n&No", 2) ~= 1 then return end
    discard(s)
    vim.notify("Grip · 已断开脚本会话")
  end)
  api.nvim_create_user_command("GripResult", function(opts)
    local s = M.get()
    if not s or not s.result or not api.nvim_buf_is_valid(s.result) then warn("当前没有脚本结果"); return end
    local win = vim.fn.bufwinid(s.result)
    if win == -1 then vim.cmd("belowright sbuffer " .. s.result) else api.nvim_set_current_win(win) end
    if opts.args ~= "" then
      if not opts.args:match("^%d+$") then warn("请输入结果编号"); return end
      require("config.sql-script-grid").switch(s, tonumber(opts.args))
    end
  end, { nargs = "?" })
  api.nvim_create_user_command("GripScript", function(opts)
    local sql = table.concat(api.nvim_buf_get_lines(0, opts.line1 - 1, opts.line2, false), "\n")
    require("config.sql-runner").run(sql, true)
  end, { range = "%" })
  -- :Grip 的无 URL 命令也可能接收 SQL。保留普通表浏览、插件内部调用和查询网格。
  local grip = require("dadbod-grip")
  if not grip._nvim_script_session then
    local open = grip.open
    grip.open = function(arg, url, opts)
      if not url and not opts and type(arg) == "string" and (vim.bo.ft == "sql" or vim.bo.ft == "mysql") then
        local conn = require("config.sql-runner").current_connection()
        local explicit = arg:find(";", 1, true) or arg:match("%s") or arg:upper() == "COMMIT"
          or arg:upper() == "ROLLBACK" or arg:upper() == "BEGIN"
        if conn and explicit and M.route(api.nvim_get_current_buf(), conn, arg) then return end
      end
      return open(arg, url, opts)
    end
    grip._nvim_script_session = true
  end
  local group = api.nvim_create_augroup("GripScriptSession", { clear = true })
  api.nvim_create_autocmd({ "BufUnload", "BufWipeout" }, { group = group, callback = function(ev)
    local s = sessions[ev.buf]
    if s then discard(s) end
  end })
  api.nvim_create_autocmd("VimLeavePre", { group = group, callback = function()
    for _, s in pairs(sessions) do discard(s) end
  end })
end

return M
