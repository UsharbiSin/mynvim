local desktop = require('config.desktop-app')
local M = {}
local latest = 0

local function clients(callback)
  vim.system({ 'hyprctl', '-j', 'clients' }, { text = true, timeout = 1000 }, vim.schedule_wrap(function(result)
    local ok, windows = pcall(vim.json.decode, result.stdout or '')
    callback(result.code == 0 and ok and type(windows) == 'table' and windows or nil)
  end))
end

local function belongs(win, app)
  return app and (app.classes[(win.class or ''):lower()] or app.classes[(win.initialClass or ''):lower()])
end

-- 旧窗口关闭后，Hyprland 可能马上把它的 address 分配给另一个窗口。
local function identity(win)
  return win.stableId or win.address
end

local function wps_title(title, name)
  -- WPS 复用窗口并按当前标签页更新标题，未保存时会在文件名后追加「 *」。
  local doc = title:match('^(.*) %- WPS.*$')
  if not doc then return false end
  doc = doc:gsub('%s*%*$', ''):gsub('%s*%[[^%]]+%]$', '')
  return doc == name or doc == '*' .. name
end

local function shows_file(title, name)
  local first, last = title:find(name, 1, true)
  if not first then return false end
  return (first == 1 or title:sub(first - 1, first - 1):match('[/ %[%(*]'))
    and (last == #title or title:sub(last + 1, last + 1):match('[ %]%)*]'))
end

local function priority(job, win, elapsed)
  local title = win.title or ''
  local changed = job.before[identity(win)] ~= title
  local app = job.app
  if not app then
    -- 无法查询默认应用时，仅接受本次新出现或改名且显示目标文件名的窗口。
    if changed and shows_file(title, job.name) then return 1 end
    return
  end
  if not belongs(win, app) then return end
  if app.wps then
    if wps_title(title, job.name) then return 4 end
    return
  end
  -- 浏览器可能只显示网页标题。先找目标文件，再找默认应用新开或切换标签的窗口。
  if shows_file(title, job.name) then return changed and 4 or 3 end
  if changed then return 2 end
  -- 有些查看器始终显示固定标题，给新窗口留出启动时间后再考虑唯一的现有窗口。
  if elapsed >= 900 then return 1 end
end

local function target(job, windows, elapsed)
  local best, selected, active = 0, nil, nil
  for _, win in ipairs(windows) do
    if win.focusHistoryID == 0 then active = win end
    if win.mapped and not win.hidden and win.acceptsInput ~= false then
      local score = priority(job, win, elapsed)
      if score and score > best then
        best, selected = score, win
      elseif score and score == best then
        selected = nil -- 同等匹配的多个窗口不猜测。
      end
    end
  end
  -- 等待启动时若用户已切到其他应用，停止跟随。
  if active and job.source and identity(active) ~= job.source and active ~= selected
      and not belongs(active, job.app) then return nil, true end
  return selected
end

-- 只把校验过的窗口标识传给 Hyprland，文件名和窗口标题不进入执行代码。
local focus = [[
  local win = hl.get_window("address:%s")
  if not win or not win.mapped or win.hidden then return end
  local id = "%s"
  if id ~= "" and win.stable_id ~= id then return end
  hl.dispatch(hl.dsp.focus({ window = win }))
  if hl.get_active_window() == win and not win.floating and win.workspace
      and win.workspace.tiled_layout == "scrolling" then
    hl.dispatch(hl.dsp.layout("fit_into_view"))
    hl.dispatch(hl.dsp.focus({ window = win }))
  end
]]

local function follow(job)
  local start, delay = vim.uv.now(), 80
  local function check()
    if latest ~= job.id or vim.uv.now() - start >= 6000 then return end
    clients(function(windows)
      local elapsed = vim.uv.now() - start
      if latest ~= job.id or not windows or elapsed >= 6000 then return end
      local win, stop = target(job, windows, elapsed)
      if stop then return end
      if win then
        local address, id = win.address, win.stableId or ''
        if type(address) ~= 'string' or not address:match('^0x%x+$') then return end
        if type(id) ~= 'string' or not id:match('^%x*$') then return end
        vim.system({ 'hyprctl', 'eval', focus:format(address, id) }, { timeout = 1000 })
      else
        delay = math.min(delay * 2, 500)
        vim.defer_fn(check, delay)
      end
    end)
  end
  vim.defer_fn(check, delay)
end

function M.open()
  local api = require('nvim-tree.api')
  local node = api.tree.get_node_under_cursor()
  if not node then return end
  local path = node.link_to or node.absolute_path
  latest = latest + 1
  local job = { id = latest, name = vim.fs.basename(path), before = {} }
  if not vim.env.HYPRLAND_INSTANCE_SIGNATURE or vim.fn.executable('hyprctl') ~= 1 then
    return api.node.run.system(node)
  end

  local buf = vim.api.nvim_get_current_buf()
  desktop.resolve(path, function(app)
    -- xdg-open 的通用后端不会为 Terminal=true 创建终端，避免在后台启动无界面的 nvim。
    if app and app.nvim then
      if latest == job.id and vim.api.nvim_get_current_buf() == buf then api.node.open.edit(node) end
      return
    end
    job.app = app
    clients(function(windows)
      for _, win in ipairs(windows or {}) do
        if win.focusHistoryID == 0 then job.source = identity(win) end
        if win.mapped and not win.hidden then job.before[identity(win)] = win.title or '' end
      end
      if app and app.gio then
        local _, err = vim.ui.open(path, { cmd = { 'gio', 'open' } })
        if err then return vim.notify(err, vim.log.levels.WARN) end
      else
        api.node.run.system(node)
      end
      if latest == job.id and windows then follow(job) end
    end)
  end)
end

return M
