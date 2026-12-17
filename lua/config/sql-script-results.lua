-- mysql --html 为每个结果（包括零行）输出一张表。只解析客户端的固定格式，
-- 不执行 HTML，不在用户语句之间插入分隔查询，避免改写 ROW_COUNT()。
local M = {}
local entities = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }
local function decode(value)
  return (value:gsub("&(%a+);", entities):gsub("\r\n", "\n"):gsub("\r", "↵")
    :gsub("\n", "↵"):gsub("\t", "⇥"))
end

local function parse_table(raw, limits, stats)
  local columns, rows, seen = {}, {}, {}
  local start = raw:match("^%s*<[Tt][Aa][Bb][Ll][Ee][^>]*>()")
  if not start then return nil, "无法识别 MySQL 结果集开头" end
  local header = true
  while true do
    start = raw:match("^%s*()", start)
    if raw:sub(start, start + 7):upper() == "</TABLE>" then break end
    start = raw:match("^<[Tt][Rr]>%s*()", start)
    if not start then return nil, "MySQL 表格行格式异常" end
    local row = {}
    local tag = header and "TH" or "TD"
    while raw:sub(start, start + 3):upper() == "<" .. tag .. ">" do
      local stop = raw:find("</", start + 4, true)
      if not stop or raw:sub(stop + 2, stop + 4):upper() ~= tag .. ">" then
        return nil, "MySQL 单元格格式异常"
      end
      if #row >= limits.max_columns then return nil, "脚本结果超过列数上限" end
      local value = decode(raw:sub(start + 4, stop - 1))
      if header then
        -- Grip 按列名索引，重名列必须消歧，否则会把后一列的值显示两次。
        local base = value:match("^%s*$") and ("列" .. (#row + 1)) or value
        local n = 1
        value = base
        while seen[value] do n = n + 1; value = base .. " (" .. n .. ")" end
        seen[value] = true
      end
      row[#row + 1] = value
      start = raw:match("^%s*()", stop + 5)
    end
    start = raw:match("^</[Tt][Rr]>()", start)
    if not start or #row == 0 or (not header and #row ~= #columns) then
      return nil, "MySQL 表格的列数与表头不一致"
    end
    if header then columns, header = row, false else rows[#rows + 1] = row end
    if columns[1] ~= stats.marker then
      stats.rows, stats.cells = stats.rows + 1, stats.cells + #row
      if stats.rows > limits.max_rows or stats.cells > limits.max_cells then
        return nil, "脚本结果超过行或单元格上限"
      end
    end
  end
  if header then return nil, "MySQL 结果集缺少列名" end
  return { columns = columns, rows = rows, readonly = true }
end

function M.decoder(marker, limits)
  local stats = { marker = marker, bytes = 0, cells = 0, rows = 0 }
  local pages, parts, tail = {}, {}, ""
  return function(chunk)
    stats.bytes = stats.bytes + #chunk
    if stats.bytes > limits.max_bytes then return nil, "脚本结果超过字节上限" end
    -- 只保留可能被截断的结束标签，长字段跨包时避免反复扫描前缀。
    local data, first = tail .. chunk, 1
    while true do
      local _, last = data:find("</[Tt][Aa][Bb][Ll][Ee]>", first)
      if not last then
        local keep = math.max(first, #data - 6)
        if keep > first then parts[#parts + 1] = data:sub(first, keep - 1) end
        tail = data:sub(keep)
        return
      end
      parts[#parts + 1] = data:sub(first, last)
      local page, err = parse_table(table.concat(parts), limits, stats)
      if not page then return nil, err end
      parts, first = {}, last + 1
      if page.columns[1] == marker then
        if #page.columns ~= 1 or #page.rows ~= 1 or not page.rows[1][1]:match("^%d+$")
            or data:find("%S", first) then return nil, "MySQL 会话标识异常" end
        return pages, nil, page.rows[1][1]
      end
      pages[#pages + 1] = page
    end
  end
end

return M
