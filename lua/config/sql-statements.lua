local M = {}

-- Recognize this one MySQL command without accepting arbitrary SHOW statements
-- or executable comments. Used by both execution and the SQLFluff workaround.
function M.is_processlist(sql)
  if type(sql) ~= "string" or sql:find("%z") then return false end

  local tokens, index = {}, 1
  while index <= #sql do
    local char = sql:sub(index, index)
    local pair = sql:sub(index, index + 1)
    if char:match("%s") then
      index = index + 1
    elseif char == "#"
        or (pair == "--" and sql:sub(index + 2, index + 2):match("[%s%c]")) then
      local newline = sql:find("\n", index, true)
      local carriage_return = sql:find("\r", index, true)
      -- A bare CR may terminate a MySQL comment. Do not absorb later SQL;
      -- accept CRLF, but leave ambiguous lone-CR input to the normal path.
      if carriage_return and (not newline or carriage_return < newline - 1) then
        return false
      end
      index = (newline or #sql) + 1
    elseif pair == "/*" then
      local marker = sql:sub(index + 2, index + 3):upper()
      if marker:sub(1, 1) == "!" or marker:sub(1, 1) == "+" or marker == "M!" then
        return false
      end
      local closing = sql:find("*/", index + 2, true)
      local nested = sql:find("/*", index + 2, true)
      if not closing or (nested and nested < closing) then return false end
      index = closing + 2
    elseif char == ";" then
      tokens[#tokens + 1] = char
      index = index + 1
    elseif char:match("[A-Za-z]") then
      local word = sql:sub(index):match("^[A-Za-z]+")
      tokens[#tokens + 1] = word:upper()
      index = index + #word
    else
      return false
    end
  end

  if tokens[#tokens] == ";" then table.remove(tokens) end
  return (#tokens == 2 and tokens[1] == "SHOW" and tokens[2] == "PROCESSLIST")
    or (#tokens == 3 and tokens[1] == "SHOW" and tokens[2] == "FULL" and tokens[3] == "PROCESSLIST")
end

-- 只把单条 MySQL 查询交给异步通道。字符串/注释内的分号不是语句边界。
-- 与适配器的 ANSI_QUOTES,NO_BACKSLASH_ESCAPES 会话语义一致。
function M.is_single_mysql_query(sql)
  if type(sql) ~= "string" or sql:find("%z") then return false end
  local first = sql:match("^%s*(%a+)")
  if not first or (first:upper() ~= "SELECT" and first:upper() ~= "WITH") then return false end
  local pos, ended = 1, false
  while pos <= #sql do
    local c, pair = sql:sub(pos, pos), sql:sub(pos, pos + 1)
    if c:match("%s") then
      pos = pos + 1
    elseif c == "#" or (pair == "--" and sql:sub(pos + 2, pos + 2):match("[%s%c]")) then
      local newline = sql:find("\n", pos + 1, true)
      local carriage_return = sql:find("\r", pos + 1, true)
      if carriage_return and (not newline or carriage_return < newline - 1) then return false end
      pos = (newline or #sql) + 1
    elseif pair == "/*" then
      if sql:sub(pos + 2, pos + 2) == "!" or sql:sub(pos + 2, pos + 3):upper() == "M!" then return false end
      local close = sql:find("*/", pos + 2, true)
      local nested = sql:find("/*", pos + 2, true)
      if not close or (nested and nested < close) then return false end
      pos = close + 2
    elseif ended or c == "\\" then
      -- mysql 客户端的 \g/\G 等命令也能提交语句，不能视为普通 SQL 字符。
      return false
    elseif c == "'" or c == '"' or c == string.char(96) then
      local quote, closed = c, false
      pos = pos + 1
      while pos <= #sql do
        if sql:sub(pos, pos) == quote then
          if sql:sub(pos + 1, pos + 1) == quote then pos = pos + 2
          else pos, closed = pos + 1, true; break end
        else pos = pos + 1 end
      end
      if not closed then return false end
    elseif c == ";" then
      ended, pos = true, pos + 1
    else
      pos = pos + 1
    end
  end
  return true
end

return M
