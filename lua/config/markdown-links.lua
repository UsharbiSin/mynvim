local M = {}
local ts = vim.treesitter

local definitions = ts.query.parse('markdown', [[
  (link_reference_definition (link_label) @label (link_destination) @url)
]])

local function label_key(text)
  return vim.fn.tolower((vim.trim(text):gsub('%s+', ' ')))
end

local function reference_url(parser, label)
  local root = parser:parse()[1]:root()
  label = label_key(label)
  for _, match in definitions:iter_matches(root, 0) do
    local key = ts.get_node_text(match[1][1], 0):sub(2, -2)
    if label_key(key) == label then
      return ts.get_node_text(match[2][1], 0)
    end
  end
end

local function link_at_cursor()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local range = { row - 1, col, row - 1, col + 1 }
  local parser = ts.get_parser(0, 'markdown')
  parser:parse(range)
  -- 只检查正文的内联语法树，围栏代码里的链接示例不能跳转。
  local inline = parser:children().markdown_inline
  local node = inline and inline:named_node_for_range(range)
  if not node then return end

  local label, literal
  while node do
    if node:type() == 'inline_link' then
      for child in node:iter_children() do
        if child:type() == 'link_destination' then
          return ts.get_node_text(child, 0)
        end
      end
    elseif node:type() == 'full_reference_link' then
      label = ts.get_node_text(node:named_child(1), 0):sub(2, -2)
    elseif node:type() == 'collapsed_reference_link' or node:type() == 'shortcut_link' then
      label = ts.get_node_text(node:named_child(0), 0)
    end
    literal = literal or node:type() == 'code_span' or node:type() == 'backslash_escape'
    node = node:parent()
  end

  if not literal then
    local line = vim.api.nvim_get_current_line()
    for first, target, last in line:gmatch('()%[%[([^%[%]]+)%]%]()') do
      if first <= col + 1 and col + 1 < last then
        local escapes = line:sub(1, first - 1):match('(\\*)$')
        if #escapes % 2 == 1 then return end
        return vim.trim(target:match('^[^|]+') or ''), true
      end
    end
  end
  if label then return reference_url(parser, label) end
end

local hidden_markup = ts.query.parse('markdown_inline', [[
  [(emphasis_delimiter) (link_destination) (link_title) (link_label) (html_tag)] @hidden
]])

local function heading_slug(title)
  local chars = {}
  title = vim.trim((title:gsub('%s+#+%s*$', '')))
  if title:find('[_%[<]') then
    local root = ts.get_string_parser(title, 'markdown_inline'):parse()[1]:root()
    local parts, offset = {}, 0
    for _, node in hidden_markup:iter_captures(root, title) do
      local _, _, first = node:start()
      local _, _, last = node:end_()
      table.insert(parts, title:sub(offset + 1, first))
      offset = last
    end
    title = table.concat(parts) .. title:sub(offset + 1)
  end
  for _, ch in ipairs(vim.fn.split(vim.fn.tolower(title), [[\zs]])) do
    local class = vim.fn.charclass(ch)
    if ch == ' ' then
      table.insert(chars, '-')
    elseif ch == '-' or class == 2 or class > 3 then
      table.insert(chars, ch)
    end
  end
  return table.concat(chars)
end

local anchors = ts.query.parse('markdown', [[
  [(atx_heading heading_content: (_) @heading)
   (setext_heading heading_content: (_) @heading)]
  ([(inline) (html_block)] @html (#lua-match? @html "<[aA]%s"))
]])

local anchor_tags = ts.query.parse('markdown_inline', [[
  ((html_tag) @tag (#lua-match? @tag "^<[aA]%s"))
]])

local function anchor_row(fragment)
  local used = {}
  local root = ts.get_parser(0, 'markdown'):parse()[1]:root()
  for id, node in anchors:iter_captures(root, 0) do
    local text = ts.get_node_text(node, 0)
    if anchors.captures[id] == 'heading' then
      local base = heading_slug(text)
      local slug, suffix = base, 0
      while used[slug] do
        suffix = suffix + 1
        slug = base .. '-' .. suffix
      end
      used[slug] = true
      if slug == fragment or vim.trim(text) == fragment then return node:start() + 1 end
    else
      local inline = ts.get_string_parser(text, 'markdown_inline'):parse()[1]:root()
      for _, tag in anchor_tags:iter_captures(inline, text) do
        for name, _, value in ts.get_node_text(tag, text):gmatch('([%w:-]+)%s*=%s*(["\'])(.-)%2') do
          if (name:lower() == 'id' or name:lower() == 'name') and value == fragment then
            return node:start() + tag:start() + 1
          end
        end
      end
    end
  end
end

function M.follow()
  local link, wiki = link_at_cursor()
  if not link then
    vim.cmd.normal({ args = { vim.v.count1 .. '+' }, bang = true })
    return
  end
  if not wiki then
    link = link:gsub('^<(.*)>$', '%1'):gsub('\\(%p)', '%1')
  end
  if link:match('^https?://') or link:match('^mailto:') then
    vim.ui.open(link)
    return
  end

  local path, fragment = link:match('^([^#]*)#?(.*)$')
  if path ~= '' then
    path = vim.fs.normalize(vim.uri_decode(path), { expand_env = false })
    if vim.fn.isabsolutepath(path) == 0 then
      path = vim.fs.joinpath(vim.fn.expand('%:p:h'), path)
    end
    if wiki and vim.fn.filereadable(path) == 0 then path = path .. '.md' end
    if vim.fn.filereadable(path) == 0 then
      vim.notify('找不到链接文件：' .. path, vim.log.levels.WARN)
      return
    end
    vim.api.nvim_cmd({ cmd = 'edit', args = { path }, magic = { file = false, bar = false } }, {})
  end

  if fragment ~= '' then
    fragment = vim.uri_decode(fragment)
    local row = anchor_row(fragment)
    if not row then
      vim.notify('找不到 Markdown 锚点：#' .. fragment, vim.log.levels.WARN)
      return
    end
    if path == '' then vim.cmd("normal! m'") end
    vim.api.nvim_win_set_cursor(0, { row, 0 })
    vim.cmd('normal! zv')
  end
end

return M
