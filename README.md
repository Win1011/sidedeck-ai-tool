# SideDeck

SideDeck 是一个 macOS 侧边栏。它把本机已经有的 Antigravity、Codex、Claude Code 会话列出来，可以吸附在当前窗口旁边，并从菜单栏常驻。

这个仓库目前只准备 Mac 版。脚本按你正在用的电脑架构编译，最低系统是 macOS 13。

## 它做什么

这些行为都写在当前代码里：

- 读 Antigravity 的会话。地址来自 `~/.config/sidedeck/config.json`，或环境变量 `ANTIGRAVITY_LS_ADDRESS`。没有这份地址时，不会再去猜一个端口。
- 读 Codex 的本地数据库 `~/.codex/state_*.sqlite`，以及 `~/.codex/session_index.jsonl`。
- 读 Claude Code 的 `~/.claude/projects/**/*.jsonl`。项目名会去掉当前用户主目录，不再写死某一个人的路径。
- 如果这些目录存在，也会读 `~/.pi/agent/sessions`、`~/.orca/sessions`、`~/.muse/sessions`、`~/.grok/sessions`。设置里还可以加自定义目录。
- 侧边栏可以吸附在目标窗口的左/右、内/外。默认只在 Antigravity、Codex、Claude、Orca、Muse、Grok Bot 位于前台时显示。设置里可以改跟随名单，或改成所有应用都显示。
- 菜单栏有 SideDeck 图标。全局快捷键是 ⌥⌘S、⌥⌘K、⌥⌘P、⌥⌘D，以及 ⌥⌘1 到 ⌥⌘8。这需要辅助功能权限。SideDeck 自己在前台时，不需要这项权限也能用快捷键。
- 设置窗口里有外观、图标、扩展、窗口跟随、项目文件夹、Agent 接入、排序和筛选。用量统计默认关闭，打开后只读本机文件。
- 可以把配置导出成 `.sidedeck`，再导回来。

## 系统要求

- macOS 13 或更高。
- 编译需要 Xcode 自带的 Swift 命令行工具。
- 只有在要给 Antigravity 做一键跳转时才需要 Node.js。列表本身不需要 Node。

## 构建和安装

在仓库根目录：

```bash
./build.sh
open build/SideDeck.app
```

产物在 `build/SideDeck.app`。这个脚本拒绝往 `/Applications` 里写。它会做一个临时的 ad-hoc 签名，让本机可以打开，这不是 Developer ID 签名，也没有公证。

打一个本地磁盘映像：

```bash
./scripts/make-dmg.sh
```

映像在 `build/SideDeck.dmg`。打开后把 SideDeck 拖到「应用程序」文件夹即可。脚本不会替你安装，也不会上传。

`build/`、磁盘映像、仓库根目录的 `SideDeck` 二进制，以及 `promo/` 都不进入 git。

## 第一次打开

没有配置文件也可以打开。配置会写在 `~/.config/sidedeck/`。

- 如果前台不是 SideDeck，也不是上面那些跟随的应用，侧边栏会藏起来。第一次遇到这种情况，会提示你去菜单栏找 SideDeck。
- 还没有会话时，侧边栏会写明：打开 Antigravity、Codex 或 Claude 后列表会自己出现。
- 全局快捷键如果因为没有辅助功能权限而不可用，会提示一次。菜单栏里的「辅助功能设置…」会打开系统设置对应页面。
- 完成通知走系统通知。系统可能会询问是否允许通知。

代码没有申请摄像头、麦克风或完全磁盘访问。它直接读上面那些用户目录。如果系统拦住了某个目录，对应来源就是空的，应用不应因此退出。

登录时启动会写 `~/Library/LaunchAgents/local.sidedeck.plist`。如果 `/Applications/SideDeck.app` 存在，登录项打开的是那一份，否则打开当前这份应用包。

## 和 Antigravity 的 bridge

跳转对话需要 Antigravity，以及它的插件目录里的 SideDeck bridge。侧边栏里的引导可以安装它：把 `bridge/` 复制到 `~/.gemini/config/plugins/sidedeck-bridge`，再写成这台电脑的 Node 路径和 `~/.config/sidedeck/jump.sock`。

安装之后需要在 Antigravity 里打开 SideDeck Navigation，并重启一次 Antigravity。Node 会按这个顺序找：`/opt/homebrew/bin/node`、`/usr/local/bin/node`、`/usr/bin/node`。

仓库里的 bridge 模板不包含某一个人的主目录。Antigravity 写下来的语言服务地址和 CSRF 只留在本机的 `config.json`，不在仓库里。

没有 bridge 时，Codex 和 Claude 的本地列表仍然可以读。Antigravity 的一键跳转不可用。

## 已知限制

- 只在 Apple 芯片的 Mac 上实际编过。脚本也会在 Intel 机器上按本机架构编，但那次编译没有在这里跑过。
- 没有做 Developer ID 签名和公证。换一台 Mac 打开磁盘映像时，系统会按未签名应用处理。
- Bundle ID 仍是 `local.sidedeck.app`，版本号是 1.0 (1.0)。
- 用量统计和会话扫描会读本机的 Codex 数据库和 Claude 的 jsonl。历史很大时，这一轮扫描会变慢。重复的刷新不会叠在一起跑。
- 语言服务地址如果不是本机地址，系统的本地网络权限可能不够，请求会失败。
- `promo/` 是宣传片素材，不是应用的一部分。

## English

SideDeck is a macOS sidebar for local Antigravity, Codex, and Claude Code sessions. It can snap next to the frontmost window and stay in the menu bar.

Build with `./build.sh`. The app is written to `build/SideDeck.app` and is not copied to `/Applications`. `./scripts/make-dmg.sh` writes `build/SideDeck.dmg`. Both are local only: ad-hoc signed, not notarized.

On first launch the app works without a config file. Antigravity jump needs the bundled bridge, Node.js, and the SideDeck Navigation plugin enabled inside Antigravity. Global shortcuts need Accessibility permission. Session data stays on this Mac under `~/.config/sidedeck`, `~/.codex`, `~/.claude`, and `~/.gemini`.
