-- Offline checks for paired MySQL requests, including late replies and key order.
vim.opt.runtimepath:prepend(vim.fn.getcwd())
vim.opt.runtimepath:append(vim.env.DADBOD_GRIP_DIR or vim.fn.stdpath("data") .. "/lazy/dadbod-grip.nvim")
local requests, replies = {}, {}
local url = "mysql://test@fixture.invalid/example"
local schema = require("config.sql-schema")
require("config.sql-query-async").query = function(sql, connection, cb)
  assert(connection == url)
  local req = { sql = sql, reply = cb, cancelled = 0 }
  req.cancel = function() req.cancelled = req.cancelled + 1 end
  table.insert(requests, req)
  return req
end
local function submit()
  requests, replies = {}, {}
  local handle = schema.query("SELECT * FROM people", url, "example.people", function(result, err)
    table.insert(replies, { result = result, err = err })
  end)
  assert(#requests == 2 and requests[1].sql == "SELECT * FROM people")
  assert(requests[2].sql:find("TABLE_SCHEMA = 'example'") and requests[2].sql:find("TABLE_NAME = 'people'"))
  return handle
end
local info = {
  columns = { "name", "type", "nullable", "default", "key", "pos" },
  rows = { { "a", "int", "NO", "", "PRI", "2" }, { "b", "int", "NO", "", "PRI", "1" } },
}
local handle = submit()
handle.cancel()
assert(requests[1].cancelled == 1 and requests[2].cancelled == 1)
requests[2].reply(info)
requests[1].reply({})
assert(#replies == 0)
submit()
requests[1].reply(nil, "main error")
assert(requests[2].cancelled == 1 and replies[1].err == "main error")
requests[2].reply(info)
assert(#replies == 1)
submit()
requests[1].reply({})
assert(#replies == 0)
requests[2].reply(info)
assert(vim.deep_equal(replies[1].result._sql_schema.keys, { "b", "a" }))
submit()
requests[2].reply(nil, "metadata failure")
requests[1].reply({ rows = {} })
assert(#replies == 1 and replies[1].result and replies[1].result._sql_schema == nil)
print("PASS: paired metadata, key order, cancellation, failure and late delivery")
