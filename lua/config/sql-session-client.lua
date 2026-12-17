-- 一个进程对应一个服务端连接。批处理遇错退出，禁止断线重连和客户端命令。
local M = {}
local budget = require("config.sql-result-budget")

function M.new(parsed, on_failure)
  local args = { "mysql", "--batch", "--html", "--unbuffered", "--binary-mode", "--quick",
    "--skip-reconnect", "--skip-force", "--skip-raw", "--column-names",
    "--default-character-set=utf8mb4", "--local-infile=0",
    "-h", parsed.host, "-P", parsed.port, "-u", parsed.user, "--database=" .. parsed.dbname }
  local client, process, current, closed = {}, nil, nil, false
  local stderr = ""
  local initial_secret
  local limits = assert(budget.normalize_budget(require("config.sql-result-guard").get_limits()))

  function client.close()
    if closed then return end
    closed, initial_secret = true, nil
    if current then current.timer:stop(); current.timer:close(); current = nil end
    if process then pcall(process.kill, process, 9) end
  end

  local function fail(reason)
    if closed then return end
    client.close()
    vim.schedule(function() on_failure(reason) end)
  end

  local function diagnostics()
    local text = stderr
    if initial_secret and initial_secret ~= "" then
      text = text:gsub(vim.pesc(initial_secret), function() return "***" end)
    end
    stderr, initial_secret = "", nil
    return text
  end

  local function stdout(err, data)
    if closed then return end
    if err then fail("MySQL 输出流异常"); return end
    if not data then return end
    if not current then
      if data:find("%S") then fail("收到意外的 MySQL 输出") end
      return
    end
    local r = current
    local ok, pages, reason, id = pcall(r.decode, data)
    if not ok then fail("MySQL 结果解码失败"); return end
    if reason then fail(reason); return end
    if not pages then return end
    if client.id and client.id ~= id then fail("MySQL 会话标识不一致"); return end
    client.id, current = id, nil
    r.timer:stop()
    r.timer:close()
    local warnings = diagnostics()
    vim.schedule(function()
      if not closed then r.done(pages, warnings) end
    end)
  end

  local function errors(err, data)
    if closed or not data then return end
    if err or #stderr + #data > limits.max_stderr_bytes then fail("MySQL 错误输出异常或过长"); return end
    stderr = stderr .. data
  end

  local function exited()
    if closed then return end
    -- 不将客户端参数或环境变量写入通知。
    fail(stderr ~= "" and diagnostics() or "MySQL 会话已断开")
  end

  function client.send(sql, readonly, done)
    assert(not closed and not current)
    local marker = "grip_" .. vim.fn.sha256(tostring(vim.uv.hrtime()) .. tostring({})):sub(1, 32)
    local timer = assert(vim.uv.new_timer())
    current = { decode = require("config.sql-script-results").decoder(marker, limits), timer = timer, done = done }
    timer:start(require("dadbod-grip").get_opts().timeout or 300000, 0, function() fail("脚本执行超时") end)
    local payload = sql .. "\n;\nSELECT CONNECTION_ID() AS " .. marker .. ";\n"
    local function write(text)
      if not pcall(process.write, process, text) then fail("MySQL 会话写入失败") end
    end
    if process then write(payload); return end
    local setup = "SET SESSION sql_mode=CONCAT_WS(',', NULLIF(@@sql_mode,''),'ANSI_QUOTES,NO_BACKSLASH_ESCAPES');\n"
      .. (readonly and "SET SESSION TRANSACTION READ ONLY;\n" or "") .. "SET autocommit=0;\n"
    require("config.sql-credentials.grip").session_client(args, parsed.pass, function(argv, env, err)
      if closed then return end
      if err then fail(err); return end
      initial_secret = env.MYSQL_PWD
      local ok, job = pcall(vim.system, argv, {
        env = env, clear_env = true, stdin = true, stdout = stdout, stderr = errors,
      }, exited)
      if not ok then fail("无法启动 mysql 客户端"); return end
      process = job
      write(setup .. payload)
    end)
  end
  return client
end

return M
