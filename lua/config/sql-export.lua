-- 全量 MySQL 导出单独落盘，不让大结果进入网格、Lua 行表或 JSON。
local M = {}

function M.run(python, script, payload, sql, url, done)
  local path, fd
  local function cleanup()
    if fd then vim.uv.fs_close(fd); fd = nil end
    if path then vim.uv.fs_unlink(path); path = nil end
  end
  local function finish(rows, err)
    cleanup()
    done(rows, err)
  end
  local function convert()
    local ok = pcall(function()
      vim.system({ python, script }, { text = true, stdin = vim.json.encode(payload) }, vim.schedule_wrap(function(result)
        local parsed, report = pcall(vim.json.decode, result.stdout or "")
        if result.code ~= 0 or not parsed or type(report) ~= "table" or not report.rows then
          finish(nil, vim.trim(result.stderr or "导出程序失败"))
          return
        end
        finish(report.rows)
      end))
    end)
    if not ok then finish(nil, "无法启动导出程序") end
  end
  if not sql then return convert() end
  if not url or not url:match("^mysql://") then
    return finish(nil, "分页全量导出需要 MySQL 连接")
  end
  if not require("config.sql-statements").is_single_mysql_query(sql) then
    return finish(nil, "无法安全地重查多条语句，请先检查筛选条件")
  end
  path = vim.fn.tempname()
  fd = vim.uv.fs_open(path, "wx", 384)
  if not fd then path = nil; return finish(nil, "无法创建临时导出文件") end
  local function write(chunk)
    return fd and vim.uv.fs_write(fd, chunk, -1) == #chunk
  end
  local handle, err = require("config.sql-query-async").query(sql, url, function(result, failure)
    if not result then return finish(nil, failure) end
    local closed = vim.uv.fs_close(fd)
    fd = nil
    if not closed then return finish(nil, "临时导出文件写入失败") end
    payload.batch_path = path
    convert()
  end, write)
  if not handle then finish(nil, err) end
end

return M
