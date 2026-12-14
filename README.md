# 点点与悠悠

macOS 13+ 原生双人桌宠：**点点是西高地，悠悠是暹罗猫**。支持 Apple Silicon 和 Intel。

## 安装与更新（私有仓库）

仓库：`tomato-tmd/diandian-youyou`。下载者必须使用自己的 GitHub 账号，并已获得此仓库访问权限。不要共享仓库所有者的 Token。

先安装 GitHub CLI (`gh`)，完成一次登录：

```bash
gh auth login --hostname github.com
```

首次安装（一行；下载成功后才执行脚本）：

```bash
(set -e; d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT; gh release download --repo tomato-tmd/diandian-youyou --pattern install.sh --dir "$d"; bash "$d/install.sh")
```

以后更新（一行，无需重新填写配对信息）：

```bash
~/.local/bin/petduo update
```

如果 `~/.local/bin` 已加入 PATH，也可使用 `petduo update`。脚本不修改 shell 配置，不把 Token 写入项目或配置文件，使用 `gh` 的登录凭据。

默认安装到 `~/Applications/点点与悠悠.app`；若 `/Applications` 已有同名应用，则更新该位置。安装器会验证 SHA-256、应用标识、版本和代码签名，下载/校验失败不影响旧版，替换失败自动尝试恢复旧版。

安装包使用本地 Ad-hoc 签名，**未进行 Apple 公证**。系统若拦截首次打开，请先确认下载来源，再在「系统设置 → 隐私与安全性」中处理「仍要打开」。安装器不会清除隔离标记或关闭系统安全检查。

也可以登录 GitHub 后，从 Releases 下载 ZIP 并解压 `.app`，拖入「应用程序」（如该版本提供 DMG，也可以使用 DMG）；这种方式不自动安装更新命令。

## 使用

点击顶部菜单栏 **🐾**：

- **收起桌宠 / 显示桌宠**：隐藏宠物和小门，保持连接，纸条横幅仍显示；重启后记住收起状态。
- **配对与设置**：选择宠物、同步地址、房间码和开机启动。
- **退出**：结束应用并断开连接。

未配置同步服务时默认使用「本地单机体验模式」。该模式的串门和纸条是模拟，不会连接其他电脑。

## 双机配对与同步服务

GitHub 负责代码和安装包，**不是同步服务器**。真实双机互动需要两台电脑都能访问的中继服务。

### 局域网体验

在其中一台电脑运行（需要 Node.js）：

```bash
node server/local-relay/server.mjs
```

两台电脑填写运行中继的电脑的局域网地址，例如 `ws://192.168.1.20:8787`。该地址仅为示例。运行中继的电脑需要保持运行，关闭程序或休眠会中断同步；暂存纸条在进程重启后不保留。

### 异地使用

项目附带 Cloudflare Workers 服务端源码，但没有预先部署的地址。在自己的 Cloudflare 账号下部署后得到地址：

```bash
cd server/cloudflare-worker
npm install
npx wrangler login
npx wrangler deploy
```

部署前检查平台当前配额和费用，不保证永久免费。公网使用 `wss://你的服务域名`；`ws` 是未加密 WebSocket，`wss` 是 TLS 加密的 WebSocket。客户端也接受服务的 `http` / `https` 根地址，并分别转换为 `ws` / `wss`。普通网页或 GitHub 地址不会因此变成同步服务。

### 配对

两台 Mac 均关闭单机模式，填写**同一个服务根地址、同一个房间码**，选择不同宠物，再点击「保存并重新连接」。不要手动添加 `/room/...`，客户端会自动拼接。

当前服务仅凭房间码和角色区分连接，没有可靠的设备授权撤销、限流或端到端加密。不要发送敏感信息；私有 GitHub 仓库并不能保护公网同步接口。正式开放公网前应加固服务。

## 换电脑

1. 在旧电脑保存服务地址、房间码以及自己的角色，退出桌宠并关闭其开机启动。
2. 新电脑使用有仓库权限的 GitHub 账号下载安装。
3. 在新电脑填写相同地址和房间码，选择旧电脑的角色。

**本版不支持可靠的“新电脑绑定后自动撤销旧电脑权限”。**同角色的新连接会顶掉旧连接，但旧客户端会尝试重连，可能互相顶号。不要让新旧电脑同时登录同一个角色。

要彻底废弃旧配对，应让双方改用新的随机房间码，并妥善处理旧电脑上的应用和设置。自动换机解绑需要后续加入服务端设备凭据及撤销机制，不应仅依靠断开旧 WebSocket。

## 开发与发布

```bash
./scripts/run-dev.sh
./scripts/test.sh
./scripts/build-app.sh --universal
```

打包产物在 `dist/`，包含通用架构 ZIP、安装脚本和校验文件；环境支持创建磁盘镜像时额外生成 DMG。`com.petduo.macos` 与宠物协议 ID 保持不变，改名不会主动清除已有设置。

源码修改并提交后，在 Mac 上发布新版本：

```bash
./scripts/publish.sh 1.0.1
```

脚本先测试、编译，再推送提交和版本标签，上传完整资产到草稿，最后公开为**私有仓库内可见的 Release**。

GitHub Actions 默认不随 push/tag 自动运行，以免触发私有仓库的构建费用。确需云端构建时，可手动运行 Release 工作流，并确认已检查 Actions 配额和可能费用。不要重复使用已有版本号。
