[返回项目使用说明](../../../README.md) · [返回插件索引](../../README.md)

# nvim-tree.lua：文件树

仓库：`nvim-tree/nvim-tree.lua`。按 `tt` 或 `<Space>f` 时加载；依赖
[nvim-web-devicons](nvim-web-devicons.md)。配置在 [nvim-tree.lua](../../../lua/config/nvim-tree.lua)，
同时禁用 netrw。

全局 `tt` 以当前 Git 仓库根目录打开文件树，再按一次关闭。同一仓库内切换子目录时根节点
保持不变；切换到其他仓库后使用新仓库根目录。仓库外使用当前文件所在目录，无名或特殊
buffer 使用当前工作目录。
`<Space>f` 在文件树中定位当前文件。树内常用键：Enter 打开/展开，`i` 垂直分屏，
`o` 标签页，`h` 收起，`/` 搜索，`n`/`N` 跳到下一个/上一个匹配，Backspace 上级根，
`a`/`M` 新建，`rn` 重命名，`dD` 永久删除，
`yy`/`dd`/`pp` 复制剪切粘贴，`yp`/`yn` 复制路径/文件名，`.` 或 `zh` 切换点文件/路径，
`I` 切换 `.gitignore` 忽略项，`R` 刷新，`?` 帮助，`q` 关闭。`s` 标记节点，`[c ]c` 跳 Git 状态，
`[d ]d` 跳诊断。

`X` 使用系统默认应用打开文件或目录。在 Hyprland 下，文件树会切换到对应窗口所在的工作区，
聚焦该窗口，并在滚动布局下把窗口带回可见区域。默认应用是终端版 Neovim 时，文件直接在当前
Neovim 打开。其他桌面环境沿用 nvim-tree 原本的系统打开操作。

文件树通过 `xdg-mime` 查询默认应用，查不到时再尝试 `gio`。它会比较打开前后的窗口，优先匹配
文件名，也能跟随浏览器等应用新开的窗口或标题发生变化的标签页。对于固定标题的查看器，只有
一个匹配窗口时才会切换。WPS 仍需匹配完整文件名。多个窗口无法区分、启动后 6 秒内没有匹配
结果或已切到其他应用时，停止自动聚焦。连续按 `X` 时只跟随最后一次操作。
实现见 [desktop-app.lua](../../../lua/config/desktop-app.lua) 和
[nvim-tree-open.lua](../../../lua/config/nvim-tree-open.lua)。

默认隐藏点文件和 `.git`，但显示 `.gitignore` 忽略的普通文件/路径；这些忽略项使用 `Comment`
高亮整体调淡，便于与正常文件区分。宽度 30，显示 Git 与诊断。`dD` 是永久文件操作，确认目标后再用。
上游：[nvim-tree.lua](https://github.com/nvim-tree/nvim-tree.lua)。
