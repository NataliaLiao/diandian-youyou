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

## 双机配对与同步服务（v1.1）

GitHub 负责安装包，不是同步服务器。**Cloudflare 同步服务已于 2026-12-14 完成部署并通过公网 Swift 客户端联调。**

在两台电脑的「配对与设置」中填写这个服务根地址：

```text
wss://diandian-youyou-sync.reminder-assistant.workers.dev
```

现有 v1.1.0 客户端即可连接，无需因为服务器上线再安装新版本。PocketBay 服务仍保留，但其 WebSocket 问题尚未修复，不用于当前配对。

两台电脑都升级 v1.1 后：

1. 关闭「本地演示」，填写上面的服务地址。
2. 由一方重新生成 **32 位随机配对密钥**，使用「复制配对信息」私下发给另一方。
3. 双方填写相同密钥，选择不同宠物，点击「保存并重新连接」。

双方显示「对方在线 · 已同步」后，互发一张纸条进行确认。切换到 Cloudflare 会在新服务建立独立房间，不会自动迁移 PocketBay 的绑定或纸条。

旧版 6 位房间码及 `/room/...` 无认证协议不再被新版服务接受，不会静默降级。配对密钥属于房间邀请凭据，请勿公开。公网传输加密，但不是端到端加密；服务端可以处理纸条内容。

设备凭据保存在这台 Mac 的钥匙串中，不随 iCloud 同步；服务器只存凭据摘要。应用更新后 macOS 可能再次要求允许钥匙串访问，拒绝时显示错误，不会重置凭据。首次领用尚未绑定的角色需要配对密钥；已绑定角色必须使用换机码才能接管。

### 换电脑：新设备接管，旧设备失效

1. 旧电脑「配对与设置 → 换电脑 → 生成我的换机码」。旧电脑不在手边时，可让对方在其在线电脑上点击「帮对方换机」。
2. 新电脑安装新版，填写原服务地址和配对密钥，选择自己的宠物。
3. 在「换电脑」中输入换机码，点击「在此电脑接管」，确认后完成。

换机码 **10 分钟内有效、只能用一次**；再次生成会使上一个失效。接管成功后旧设备立即断开，自动重连、重启和原设备凭据均无法恢复登录。旧设备若要再接管，必须重新取得有效换机码。

服务端持久化角色绑定和撤销记录；即使旧电脑当时离线，之后上线也会被拒绝。两台原有设备都无法访问且没有有效换机码时，不能绕过授权恢复原角色；需要双方建立新房间。

### PocketBay 部署

**当前阻塞（2026-12-14）**：部署 `19543`（项目 `4429`）的 HTTP 健康、绑定和换机接口正常；公网 WebSocket 请求在进入应用前被拒绝。服务器协议诊断明确为 `duplicate_host_header`。需要平台保证升级转发请求只有一个 `Host` 请求头，并保留 `Connection: Upgrade`、`Upgrade: websocket` 和 `Authorization`。不要放宽 HTTP 解析器去接受歧义请求。

已实际验证 `/data` 跨版本持久化：部署 `19542` 创建的设备绑定和撤销记录，在 `19543` 替换容器后仍生效。平台未执行表结构验收；此结论来自合成测试房间的业务验证。

平台修复后，运行 `.build/checks/SyncIntegration https://diandian-youyou.pocketbay.app` 验证完整流程，全部通过后才将该地址标为可用。该测试创建隔离的随机测试房间，不读取真实配对信息。

整个仓库上传为一个项目。根目录 `main.py` 运行可移植同步服务，根目录 `requirements.txt` 声明依赖；macOS 原生桌宠继续下载安装使用，不是网页前端。

PocketBay 注入 `PORT` 和 `POCKETBAY_DATA_DIR=/data`；服务监听 `0.0.0.0`，SQLite 文件固定为 `/data/petduo.sqlite`，由应用启动时创建结构。必须保留整个持久卷，单进程运行，不能扩为多副本。

```bash
pip install -r requirements.txt
python main.py
python Tests/test-pocketbay.py
```

应用不输出房间标识、设备凭据或纸条内容；TLS 由平台终止，同一个域名承载 HTTPS 与 WSS。详见 `server/pocketbay/README.md`。

### Cloudflare 当前服务与测试

新版以 Cloudflare SQLite Durable Object 为统一服务端，使用可休眠 WebSocket，减少空闲资源消耗。旧 Node 中继仍保留供 v1.0 本地实验，不支持新协议，也不要对公网开放。

本次已从账号控制台确认使用 Workers 免费套餐，未进行付费升级。免费额度存在限制，不承诺无限可用。公网验证使用独立合成房间，不读取用户真实配对信息。

已通过 7 项真实 Swift 公网联调，并验证重新部署后设备绑定、旧凭据撤销及离线纸条仍保留；纸条确认后不再重复交付。双方仍需在各自网络下完成一次实际配对。

```bash
cd server/cloudflare-worker
npm ci
npm run typecheck
npm test
npx wrangler dev --ip 127.0.0.1
```

本机测试可用 `http://127.0.0.1:8787`；普通局域网 HTTP 传输不用于新版设备凭据，异地使用 WSS。

部署前登录自己的 Cloudflare 账号并确认套餐/配额：

```bash
npx wrangler login
npx wrangler deploy
```

不要启用付费套餐或认为免费额度无限。部署后将 CLI 输出的根地址填到客户端，不要手动添加 `/v2/rooms/...`。

## 开发与发布

```bash
./scripts/run-dev.sh
./scripts/test.sh
./scripts/test-sync.sh
./scripts/build-app.sh --universal
```

打包产物在 `dist/`，包含通用架构 ZIP、安装脚本和校验文件；环境支持创建磁盘镜像时额外生成 DMG。`com.petduo.macos` 与宠物协议 ID 保持不变，改名不会主动清除已有设置。

源码修改并提交后，在 Mac 上发布新版本：

```bash
./scripts/publish.sh 1.1.1
```

脚本先测试、编译，再推送提交和版本标签，上传完整资产到草稿，最后公开为**私有仓库内可见的 Release**。

GitHub Actions 默认不随 push/tag 自动运行，以免触发私有仓库的构建费用。确需云端构建时，可手动运行 Release 工作流，并确认已检查 Actions 配额和可能费用。不要重复使用已有版本号。
