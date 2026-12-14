import AppKit
import SwiftUI

public struct PairingSettingsView: View {
    @ObservedObject public var coordinator: PetCoordinator
    @ObservedObject public var settings: PairSettings

    @State private var copiedFeedback: Bool = false
    @State private var launchAtLogin: Bool = false

    public init(coordinator: PetCoordinator, settings: PairSettings) {
        self.coordinator = coordinator
        self.settings = settings
        self._launchAtLogin = State(initialValue: settings.isLaunchAtLoginEnabled)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header status card
                HStack(spacing: 12) {
                    if let img = SpriteBank.shared.firstFrame(for: settings.myPet) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 48, height: 48)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("点点与悠悠 · 1v1 桌面双宠")
                            .font(.system(size: 15, weight: .semibold))
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 8, height: 8)
                            Text(coordinator.connectionStatus.menuLabel)
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                // Identity & Pet Selection
                GroupBox("我的角色与昵称") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("我的桌宠", selection: $settings.myPet) {
                            ForEach(PetId.allCases) { pet in
                                Text("\(pet.emoji) \(pet.defaultPetName)（\(pet.breedLabel)）").tag(pet)
                            }
                        }
                        .pickerStyle(.segmented)

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("我的昵称")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                TextField("例如：小满", text: $settings.myName)
                                    .textFieldStyle(.roundedBorder)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("对方昵称")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                TextField("例如：阿屿", text: $settings.partnerName)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                        Text("两人只需选不同的宠物（一只选悠悠、一只选点点）并填写相同的 6 位配对码即可连线。")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .padding(6)
                }

                // 1v1 Sync Pairing
                GroupBox("双机配对与同步服务") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("本地单机体验模式（不连服务器，可直接预览所有互动）", isOn: $settings.localDemoMode)

                        if !settings.localDemoMode {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("同步服务地址（Cloudflare Worker 或局域网转发）")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                TextField("例如：wss://pet-duo-sync.yourname.workers.dev", text: $settings.serverURL)
                                    .textFieldStyle(.roundedBorder)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("6 位配对房间码")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                HStack(spacing: 8) {
                                    TextField("6 位数字或字母", text: $settings.roomCode)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 14, weight: .semibold, design: .monospaced))

                                    Button("重新生成") {
                                        settings.regenerateRoomCode()
                                    }

                                    Button(copiedFeedback ? "已复制 ✓" : "复制配对信息") {
                                        copyInviteInfo()
                                    }
                                }
                            }

                            HStack {
                                Button("保存并重新连接") {
                                    coordinator.applySettingsAndReconnect()
                                }
                                .buttonStyle(.borderedProminent)
                                Spacer()
                            }
                        } else {
                            HStack(spacing: 8) {
                                Button("模拟对方穿门来串门 🚪") {
                                    coordinator.simulatePartnerVisitInDemo()
                                }
                                Button("测试收到纸条横幅 💌") {
                                    coordinator.sendPaperNote(text: "今天也要开心呀~", tag: "💕")
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                // Appearance & System
                GroupBox("桌面显示与系统") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("桌宠大小")
                                .font(.system(size: 12))
                            Slider(value: $settings.petScale, in: 0.85...1.35, step: 0.05)
                            Text("\(Int(settings.petScale * 100))%")
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(width: 38, alignment: .trailing)
                        }

                        Toggle("开机自动启动（需打包为 .app 后生效）", isOn: $launchAtLogin)
                            .onChange(of: launchAtLogin) { newValue in
                                let ok = settings.setLaunchAtLogin(newValue)
                                if !ok {
                                    launchAtLogin = settings.isLaunchAtLoginEnabled
                                }
                            }
                    }
                    .padding(6)
                }
            }
            .padding(18)
        }
        .frame(width: 470, height: 540)
        .onChange(of: settings.localDemoMode) { _ in
            coordinator.applySettingsAndReconnect()
        }
    }

    private var statusColor: Color {
        switch coordinator.connectionStatus {
        case .localDemo, .connecting:
            return .orange
        case .disconnected:
            return .gray
        case .connected(let online):
            return online ? .green : .secondary
        }
    }

    private func copyInviteInfo() {
        let partnerPet = settings.partnerPet
        let summary = """
        🐾 点点与悠悠 1v1 桌宠配对信息
        • 同步地址：\(settings.serverURL.isEmpty ? "（请填入已部署的同步地址）" : settings.serverURL)
        • 配对房间码：\(settings.roomCode)
        • 你的角色：\(partnerPet.emoji) \(partnerPet.defaultPetName)（\(partnerPet.breedLabel)）
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary, forType: .string)
        copiedFeedback = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            copiedFeedback = false
        }
    }
}
