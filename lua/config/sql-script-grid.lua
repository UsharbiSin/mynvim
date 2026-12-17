-- 结果页只保存客户端已返回的数据，切页不接触 MySQL。
local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("grip_script_pages")
local hints = "Tab / S-Tab 切换   ]r / [r 下一个 / 上一个   :GripResult 3 跳转   q 隐藏"
local controls = ":GripCommit 提交   :GripRollback 回滚   :GripClose 断开"

local function update_bar(s, win)
  local info = vim.fn.getwininfo(win)[1]
  local bar = s.bar
  if s.header and info and info.topline > 4 then
    local left = api.nvim_win_call(win, vim.fn.winsaveview).leftcol
    local width = info.width - info.textoff
    local badges = {}
    if vim.fn.strdisplaywidth(s.header) < width - 20 then
      badges[1] = { text = ("%d/%d · %s"):format(s.index, #s.pages, s.status), hl = "GripHeader" }
    end
    bar = require("dadbod-grip.view.sticky_header").build(s.header, left, width, nil, badges, info.textoff)
  end
  if vim.wo[win].winbar ~= bar then vim.wo[win].winbar = bar end
end

local function set_bar(s)
  local page = s.pages[s.index]
  local info = page and ("结果 %d/%d  ·  %d 行  ·  "):format(s.index, #s.pages, #page.rows) or ""
  local title = ("%s%s  ·  %d ms  ·  MySQL #%s"):format(info, s.status, s.elapsed, s.client.id)
  s.bar = "%#GripHeader# " .. title .. "%*%=" .. (#s.pages > 1 and " Tab / S-Tab  " or "") .. "q 隐藏 "
  for _, win in ipairs(vim.fn.win_findbuf(s.result)) do
    local opt = vim.wo[win]
    opt.wrap, opt.number, opt.relativenumber, opt.list = false, false, false, false
    opt.signcolumn, opt.foldcolumn, opt.foldenable = "no", "0", false
    update_bar(s, win)
  end
end

local function render(s)
  local b, page = s.result, s.pages[s.index]
  local view = require("dadbod-grip.view")
  api.nvim_buf_clear_namespace(b, ns, 0, -1)
  if page then
    -- 只借用 Grip 的列宽、截断、边框、单元格和高亮。不要注册可编辑网格、
    -- 自动刷新、唯一键发现或表浏览回调，以免操作落到另一条数据库连接上。
    local state = require("dadbod-grip.data").new(page)
    local grid = { state = state, url = s.url, opts = {}, hidden_columns = {},
      _mutation_title = ("结果 %d/%d"):format(s.index, #s.pages), elapsed_ms = s.elapsed }
    view._sessions[b] = grid
    local ok, err = pcall(view.render, b, state)
    view._sessions[b] = nil
    if not ok then error(err, 0) end
    -- 原生标题会带工作区的默认连接名，它可能与源文件选库不同。
    s.header = grid._render.lines[2]
    local width = vim.fn.strdisplaywidth(s.header)
    vim.bo[b].modifiable = true
    api.nvim_buf_set_lines(b, 0, 1, false, { "╔" .. string.rep("═", math.max(0, width - 2)) .. "╗" })
    api.nvim_buf_set_lines(b, -2, -1, false, { controls })
  else
    s.header = nil
    vim.bo[b].modifiable = true
    api.nvim_buf_clear_namespace(b, api.nvim_create_namespace("dadbod_grip"), 0, -1)
    api.nvim_buf_set_lines(b, 0, -1, false, { controls })
  end
  local caption = s.label .. "  ·  " .. s.status .. (s.warnings ~= "" and "  ·  末尾有警告" or "")
  local tabs, active_start, active_end = "", 0, 0
  if page then
    local first = math.max(1, math.min(s.index - 2, #s.pages - 4))
    if first > 1 then tabs = "…  " end
    for i = first, math.min(first + 4, #s.pages) do
      local title = require("dadbod-grip.ui").truncate_display(s.pages[i].columns[1], 14)
      local label = (" %d %s · %d 行 "):format(i, title, #s.pages[i].rows)
      local offset = #tabs
      tabs = tabs .. (i == s.index and ("[" .. label .. "]") or label) .. "  "
      if i == s.index then active_start, active_end = offset, #tabs - 2 end
    end
    if first + 4 < #s.pages then tabs = tabs .. "…  " end
  end
  api.nvim_buf_set_lines(b, 0, 0, false, { caption, tabs .. (#s.pages > 1 and hints or "q 隐藏结果") })
  api.nvim_buf_set_extmark(b, ns, 0, 0, { end_col = #caption, hl_group = "Title" })
  if page then
    api.nvim_buf_set_extmark(b, ns, 1, active_start, { end_col = active_end, hl_group = "TabLineSel" })
    api.nvim_buf_set_extmark(b, ns, 2, 0, { end_row = 3, hl_group = "GripBorder" })
  end
  if s.warnings ~= "" then
    api.nvim_buf_set_lines(b, -1, -1, false, vim.split(s.warnings, "\n", { plain = true }))
  end
  vim.bo[b].modifiable = false
  for _, win in ipairs(vim.fn.win_findbuf(b)) do
    api.nvim_win_call(win, function()
      vim.fn.winrestview(s.positions[s.index] or { lnum = 1, col = 0, leftcol = 0, topline = 1 })
    end)
  end
  set_bar(s)
end

function M.switch(s, index)
  if not s.pages or #s.pages == 0 then return end
  if index < 1 or index > #s.pages then
    vim.notify("结果编号应为 1 到 " .. #s.pages, vim.log.levels.WARN)
    return
  end
  if index == s.index then return end
  local win = vim.fn.bufwinid(s.result)
  if win ~= -1 then s.positions[s.index] = api.nvim_win_call(win, vim.fn.winsaveview) end
  s.index = index
  render(s)
end

local function create(s)
  local b = api.nvim_create_buf(false, true)
  s.result = b
  vim.bo[b].bufhidden, vim.bo[b].swapfile, vim.bo[b].undolevels = "hide", false, -1
  vim.b[b].grip_script_source = s.buf
  api.nvim_buf_set_name(b, "GripScript://" .. s.buf .. "/" .. b)
  local function cycle(delta)
    return function()
      if vim.b[b].grip_script_source and #s.pages > 1 then
        M.switch(s, (s.index - 1 + delta * vim.v.count1) % #s.pages + 1)
      end
    end
  end
  local opts = { buffer = b, silent = true, nowait = true }
  for _, key in ipairs({ "<Tab>", "]r" }) do vim.keymap.set("n", key, cycle(1), opts) end
  for _, key in ipairs({ "<S-Tab>", "[r" }) do vim.keymap.set("n", key, cycle(-1), opts) end
  vim.keymap.set("n", "q", "<cmd>close<CR>", opts)
  api.nvim_create_autocmd({ "WinScrolled", "CursorMoved" }, { buffer = b, callback = function()
    if vim.b[b].grip_script_source and s.bar then
      for _, win in ipairs(vim.fn.win_findbuf(b)) do update_bar(s, win) end
    end
  end })
  api.nvim_create_autocmd("BufWinEnter", { buffer = b, callback = function()
    if vim.b[b].grip_script_source then set_bar(s) end
  end })
end

function M.show(s, pages, warnings, status, elapsed)
  s.status, s.elapsed, s.warnings = status, elapsed, warnings
  s.pages, s.positions, s.index = pages, {}, 1
  if not s.result or not api.nvim_buf_is_valid(s.result) then create(s) end
  local win = vim.fn.bufwinid(s.result)
  if win == -1 and api.nvim_get_current_buf() == s.buf then
    api.nvim_open_win(s.result, false, { split = "below", height = math.min(18, math.max(8, math.floor(vim.o.lines * 0.38))) })
  elseif win == -1 then
    vim.notify(s.label .. " · " .. status .. "，在源文件用 :GripResult 查看")
  end
  render(s)
end

function M.detach(s)
  for _, win in ipairs(vim.fn.win_findbuf(s.result)) do vim.wo[win].winbar = " 已断开 · 历史结果 " end
  api.nvim_buf_clear_namespace(s.result, ns, 0, -1)
  s.pages, s.positions = {}, {}
end

return M
