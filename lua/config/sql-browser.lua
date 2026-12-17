local M = {}

local metadata = require("config.sql-metadata")
local namespace = vim.api.nvim_create_namespace("SqlCommentBrowser")
local filter_join_namespace = vim.api.nvim_create_namespace("SqlFilterJoin")
local result_query_namespace = vim.api.nvim_create_namespace("SqlResultQuery")
local result_column_orders = {}
local result_cleanup_registered = {}
local result_filter_join_modes = {}
local export_in_progress = {}
local state = {
  bufnr = nil,
  winid = nil,
  source_win = nil,
  url = nil,
  connection_name = nil,
  tables = {},
  visible = {},
  nodes = {},
  expanded = {},
  filter = "",
}

local function merge_column_order(saved, current)
  local available = {}
  for _, column in ipairs(current or {}) do
    available[column] = true
  end

  local ordered = {}
  for _, column in ipairs(saved or {}) do
    if available[column] then
      table.insert(ordered, column)
      available[column] = nil
    end
  end
  for _, column in ipairs(current or {}) do
    if available[column] then
      table.insert(ordered, column)
      available[column] = nil
    end
  end
  return ordered
end

local function reorder_result_state(state, desired_order)
  local current = state.columns or {}
  local ordered = merge_column_order(desired_order, current)

  -- 当前字段名对应当前 rows 中的物理位置。
  local source_index = {}
  for index, column in ipairs(current) do
    source_index[column] = index
  end

  -- columns 改顺序时，rows 必须按完全相同的顺序一起重排。
  local rows = {}
  for row_index, row in ipairs(state.rows or {}) do
    local reordered_row = {}
    for column_index, column in ipairs(ordered) do
      reordered_row[column_index] = row[source_index[column]]
    end
    rows[row_index] = reordered_row
  end

  -- 不原地修改 dadbod-grip 的 columns/rows。
  -- 新建 state，并保留 changes/deleted/inserted 等其它状态。
  local next_state = {}
  for key, value in pairs(state) do
    next_state[key] = value
  end

  next_state.columns = ordered
  next_state.rows = rows

  return next_state
end

local function restore_result_column_order(bufnr, view)
  local saved = result_column_orders[bufnr]
  local session = view._sessions[bufnr]
  if not saved or not session or not session.state then return end

  local next_state = reorder_result_state(session.state, saved)
  view.render(bufnr, next_state)
end

local function install_local_sort_support()
  local data = require("dadbod-grip.data")
  if data._sql_browser_local_sort_support then return end

  local original_get_ordered_rows = data.get_ordered_rows
  data._sql_browser_original_get_ordered_rows = original_get_ordered_rows
  data.get_ordered_rows = function(result_state)
    local local_order = result_state and result_state._sql_browser_order
    if not local_order then return original_get_ordered_rows(result_state) end

    -- 本地排序只保存行索引，不改写 Dadbod Grip 的原始 rows。
    -- 若排序后又插入了新行，把新行补到末尾，避免它从结果表消失。
    local base_order = original_get_ordered_rows(result_state)
    local available = {}
    for _, row_index in ipairs(base_order) do available[row_index] = true end

    local order = {}
    for _, row_index in ipairs(local_order) do
      if available[row_index] then
        order[#order + 1] = row_index
        available[row_index] = nil
      end
    end
    for _, row_index in ipairs(base_order) do
      if available[row_index] then order[#order + 1] = row_index end
    end
    return order
  end
  data._sql_browser_local_sort_support = true
end

local function compare_result_values(left, right)
  if left == right then return 0 end
  if left == nil then return -1 end
  if right == nil then return 1 end

  local left_number = tonumber(left)
  local right_number = tonumber(right)
  if left_number and right_number then
    if left_number < right_number then return -1 end
    if left_number > right_number then return 1 end
    return 0
  end

  local left_text = tostring(left)
  local right_text = tostring(right)
  if left_text < right_text then return -1 end
  if left_text > right_text then return 1 end
  return 0
end

local function sorted_result_order(result_state, sorts)
  if not sorts or #sorts == 0 then return nil end

  local data = require("dadbod-grip.data")
  local get_base_order = data._sql_browser_original_get_ordered_rows or data.get_ordered_rows
  local order = get_base_order(result_state)
  local original_position = {}
  for index, row_index in ipairs(order) do original_position[row_index] = index end

  table.sort(order, function(left_row, right_row)
    for _, sort in ipairs(sorts) do
      local comparison = compare_result_values(
        data.effective_value(result_state, left_row, sort.column),
        data.effective_value(result_state, right_row, sort.column)
      )
      if comparison ~= 0 then
        if sort.dir == "DESC" then return comparison > 0 end
        return comparison < 0
      end
    end
    return original_position[left_row] < original_position[right_row]
  end)
  return order
end

local function apply_local_result_sort(bufnr, view, spec)
  local session = view._sessions[bufnr]
  if not session or not session.state or not spec then return false end

  local next_state = {}
  for key, value in pairs(session.state) do next_state[key] = value end
  next_state._sql_browser_order = sorted_result_order(next_state, spec.sorts or {})

  session.query_spec = vim.deepcopy(spec)
  session._sql_browser_local_sort = #(spec.sorts or {}) > 0
  view.render(bufnr, next_state)
  return true
end

local function differs_only_by_sort(current_spec, next_spec)
  if not current_spec or not next_spec then return false end
  if vim.deep_equal(current_spec.sorts or {}, next_spec.sorts or {}) then return false end

  local current = vim.deepcopy(current_spec)
  local next_value = vim.deepcopy(next_spec)
  current.sorts, next_value.sorts = nil, nil
  -- Dadbod Grip 的排序操作会顺手回到第 1 页；本地排序不换页。
  current.page, next_value.page = nil, nil
  return vim.deep_equal(current, next_value)
end

local function wrap_result_requery(bufnr, view)
  local session = view._sessions[bufnr]
  if not session or not session.on_requery or session._sql_browser_requery_wrapped then return end

  local original_on_requery = session.on_requery
  session._sql_browser_requery_wrapped = true
  session.on_requery = require("config.sql-result-guard").wrap_refresh(bufnr, "on_requery", function(target_bufnr, next_spec)
    local current = view._sessions[target_bufnr]
    if not current then return end

    if current.query_spec
        and current.query_spec.is_raw
        and differs_only_by_sort(current.query_spec, next_spec) then
      local local_spec = vim.deepcopy(next_spec)
      local_spec.page = current.query_spec and current.query_spec.page or local_spec.page
      apply_local_result_sort(target_bufnr, view, local_spec)
      return
    end

    if not current._sql_browser_local_sort or not (current.query_spec and current.query_spec.is_raw) then
      original_on_requery(target_bufnr, next_spec)
      return
    end

    -- <leader>sr 的原始 SQL 结果是完整结果集，因此筛选/翻页刷新后
    -- 排序仍只在当前完整结果集本地执行。
    -- 因此数据库查询去掉 ORDER BY，查询完成后再对新结果重排。
    local previous_state = current.state
    local previous_spec = vim.deepcopy(current.query_spec)
    local previous_sql = current.query_sql
    local previous_total_rows = current.total_rows

    local database_spec = vim.deepcopy(next_spec)
    database_spec.sorts = {}
    original_on_requery(target_bufnr, database_spec)

    local refreshed = view._sessions[target_bufnr]
    if not refreshed then return end
    if refreshed.state == previous_state then
      refreshed.query_spec = previous_spec
      refreshed.query_sql = previous_sql
      refreshed.total_rows = previous_total_rows
      return
    end

    local local_spec = vim.deepcopy(next_spec)
    if refreshed.query_spec then local_spec.page = refreshed.query_spec.page end
    apply_local_result_sort(target_bufnr, view, local_spec)
  end)
end

local function valid_win(winid)
  return winid and vim.api.nvim_win_is_valid(winid)
end

local function current_node()
  return state.nodes[vim.api.nvim_win_get_cursor(0)[1]]
end

local function close()
  if valid_win(state.winid) then
    vim.api.nvim_win_close(state.winid, true)
  end
  state.bufnr, state.winid = nil, nil
end

local function render()
  if not state.bufnr or not vim.api.nvim_buf_is_valid(state.bufnr) then
    return
  end

  state.visible = metadata.filter(state.tables, state.filter)
  state.nodes = {}
  local lines = {}
  local comments = {}

  if state.filter ~= "" then
    table.insert(lines, "筛选：" .. state.filter)
    comments[#lines] = "按 F 清除"
  end

  for _, item in ipairs(state.visible) do
    local expanded = state.expanded[item.name]
    local marker = expanded and "▾ " or "▸ "
    table.insert(lines, marker .. item.name)
    state.nodes[#lines] = { kind = "table", value = item }
    comments[#lines] = item.comment ~= "" and item.comment or (item.type == "view" and "视图" or "")

    if expanded then
      for _, column in ipairs(item.columns) do
        table.insert(lines, "    " .. column.name .. "  " .. column.type)
        state.nodes[#lines] = { kind = "column", value = column, parent = item }
        comments[#lines] = column.comment
      end
    end
  end

  if #state.visible == 0 then
    table.insert(lines, "没有匹配的数据表")
  end

  vim.bo[state.bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(state.bufnr, 0, -1, false, lines)
  vim.api.nvim_buf_clear_namespace(state.bufnr, namespace, 0, -1)
  for line, comment in pairs(comments) do
    if comment and comment ~= "" then
      vim.api.nvim_buf_set_extmark(state.bufnr, namespace, line - 1, 0, {
        virt_text = { { "  " .. comment, "Comment" } },
        virt_text_pos = "eol",
      })
    end
  end
  vim.bo[state.bufnr].modifiable = false
end

local function show_node_comment()
  local node = current_node()
  if not node then
    return
  end
  local item = node.kind == "table" and node.value or node.parent
  local lines = {
    "# " .. item.name,
    item.comment ~= "" and item.comment or "（无表注释）",
    "",
  }
  for _, column in ipairs(item.columns) do
    local comment = column.comment ~= "" and column.comment or "（无注释）"
    table.insert(lines, ("- `%s` · %s：%s"):format(column.name, column.type, comment))
  end
  vim.lsp.util.open_floating_preview(lines, "markdown", { border = "rounded" })
end

local function open_table(item)
  if valid_win(state.source_win) then
    vim.api.nvim_set_current_win(state.source_win)
  end
  require("dadbod-grip").open(item.name, state.url)
end

local function set_keymaps()
  local opts = { buffer = state.bufnr, silent = true }
  vim.keymap.set("n", "q", close, opts)
  vim.keymap.set("n", "<Esc>", close, opts)
  vim.keymap.set("n", "<CR>", function()
    local node = current_node()
    if not node then return end
    open_table(node.kind == "table" and node.value or node.parent)
  end, opts)
  vim.keymap.set("n", "l", function()
    local node = current_node()
    if not node then return end
    local item = node.kind == "table" and node.value or node.parent
    state.expanded[item.name] = true
    render()
  end, opts)
  vim.keymap.set("n", "h", function()
    local node = current_node()
    if not node then return end
    local item = node.kind == "table" and node.value or node.parent
    state.expanded[item.name] = nil
    render()
  end, opts)
  vim.keymap.set("n", "K", show_node_comment, opts)
  vim.keymap.set("n", "/", function()
    vim.ui.input({ prompt = "按表名或中文注释筛选：", default = state.filter }, function(value)
      if value == nil then return end
      state.filter = value
      render()
    end)
  end, opts)
  vim.keymap.set("n", "F", function()
    state.filter = ""
    render()
  end, opts)
  vim.keymap.set("n", "r", function()
    local tables, err = metadata.fetch(state.url, true)
    if not tables then
      vim.notify("SQL 表浏览器：" .. err, vim.log.levels.ERROR)
      return
    end
    state.tables = tables
    render()
  end, opts)
end

local function open_for_connection(connection)
  local tables, err = metadata.fetch(connection.url)
  if not tables then
    vim.notify("SQL 表浏览器：" .. err, vim.log.levels.ERROR)
    return
  end

  state.source_win = vim.api.nvim_get_current_win()
  state.url = connection.url
  state.connection_name = connection.name
  state.tables = tables
  state.filter = ""
  state.expanded = {}

  vim.cmd("topleft 38vnew")
  state.winid = vim.api.nvim_get_current_win()
  state.bufnr = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_name(state.bufnr, "SQL 表与注释 [" .. connection.name .. "]")
  vim.bo[state.bufnr].buftype = "nofile"
  vim.bo[state.bufnr].bufhidden = "wipe"
  vim.bo[state.bufnr].swapfile = false
  vim.bo[state.bufnr].filetype = "sql_metadata"
  vim.wo[state.winid].number = false
  vim.wo[state.winid].relativenumber = false
  vim.wo[state.winid].wrap = false
  set_keymaps()
  render()
end

function M.toggle()
  if valid_win(state.winid) then
    if vim.api.nvim_get_current_win() == state.winid then
      close()
    else
      vim.api.nvim_set_current_win(state.winid)
    end
    return
  end
  require("config.sql-runner").with_connection(open_for_connection)
end

function M.show_result_comments()
  local view = require("dadbod-grip.view")
  local session = view._sessions[vim.api.nvim_get_current_buf()]
  if not session or not session.state then
    vim.notify("当前窗口不是 Dadbod Grip 查询结果", vim.log.levels.WARN)
    return
  end

  local tables, err = metadata.fetch(session.url)
  if not tables then
    vim.notify("SQL 列注释：" .. err, vim.log.levels.ERROR)
    return
  end

  local render_state = session._render
  local columns = render_state
      and (render_state.visible_columns or session.state.columns)
      or session.state.columns
  local cursor = vim.api.nvim_win_get_cursor(0)
  local column = render_state
      and view._resolve_col_at(render_state, columns, cursor[1], cursor[2])
      or nil
  if not column then
    vim.notify("当前光标不在查询结果字段上", vim.log.levels.WARN)
    return
  end

  local comments = metadata.column_comments(
    tables,
    { column },
    session.state.table_name
  )
  local lines = { "# " .. column, "" }
  if #comments == 0 then
    table.insert(lines, "当前字段没有可用的数据库注释。")
  else
    for _, item in ipairs(comments) do
      table.insert(lines, ("- `%s.%s` · `%s`：%s"):format(
        item.table_name,
        item.column_name,
        item.type ~= "" and item.type or "未知类型",
        item.comment
      ))
    end
  end
  vim.lsp.util.open_floating_preview(lines, "markdown", { border = "rounded" })
end

function M.reorder_result_column(direction)
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  if not session or not session.state or not session._render then
    vim.notify("当前窗口不是 Dadbod Grip 查询结果", vim.log.levels.WARN)
    return
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local visible = session._render.visible_columns or session.state.columns
  local column = view._resolve_col_at(session._render, visible, cursor[1], cursor[2])
  if not column then
    vim.notify("请先把光标移到需要调整的列", vim.log.levels.INFO)
    return
  end

  local visible_index
  for index, name in ipairs(visible) do
    if name == column then
      visible_index = index
      break
    end
  end
  local adjacent = visible[visible_index and (visible_index + direction) or 0]
  if not adjacent then
    vim.notify(direction < 0 and "当前列已经在最左侧" or "当前列已经在最右侧", vim.log.levels.INFO)
    return
  end

  local column_index, adjacent_index
  for index, name in ipairs(session.state.columns) do
    if name == column then column_index = index end
    if name == adjacent then adjacent_index = index end
  end
  if not column_index or not adjacent_index then return end

  local next_order = vim.deepcopy(session.state.columns)

  next_order[column_index], next_order[adjacent_index] =
      next_order[adjacent_index], next_order[column_index]

  local next_state = reorder_result_state(session.state, next_order)

  result_column_orders[bufnr] = vim.deepcopy(next_state.columns)
  view.render(bufnr, next_state)

  local render = session._render
  local positions
  if cursor[1] == 2 then
    positions = render.hdr_byte_positions
  elseif render.type_row_byte_positions and cursor[1] == 3 then
    positions = render.type_row_byte_positions
  elseif cursor[1] >= render.data_start then
    positions = render.byte_positions[cursor[1] - render.data_start + 1]
  end
  local target = positions and positions[column]
  if target then
    vim.api.nvim_win_set_cursor(0, { cursor[1], target.start })
  end
end

local function resize_width(width, delta)
  return math.max(6, math.min(200, (width or 10) + delta))
end

function M.resize_result_column(delta)
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  if not session or not session._render then
    vim.notify("当前窗口没有可调整宽度的结果表", vim.log.levels.WARN)
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local visible = session._render.visible_columns or session.state.columns
  local column = view._resolve_col_at(session._render, visible, cursor[1], cursor[2])
  if not column then
    vim.notify("请先把光标移到需要调整宽度的列", vim.log.levels.INFO)
    return
  end
  session.col_width_overrides = session.col_width_overrides or {}
  local current = session._render.widths and session._render.widths[column]
  session.col_width_overrides[column] = resize_width(
    session.col_width_overrides[column] or current,
    delta
  )
  view.render(bufnr, session.state)
end

M._resize_width = resize_width

local function export_rows(state)
  local data = require("dadbod-grip.data")
  local rows = {}
  for _, row_index in ipairs(data.get_ordered_rows(state)) do
    if not state.deleted[row_index] then
      local row = {}
      for _, column in ipairs(state.columns or {}) do
        local value = data.effective_value(state, row_index, column)
        -- SQL NULL 在 Dadbod Grip 中表示为 nil。Lua 数组写入 nil 会直接
        -- 丢失该位置，导致后续字段左移、导出行列数不一致；导出时保留为空单元格。
        row[#row + 1] = value == nil and "" or value
      end
      rows[#rows + 1] = row
    end
  end
  return rows
end

local function sanitize_export_name(name)
  name = vim.trim(tostring(name or ""))
  name = name:gsub("[<>:\"/\\|%?%*%c]", "_")
  name = name:gsub("[%. ]+$", "")
  return name ~= "" and name or "查询结果"
end

local function export_default_path(session, format)
  local table_name = session.state and session.state.table_name
    or session.query_spec and session.query_spec.table_name
  local source_path = session.opts and session.opts.source_path
  local name = table_name
  if not name and source_path and source_path ~= "" then
    name = vim.fn.fnamemodify(source_path, ":t:r")
  end
  return vim.fs.joinpath(vim.fn.getcwd(), sanitize_export_name(name) .. "." .. format)
end

function M.export_result()
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  if not session or not session.state or #(session.state.columns or {}) == 0 then
    vim.notify("当前窗口没有可导出的查询结果", vim.log.levels.WARN)
    return
  end
  if export_in_progress[bufnr] then
    vim.notify("当前查询结果正在导出，请稍候", vim.log.levels.INFO)
    return
  end

  vim.ui.select({ "xlsx", "csv" }, { prompt = "选择查询结果导出格式：" }, function(format)
    if not format or not vim.api.nvim_buf_is_valid(bufnr) then return end
    local default = export_default_path(session, format)
    vim.ui.input({
      prompt = "导出到：",
      default = default,
      completion = "file",
    }, function(path)
      if not path or vim.trim(path) == "" or not vim.api.nvim_buf_is_valid(bufnr) then return end
      path = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
      if vim.fn.fnamemodify(path, ":e"):lower() ~= format then path = path .. "." .. format end
      if vim.fn.filereadable(path) == 1 then
        local choice = vim.fn.confirm("File already exists. Overwrite it?\n" .. path, "&Overwrite\n&Cancel", 2)
        if choice ~= 1 then return end
      end
      local python
      for _, executable in ipairs(vim.fn.has("win32") == 1 and { "python", "python3" } or { "python3", "python" }) do
        local candidate = vim.fn.exepath(executable)
        if candidate ~= "" then python = candidate; break end
      end
      if not python then
        vim.notify("导出查询结果需要 Python 3", vim.log.levels.ERROR)
        return
      end
      local script = vim.fs.joinpath(vim.fn.stdpath("config"), "scripts", "sql_export.py")
      if view._sessions[bufnr] ~= session or export_in_progress[bufnr] then return end
      local payload = { format = format, path = path, columns = vim.deepcopy(session.state.columns) }
      local spec, sql = session.query_spec
      local paged = spec and not spec._sql_exact and not session.pending_mutation
        and (spec.table_name or (spec.is_raw and spec.base_sql and session.total_rows == nil))
      if paged then
        if require("dadbod-grip.data").has_changes(session.state)
            and vim.fn.confirm("全量导出将读取数据库中的值，不包含暂存修改。继续导出？",
              "&导出\n&取消", 2) ~= 1 then return end
        sql = require("dadbod-grip.query").build_sql(spec, { paginate = false })
        if not (session.url or ""):match("^mysql://") then
          -- 其他适配器仍使用其原有的受保护查询接口。
          local result, err = require("dadbod-grip.db").query(sql, session.url)
          if not result then
            vim.notify("查询结果导出失败：" .. tostring(err), vim.log.levels.ERROR)
            return
          end
          if #result.rows > 0 then
            local ordered = reorder_result_state(result, payload.columns)
            if not vim.deep_equal(ordered.columns, payload.columns) then
              vim.notify("结果列已变化，请刷新后重试", vim.log.levels.ERROR)
              return
            end
            payload.rows = ordered.rows
          else
            payload.rows = {}
          end
          sql = nil
        end
      else
        payload.rows = export_rows(session.state)
      end
      export_in_progress[bufnr] = true
      vim.notify("正在导出全部查询结果……")
      require("config.sql-export").run(python, script, payload, sql, session.url, function(count, err)
        export_in_progress[bufnr] = nil
        if not count then
          vim.notify("查询结果导出失败：" .. tostring(err), vim.log.levels.ERROR)
          return
        end
        vim.notify(("已导出 %d 行到：%s"):format(count, path))
      end)
    end)
  end)
end

M._export_rows = export_rows
M._export_default_path = export_default_path

local function filter_atom(clause)
  clause = tostring(clause or "")
  local upper = clause:upper()
  if upper:find("%f[%a]AND%f[^%a]") or upper:find("%f[%a]OR%f[^%a]") then
    return "(" .. clause .. ")"
  end
  return clause
end

local function joined_where_clause(spec)
  local pinned = {}
  local user = {}
  for _, filter in ipairs((spec and spec.filters) or {}) do
    if filter.pinned then
      pinned[#pinned + 1] = filter
    else
      user[#user + 1] = filter
    end
  end

  local parts = {}
  for _, filter in ipairs(pinned) do
    parts[#parts + 1] = filter_atom(filter.clause)
  end

  local user_expr
  local user_precedence = 3
  if #user > 0 then
    user_expr = filter_atom(user[1].clause)
    for index = 2, #user do
      local join = user[index].join == "OR" and "OR" or "AND"
      local precedence = join == "AND" and 2 or 1
      if user_precedence < precedence then
        user_expr = "(" .. user_expr .. ")"
      end
      user_expr = user_expr .. " " .. join .. " " .. filter_atom(user[index].clause)
      user_precedence = precedence
    end
  end

  if user_expr then
    if #parts > 0 and user_precedence < 2 then
      user_expr = "(" .. user_expr .. ")"
    end
    parts[#parts + 1] = user_expr
  end

  if #parts == 0 then return nil end
  return "WHERE " .. table.concat(parts, " AND ")
end

M._joined_where_clause = joined_where_clause

local function last_plain_match(text, needle)
  local found
  local start = 1
  while true do
    local index = text:find(needle, start, true)
    if not index then return found end
    found = index
    start = index + 1
  end
end

local function inject_where(sql, spec, opts, where)
  if not where then return sql end

  local marker
  if #(spec.sorts or {}) > 0 then
    marker = " ORDER BY "
  elseif not opts or opts.paginate ~= false then
    marker = " LIMIT "
  end

  if not marker then return sql .. " " .. where end

  local index = last_plain_match(sql, marker)
  if not index then return sql .. " " .. where end
  return sql:sub(1, index - 1) .. " " .. where .. sql:sub(index)
end

local function install_query_join_support()
  local query = require("dadbod-grip.query")
  if query._sql_browser_join_support then return end

  local original_build_sql = query.build_sql
  local original_build_count_sql = query.build_count_sql

  query.build_sql = function(spec, opts)
    -- 原 SQL 刷新、清除筛选时不能用上一次的返回行数截断新结果。
    if spec and spec._sql_exact then
      if #spec.filters == 0 and #spec.sorts == 0 then return spec.base_sql end
      opts = vim.tbl_extend("force", {}, opts or {}, { paginate = false })
    end
    if #((spec and spec.filters) or {}) == 0 then
      return original_build_sql(spec, opts)
    end

    local base_spec = vim.deepcopy(spec)
    base_spec.filters = {}
    return inject_where(original_build_sql(base_spec, opts), spec, opts, joined_where_clause(spec))
  end

  query.build_count_sql = function(spec)
    if #((spec and spec.filters) or {}) == 0 then
      return original_build_count_sql(spec)
    end

    local base_spec = vim.deepcopy(spec)
    base_spec.filters = {}
    return original_build_count_sql(base_spec) .. " " .. joined_where_clause(spec)
  end

  query._sql_browser_join_support = true
end

local function filter_block_start(bufnr, filters)
  if #filters == 0 or not vim.api.nvim_buf_is_valid(bufnr) then return nil end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for start = 1, #lines - #filters + 1 do
    local matched = true
    for index, filter in ipairs(filters) do
      if lines[start + index - 1] ~= " ▾ " .. filter.clause then
        matched = false
        break
      end
    end
    if matched then return start end
  end
end

local function filter_index_at_cursor(bufnr, session)
  local filters = session and session.query_spec and session.query_spec.filters or {}
  if #filters == 0 or not vim.startswith(vim.api.nvim_get_current_line(), " ▾ ") then return nil end
  local start = filter_block_start(bufnr, filters)
  if not start then return nil end
  local row = vim.api.nvim_win_get_cursor(0)[1]
  if row < start or row >= start + #filters then return nil end
  return row - start + 1
end

local function annotate_filter_joins(bufnr, view)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  vim.api.nvim_buf_clear_namespace(bufnr, filter_join_namespace, 0, -1)
  local session = view._sessions[bufnr]
  local filters = session and session.query_spec and session.query_spec.filters or {}
  local start = filter_block_start(bufnr, filters)
  if not start then return end

  local seen_user = 0
  for index, filter in ipairs(filters) do
    local join
    if index > 1 then
      if filter.pinned or seen_user == 0 then
        join = "AND"
      else
        join = filter.join == "OR" and "OR" or "AND"
      end
    end
    if not filter.pinned then seen_user = seen_user + 1 end
    if join then
      vim.api.nvim_buf_set_extmark(bufnr, filter_join_namespace, start + index - 2, 5, {
        virt_text = { { join .. " ", "Keyword" } },
        virt_text_pos = "inline",
      })
    end
  end
end

local function mysql_display_identifier_quotes(sql)
  local output = {}
  local index = 1

  while index <= #sql do
    local char = sql:sub(index, index)

    if char == "'" then
      local start = index
      index = index + 1
      while index <= #sql do
        if sql:sub(index, index) == "'" then
          if sql:sub(index + 1, index + 1) == "'" then
            index = index + 2
          else
            index = index + 1
            break
          end
        else
          index = index + 1
        end
      end
      output[#output + 1] = sql:sub(start, index - 1)
    elseif char == '"' then
      local identifier = {}
      index = index + 1
      while index <= #sql do
        local current = sql:sub(index, index)
        if current == '"' then
          if sql:sub(index + 1, index + 1) == '"' then
            identifier[#identifier + 1] = '"'
            index = index + 2
          else
            index = index + 1
            break
          end
        else
          identifier[#identifier + 1] = current
          index = index + 1
        end
      end
      output[#output + 1] = "`" .. table.concat(identifier):gsub("`", "``") .. "`"
    else
      output[#output + 1] = char
      index = index + 1
    end
  end

  return table.concat(output)
end

local function result_display_sql(session)
  local sql = session and session.query_sql
  if not sql then return sql end

  local spec = session.query_spec
  local url = tostring(session.url or ""):lower()
  if spec and spec.is_raw == false and (url:match("^mysql:") or url:match("^mariadb:")) then
    return mysql_display_identifier_quotes(sql)
  end
  return sql
end

local function result_query_lines(session)
  local sql = result_display_sql(session)
  if not sql or vim.trim(sql) == "" then return {} end

  sql = vim.trim(sql:gsub("%s+", " "))
  return { " " .. sql }
end

M._mysql_display_identifier_quotes = mysql_display_identifier_quotes
M._result_display_sql = result_display_sql
M._result_query_lines = result_query_lines

local function append_result_query(bufnr, view)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end

  local lines = result_query_lines(view._sessions[bufnr])
  if #lines == 0 then return end

  local start_line = vim.api.nvim_buf_line_count(bufnr)
  vim.api.nvim_set_option_value("modifiable", true, { buf = bufnr })
  vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, lines)
  vim.api.nvim_set_option_value("modifiable", false, { buf = bufnr })
  vim.api.nvim_buf_clear_namespace(bufnr, result_query_namespace, 0, -1)
  vim.api.nvim_buf_set_extmark(bufnr, result_query_namespace, start_line, 0, {
    end_col = #lines[1],
    hl_group = "Comment",
  })
end

local function install_filter_join_render()
  local view = require("dadbod-grip.view")
  if view._sql_browser_join_render then return end
  local original_render = view.render
  view.render = function(bufnr, render_state)
    local session = view._sessions[bufnr]
    if session and session.query_spec and session.query_spec._sql_exact and render_state then
      session.total_rows = #render_state.rows
      session.query_spec.page, session.query_spec.page_size = 1, math.max(1, session.total_rows)
    end
    local sorts = session and session.query_spec and session.query_spec.sorts or {}
    if render_state and #sorts > 0 and session.query_spec.is_raw and not render_state._sql_browser_order then
      local next_state = {}
      for key, value in pairs(render_state) do next_state[key] = value end
      next_state._sql_browser_order = sorted_result_order(next_state, sorts)
      render_state = next_state
    end
    local result = require("config.sql-grid-speed").render(original_render, bufnr, render_state)
    append_result_query(bufnr, view)
    annotate_filter_joins(bufnr, view)
    return result
  end
  view._sql_browser_join_render = true
end

local function line_in_result_data(session, line)
  local render = session and session._render
  if not render then return false end

  local data_start = render.data_start or 4
  local data_end = data_start + #(render.ordered or {}) - 1
  return line >= data_start and line <= data_end
end

M._line_in_result_data = line_in_result_data

local function visual_selection_in_result_data(session)
  local start_line = vim.fn.line("v")
  local end_line = vim.fn.line(".")
  if start_line > end_line then start_line, end_line = end_line, start_line end
  return line_in_result_data(session, start_line)
    and line_in_result_data(session, end_line)
end

function M.result_yank_expr()
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  local line = vim.api.nvim_win_get_cursor(0)[1]

  if line_in_result_data(session, line) then
    local cell = view.get_cell(bufnr)
    if cell then
      local value = cell.value or ""
      vim.fn.setreg("+", value)
      vim.schedule(function()
        vim.notify("Yanked: " .. value, vim.log.levels.INFO)
      end)
      return "<Ignore>"
    end
  end

  -- 表格外恢复 Vim 原生 yank 运算符，并直接写入系统剪贴板。
  return '"+y'
end


function M.result_visual_yank_expr()
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]

  if visual_selection_in_result_data(session) then
    local cell = view.get_cell(bufnr)
    if cell then
      local render = session._render
      local data_start = render.data_start or 4
      local start_line = vim.fn.line("v")
      local end_line = vim.fn.line(".")
      if start_line > end_line then start_line, end_line = end_line, start_line end

      local data = require("dadbod-grip.data")
      local values = {}
      for line = start_line, end_line do
        local row_index = render.ordered[line - data_start + 1]
        local value = row_index and data.effective_value(session.state, row_index, cell.col_name)
        values[#values + 1] = value or ""
      end

      vim.fn.setreg("+", table.concat(values, "\n"))
      vim.schedule(function()
        vim.notify(
          ("Yanked %d cells from %s"):format(#values, cell.col_name),
          vim.log.levels.INFO
        )
      end)
      return "<Esc>"
    end
  end

  -- 状态、筛选、提示、查询 SQL 等非数据区按普通文本复制。
  return '"+y'
end

local function confirm_discard_result_changes(session, action)
  local data = require("dadbod-grip.data")
  if not data.has_changes(session.state) then return true end
  local staged = data.count_staged(session.state)
  return vim.fn.confirm(
    ("%s会放弃 %d 项尚未提交的修改，是否继续？"):format(action, staged),
    "&继续\n&取消",
    2
  ) == 1
end

local function requery_result(bufnr, view, spec, prefetched)
  local current = view._sessions[bufnr]
  if not current or not current.on_requery then return false end

  local previous_state = current.state
  local previous_spec = vim.deepcopy(current.query_spec)
  local previous_sql = current.query_sql
  local previous_total_rows = current.total_rows
  current.on_requery(bufnr, spec, prefetched)

  local refreshed = view._sessions[bufnr]
  if not refreshed then return false end
  if refreshed.state == previous_state then
    refreshed.query_spec = previous_spec
    refreshed.query_sql = previous_sql
    refreshed.total_rows = previous_total_rows
    return false
  end

  restore_result_column_order(bufnr, view)
  return true
end

local column_condition_operators = {
  LIKE = true, ILIKE = true, IN = true, BETWEEN = true, IS = true,
  REGEXP = true, RLIKE = true, GLOB = true, MATCH = true, SIMILAR = true,
}

local function has_column_condition_operator(condition)
  if condition:match("^[<>=~]") or condition:match("^![=<>~]") then return true end

  local expression = condition:upper():gsub("^NOT%s+", "", 1)
  local operator, suffix = expression:match("^([A-Z]+)(.*)$")
  -- 关键词后必须是 SQL 分隔符，避免把 inside、LIKE_name、LIKE工程等搜索词当成条件。
  return column_condition_operators[operator] == true
    and (suffix == "" or suffix:match([=[^[%s('"]]=]) ~= nil)
end

local function build_column_where_clause(column, condition)
  condition = vim.trim(tostring(condition or ""))
  if condition == "" then return nil end

  local sql = require("dadbod-grip.sql")
  if not has_column_condition_operator(condition) then
    condition = "LIKE " .. sql.quote_value("%" .. condition .. "%")
  end
  return sql.quote_ident(column) .. " " .. condition
end

M._build_column_where_clause = build_column_where_clause

local function requery_column_filter(bufnr, view, spec, index)
  local current = view._sessions[bufnr]
  local win = vim.api.nvim_get_current_buf() == bufnr and vim.api.nvim_get_current_win() or vim.fn.bufwinid(bufnr)
  local cursor = index and win ~= -1 and vim.api.nvim_win_get_cursor(win)
  local function refresh(prefetched)
    -- 行数变化时跟随原条件；等待后台查询时已移走的光标不要拉回来。
    local follow = cursor and valid_win(win) and vim.deep_equal(cursor, vim.api.nvim_win_get_cursor(win))
    if not requery_result(bufnr, view, spec, prefetched) then return false end
    if follow and valid_win(win) and vim.api.nvim_win_get_buf(win) == bufnr then
      local start = filter_block_start(bufnr, spec.filters)
      if start then vim.api.nvim_win_set_cursor(win, { start + index - 1, cursor[2] }) end
    end
    return true
  end

  if current._sql_browser_requery_wrapped and (not spec.is_raw or spec._sql_exact)
      and current.url and current.url:match("^mysql://")
      and require("dadbod-grip.adapters")._nvim_sql_credentials then
    local database_spec = vim.deepcopy(spec)
    if spec.is_raw and current._sql_browser_local_sort then database_spec.sorts = {} end
    local sql = require("dadbod-grip.query").build_sql(database_spec)
    if win ~= -1 and require("config.sql-statements").is_single_mysql_query(sql) then
      local state, url = current.state, current.url
      require("config.sql-runner").filter(sql, url, bufnr, win, function(prefetched)
        if view._sessions[bufnr] ~= current or current.state ~= state or current.url ~= url then
          return false, "结果已更改，已丢弃旧筛选"
        end
        return refresh(prefetched), "筛选未更新，已保留原结果"
      end)
      return
    end
  end
  refresh()
end

local function prompt_column_filter(bufnr, view, column, index)
  local session = view._sessions[bufnr]
  local original = session.query_spec
  local filter = index and original.filters[index]
  local quoted = require("dadbod-grip.sql").quote_ident(column)
  local join_mode = result_filter_join_modes[bufnr] or "AND"
  if filter then join_mode = filter.join == "OR" and "OR" or "AND" end
  vim.ui.input({
    prompt = ("WHERE %s  [%s] "):format(quoted, join_mode),
    default = filter and filter.clause:sub(#quoted + 2) or nil,
  }, function(condition)
    local clause = build_column_where_clause(column, condition)
    if not clause or (filter and clause == filter.clause) or not vim.api.nvim_buf_is_valid(bufnr) then return end

    local current = view._sessions[bufnr]
    if current ~= session or current.query_spec ~= original then return end

    local spec
    if filter then
      if not confirm_discard_result_changes(current, "编辑筛选条件") then return end
      spec = vim.deepcopy(original)
      spec.filters[index].clause = clause
      spec.page = 1
    else
      spec = require("dadbod-grip.query").add_filter(original, clause)
      local filters = spec.filters
      for i = 1, #filters - 1 do
        if not filters[i].pinned then
          filters[#filters].join = join_mode
          break
        end
      end
    end
    -- 空结果可能连列头也没有，仍需能从条件行恢复原列。
    spec.filters[index or #spec.filters]._sql_column = column
    requery_column_filter(bufnr, view, spec, index)
  end)
end

function M.filter_result_column()
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  if not session or not session.query_spec or not session._render then
    vim.notify("当前窗口没有可用的列筛选功能", vim.log.levels.WARN)
    return
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local visible = session._render.visible_columns or session.state.columns
  local column = view._resolve_col_at(session._render, visible, cursor[1], cursor[2])
  if not column then
    vim.notify("请先把光标移到需要筛选的列", vim.log.levels.INFO)
    return
  end

  if not confirm_discard_result_changes(session, "筛选") then return end
  prompt_column_filter(bufnr, view, column)
end

local function install_result_edit(bufnr, view)
  -- 只接管条件行，其他位置沿用 Grip 原来的可编辑性判断和单元格编辑器。
  local edit_cell
  for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if map.lhs == "i" then edit_cell = map.callback end
  end
  vim.keymap.set("n", "i", function()
    local session = view._sessions[bufnr]
    local index = filter_index_at_cursor(bufnr, session)
    if not index then
      if edit_cell then edit_cell() end
      return
    end

    local filter = session.query_spec.filters[index]
    if filter.pinned then
      vim.notify("固定筛选上下文不能编辑", vim.log.levels.INFO)
      return
    end
    -- 也支持已存在的筛选。用实际列名匹配前缀，兼容列名中的空格、引号和中文。
    local sql = require("dadbod-grip.sql")
    local columns = filter._sql_column and { filter._sql_column } or session.state.columns
    for _, column in ipairs(columns) do
      if vim.startswith(filter.clause, sql.quote_ident(column) .. " ") then
        prompt_column_filter(bufnr, view, column, index)
        return
      end
    end
    vim.notify("当前条件不是可编辑的列筛选", vim.log.levels.INFO)
  end, { buffer = bufnr, silent = true, desc = "SQL：编辑当前筛选条件或单元格" })
end

function M.toggle_filter_join_mode()
  local bufnr = vim.api.nvim_get_current_buf()

  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  local filter_index = session and session.query_spec and filter_index_at_cursor(bufnr, session) or nil
  if filter_index then
    local filters = session.query_spec.filters or {}
    local filter = filters[filter_index]
    if not filter then return end

    if filter.pinned then
      vim.notify("固定筛选上下文不能切换 AND/OR", vim.log.levels.INFO)
      return
    end

    local has_previous_user_filter = false
    for index = 1, filter_index - 1 do
      if not filters[index].pinned then
        has_previous_user_filter = true
        break
      end
    end
    if not has_previous_user_filter then
      vim.notify("首个筛选条件没有 AND/OR 连接符", vim.log.levels.INFO)
      return
    end

    if not confirm_discard_result_changes(session, "切换筛选连接方式") then return end

    local spec = vim.deepcopy(session.query_spec)
    local current = spec.filters[filter_index].join == "OR" and "OR" or "AND"
    local next_mode = current == "AND" and "OR" or "AND"
    spec.filters[filter_index].join = next_mode
    spec.page = 1
    if requery_result(bufnr, view, spec) then
      vim.notify("当前筛选连接方式：" .. next_mode, vim.log.levels.INFO)
    end
    return
  end

  local current = result_filter_join_modes[bufnr] or "AND"
  local next_mode = current == "AND" and "OR" or "AND"
  result_filter_join_modes[bufnr] = next_mode
  vim.notify("SQL 新筛选连接方式：" .. next_mode, vim.log.levels.INFO)
end

function M.delete_result_filter()
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  if not session or not session.query_spec then return false end

  local filter_index = filter_index_at_cursor(bufnr, session)
  if not filter_index then return false end
  if not confirm_discard_result_changes(session, "删除筛选条件") then return true end

  local spec = vim.deepcopy(session.query_spec)
  local removed = table.remove(spec.filters, filter_index)
  if not removed then return true end
  if spec.filters[1] then spec.filters[1].join = nil end
  spec.page = 1
  requery_result(bufnr, view, spec)
  return true
end

function M.delete_filter_or_row()
  if M.delete_result_filter() then return end

  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  if not session then return end
  if session.state and session.state.readonly then
    vim.notify("Read-only: no primary key detected", vim.log.levels.INFO)
    return
  end

  local cell = view.get_cell(bufnr)
  if not cell then
    vim.notify("请把光标移到筛选条件或数据行", vim.log.levels.INFO)
    return
  end
  if session.on_delete then session.on_delete(bufnr, cell.row_idx) end
end

M._filter_index_at_cursor = filter_index_at_cursor

function M.sort_result_column(direction)
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  if not session or not session.query_spec or not session._render then
    vim.notify("当前窗口没有可用的列排序功能", vim.log.levels.WARN)
    return
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local visible = session._render.visible_columns or session.state.columns
  local column = view._resolve_col_at(session._render, visible, cursor[1], cursor[2])
  if not column then
    vim.notify("请先把光标移到需要排序的列", vim.log.levels.INFO)
    return
  end

  local spec = vim.deepcopy(session.query_spec)
  spec.sorts = M._next_sorts(spec.sorts or {}, column, direction)
  if session.query_spec.is_raw then
    -- <leader>sr 已经取得用户 SQL 的完整结果，本地排序即可。
    spec.page = session.query_spec.page
    apply_local_result_sort(bufnr, view, spec)
    return
  end

  -- <leader>st 只加载当前分页（默认 LIMIT 1000）。排序必须重新访问数据库，
  -- 让 ORDER BY 先作用于完整表，再由数据库返回排序后的当前页。
  spec.page = 1
  requery_result(bufnr, view, spec)
end

M._next_sorts = function(sorts, column, direction)
  local next_sorts = {}
  local found = false
  for _, sort in ipairs(sorts or {}) do
    if sort.column == column then
      found = true
      if sort.dir ~= direction then
        next_sorts[#next_sorts + 1] = { column = column, dir = direction }
      end
    else
      next_sorts[#next_sorts + 1] = vim.deepcopy(sort)
    end
  end
  if not found then next_sorts[#next_sorts + 1] = { column = column, dir = direction } end
  return next_sorts
end

M._merge_column_order = merge_column_order
M._sorted_result_order = sorted_result_order

function M.toggle_result_sort(stacked)
  local bufnr = vim.api.nvim_get_current_buf()
  local view = require("dadbod-grip.view")
  local session = view._sessions[bufnr]
  if not session or not session.query_spec or not session._render then return end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local visible = session._render.visible_columns or session.state.columns
  local column = view._resolve_col_at(session._render, visible, cursor[1], cursor[2])
  if not column then
    vim.notify("请先把光标移到需要排序的列", vim.log.levels.INFO)
    return
  end

  local query = require("dadbod-grip.query")
  local spec = stacked
      and query.add_sort(session.query_spec, column)
      or query.toggle_sort(session.query_spec, column)
  if session.query_spec.is_raw then
    spec.page = session.query_spec.page
    apply_local_result_sort(bufnr, view, spec)
  else
    spec.page = 1
    requery_result(bufnr, view, spec)
  end
end

function M.setup()
  require("config.sql-grid-speed").install()
  install_local_sort_support()
  install_query_join_support()
  install_filter_join_render()

  local group = vim.api.nvim_create_augroup("SqlResultComments", { clear = true })
  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function(event)
      -- Grip 会在打开网格的后半段创建默认 K 映射，延迟到本轮事件结束后再覆盖。
      vim.schedule(function()
        if not vim.api.nvim_buf_is_valid(event.buf) then return end
        local ok, view = pcall(require, "dadbod-grip.view")
        if not ok or not view._sessions[event.buf] then return end
        wrap_result_requery(event.buf, view)
        if not result_cleanup_registered[event.buf] then
          result_cleanup_registered[event.buf] = true
          install_result_edit(event.buf, view)
          vim.api.nvim_create_autocmd("BufWipeout", {
            buffer = event.buf,
            once = true,
            callback = function()
              result_column_orders[event.buf] = nil
              result_filter_join_modes[event.buf] = nil
              result_cleanup_registered[event.buf] = nil
            end,
          })
        end
        vim.keymap.set("n", "K", M.show_result_comments, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：显示光标所在字段的类型和注释",
        })
        vim.keymap.set("n", "<C-h>", function()
          M.reorder_result_column(-1)
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：将当前列向左移动",
        })
        vim.keymap.set("n", "<C-l>", function()
          M.reorder_result_column(1)
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：将当前列向右移动",
        })
        vim.keymap.set("n", "<C-s>", function()
          M.sort_result_column("ASC")
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：按当前列升序排列",
        })
        vim.keymap.set("n", "<C-d>", function()
          M.sort_result_column("DESC")
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：按当前列降序排列",
        })
        vim.keymap.set("n", "s", function()
          M.toggle_result_sort(false)
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：本地切换当前列排序",
        })
        vim.keymap.set("n", "S", function()
          M.toggle_result_sort(true)
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：本地叠加当前列排序",
        })
        vim.keymap.set("n", "/", M.filter_result_column, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：按当前列输入 WHERE 条件筛选",
        })
        vim.keymap.set("n", "|", M.toggle_filter_join_mode, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：切换当前筛选或新筛选的 AND/OR 连接方式",
        })
        vim.keymap.set("n", "d", M.delete_filter_or_row, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：删除当前筛选条件或数据行",
        })
        vim.keymap.set("n", "y", M.result_yank_expr, {
          buffer = event.buf,
          silent = true,
          expr = true,
          desc = "SQL：表格内复制单元格，表格外使用原生复制",
        })
        vim.keymap.set("x", "y", M.result_visual_yank_expr, {
          buffer = event.buf,
          silent = true,
          expr = true,
          desc = "SQL：表格内复制选中单元格，表格外复制选中文本",
        })
        vim.keymap.set("n", "<leader>ss", function()
          M.sort_result_column("ASC")
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：按当前列升序或取消升序",
        })
        vim.keymap.set("n", "<leader>sd", function()
          M.sort_result_column("DESC")
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：按当前列降序或取消降序",
        })
        vim.keymap.set("n", "<leader>[", function()
          M.resize_result_column(-4)
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：缩窄当前列",
        })
        vim.keymap.set("n", "<leader>]", function()
          M.resize_result_column(4)
        end, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：加宽当前列",
        })
        vim.keymap.set("n", "<leader>sx", M.export_result, {
          buffer = event.buf,
          silent = true,
          desc = "SQL：导出全部匹配行（XLSX 或 CSV）",
        })
      end)
    end,
  })
end

return M
