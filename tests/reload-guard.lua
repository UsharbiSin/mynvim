-- nvim --headless -u NONE -i NONE -n -l tests/reload-guard.lua
-- 仅使用临时文件。覆盖 CodexRefresh 与内置 watcher 使用的 :checktime 路径。
vim.opt.rtp:prepend(vim.fn.getcwd())
local codex = require("config.codex")
codex.setup()
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local path, copy = dir .. "/原文件 [1],a.txt", dir .. "/copy.txt"
local api = vim.api
local function test()
  vim.fn.writefile({ "original" }, path)
  vim.cmd.edit(path)
  vim.cmd.write()
  local buf = api.nvim_get_current_buf()
  local function fail_once()
    api.nvim_create_autocmd("BufReadPost", {
      buffer = buf, once = true, callback = function() error("test read failure") end,
    })
  end
  for i, mode in ipairs({ "codex", "checktime" }) do
    local disk = { "updated externally", string.rep("x", i * 10) }
    vim.fn.writefile(disk, path)
    fail_once()
    if mode == "codex" then
      local notify, message = vim.notify
      vim.notify = function(msg) message = msg end
      codex.refresh()
      vim.notify = notify
      assert(message and message:find("test read failure"), "missing refresh error")
    else
      assert(not pcall(vim.cmd.checktime, buf), "failure not triggered")
    end
    api.nvim_buf_set_lines(buf, 0, 1, false, { "local change" })
    local ok, err = pcall(vim.cmd, "write")
    assert(not ok and tostring(err):find("已阻止覆盖"), mode .. ": write not blocked: " .. tostring(err))
    assert(vim.deep_equal(vim.fn.readfile(path), disk), "overwrote external version")
    -- 键入 :w 与在 Lua try 环境下执行 vim.cmd 的异常行为不同。
    for _, cmd in ipairs({ "w", "w!", "silent! write" }) do
      api.nvim_feedkeys(vim.keycode(":" .. cmd .. "<CR>"), "nx", false)
      assert(vim.deep_equal(vim.fn.readfile(path), disk), cmd .. " overwrote external version")
    end
    vim.cmd("write! " .. vim.fn.fnameescape(copy))
    assert(vim.fn.readfile(copy)[1] == "local change", "cannot save a separate copy")
    vim.cmd("edit!")
    assert(vim.deep_equal(api.nvim_buf_get_lines(buf, 0, -1, false), disk), "edit! recovery failed")
    vim.cmd.write()
  end
  vim.fn.writefile({ "clean refresh" }, path)
  codex.refresh()
  assert(api.nvim_get_current_line() == "clean refresh", "normal refresh failed")
  vim.cmd.write()
end
local ok, err = xpcall(test, debug.traceback)
vim.cmd("bwipeout!")
vim.fn.delete(dir, "rf")
assert(ok, err)
print("Reload guard: passed")
