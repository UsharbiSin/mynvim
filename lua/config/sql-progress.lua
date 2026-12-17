-- 非聚焦浮窗属于发起查询的标签页。切页不销毁浮窗，也不占用输入。
return function(label)
  local api = vim.api
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local width = math.max(1, math.min(46, vim.o.columns - 4))
  local ok, win = pcall(api.nvim_open_win, buf, false, {
    relative = "editor", style = "minimal", border = "rounded", noautocmd = true,
    focusable = false, width = width, height = 3,
    row = math.max(0, math.floor((vim.o.lines - 5) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
  })
  if not ok then
    api.nvim_buf_delete(buf, { force = true })
    vim.notify(label)
    return function() end
  end
  vim.wo[win].wrap = false
  local frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
  local start = vim.uv.hrtime()
  local closed = false
  local function tick()
    if closed or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then return end
    local seconds = (vim.uv.hrtime() - start) / 1e9
    local frame = frames[math.floor(seconds * 10) % #frames + 1]
    api.nvim_buf_set_lines(buf, 0, -1, false, {
      "", ("  %s  %s   %.1f s"):format(frame, label, seconds), "     :SQLCancel 取消",
    })
    vim.defer_fn(tick, 100)
  end
  tick()
  return function()
    closed = true
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      pcall(api.nvim_win_close, win, true)
    end
  end
end
