# Claude Usage Monitor

macOS 菜单栏小工具，在一处查看本机四家 AI 编程工具的额度：Claude、Codex、DeepSeek、Antigravity。

所有数据来自各工具已有的本机登录状态。本 app 没有自己的登录流程，对其他工具的文件与钥匙串只读不写。

## 功能

- **四家 agent**：Claude、Codex、Antigravity 显示各额度窗口的已用百分比与重置时间；DeepSeek 显示账户余额、累计花费与近 30 天用量。
- **菜单栏**：显示顺序中第一个开启的家，顺序在弹出的面板中调整（见"顺序与置顶"）。两行布局，上行为窗口名，下行为百分比（绿到红渐变）或余额（不足时为红色）。菜单栏显示的家出现问题时整体变暗，数值保持上次读数。
- **每家的菜单栏窗口**：可选"全部"或某一个窗口；DeepSeek 固定显示余额。
- **点击面板**：点击菜单栏图标弹出，按 agent 分节，每个窗口一行（名称、进度条、百分比、重置时间），节底部显示数据时间与来源。内容超出屏幕高度时在面板内滚动。只响应点击，没有悬停弹出。
- **顺序与置顶**：面板按顺序只显示已开启的家。鼠标移到某家的标题行上，行尾出现置顶、上移、下移三个图标按钮（悬停在按钮上有文字说明）；开启旁白（VoiceOver）时，也可在各家标题的"操作"菜单中执行置顶、上移、下移；排第一的家显示在菜单栏。顺序立即保存，设置页中各家也按同一顺序排列。默认顺序为 Claude、Codex、DeepSeek、Antigravity。从 0.3.0 升级后，原"菜单栏显示"所选的家排在最前，其余按 Claude、Codex、DeepSeek、Antigravity 的先后；菜单栏显示的家不变。
- **启用开关**：每家一个。首次启动时本机检测到登录的家默认开启。关闭后不再读取该家凭证、不发请求，并清除该家已缓存的数值，它在顺序中的位置保留。开启某家不会改变菜单栏显示的家（此前一家都未开启时除外）。
- **刷新间隔**：3 / 5 / 10 分钟，默认且最短 3 分钟。面板的刷新按钮一次刷新全部已启用的家。某家被限流后按 180 → 360 → 720 → 900 秒退避（服务端给出更长的 `Retry-After` 时取之，上限 1 小时），手动刷新同样受退避约束。
- **开机自动启动**：在设置中开关。
- **单家隔离**：一家失败或超时不影响其他家；失败时保留上次数值并显示原因。

## 数据来源

### Claude

两级来源，第一级可用时不发任何网络请求。

1. **Claude Desktop 的本机缓存**：读取 Claude Desktop 自己缓存的用量响应。数据时间在 15 分钟内直接采用。
2. **OAuth 用量接口**：第一级不可用时，用 Claude Code 存在钥匙串里的访问令牌请求官方用量接口。请求失败时，30 分钟内的桌面版缓存读数作为兜底显示。

面板的"数据时间"一行会写明本次读数来自"Claude 桌面版缓存"还是"OAuth 接口"。本 app 不调用 `claude` 命令行。

### Codex

读取 Codex 的登录文件，本地判断令牌是否过期，未过期时请求 ChatGPT 的用量接口。

### DeepSeek

- 余额：用 DeepSeek Harness 保存的 API key 请求公开的余额接口。
- 累计花费与近 30 天用量：借用 DeepSeek Harness 保存的平台令牌请求平台接口。未检测到平台令牌时只显示余额。

### Antigravity

读取 Antigravity 写在本机的服务发现文件，向它在本机启动的 language server 查询额度。本 app 只访问 `127.0.0.1`，自身不向 Google 发任何请求。查询请求带有 `forceRefresh: true`，每次查询都会触发 Antigravity 的 language server 自行向 Google 刷新额度，这部分流量由 Antigravity 发出，走它自己的网络与代理设置。

## 读取与外发清单

### 读取的文件与钥匙串条目（全部只读）

| 来源 | 路径或条目 | 取用内容 |
|---|---|---|
| Claude | `~/Library/Application Support/Claude/Cache/Cache_Data/` | 列目录，按修改时间只看最新 400 个条目的头部；只对本组织的用量条目读全文 |
| Claude | `~/.claude.json` | 只解码 `oauthAccount.organizationUuid`，仅存于内存 |
| Claude | 钥匙串条目 `Claude Code-credentials`，以及带 8 位后缀的同名条目 `Claude Code-credentials-<后缀>` | 访问令牌与过期时间。经 `/usr/bin/security find-generic-password -s <条目名> -w` 读取 |
| Codex | `~/.codex/auth.json` | 登录方式、访问令牌、账户 ID |
| DeepSeek | `~/.dsh/.credentials.yaml` | 只提取 `DEEPSEEK_API_KEY` 与 `deepseek-account-platform/default` 记录的平台令牌两项，文件中的其他内容读过即弃 |
| Antigravity | `~/.gemini/antigravity/daemon/hub_*.json` | 进程号、本机端口、CSRF token |

首次启动（或从 0.2.8 升级）时另做一次登录检测，只判断是否存在、不读取内容：上述两个钥匙串条目（`security find-generic-password -s <条目名>`，不带 `-w`，只看退出码）、`~/.codex/auth.json`、`~/.dsh/.credentials.yaml`、目录 `~/.gemini/antigravity`。

本 app 启动的外部程序只有 `/usr/bin/security`。

### 请求的地址

| 主机 | 路径 | 用途 |
|---|---|---|
| `api.anthropic.com` | `/api/oauth/usage` | Claude 用量（仅第二级来源） |
| `chatgpt.com` | `/backend-api/wham/usage` | Codex 用量 |
| `api.deepseek.com` | `/user/balance` | DeepSeek 余额 |
| `platform.deepseek.com` | `/api/v0/users/get_user_summary`、`/api/v0/usage/by_api_key/amount` | DeepSeek 累计花费、近 30 天用量 |
| `127.0.0.1`（明文 http，端口取自发现文件） | `/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary` | Antigravity 额度 |

除此之外本 app 不访问任何地址。请求走系统网络栈，app 自身不设代理。

间接外发：上表最后一行对 `127.0.0.1` 的查询带有 `forceRefresh: true`，每次查询都会触发 Antigravity 的 language server 自行向 Google 刷新额度。该请求由 Antigravity 发出，本 app 不参与，但其发生频率由本 app 的刷新间隔决定。

### 写入

只写 app 自己的偏好设置（UserDefaults，域 `app.claude-usage-monitor`）：

- `AppSettings.v2`：设置。
- `AgentState.v2.<agent>`：每家最近一次读数（百分比、重置时间、余额与用量数值、数据时间）与限流退避状态。
- `Migration.legacyHTTPCachePurged.v1`：旧缓存清理是否已完成的标记。

0.2.8 的设置键 `AppSettings.v1` 保持不动，便于回退到旧版本。

## 隐私说明

- **只读**：不写其他工具的任何文件与钥匙串条目。
- **钥匙串授权弹窗显示的程序名为 `security`**：Claude 的钥匙串条目经 `/usr/bin/security` 读取，因此系统弹出授权窗口时，其中显示的调用程序是 `security`，不是本 app 的名字。
- **不刷新他人令牌**：令牌过期时只提示在原工具中续期。自行刷新会轮转 refresh token，使原工具的登录失效。
- **凭证不落盘**：令牌、API key 只存在于一次刷新的内存中，不进入偏好设置、错误文案；核心库 `UsageCore` 不写任何日志。响应中的邮箱、用户 ID 等账户标识不解码、不保存。
- **网络会话不落盘**：使用 ephemeral 会话，并关闭 URL 缓存、cookie 与凭证存储。
- **拒绝重定向**：任何 HTTP 重定向都不跟随，带凭证的请求头不会被带到其他主机。
- **清除 0.2.8 落盘的旧网络缓存**：0.2.8 使用系统默认会话，带令牌的请求会被写进 app 自己的缓存目录。0.3.0 首次启动时删除下列固定路径（只执行一次；目录本身与清单外的文件保留）：
  - `~/Library/Caches/app.claude-usage-monitor/` 下的 `Cache.db`、`Cache.db-shm`、`Cache.db-wal`、`fsCachedData`
  - `~/Library/HTTPStorages/app.claude-usage-monitor/` 下的 `httpstorages.sqlite`、`httpstorages.sqlite-shm`、`httpstorages.sqlite-wal`
  - `~/Library/HTTPStorages/app.claude-usage-monitor.binarycookies`
- 0.2.8 的额度缓存（含接口响应全文）在首次启动时迁移出百分比后删除。
- 不使用 WKWebView，不内嵌任何登录页面。

## 构建

需要 macOS 13 或更高版本，以及 Swift 5.9 或更高版本的工具链（Xcode 或 CommandLineTools）。

```bash
./build_app.sh
open build/ClaudeUsageMonitor.app
```

安装：

```bash
cp -R build/ClaudeUsageMonitor.app /Applications/
```

产物为 ad-hoc 签名，未经 Apple 公证。首次打开被系统拦截时，可在"系统设置 → 隐私与安全性"中放行。签名失败时 `build_app.sh` 会中止并报错。

推荐按上面的步骤从源码构建。使用 Release 下载包时，先核对压缩包的 sha256 与 Release 说明中给出的值一致：

```bash
shasum -a 256 <下载的 zip 文件>
```

## 测试

```bash
scripts/test.sh                              # 全部
scripts/test.sh --filter 'AcceptanceTests\.' # 只跑验收测试
scripts/test.sh --filter '^UnitTests\.'      # 只跑单元测试
```

测试使用 swift-testing。只装 CommandLineTools（没有 Xcode）时，直接运行 `swift test` 会报找不到 `Testing` 模块；`scripts/test.sh` 已带上 CommandLineTools 的框架搜索路径、运行时库路径和关闭交叉导入模块的编译参数。脚本中的路径按 CommandLineTools 写死。CI 在 GitHub 的 macOS 15 机器上用 Xcode 工具链直接运行 `swift test`。

测试夹具中的令牌、金额与用量均为虚构值。

## 已知限制

- **Antigravity 需要正在运行**：额度来自它的本机服务，未运行时显示"未运行"并保留上次数值。
- **Claude 桌面版缓存的数值有滞后**：缓存由 Claude Desktop 自行更新，通常滞后数分钟。
- **Claude Desktop 未运行时 Claude 仍可能被限流**：此时走 OAuth 用量接口，该接口按账号限流，并发的 Claude Code 会话多时容易触发。面板会提示"打开 Claude Desktop 可避免限流"。
- **依赖非公开接口与缓存格式**：Claude Desktop 的缓存格式、Claude 与 Codex 的用量接口、DeepSeek 平台接口、Antigravity 的发现文件与本机接口都没有公开的稳定性承诺，对方升级后可能失效。失效时该家显示错误提示，其他家不受影响。
- **系统时钟回拨**：定时刷新按"距上次成功是否满 120 秒"判断是否跳过。时钟被调回过去后，定时刷新会暂停，直到时间追上或手动点击刷新。
- **Claude 请求头中的版本号写死**：OAuth 用量请求沿用 0.2.8 的请求头，其中的 Claude Code 版本号不随本机升级变化。
- **退避倒计时不逐秒更新**：限流提示中的剩余秒数在面板重绘时计算。
- **旧缓存只清理一次**：首次启动时清理 0.2.8 及更早版本留下的网络缓存，并记下已完成的标记。之后若再运行旧版本，旧版本会重新写入缓存，本 app 不会再次清理；升级后请不要再运行旧版本。
- **HTTP 403 一律按"未授权"处理**：任何一家接口返回 401 或 403 都提示凭证失效。若 403 实际由地区限制、风控等其他原因引起，提示可能不准确。
- **DeepSeek API key 失效时菜单栏持续变暗**：余额改用平台数据照常显示，同时给出橙色提示。在 DeepSeek Harness 中更新 API key 之前，菜单栏图标保持变暗，每次刷新都会重读一次凭证文件，读到新 key 后自动恢复。
- **升级后首次启动短暂显示 `--`**：登录检测在后台进行，完成前菜单栏显示 `--`。
- **弹窗最大高度按主屏幕计算**：多显示器且菜单栏不在主屏幕时，弹窗高度上限可能与实际所在屏幕不符。
- **悬停按钮的实测范围**：面板标题的悬停按钮只在 macOS 15 上实测过，macOS 13、14 未实测。
- **只用键盘时无法排序**：排序按钮只在鼠标悬停时出现，标题行也不能用 Tab 键选中，不开旁白、只用键盘时无法调整顺序。开启旁白时可用标题的"操作"菜单排序。
- **退回 0.3.0 再升级时自定义顺序不保留**：菜单栏显示的那家排第一，其余回到默认先后（0.3.0 启动时会按它自己的格式重写设置）。
- **关闭再开启菜单栏显示的那家，它不回到第一位**：关闭菜单栏显示的那家，菜单栏改为显示顺序中下一个开启的家；之后重新开启它，它排在新的菜单栏那家后面（第二位），不会回到第一位。需要时用置顶按钮调回。

## 第三方代码

`Sources/CZstd/` 内嵌 zstd v1.5.7 的官方单文件解码器（BSD 许可），只用于解压 Claude Desktop 缓存中的响应体。许可原文见 `Sources/CZstd/LICENSE`，来源、校验值与再生成步骤见 `Sources/CZstd/README.md`。除此之外没有第三方依赖。

## 项目结构

```
Sources/
  CZstd/                 # zstd 解码器（第三方，C 目标）
  UsageCore/             # 库目标：模型、四家取数与解析、设置、刷新调度、菜单栏模型、旧数据迁移
  ClaudeUsageMonitor/    # 可执行目标：AppDelegate 与菜单栏绘制、面板、设置页、开机自启
tests/
  acceptance/            # 验收测试
  unit/                  # 单元测试
  fixtures/              # 两者共用的夹具
scripts/test.sh          # 测试入口
build_app.sh             # 打包为 .app
```
