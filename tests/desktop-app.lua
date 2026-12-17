-- nvim --headless -u NONE -i NONE -n -l tests/desktop-app.lua
local src = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p')
vim.opt.runtimepath:prepend(vim.fs.dirname(vim.fs.dirname(src)))
local desktop = require('config.desktop-app')
local root = vim.fn.tempname()
local path = '/tmp/中文 "话费"; $(echo test).txt'
local handler, gio
vim.env.XDG_DATA_HOME = root .. '/user'
vim.env.XDG_DATA_DIRS = root .. '/system'
vim.fn.executable = function() return 1 end
vim.schedule_wrap = function(fn) return fn end
vim.system = function(cmd, opts, callback)
  assert(opts.timeout)
  local output
  if cmd[1] == 'xdg-mime' then
    assert(cmd[2] == 'query')
    if cmd[3] == 'filetype' then
      assert(cmd[4] == path and #cmd == 4)
      output = 'text/plain'
    else
      assert(cmd[3] == 'default' and cmd[4] == 'text/plain')
      output = handler
    end
  else
    assert(cmd[1] == 'gio' and opts.env.LC_ALL == 'C')
    if cmd[2] == 'info' then
      assert(cmd[5] == path)
      output = 'attributes:\n  standard::content-type: text/x-python'
    else
      assert(cmd[2] == 'mime' and cmd[3] == 'text/x-python')
      output = gio and ('Default application for “text/x-python”: ' .. gio .. '\nRegistered applications:\n other.desktop')
    end
  end
  callback({ code = 0, stdout = output and output .. '\n' or '' })
end
local function lookup(id, fallback)
  handler, gio = id, fallback
  local result, calls = nil, 0
  desktop.resolve(path, function(app) result, calls = app, calls + 1 end)
  assert(calls == 1)
  return result
end
local function fixture(dir, id, lines)
  local folder = root .. '/' .. dir .. '/applications'
  vim.fn.mkdir(folder, 'p')
  table.insert(lines, 1, '[Desktop Entry]')
  vim.fn.writefile(lines, folder .. '/' .. id)
end
local function run()
  fixture('system', 'org.example.Viewer.desktop', { 'StartupWMClass=system-class' })
  fixture('user', 'org.example.Viewer.desktop', {
    'Exec="/opt/Example Viewer/viewer-bin" %U', 'StartupWMClass=My-Window',
    '[Desktop Action New]', 'Exec=wrong', 'StartupWMClass=unrelated',
  })
  local viewer = lookup('org.example.Viewer.desktop')
  assert(viewer.classes['org.example.viewer'] and viewer.classes.viewer)
  assert(viewer.classes['my-window'] and viewer.classes['viewer-bin'])
  assert(not viewer.classes['system-class'] and not viewer.classes.unrelated and not viewer.classes.wrong)
  fixture('user', 'thunar.desktop', { 'Exec=/usr/bin/env LANG=zh_CN.UTF-8 thunar %U' })
  local files = lookup('thunar.desktop')
  assert(files.classes.thunar and not files.classes.env)
  fixture('system', 'wps-office-pdf.desktop', { 'Exec=wpspdf %F', 'StartupWMClass=wpspdf' })
  local pdf = lookup('wps-office-pdf.desktop')
  assert(pdf.wps and pdf.classes.pdf and pdf.classes.wpspdf and pdf.classes.wpsoffice)
  fixture('system', 'org.neovim.nvim.desktop', { 'Exec=nvim %F', 'Terminal=true' })
  local editor = lookup(nil, 'org.neovim.nvim.desktop')
  assert(editor.nvim and editor.gio)
  assert(not lookup('org.neovim.nvim.desktop').gio)
  assert(not lookup('../bad.desktop'))
  assert(not lookup(nil, nil))
end
local ok, err = xpcall(run, debug.traceback)
vim.fn.delete(root, 'rf')
assert(ok, err)
print('PASS: desktop association lookup, precedence, GIO fallback and aliases')
