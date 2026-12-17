-- Compare the accelerated grid layout with the installed Grip implementation.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:append(vim.env.DADBOD_GRIP_DIR or vim.fn.stdpath("data") .. "/lazy/dadbod-grip.nvim")
local ui = require("dadbod-grip.ui")
local original = ui.truncate_display
local speed = require("config.sql-grid-speed")
speed.install()
local checks = 0
for _, ambi in ipairs({ "single", "double" }) do
  vim.o.ambiwidth = ambi
  speed.render(function()
    for _, text in ipairs({
      "ASCII text", "中文测试567890", "中文字符串长长长长长", "中文\t1234567890",
      "ábćd́测试", "́123456", "😀🎵🌍abc", "👨‍👩‍👧‍👦中文", "中文\n换行", "abc\128def", "a\255中文",
    }) do
      for width = 0, 20 do
        local expected, cells = original(text, width)
        for _ = 1, 2 do
          local actual, used = ui.truncate_display(text, width)
          assert(expected == actual and used == cells, vim.inspect({ text, width, expected, actual }))
          checks = checks + 1
        end
      end
    end
  end)
end
print(("PASS: %d grid display-width comparisons"):format(checks))
