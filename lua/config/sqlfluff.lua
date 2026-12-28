-- lint、排版和重构共用 MySQL 输入设置，两个写入入口各自明确列出允许执行的规则。
local M = {}
local layout = "LT01,LT02,LT03,LT04,LT05,LT06,LT07,LT08,LT09,LT10,LT11,LT12,LT13,LT14,LT15,CP01"

-- Windows 上 Mason 的 .cmd 不是原生可执行文件。两个入口共用同一份 SQLFluff。
function M.command()
  local exe = vim.fn.exepath("sqlfluff")
  if vim.fn.has("win32") == 1 and exe:lower():match("%.cmd$") then
    local root = vim.fs.dirname(vim.fs.dirname(exe))
    local native = vim.fs.joinpath(root, "packages", "sqlfluff", "venv", "Scripts", "sqlfluff.exe")
    if vim.fn.executable(native) == 1 then return native end
    return vim.fn.exepath("sqlfluff.exe")
  end
  return exe
end

local function refactor_rules(sql)
  local rules = "AL01,AL02,AL09,AM03,AM05,ST01"
  -- 4.6.1 的别名和 CASE 改写可能吞掉注释后的 SQL（#9579、#9628）。
  -- 即使标记出现在字符串里，也宁可少给建议。下面的规则仅生成手动预览。
  if sql:find("--", 1, true) or sql:find("#", 1, true) or sql:find("/*", 1, true) then
    return rules
  end
  rules = rules .. ",AL05,ST02,ST04"
  -- #9485：跳过可能带有派生表列名列表的语句，如 (...) AS s(x, w)。
  if not sql:find("%)[^();]-%(") then
    rules = rules .. ",ST05"
  end
  return rules
end

function M.args(action, sql)
  local args = {
    action == "lint" and "lint" or "fix",
    "--dialect=mysql",
    "--templater=raw",
    "--library-path=none",
    "--ignore-local-config",
  }
  if action == "lint" then
    table.insert(args, "--format=json")
    table.insert(args, "--exclude-rules=CP02,RF05,ST06")
  elseif action == "format" then
    table.insert(args, "--rules=" .. layout)
  else
    assert(action == "refactor" and sql, "expected SQL for refactoring")
    table.insert(args, "--rules=" .. refactor_rules(sql))
  end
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
      vim.notify("检测到内嵌 SQLFluff 配置，已暂停此缓冲区的检查、排版和重构。移除指令后恢复。",
        vim.log.levels.WARN)
    end
    state.sqlfluff_blocked = blocked
    state.sqlfluff_checked_tick = tick
  end
  return not state.sqlfluff_blocked
end

-- 两个排版快捷键均从当前可视模式取范围，避免读取上一次选择的 '< 和 '>。
function M.format(buf)
  local opts = { bufnr = buf, async = true, lsp_format = "never" }
  local mode = vim.fn.mode()
  if mode == "v" or mode == "V" or mode == "\22" then
    local a, b = vim.fn.line("v"), vim.fn.line(".")
    local first, last = math.min(a, b), math.max(a, b)
    local line = vim.api.nvim_buf_get_lines(buf, last - 1, last, true)[1]
    opts.range = { start = { first, 0 }, ["end"] = { last, #line } }
  end
  require("conform").format(opts)
end

return M
