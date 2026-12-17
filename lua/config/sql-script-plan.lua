-- 识别 MySQL 脚本的语句边界。原文整体交给客户端，不按分号拼接或重写 SQL。
local M = {}

local function scan(sql)
  local list, words, i, depth = {}, {}, 1, 0
  local function finish()
    if #words > 0 then list[#list + 1], words = words, {} end
  end
  while i <= #sql do
    local c, pair = sql:sub(i, i), sql:sub(i, i + 1)
    if c:match("%s") then
      i = i + 1
    elseif c == "#" or (pair == "--" and sql:sub(i + 2, i + 2):match("[%s%c]")) then
      i = sql:find("\n", i, true) or #sql + 1
    elseif pair == "/*" then
      local stop = sql:find("*/", i + 2, true)
      if not stop or sql:sub(i + 2, i + 2) == "!" or sql:sub(i + 2, i + 3):upper() == "M!" then
        return list, "脚本不支持可执行注释或未闭合的注释"
      end
      i = stop + 2
    elseif c == "'" or c == '"' or c == "`" then
      local start = i
      repeat
        local stop = sql:find(c, i + 1, true)
        if not stop then return list, "引号未闭合" end
        i = stop + 1
        if sql:sub(i, i) ~= c then break end
      until false
      if depth == 0 then words[#words + 1] = sql:sub(start, i - 1) end
    elseif c == ";" then
      if depth ~= 0 then return list, "分号前括号未闭合" end
      finish()
      i = i + 1
    elseif c == "\\" then
      return list, "请使用普通 SQL，脚本不接受客户端反斜杠命令"
    elseif c == "(" or c == ")" then
      depth = depth + (c == "(" and 1 or -1)
      if depth < 0 then return list, "括号不匹配" end
      i = i + 1
    else
      local word = sql:match("^[%w_$\128-\255]+", i) or c
      if depth == 0 then words[#words + 1] = word:upper() end
      i = i + #word
    end
  end
  if depth ~= 0 then return list, "括号未闭合" end
  finish()
  return list
end

local reads = { SELECT = true, SHOW = true, DESCRIBE = true, DESC = true }
local writes = { INSERT = true, UPDATE = true, DELETE = true, REPLACE = true, WITH = true }
local function temporary(w)
  return (w[1] == "CREATE" or w[1] == "DROP") and w[2] == "TEMPORARY" and w[3] == "TABLE"
end

function M.classify(sql, active)
  local list, err = scan(sql)
  local first = list[1] or {}
  local k = first[1]
  if not active and #list <= 1 and not err and not temporary(first)
      and k ~= "SET" and k ~= "START" and k ~= "BEGIN" and k ~= "COMMIT"
      and k ~= "ROLLBACK" and k ~= "SAVEPOINT" and k ~= "RELEASE" then
    return nil
  end
  if err then return nil, err end
  if sql:find("%z") or sql:gsub("\r\n", ""):find("\r") then return nil, "脚本包含非法控制字符" end
  if #list == 0 then return nil, "没有可执行语句" end
  local plan = { count = #list }
  local permanent_write, temps = false, {}
  for n, w in ipairs(list) do
    local op = w[1]
    if op == "COMMIT" or (op == "ROLLBACK" and w[2] ~= "TO") then
      if n ~= #list or (#w > 1 and not (#w == 2 and w[2] == "WORK")) then
        return nil, "COMMIT 或 ROLLBACK 请放在最后，或单独执行"
      end
      plan.finish = op
    elseif op == "START" or op == "BEGIN" then
      if plan.begin or permanent_write or not ((op == "START" and #w == 2 and w[2] == "TRANSACTION")
          or (op == "BEGIN" and #w == 1)) then
        return nil, "请在正式写入前只使用一次 START TRANSACTION，避免隐式提交"
      end
      plan.begin = true
    elseif op == "SET" then
      for j, token in ipairs(w) do
        if (j == 1 or token == ",") and (w[j + 1] ~= "@" or w[j + 2] == "@") then
          return nil, "脚本仅支持 SET @变量，事务和连接选项由会话管理"
        end
      end
    elseif temporary(w) then
      if op == "DROP" then
        temps = {}
      elseif w[4] and w[4] ~= "IF" and w[5] ~= "." then
        temps[w[4]] = true
      end
      plan.temporary = true
    elseif writes[op] then
      plan.write = true
      if not (op == "INSERT" and w[2] == "INTO" and temps[w[3]] and w[4] ~= ".") then
        permanent_write = true
      end
    elseif op == "SAVEPOINT" or op == "RELEASE" or op == "ROLLBACK" then
      plan.savepoint = true
    elseif not reads[op] then
      return nil, ("第 %d 条语句不适合事务脚本。请单独执行普通 DDL 或客户端命令"):format(n)
    end
  end
  return plan
end

return M
