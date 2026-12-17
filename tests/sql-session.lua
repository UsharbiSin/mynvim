-- nvim --headless -u NONE -i NONE -l tests/sql-session.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.opt.rtp:append(vim.env.DADBOD_GRIP_DIR or (vim.fn.stdpath("data") .. "/lazy/dadbod-grip.nvim"))
local classify = require("config.sql-script-plan").classify
assert(not classify("SELECT 'a;''b', `x;y`; -- comments ;\n"))
assert(not classify("UPDATE t SET n = 1;"))
assert(classify([[
-- note with a.b ; COMMIT;
SET @x = '一;二', @y = IF(1, 2, 3);
CREATE TEMPORARY TABLE t (a INT);
INSERT INTO t VALUES (1);
START TRANSACTION;
SELECT * FROM information_schema.tables;
-- COMMIT;
]]).count == 5)
assert(classify("BEGIN; SELECT 5; COMMIT;").finish == "COMMIT")
assert(classify("ROLLBACK TO SAVEPOINT abc", true).savepoint)
assert(classify("SELECT 'a;b'; /* ; */ SELECT 2; # ;").count == 2)
for _, sql in ipairs({
  "SET autocommit=1", "SET @x=1, autocommit=1", "SET @@session.autocommit=1",
  "BEGIN; BEGIN;", "BEGIN; CREATE TABLE foo(n INT)", "INSERT INTO real_t VALUES (1); START TRANSACTION",
  "CREATE TEMPORARY TABLE t (x INT); DROP TEMPORARY TABLE t; INSERT INTO t VALUES (2); BEGIN",
  "SELECT 1; COMMIT; DELETE FROM t;", "SELECT 'abc", "SELECT 1; /*! COMMIT */", "SELECT 1; \\g",
  "DELIMITER //", "USE another_db", "TRUNCATE TABLE t", "SELECT 1; /* open",
}) do
  local result, err = classify(sql, true)
  assert(not result and err, sql)
end

local creds = require("config.sql-credentials")
local helper = require("config.sql-credentials.grip")
local fake = { host = "fixture.invalid", port = "3317", user = "fixture" }
creds.profile = function() return fake end
local fetched = 0
creds.fetch = function(_, cb) fetched = fetched + 1; cb("fixture_secret") end
helper.session_client({ "mysql", "-h", "wrong.invalid", "-P", "3317", "-u", "fixture" },
  "__NVIM_SQL_CREDENTIAL_fixture__", function(args, _, err) assert(not args and err) end)
assert(fetched == 0)
local opts, payload, killed, failure, ended
vim.system = function(args, config, done)
  assert(vim.tbl_contains(args, "--skip-reconnect") and vim.tbl_contains(args, "--skip-force"))
  assert(config.env.MYSQL_PWD == "fixture_secret" and not table.concat(args, " "):find("fixture_secret"))
  opts, ended = config, done
  return { kill = function() killed = true end, write = function(_, text) payload = text end }
end
local function new()
  return require("config.sql-session-client").new(vim.tbl_extend("force", fake, {
    dbname = "fixture", pass = "__NVIM_SQL_CREDENTIAL_fixture__",
  }), function(msg) failure = msg end)
end
local client, result = new()
client.send("SELECT 'ok';", true, function(lines) result = lines end)
assert(payload:find("TRANSACTION READ ONLY") and payload:find("SET autocommit=0"))
assert(opts.env.MYSQL_PWD == nil and fetched == 1)
local marker = assert(payload:match("AS (grip_%x+);"))
local function page(name, value)
  return "<TABLE BORDER=1><TR><TH>" .. name .. "</TH></TR><TR><TD>" .. value .. "</TD></TR></TABLE>"
end
for c in (page("reply", "ok") .. page(marker, "15")):gmatch(".") do opts.stdout(nil, c) end
assert(vim.wait(200, function() return result ~= nil end))
assert(client.id == "15" and vim.deep_equal(result, { { columns = { "reply" }, rows = { { "ok" } }, readonly = true } }))
client.send("SELECT 42;", true, function() error("wrong session") end)
assert(not payload:find("autocommit") and fetched == 1)
opts.stdout(nil, page(payload:match("AS (grip_%x+);"), "16"))
assert(vim.wait(200, function() return failure ~= nil end) and killed)
failure = nil
local bad = new()
bad.send("SELECT 1;", false, function() error("bad login") end)
opts.stderr(nil, "rejected fixture_")
opts.stderr(nil, "secret!")
ended()
assert(vim.wait(200, function() return failure ~= nil end) and failure == "rejected ***!", failure)
local delayed
creds.fetch = function(_, cb) delayed = cb end
local cancelled = new()
cancelled.send("SELECT 1;", false, function() error("late credential") end)
cancelled.close()
vim.system = function() error("late process") end
delayed("fixture_secret")
print("PASS: script routing, implicit commit guards, credential boundary, split markers and connection loss")

local results = require("config.sql-script-results")
local limits = require("config.sql-result-budget").DEFAULTS
local wire = page("工点", "甲&amp;乙") .. page("工点", "二") ..
  "<TABLE BORDER=1><TR><TH>无数据</TH></TR></TABLE>" ..
  page("tab", "a\tb\nc&lt;/TABLE&gt;") .. page("end_id", "231")
for split = 1, #wire - 1 do
  local consume = results.decoder("end_id", limits)
  local partial, partial_err = consume(wire:sub(1, split))
  assert(not partial and not partial_err)
  local pages, err, id = consume(wire:sub(split + 1))
  assert(not err and id == "231" and #pages == 4, err)
  assert(pages[1].rows[1][1] == "甲&乙" and pages[2].rows[1][1] == "二")
  assert(pages[3].columns[1] == "无数据" and #pages[3].rows == 0)
  assert(pages[4].rows[1][1] == "a⇥b↵c</TABLE>")
end
for _, limit in ipairs({ "max_bytes", "max_cells", "max_rows" }) do
  local consume = results.decoder("end_id", vim.tbl_extend("force", limits, { [limit] = 1 }))
  local pages, err = consume(wire)
  assert(not pages and err:find("上限"))
end
local malformed = results.decoder("end_id", limits)
local bad_pages, bad_error = malformed("<TABLE><TR><TH>x</TH></TR><TR><TD>a</TD><TD>b</TD></TR></TABLE>")
assert(not bad_pages and bad_error)
print("PASS: identical and empty results, all byte splits, escaped content and combined budgets")
