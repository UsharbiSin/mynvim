local conform = require("conform")
local sqlfluff = require("config.sqlfluff")

conform.setup({
  formatters = {
    sqlfluff = {
      command = sqlfluff.command,
      args = sqlfluff.args("format"),
      condition = function(_, ctx)
        return sqlfluff.allowed(ctx.buf)
      end,
      env = {
        PYTHONUTF8 = "1",
        PYTHONIOENCODING = "utf-8",
      },
      exit_codes = { 0, 1 },
      require_cwd = false,
    },
  },
  formatters_by_ft = {
    python = { "isort", "black" },

    -- 数据库查询排版
    sql = { "sqlfluff" },
    mysql = { "sqlfluff" },

    -- 前端与通用数据格式 (JSON, Markdown等)
    javascript = { "prettier" },
    html = { "prettier" },
    css = { "prettier" },
    json = { "prettier" },
    markdown = { "prettier" },

    -- Neovim 自身的 Lua 配置文件格式化
    lua = { "stylua" },
  },
})
