-- Grip 对超宽中文字段逐字符调用 strcharpart/strdisplaywidth，反复扫描前缀。
-- 只在网格绘制期间缓存宽度，沿用原有逐码点截断规则。
local M = {}
local cache

function M.render(render, ...)
  local previous = cache
  cache = { widths = {}, values = {}, count = 0 }
  local ok, result = pcall(render, ...)
  cache = previous
  if not ok then error(result, 0) end
  return result
end

function M.install()
  local ok, ui = pcall(require, "dadbod-grip.ui")
  if not ok then return end
  if ui._sql_fast_grid then return end
  local original = ui.truncate_display
  ui.truncate_display = function(s, width, ellipsize, marker)
    if not cache or type(s) ~= "string" or width <= 0 or marker or ellipsize == false
        or not s:find("[\128-\255]") then
      return original(s, width, ellipsize, marker)
    end
    local hit = cache.values[s]
    if hit and hit.width == width then return hit.text, hit.used end
    local used, text = vim.fn.strdisplaywidth(s), s
    if used > width then
      local widths = cache.widths
      local suffix = "…"
      local ell = widths[suffix] or vim.fn.strdisplaywidth(suffix)
      widths[suffix] = ell
      local target, last = math.max(0, width - ell), 0
      used = 0
      while last < #s and ell ~= width do
        local first = s:byte(last + 1)
        local bytes, size = 1, 1
        if first < 32 or first > 126 then
          if first >= 128 then
            if first < 194 or first > 244 then return original(s, width, ellipsize, marker) end
            bytes = first < 224 and 2 or (first < 240 and 3 or 4)
            for index = last + 2, last + bytes do
              local next_byte = s:byte(index)
              if not next_byte or next_byte < 128 or next_byte > 191 then
                return original(s, width, ellipsize, marker)
              end
            end
          end
          local ch = s:sub(last + 1, last + bytes)
          size = widths[ch]
          if not size then
            size = vim.fn.strdisplaywidth(ch)
            widths[ch] = size
          end
        end
        if used + size > target then break end
        last, used = last + bytes, used + size
      end
      text = s:sub(1, last)
      if used + ell <= width then text, used = text .. suffix, used + ell end
    end
    if cache.count < 4096 and #s <= 1024 then
      cache.values[s] = { width = width, text = text, used = used }
      cache.count = cache.count + 1
    end
    return text, used
  end
  ui._sql_fast_grid = true
end

return M
