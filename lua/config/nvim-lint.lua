local lint = require("lint")
local policy = require("config.sqlfluff")

-- 将 SQL 文件类型关联到 sqlfluff
lint.linters_by_ft = {
  sql = { "sqlfluff" },
  mysql = { "sqlfluff" },
}

-- 全局指定 MySQL 方言
local sqlfluff = lint.linters.sqlfluff
sqlfluff.args = policy.args("lint")
sqlfluff.env = vim.fn.environ()
sqlfluff.env.PYTHONUTF8 = "1"
sqlfluff.env.PYTHONIOENCODING = "utf-8"

-- AM04 会把整条查询作为诊断范围返回，导致无关的 FROM、WHERE 等内容也被画黄线。
-- 保留该检查，但将提示精确放到 SELECT 列表中的通配符上。
local sqlfluff_parser = sqlfluff.parser
sqlfluff.parser = function(output, bufnr)
  -- 忽略在缓冲区被暂停前已启动的检查结果。
  if bufnr and vim.api.nvim_buf_is_loaded(bufnr) and not policy.allowed(bufnr) then return {} end
  local diagnostics = sqlfluff_parser(output, bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then return diagnostics end

  -- SQLFluff 4.3.0 lacks MySQL SHOW PROCESSLIST. Only hide its PRS for a
  -- complete, single command: a PRS can otherwise span later invalid SQL too.
  local sql = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  if require("config.sql-statements").is_processlist(sql) then
    diagnostics = vim.tbl_filter(function(diagnostic)
      return diagnostic.code ~= "PRS"
    end, diagnostics)
  end

  for _, diagnostic in ipairs(diagnostics) do
    if diagnostic.code == "AM04"
        and diagnostic.end_lnum
        and diagnostic.end_lnum > diagnostic.lnum then
      local lines = vim.api.nvim_buf_get_lines(
        bufnr,
        diagnostic.lnum,
        diagnostic.end_lnum + 1,
        false
      )
      for offset, line in ipairs(lines) do
        local wildcard = line:find("*", 1, true)
        if wildcard then
          diagnostic.lnum = diagnostic.lnum + offset - 1
          diagnostic.col = wildcard - 1
          diagnostic.end_lnum = diagnostic.lnum
          diagnostic.end_col = diagnostic.col + 1
          break
        end
      end
    end
  end
  return diagnostics
end

-- 自动与手动入口都在启动进程前检查实际传递给 nvim-lint 的缓冲区。
local function check()
  lint.try_lint(nil, {
    filter = function(linter)
      if linter.name ~= "sqlfluff" or policy.allowed(0) then return true end
      vim.diagnostic.reset(lint.get_namespace("sqlfluff"), 0)
      return false
    end,
  })
end

local lint_augroup = vim.api.nvim_create_augroup("lint", { clear = true })
vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "InsertLeave" }, {
  group = lint_augroup,
  callback = check,
})

return { check = check }
