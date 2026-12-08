-- nvim --headless -u NONE -i NONE -n -l tests/markdown-links.lua
local test_path = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
local repo = vim.fs.dirname(vim.fs.dirname(test_path))
vim.opt.runtimepath:prepend(repo)
vim.opt.runtimepath:append(vim.fs.joinpath(repo, "after"))
vim.cmd("filetype plugin on")

local dir = vim.fs.normalize(vim.fn.tempname())
local index = vim.fs.joinpath(dir, "index.md")
local other = vim.fs.joinpath(dir, "Other Page.md")

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end

local function expect_position(path, row, col)
  local actual = vim.api.nvim_win_get_cursor(0)
  assert(vim.fs.normalize(vim.api.nvim_buf_get_name(0)) == path, "expected to be in " .. path)
  assert(actual[1] == row and (col == nil or actual[2] == col),
    ("expected row %d, col %s; got %s"):format(row, tostring(col), vim.inspect(actual)))
end

local function run()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({
    "[目录](#中文标题)",
    "[另一页](Other%20Page.md#section)",
    "ordinary text",
    "  next line",
    "`[代码](#中文标题)`",
    "after code",
    "## 中文标题",
    "[手册][Ref]",
    "[[#重复标题-1|第二节]]",
    "\\[[#中文标题]]",
    "## 重复标题",
    "## 重复标题",
    "[使用说明](#使用说明foo_bar)",
    "## **使用说明**foo_bar",
    "[显式锚点](#lesson-01)",
    '<a id="lesson-01"></a>',
    "",
    "[ref]: #中文标题",
  }, index)
  vim.fn.writefile({ "# Other page", "", "## Section" }, other)
  vim.cmd.edit(vim.fn.fnameescape(index))
  assert(vim.bo.filetype == "markdown")
  vim.api.nvim_win_set_cursor(0, { 1, 1 })
  press("<CR>")
  expect_position(index, 7)
  press("<C-o>")
  expect_position(index, 1, 1)

  vim.api.nvim_win_set_cursor(0, { 3, 3 })
  press("<CR>")
  expect_position(index, 4, 2)
  vim.api.nvim_win_set_cursor(0, { 5, 2 })
  press("<CR>")
  expect_position(index, 6, 0)

  for _, jump in ipairs({ {8, 7}, {9, 12}, {10, 11}, {13, 14}, {15, 16} }) do
    vim.api.nvim_win_set_cursor(0, { jump[1], 2 })
    press("<CR>")
    expect_position(index, jump[2])
  end

  vim.api.nvim_win_set_cursor(0, { 2, 1 })
  press("<CR>")
  expect_position(other, 3)
  vim.bo.filetype = "text"
  assert(vim.fn.maparg("<CR>", "n", false, true).buffer ~= 1,
    "Markdown Enter mapping survived changing filetype to text")
end

local ok, err = xpcall(run, debug.traceback)
vim.fn.delete(dir, "rf")
assert(ok, err)
print("Markdown link navigation passed")
