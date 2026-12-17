-- 查询系统文件关联。只读取 .desktop 中的标识，不自行执行其中的命令行。
local M = {}

local function entry(id)
  local home = vim.env.XDG_DATA_HOME or vim.fs.joinpath(vim.env.HOME, '.local/share')
  local dirs = home .. ':' .. (vim.env.XDG_DATA_DIRS or '/usr/local/share:/usr/share')
  for dir in dirs:gmatch('[^:]+') do
    local file = vim.fs.joinpath(dir, 'applications', id)
    if vim.fn.filereadable(file) == 1 then
      local fields, main = {}, false
      local ok, lines = pcall(vim.fn.readfile, file)
      if not ok then break end
      for _, line in ipairs(lines) do
        if main and line:sub(1, 1) == '[' then break end
        if line == '[Desktop Entry]' then main = true end
        local key, value = line:match('^(%w+)%s*=%s*(.-)%s*$')
        if main and key then fields[key] = value end
      end
      return fields
    end
  end
  return {}
end

local function describe(id, use_gio)
  if not id or not id:match('^[^/\r\n]+%.desktop$') then return end
  local fields = entry(id)
  local app = id:sub(1, -9):lower()
  local classes = { [app] = true, [app:match('[^.]+$') or app] = true }
  if fields.StartupWMClass then classes[fields.StartupWMClass:lower()] = true end
  local exec = fields.Exec or ''
  local bin = vim.fs.basename(exec:match('^"([^"]+)"') or exec:match('^%S+') or ''):lower()
  if bin ~= '' and not vim.tbl_contains({ 'env', 'flatpak', 'sh', 'bash', 'python', 'python3', 'java' }, bin) then
    classes[bin] = true
  end
  local wps = app:match('^wps%-office%-(%w+)$')
  if wps then
    classes[wps], classes.wpsoffice = true, true
    if wps == 'pdf' then classes.wpspdf = true end
  end
  return {
    id = id, classes = classes, wps = wps, gio = use_gio,
    nvim = fields.Terminal == 'true' and bin == 'nvim',
  }
end

local function query(cmd, callback)
  if vim.fn.executable(cmd[1]) ~= 1 then return callback(nil) end
  local opts = { text = true, timeout = 1000 }
  if cmd[1] == 'gio' then opts.env = { LC_ALL = 'C' } end
  vim.system(cmd, opts, vim.schedule_wrap(function(result)
    local out = result.code == 0 and vim.trim(result.stdout or '') or ''
    callback(out ~= '' and out or nil)
  end))
end

-- Hyprland 上 xdg-open 使用 xdg-mime。部分源文件没有精确关联，GIO 还能查到父类型。
function M.resolve(path, callback)
  local function fallback()
    query({ 'gio', 'info', '-a', 'standard::content-type', path }, function(info)
      local mime = info and info:match('standard::content%-type: (%S+)%s*$')
      if not mime then return callback(nil) end
      query({ 'gio', 'mime', mime }, function(out)
        callback(describe(out and out:match('^[^\n]-: ([^\r\n]+%.desktop)'), true))
      end)
    end)
  end
  query({ 'xdg-mime', 'query', 'filetype', path }, function(mime)
    if not mime then return fallback() end
    query({ 'xdg-mime', 'query', 'default', mime }, function(id)
      if not id then return fallback() end
      callback(describe(id, false))
    end)
  end)
end

return M
