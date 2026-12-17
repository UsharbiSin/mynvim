-- nvim --headless -u NONE -i NONE -n -l tests/nvim-tree-open.lua
local src = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p')
vim.opt.runtimepath:prepend(vim.fs.dirname(vim.fs.dirname(src)))

-- 模拟系统打开和异步窗口变化，不触碰真实桌面。
local node, now, queue, queries, focused = nil, 0, {}, 0, {}
local app, windows, opened, edited, gio = nil, {}, 0, 0, 0
local function launch(n)
  opened = opened + 1
  assert(n.absolute_path)
end
package.loaded['nvim-tree.api'] = {
  tree = { get_node_under_cursor = function() return node end },
  node = { run = { system = launch }, open = { edit = function(n)
    assert(n == node)
    edited = edited + 1
  end } },
}
package.loaded['config.desktop-app'] = { resolve = function(path, cb)
  assert(path == (node.link_to or node.absolute_path))
  cb(app)
end }
vim.ui.open = function(path, opts)
  assert(path == node.absolute_path and vim.deep_equal(opts.cmd, { 'gio', 'open' }))
  gio = gio + 1
end
vim.env.HYPRLAND_INSTANCE_SIGNATURE = 'test'
vim.fn.executable = function(cmd) return cmd == 'hyprctl' and 1 or 0 end
vim.uv.now = function() return now end
vim.defer_fn = function(fn, delay) table.insert(queue, { fn, delay }) end
vim.schedule_wrap = function(fn) return fn end
vim.system = function(cmd, opts, callback)
  assert(cmd[1] == 'hyprctl' and opts.timeout)
  if cmd[2] == 'eval' then
    assert(not callback and cmd[3]:find('fit_into_view', 1, true))
    table.insert(focused, cmd[3])
  else
    assert(cmd[2] == '-j' and cmd[3] == 'clients')
    queries = queries + 1
    local output = windows and vim.json.encode(windows) or 'invalid'
    vim.defer_fn(function() callback({ code = 0, stdout = output }) end, 1)
  end
end

local open = require('config.nvim-tree-open').open
local function step()
  local task = assert(table.remove(queue, 1))
  now = now + task[2]
  task[1]()
end
local function drain(address)
  local start = now
  while #queue > 0 do
    step()
    assert(now - start < 7000, 'polling did not stop')
  end
  assert(#focused == (address and 1 or 0), 'unexpected focus count: ' .. vim.inspect(focused))
  if address then assert(focused[1]:find('address:' .. address .. '"', 1, true)) end
  local code = focused[1]
  focused = {}
  return code
end
local function press(path, handler, before, extra)
  node = vim.tbl_extend('force', { type = 'file', absolute_path = '/tmp/' .. path }, extra or {})
  app, windows = handler, before or {}
  local count = opened + edited + gio
  open()
  if opened + edited + gio == count then step() end
  assert(opened + edited + gio == count + 1, 'X must open once')
end
local function window(class, title, address)
  return { class = class, title = title, mapped = true, address = address or '0x123' }
end

local et = { classes = { et = true }, wps = 'et' }
local name = [[考勤 (1) + [甲] "a"% 26.9.30-26.12.16.XLSX]]
local similar = { window('et', '旧表.xlsx - WPS 表格'), window('et', '副本' .. name .. ' - WPS 表格', '0xaa'),
  window('kitty', name .. ' - WPS 表格', '0xbb') }
press(name, et, similar)
step()
step()
assert(#focused == 0, 'wait for the correct WPS tab')
table.insert(windows, window('et', name .. ' * - WPS 表格', '0xabc'))
assert(not drain('0xabc'):find(name, 1, true))

for _, pair in ipairs({ { 'wps', '文档.docx' }, { 'wpp', '报告.pptx' }, { 'pdf', '报告.pdf' },
    { 'wpspdf', '说明.pdf' }, { 'et', '考勤.csv' } }) do
  local handler = { classes = { [pair[1]] = true }, wps = pair[1] }
  press('link', handler, { window(pair[1], pair[2] .. ' [只读] - WPS Office') },
    { type = 'link', link_to = '/tmp/' .. pair[2] })
  drain('0x123')
end
press('a.xlsx', et, { window('et', '另一张.xlsx - WPS 表格') })
drain()
press('a.xlsx', et, { window('et', 'a.xlsx - WPS 表格'), window('et', 'a.xlsx - WPS 表格', '0x456') })
drain()
press('a.xlsx', et, { window('et', 'a.xlsx - WPS 表格') })
step() -- 上一次窗口查询还没返回就再次按 X。
node = { type = 'file', absolute_path = '/tmp/b.xlsx' }
windows = { window('et', 'b.xlsx - WPS 表格', '0xfeed') }
open()
drain('0xfeed')

local chrome = { classes = { ['google-chrome'] = true } }
local tabs = { window('Google-Chrome', '网页 A'), window('google-chrome', '网页 B', '0x456') }
press('index.html', chrome, tabs)
tabs[2].title = '统计报表 - Google Chrome'
drain('0x456')
press('index.html', chrome, tabs)
drain() -- 两个窗口均无变化
press('index.html', chrome, { tabs[1] })
drain('0x123') -- 唯一的现有窗口
press('index.html', chrome, { tabs[1] })
windows = { tabs[1], window('google-chrome', '新页面', '0x777') }
drain('0x777')
tabs[1].stableId = '123abc'
press('index.html', chrome, tabs)
tabs[1].stableId = '456def' -- 同地址、同标题的新窗口。
assert(drain('0x123'):find('456def', 1, true))
tabs[1].stableId = 'bad" identifier'
press('index.html', chrome, { tabs[1] })
drain()
tabs[1].stableId = nil
local gradia = { classes = { ['be.alexandervanhee.gradia'] = true } }
press('新 图.png', gradia)
windows = { window('kitty', '新 图.png'), window('be.alexandervanhee.gradia', 'Gradia', '0x991') }
drain('0x991')
press('例子', { classes = { thunar = true } }, {
  window('Thunar', '例子 - Thunar'), window('Thunar', '其他例子 - Thunar', '0x333'),
}, { type = 'directory', nodes = {} })
drain('0x123')
press('a.txt', { nvim = true })
drain()
assert(edited == 1)
press('demo.dat', { classes = { viewer = true }, gio = true })
windows = { window('Viewer', 'demo.dat') }
drain('0x123')
assert(gio == 1)
press('demo.dat', nil)
windows = { window('Other', 'demo.dat - Other') }
drain('0x123')
press('demo.dat', nil, windows)
drain()
local origin = window('kitty', 'nvim')
origin.focusHistoryID = 0
press('tab.html', chrome, { origin, tabs[2] })
local chat = window('Chat', 'Chat', '0xaa')
chat.focusHistoryID = 0
windows = { chat, window('google-chrome', '新网页', '0x456') }
drain() -- 用户主动切到其他应用
press('tab.html', chrome)
windows = { window('google-chrome', '新网页', '0x123") injected') }
drain()
press('tab.html', chrome)
windows = false
drain()
local previous = queries
vim.env.HYPRLAND_INSTANCE_SIGNATURE = nil
press('a.xlsx', et)
drain()
assert(queries == previous)
print('PASS: NvimTree X default launch, WPS, reused/new windows and cancellation')
