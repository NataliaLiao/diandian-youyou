import AppKit
import SwiftUI

public struct PairingSettingsView: View {
    @ObservedObject public var coordinator: PetCoordinator
    @ObservedObject public var settings: PairSettings

    @State private var copiedFeedback: Bool = false
    @State private var launchAtLogin: Bool = false
    @State private var transferInput = ""
    @State private var generatedTransfer = ""
    @State private var transferError = ""
    @State private var transferBusy = false
    @State private var confirmTakeover = false
    @State private var confirmNewRoom = false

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
                    }
                    .padding(6)
                }

                // 1v1 Sync Pairing
                GroupBox("双机配对与同步服务") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("本地演示（不连接对方）", isOn: $settings.localDemoMode)

                        if !settings.localDemoMode {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("同步服务地址")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                TextField("例如：wss://pet-duo-sync.yourname.workers.dev", text: $settings.serverURL)
                                    .textFieldStyle(.roundedBorder)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("配对密钥")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                HStack(spacing: 8) {
                                    TextField("32 位配对密钥", text: $settings.roomCode)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 14, weight: .semibold, design: .monospaced))

                                    Button("重新生成") {
                                        confirmNewRoom = true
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

                            DisclosureGroup("换电脑") {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Button("生成我的换机码") { generateTransfer(settings.myPet) }
                                        Button("帮对方换机") { generateTransfer(settings.partnerPet) }
                                    }
                                    .disabled(transferBusy)
                                    if !generatedTransfer.isEmpty {
                                        Text(generatedTransfer).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                        HStack {
                                            Text("10 分钟有效，仅能使用一次").font(.caption).foregroundColor(.secondary)
                                            Button("复制") {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(generatedTransfer, forType: .string)
                                            }
                                        }
                                    }
                                    SecureField("在新电脑输入换机码", text: $transferInput)
                                        .textFieldStyle(.roundedBorder)
                                    Button("在此电脑接管") { confirmTakeover = true }
                                        .disabled(transferInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    if !transferError.isEmpty { Text(transferError).font(.caption).foregroundColor(.red) }
                                }
                                .padding(.top, 8)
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
        .alert("接管这个角色？", isPresented: $confirmTakeover) {
            Button("取消", role: .cancel) {}
            Button("确认接管", role: .destructive) {
                coordinator.syncClient.takeOver(using: transferInput)
                transferInput = ""
            }
        } message: {
            Text("成功后旧电脑立即解绑，重启也无法自动连回。请确认已选择自己的宠物。")
        }
        .alert("创建新配对？", isPresented: $confirmNewRoom) {
            Button("取消", role: .cancel) {}
            Button("创建") {
                coordinator.syncClient.stop()
                settings.regenerateRoomCode()
                generatedTransfer = ""
            }
        } message: {
            Text("当前电脑将退出原房间；对方需要填写新的配对密钥。")
        }
        .onChange(of: settings.roomCode) { _ in generatedTransfer = ""; transferError = "" }
        .onChange(of: settings.myPet) { _ in generatedTransfer = ""; transferError = "" }
    }

    private var statusColor: Color {
        switch coordinator.connectionStatus {
        case .localDemo, .connecting:
            return .orange
        case .disconnected:
            return .gray
        case .revoked, .blocked:
            return .red
        case .connected(let online):
            return online ? .green : .secondary
        }
    }

    private func copyInviteInfo() {
        let partnerPet = settings.partnerPet
        let summary = """
        🐾 点点与悠悠 1v1 桌宠配对信息
        • 同步地址：\(settings.serverURL.isEmpty ? "（请填入已部署的同步地址）" : settings.serverURL)
        • 配对密钥：\(settings.roomCode)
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

    private func generateTransfer(_ pet: PetId) {
        transferBusy = true
        transferError = ""
        generatedTransfer = ""
        Task { @MainActor in
            defer { transferBusy = false }
            do { generatedTransfer = try await coordinator.syncClient.makeTransferCode(for: pet) }
            catch { transferError = error.localizedDescription }
        }
    }
}
