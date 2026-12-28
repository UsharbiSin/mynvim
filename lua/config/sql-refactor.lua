-- 仅通过 stdin 获取 SQLFluff 候选文本。原缓冲区只在用户确认预览后修改一次。
local M = {}
local api = vim.api
local policy = require("config.sqlfluff")
local pending = {}
local ns = api.nvim_create_namespace("SqlRefactorPreview")

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "SQL 重构" })
end

local function writable(buf)
  if not api.nvim_buf_is_loaded(buf) then return false end
  local bo = vim.bo[buf]
  return (bo.filetype == "sql" or bo.filetype == "mysql") and bo.buftype == ""
    and bo.modifiable and not bo.readonly and not vim.b[buf].mynvim_write_guard
end

local function current(src)
  return writable(src.buf) and api.nvim_win_is_valid(src.win)
    and api.nvim_win_get_buf(src.win) == src.buf
    and api.nvim_buf_get_changedtick(src.buf) == src.tick
    and api.nvim_buf_get_name(src.buf) == src.name
end

local function show(src, before, after)
  local diff = vim.text and vim.text.diff or vim.diff
  local patch = diff(before, after, { ctxlen = 3, algorithm = "histogram" })
  if patch == "" then return notify("没有可应用的重构。") end
  local lines = vim.split(patch:gsub("\n$", ""), "\n", { plain = true })
  local hunks, added, removed = {}, 0, 0
  for i, line in ipairs(lines) do
    local sign = line:sub(1, 1)
    if sign == "@" then
      hunks[#hunks + 1] = i
      -- 可视选区的差异行号对应原文件。
      lines[i] = line:gsub("^@@ %-(%d+)(,?%d*) %+(%d+)", function(old, count, new)
        return ("@@ -%d%s +%d"):format(old + src.start, count, new + src.start)
      end)
    elseif sign == "+" then
      added = added + 1
    elseif sign == "-" then
      removed = removed + 1
    end
  end

  local buf = api.nvim_create_buf(false, true)
  local bo = vim.bo[buf]
  bo.bufhidden, bo.swapfile, bo.modeline = "wipe", false, false
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  bo.filetype, bo.modifiable, bo.readonly = "diff", false, true
  local groups = { ["+"] = "DiffAdd", ["-"] = "DiffDelete", ["@"] = "Title" }
  for i, line in ipairs(lines) do
    local group = groups[line:sub(1, 1)]
    if group then api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { line_hl_group = group }) end
  end
  local width = math.max(1, math.min(vim.o.columns - 4, math.floor(vim.o.columns * 0.9)))
  local height = math.max(1, math.min(vim.o.lines - 4, math.floor(vim.o.lines * 0.8), #lines + 2))
  local scope = src.visual and ("%d–%d 行"):format(src.start + 1, src.stop) or "全文"
  local footer = width >= 54 and " y 应用   q / Esc 取消   [c 上一处   ]c 下一处 " or " y 应用   q 取消 "
  local ok, win = pcall(api.nvim_open_win, buf, true, {
    relative = "editor", style = "minimal", border = "rounded",
    width = width, height = height, row = math.floor((vim.o.lines - height - 2) / 2),
    col = math.floor((vim.o.columns - width - 2) / 2),
    title = (" SQL 重构 · %s · +%d −%d "):format(scope, added, removed),
    footer = footer, footer_pos = "center",
  })
  if not ok then
    api.nvim_buf_delete(buf, { force = true })
    return notify("无法打开差异预览，原文未改动。", vim.log.levels.ERROR)
  end
  vim.wo[win].wrap, vim.wo[win].foldenable = true, false
  local function close()
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      api.nvim_win_close(win, true)
    end
  end
  local function map(key, fn)
    vim.keymap.set("n", key, fn, { buffer = buf, nowait = true, silent = true })
  end
  for _, key in ipairs({ "q", "n", "<Esc>" }) do map(key, close) end
  for key, step in pairs({ ["]c"] = 1, ["[c"] = -1 }) do
    map(key, function()
      local row = api.nvim_win_get_cursor(win)[1]
      local target = step == 1 and hunks[1] or hunks[#hunks]
      for j = 1, #hunks do
        local h = hunks[step == 1 and j or #hunks + 1 - j]
        if (h - row) * step > 0 then target = h; break end
      end
      api.nvim_win_set_cursor(win, { target, 0 })
    end)
  end
  local preview_tick = api.nvim_buf_get_changedtick(buf)
  map("y", function()
    local unchanged = api.nvim_buf_get_changedtick(buf) == preview_tick
    close()
    if not unchanged or not current(src) then
      return notify("原文或预览已变化，或文件不可写。请重新按 <leader>fr。", vim.log.levels.WARN)
    end
    local replacement = vim.split(after:gsub("\n$", ""), "\n", { plain = true })
    api.nvim_buf_set_lines(src.buf, src.start, src.stop, true, replacement)
    notify("已应用重构，尚未保存。按 u 可撤销。")
  end)
end

function M.preview(visual)
  local buf = api.nvim_get_current_buf()
  if not writable(buf) then return notify("当前 SQL 缓冲区不可写。", vim.log.levels.WARN) end
  if pending[buf] then return notify("正在生成重构预览。") end
  if not policy.allowed(buf) then return end
  local exe = policy.command()
  if exe == "" then return notify("未找到 SQLFluff，请检查 PATH 或 Mason。", vim.log.levels.ERROR) end
  local src = {
    buf = buf, win = api.nvim_get_current_win(), name = api.nvim_buf_get_name(buf),
    tick = api.nvim_buf_get_changedtick(buf), visual = visual,
    start = 0, stop = api.nvim_buf_line_count(buf),
  }
  if visual then
    local a, b = vim.fn.line("'<"), vim.fn.line("'>")
    if a < 1 or b < 1 then return notify("请先选择完整的 SQL 语句。") end
    src.start, src.stop = math.min(a, b) - 1, math.max(a, b)
  end
  local before = table.concat(api.nvim_buf_get_lines(buf, src.start, src.stop, true), "\n") .. "\n"
  if not before:find("%S") then return notify("没有可重构的 SQL。") end
  local cmd = vim.list_extend({ exe }, policy.args("refactor", before))
  pending[buf] = true
  local ok = pcall(vim.system, cmd, {
    text = true, stdin = before, timeout = 30000,
    env = { PYTHONUTF8 = "1", PYTHONIOENCODING = "utf-8" },
  }, vim.schedule_wrap(function(result)
    pending[buf] = nil
    if not current(src) or api.nvim_get_current_win() ~= src.win then
      return notify("原文或窗口已变化，已丢弃本次重构。", vim.log.levels.WARN)
    end
    local after = result.stdout or ""
    if result.code ~= 0 or result.signal ~= 0 or not after:find("%S") or after:find("\0", 1, true) then
      local msg = result.code == 124 and "SQLFluff 重构超时。" or "SQLFluff 重构失败，请检查语法及选区是否完整。"
      return notify(msg, vim.log.levels.ERROR)
    end
    if after:sub(-1) ~= "\n" then after = after .. "\n" end
    show(src, before, after)
  end))
  if not ok then
    pending[buf] = nil
    notify("无法启动 SQLFluff。", vim.log.levels.ERROR)
  end
end

return M
