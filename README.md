# 点点与悠悠

macOS 13+ 原生双人桌宠：**点点是西高地，悠悠是暹罗猫**。支持 Apple Silicon 和 Intel。

## 安装与更新（公开仓库，无需 GitHub 登录）

仓库：`tomato-tmd/diandian-youyou`。任何人都可下载，不需要仓库授权、GitHub 账号或安装 `gh`。

首次安装（一行；完整下载成功后才执行脚本）：

```bash
(set -e; d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT; curl -q -fL --proto '=https' --proto-redir '=https' https://github.com/tomato-tmd/diandian-youyou/releases/latest/download/install.sh -o "$d/install.sh"; bash "$d/install.sh")
```

以前安装过私有仓库版的用户也可运行这条命令，将更新器迁移为免登录版本；不会清除配对或钥匙串凭据。

以后更新（一行，无需重新填写配对信息）：

```bash
~/.local/bin/petduo update
```

如果 `~/.local/bin` 已加入 PATH，也可使用 `petduo update`。安装与更新仅使用 macOS 自带工具，不修改 shell 配置，不读取 GitHub Token。

默认安装到 `~/Applications/点点与悠悠.app`；若 `/Applications` 已有同名应用，则更新该位置。安装器会验证 SHA-256、应用标识、版本和代码签名，下载/校验失败不影响旧版，替换失败自动尝试恢复旧版。

安装包使用本地 Ad-hoc 签名，**未进行 Apple 公证**。系统若拦截首次打开，请先确认下载来源，再在「系统设置 → 隐私与安全性」中处理「仍要打开」。安装器不会清除隔离标记或关闭系统安全检查。

也可以直接从 Releases 下载 ZIP 并解压 `.app`，拖入「应用程序」（如该版本提供 DMG，也可以使用 DMG）；这种方式不自动安装更新命令。

## 使用

点击顶部菜单栏 **🐾**：

- **收起桌宠 / 显示桌宠**：隐藏宠物和小门，保持连接，纸条横幅仍显示；重启后记住收起状态。
- **配对与设置**：选择宠物、同步地址、房间码和开机启动。
- **退出**：结束应用并断开连接。

未配置同步服务时默认使用「本地单机体验模式」。该模式的串门和纸条是模拟，不会连接其他电脑。

## 配对与换机（v1.2）

同步地址已内置，正常使用不用填写。v1.2.1 菜单栏使用两个错落的小脚印，保留随系统明暗自动适配的单色效果。

### 第一次配对

1. 你选择自己的宠物，点击「邀请对方」，获得 **4 位数字码**。
2. 对方输入这 4 位数字，点击「连接」。
3. 你确认新设备名称是对方的电脑，点击「允许连接」。对方自动获得另一只宠物。

配对成功后保存到本机，之后打开自动连接，不再输入配对码。已有 v1.1 配对升级后保留，无需重配。

配对码 **10 分钟有效、仅用一次**。每个网络 10 分钟最多 5 次新的兑换尝试。4 位码只用于找到邀请，不是登录密码；未得到生成码的电脑确认前，不会发放房间或设备权限。发现陌生设备请求，点击「拒绝」后重新生成。

### 换电脑

1. 旧电脑展开「换电脑」，点击「生成我的换机码」。旧电脑不在身边时，让对方点击「帮对方换机」。
2. 新电脑只需输入这 4 位数字，不用填写地址、长密钥或手选角色。
3. 生成码的电脑点击「允许连接」，新电脑继承原角色，旧电脑立即解绑，重启也不能用旧凭据抢回。

两台已授权电脑都无法访问时，不能绕过授权恢复原房间；需双方建立新配对。更新应用不会清除已有绑定。

### 高级设置

默认服务：

```text
wss://diandian-youyou-sync.reminder-assistant.workers.dev
```

服务地址、旧版 32 位配对密钥和本地演示开关放在「高级设置」。自定义服务需要兼容相应协议；4 位配对目前由 Cloudflare 服务提供，PocketBay 备用服务仍仅实现 v2。

GitHub 负责安装包，不是同步服务器。连接通过 TLS 加密，但不是端到端加密；服务运营方仍可处理纸条内容。设备凭据保存在本机钥匙串，不随 iCloud 同步，服务端只存摘要。macOS 若询问钥匙串访问，请核对应用后允许，不要通过删除凭据绕过。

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
./scripts/test-short-pairing.sh
./scripts/build-app.sh --universal
```

打包产物在 `dist/`，包含通用架构 ZIP、安装脚本和校验文件；环境支持创建磁盘镜像时额外生成 DMG。`com.petduo.macos` 与宠物协议 ID 保持不变，改名不会主动清除已有设置。

源码修改并提交后，在 Mac 上发布新版本：

```bash
./scripts/publish.sh 1.2.3
```

脚本先测试、编译，再推送提交和版本标签，上传完整资产到草稿，最后发布为公开 Release。

GitHub Actions 默认不随 push/tag 自动运行，避免意外触发构建。确需云端构建时，可手动运行 Release 工作流，并确认已检查 Actions 配额和可能费用。不要重复使用已有版本号。

## 公开范围

公开内容包括源码、提交历史、宠物资源图片和发布安装包。真实配对数据、纸条与设备凭据不在仓库中；公开仓库不会取消服务端设备认证和配对确认。请勿将邀请信息、配置密钥或数据库提交到 Git。
