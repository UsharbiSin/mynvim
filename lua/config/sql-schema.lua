-- 单表查询与其结构读取并行。结构读取失败时交回 Grip 的原有元数据路径。
local M = {}

local function schema_sql(tbl)
  local sql = require("dadbod-grip.sql")
  local schema, name = sql.split_table_name(tbl, "")
  return ([[
SELECT c.COLUMN_NAME, c.COLUMN_TYPE, c.IS_NULLABLE, COALESCE(c.COLUMN_DEFAULT, ''),
       c.COLUMN_KEY, COALESCE(k.ORDINAL_POSITION, 0) AS grip_pk_position
FROM information_schema.COLUMNS c
LEFT JOIN information_schema.KEY_COLUMN_USAGE k
  ON k.TABLE_SCHEMA = c.TABLE_SCHEMA AND k.TABLE_NAME = c.TABLE_NAME
 AND k.COLUMN_NAME = c.COLUMN_NAME AND k.CONSTRAINT_NAME = 'PRIMARY'
WHERE c.TABLE_SCHEMA = %s AND c.TABLE_NAME = %s
ORDER BY c.ORDINAL_POSITION]]):format(schema == "" and "DATABASE()" or sql.quote_value(schema), sql.quote_value(name))
end

local function decode(result, tbl, url)
  if not result or #result.rows == 0 or #result.columns ~= 6 then return end
  local normalize = require("dadbod-grip.adapters.mysql")._normalize_column_type or tostring
  local labels = { PRI = "PRIMARY KEY", UNI = "UNIQUE", MUL = "INDEX" }
  local info, keys, count = {}, {}, 0
  for _, row in ipairs(result.rows) do
    local pos = tonumber(row[6])
    if not pos or not row[1] or row[1] == "" or not row[2] then return end
    if pos > 0 then
      if pos > #result.rows or keys[pos] or row[5] ~= "PRI" then return end
      keys[pos], count = row[1], count + 1
    elseif row[5] == "PRI" then
      return
    end
    info[#info + 1] = {
      column_name = row[1], data_type = normalize(row[2]), is_nullable = row[3],
      column_default = row[4], constraints = labels[row[5]] or "",
    }
  end
  for i = 1, count do if not keys[i] then return end end
  return { tbl = tbl, url = url, keys = keys, columns = info, at = vim.uv.hrtime() }
end

function M.recent(session, tbl, url)
  local state = session and session.state
  return state and tbl and state.table_name == tbl and state.url == url
    and session._sql_keys_at and vim.uv.hrtime() - session._sql_keys_at < 30e9
end

function M.query(sql, url, tbl, callback)
  local query = require("config.sql-query-async").query
  if not tbl then return query(sql, url, callback) end
  local view = require("dadbod-grip.view")
  local win = view._sessions[vim.api.nvim_get_current_buf()] and vim.api.nvim_get_current_win() or view.find_content_win()
  local session = win and view._sessions[vim.api.nvim_win_get_buf(win)]
  if M.recent(session, tbl, url) and session.state.pks and #session.state.pks > 0 then
    return query(sql, url, callback)
  end

  local metadata, ready, schema, pending, stopped
  local function deliver(result, err, report)
    if stopped then return end
    if not result then
      stopped = true
      if metadata then metadata.cancel() end
    elseif not ready then
      pending = { result, err, report }
      return
    else
      stopped = true
      result._sql_schema = schema
    end
    callback(result, err, report)
  end
  local main, err = query(sql, url, deliver)
  if not main then return nil, err end
  metadata = query(schema_sql(tbl), url, function(result, _, report)
    if stopped then return end
    ready = true
    local valid, decoded = pcall(decode, result, tbl, url)
    schema = valid and decoded or nil
    if schema then schema.elapsed_ms = report and report.elapsed_ms end
    if pending then deliver(unpack(pending, 1, 3)) end
  end)
  if not metadata then ready = true end
  return { cancel = function()
    stopped = true
    main.cancel()
    if metadata then metadata.cancel() end
  end }
end

return M
