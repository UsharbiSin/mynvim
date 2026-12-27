-- MySQL 编辑器入口共用的 SQLFluff 参数。诊断可以指出问题，格式化只做安全的改写。
local M = {}
local excluded = "CP02,RF05,ST06"
-- SQLFluff 4.6.1 及部分旧版：#9578、#9580、#9579、#9628、#9485、#9572。
-- 等发行版包含补丁并通过 tests/sql-format.lua 后，逐条恢复。
local fix_only = "CV06,CV10,ST02,AL05,ST04,ST05,RF06"

function M.args(action)
  local args = {
    action,
    "--dialect=mysql",
    "--templater=raw",
    "--library-path=none",
    "--ignore-local-config",
  }
  if action == "lint" then
    table.insert(args, "--format=json")
  end
  local rules = action == "fix" and excluded .. "," .. fix_only or excluded
  table.insert(args, "--exclude-rules=" .. rules)
  table.insert(args, "-")
  return args
end

-- 旧版即使忽略项目配置，仍会解析 SQL 文本内的配置指令，可能覆盖命令行参数。
-- 同时检查 SQLFluff 使用 splitlines() 识别的行分隔符。普通注释与 noqa 不受影响。
function M.allowed(buf)
  local state = vim.b[buf]
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  if state.sqlfluff_checked_tick ~= tick then
    local blocked = false
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      if line:find("sqlfluff:", 1, true) and (
        line:find("^%s*%-%-%s*sqlfluff:") or line:find("[\n\r\v\f\28-\30]%s*%-%-%s*sqlfluff:")
        or line:find("\194\133%s*%-%-%s*sqlfluff:") or line:find("\226\128[\168\169]%s*%-%-%s*sqlfluff:")
      ) then
        blocked = true
        break
      end
    end
    if blocked and not state.sqlfluff_blocked then
      vim.notify("检测到内嵌 SQLFluff 配置，已暂停此缓冲区的检查和格式化。移除指令后恢复。",
        vim.log.levels.WARN)
    end
    state.sqlfluff_blocked = blocked
    state.sqlfluff_checked_tick = tick
  end
  return not state.sqlfluff_blocked
end

return M
