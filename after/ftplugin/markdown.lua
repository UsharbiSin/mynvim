vim.keymap.set('n', '<CR>', function()
  require('config.markdown-links').follow()
end, { buffer = true, silent = true, desc = '跳转到 Markdown 链接' })

vim.b.undo_ftplugin = (vim.b.undo_ftplugin or '') .. '\n silent! nunmap <buffer> <CR>'
