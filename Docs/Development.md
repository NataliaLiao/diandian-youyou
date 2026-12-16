# 构建和测试

本仓库从 [tomato-tmd/diandian-youyou v1.2.2](https://github.com/tomato-tmd/diandian-youyou/tree/v1.2.2) 分出，保留原应用标识 `com.petduo.macos` 和配对协议。默认服务为 `wss://diandian-youyou-sync.reminder-assistant.workers.dev`。客户端开发不要求部署自己的服务器。

## 在 Mac 上运行

需要 macOS 13 或更高版本和 Xcode Command Line Tools。客户端用 Swift、AppKit 和 SwiftUI 实现。

```bash
git clone https://github.com/NataliaLiao/diandian-youyou.git
cd diandian-youyou
./scripts/run-dev.sh
```

## 本地验证

安装 Node.js 和 npm 后，在仓库根目录运行以下命令。UI 测试需要可用的图形桌面。图片与配对测试使用本机模拟的 Cloudflare Worker 和独立测试房间。

```bash
npm ci --prefix server/cloudflare-worker
./scripts/test.sh
./scripts/test-sync.sh
./scripts/test-short-pairing.sh
```

| 脚本 | 检查内容 |
| --- | --- |
| `test.sh` | 菜单栏、隐藏与恢复、长文字展开与收起、排队、模拟粘贴与预览、安装校验和失败回滚 |
| `test-sync.sh` | Worker 类型检查和单元测试、双端同步、照片转码、双向传图、首张耗时、连发等待与续传、文字排队、取消、离线与旧版兼容 |
| `test-short-pairing.sh` | 四位码邀请、确认和设备迁移 |

如需生成界面示例，先创建空目录，再将环境变量 `PETDUO_TEST_OUTPUT` 设置为该目录的绝对路径。测试只使用内置素材和示例文字。

## 图片兼容性

- [图片处理](../Sources/PetDuo/Models/NoteImage.swift)会检查文件和像素尺寸、应用旋转信息、绘制到白色背景并压缩为 JPEG。
- [图片传输](../Sources/PetDuo/Engine/PhotoTransfer.swift)复用已有的实时 `note_react` 消息。双方先交换临时公钥，只有兼容的客户端回应后才发送内容。接收方校验、解码并展示图片后返回送达回执。中继仍参与身份认证和密钥转发。
- 提速由发送端控制，兼容 v1.3.0 图片版。首次发送时，相邻分片最少间隔 10 毫秒，图片质量、分片大小及加密方式保持不变。[客户端](../Sources/PetDuo/Engine/SyncClient.swift)按每条连接最近 10.5 秒的发送量调度，给中继每 10 秒 40 条的限制留出余量。图片使用前 36 个名额，普通消息可以用到第 38 个，最后两个留给传输控制和回执。连续发图时显示预计等待秒数，等待期间可以停止。测试耗时从调用发送到收到回执，使用本机中继时不包含公网延迟。
- [长纸条](../Sources/PetDuo/Windows/TopBannerView.swift)按实际排版高度决定是否展开。[窗口管理](../Sources/PetDuo/Windows/WindowManager.swift)负责保持横幅顶边位置和选择写纸条、看大图所用的屏幕。

## 打包和发布

```bash
APP_VERSION=1.3.1 ./scripts/build-app.sh --universal
(cd dist && shasum -a 256 -c SHA256SUMS.txt)
```

这两步仅在本地创建和检查 `dist/`。如需使用开发者签名，可以设置 `DEVELOPER_ID`。默认构建为本地签名，不包含 Apple 公证。

发布时使用全新的版本号，并让应用版本与标签一致。GitHub Release 需附上 `PetDuo-macOS-universal.zip`、`SHA256SUMS.txt` 和 `install.sh`，如有 DMG 也一并上传。确认资产齐全后再设为 Latest。维护者也可以在已登录 GitHub CLI、工作区干净且 `origin` 指向本 Fork 时使用 `scripts/publish.sh`，它会运行测试、构建、推送主分支和标签，并公开发布版本。

服务端部署细节见[上游开发文档](https://github.com/tomato-tmd/diandian-youyou/blob/v1.2.2/README.md)和 [PocketBay 说明](../server/pocketbay/README.md)。不要提交任何真实配置、聊天数据或服务密钥。
