import AppKit
import SwiftUI

public struct PairingSettingsView: View {
    @ObservedObject public var coordinator: PetCoordinator
    @ObservedObject public var settings: PairSettings
    @StateObject private var pairing: PairingClient
    @State private var inputCode = ""
    @State private var confirmJoin = false
    @State private var launchAtLogin = false
    @State private var launchError = ""
    @State private var serverDraft = ""
    @State private var roomDraft = ""

    public init(coordinator: PetCoordinator, settings: PairSettings) {
        self.coordinator = coordinator
        self.settings = settings
        self._pairing = StateObject(wrappedValue: PairingClient(settings:settings,sync:coordinator.syncClient))
        self._launchAtLogin = State(initialValue:settings.isLaunchAtLoginEnabled)
        self._serverDraft = State(initialValue:settings.serverURL)
        self._roomDraft = State(initialValue:settings.roomCode)
    }
    public var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack(spacing:10) {
                    Image(systemName:"pawprint.fill").font(.system(size:22,weight:.semibold))
                    VStack(alignment:.leading,spacing:4) {
                        Text("点点与悠悠").font(.headline)
                        Text(coordinator.connectionStatus.menuLabel).font(.caption).foregroundColor(statusColor).fixedSize(horizontal:false,vertical:true)
                    }
                    Spacer()
                }
                GroupBox("我的角色") {
                    VStack(spacing:10) {
                        Picker("我的桌宠",selection:$settings.myPet) {
                            ForEach(PetId.allCases) { pet in Text("\(pet.defaultPetName) · \(pet.breedLabel)").tag(pet) }
                        }.pickerStyle(.segmented).disabled(isConnected)
                        TextField("我的昵称",text:$settings.myName).textFieldStyle(.roundedBorder)
                    }.padding(6)
                }
                GroupBox("配对") {
                    VStack(alignment:.leading,spacing:12) {
                        Button("邀请对方") { pairing.issue(target:settings.partnerPet,mode:"join") }
                            .buttonStyle(.borderedProminent).disabled(pairing.busy)
                        HStack {
                            TextField("输入 4 位配对 / 换机码",text:$inputCode)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body,design:.monospaced))
                                .onChange(of:inputCode) { value in inputCode = String(value.filter { $0.isASCII && $0.isNumber }.prefix(4)) }
                            Button("连接") { confirmJoin = true }
                                .disabled(inputCode.count != 4 || pairing.busy)
                        }
                        if !pairing.code.isEmpty {
                            HStack {
                                Text(pairing.code).font(.system(size:32,weight:.semibold,design:.monospaced)).textSelection(.enabled)
                                Spacer()
                                Button("复制") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(pairing.code,forType:.string)
                                }
                                Button("取消") { pairing.cancelInvitation() }
                            }
                            Text("10 分钟有效 · 仅用一次").font(.caption).foregroundColor(.secondary)
                        }
                        if pairing.issuedStatus == "pending" {
                            VStack(alignment:.leading,spacing:8) {
                                Text("新设备请求：\(pairing.candidateName)").font(.subheadline)
                                Text(pairing.invitationMode == "transfer" ? "仅确认你认识的电脑；确认后旧电脑立即解绑。" : "确认是对方的电脑后再允许。")
                                    .font(.caption).foregroundColor(.secondary)
                                HStack {
                                    Button("允许连接") { pairing.approve() }.buttonStyle(.borderedProminent).disabled(pairing.busy)
                                    Button("拒绝") { pairing.cancelInvitation() }
                                }
                            }.padding(10).background(Color.accentColor.opacity(0.08)).cornerRadius(8)
                        }
                        if !pairing.joiningStatus.isEmpty {
                            HStack {
                                Text(pairing.joiningStatus).font(.caption).foregroundColor(.secondary)
                                if pairing.joiningStatus != "配对完成" { Button("取消") { pairing.cancelJoin() } }
                            }
                        }
                        if pairing.issuedStatus == "approved" { Text("已允许新设备连接").font(.caption).foregroundColor(.secondary) }
                        if !pairing.errorMessage.isEmpty { Text(pairing.errorMessage).font(.caption).foregroundColor(.red).textSelection(.enabled) }
                    }.padding(6)
                }
                DisclosureGroup("换电脑") {
                    HStack {
                        Button("生成我的换机码") { pairing.issue(target:settings.myPet,mode:"transfer") }
                        Button("帮对方换机") { pairing.issue(target:settings.partnerPet,mode:"transfer") }
                    }.disabled(pairing.busy).padding(.top,8)
                }
                GroupBox("显示与启动") {
                    VStack(spacing:10) {
                        HStack {
                            Text("桌宠大小")
                            Slider(value:$settings.petScale,in:0.85...1.35,step:0.05)
                            Text("\(Int(settings.petScale * 100))%").monospacedDigit().frame(width:40)
                        }
                        Toggle("开机启动",isOn:$launchAtLogin).onChange(of:launchAtLogin) { enabled in
                            if !settings.setLaunchAtLogin(enabled) {
                                launchAtLogin = settings.isLaunchAtLoginEnabled
                                launchError = "设置未保存，请从安装后的应用中重试。"
                            } else { launchError = "" }
                        }
                        if !launchError.isEmpty { Text(launchError).font(.caption).foregroundColor(.red) }
                    }.padding(6)
                }
                DisclosureGroup("高级设置") {
                    VStack(alignment:.leading,spacing:10) {
                        TextField("同步服务地址",text:$serverDraft).textFieldStyle(.roundedBorder)
                        SecureField("旧版配对密钥",text:$roomDraft).textFieldStyle(.roundedBorder)
                        Button("保存并重连") {
                            coordinator.syncClient.stop()
                            settings.serverURL = serverDraft
                            settings.roomCode = roomDraft
                            settings.localDemoMode = false
                            coordinator.applySettingsAndReconnect()
                        }
                        Toggle("本地演示（不连接对方）",isOn:$settings.localDemoMode)
                    }.padding(.top,8)
                }
            }.padding(18)
        }
        .frame(width:470,height:540)
        .onAppear { pairing.resume() }
        .onChange(of:settings.localDemoMode) { _ in coordinator.applySettingsAndReconnect() }
        .onChange(of:settings.serverURL) { serverDraft = $0 }
        .onChange(of:settings.roomCode) { roomDraft = $0 }
        .alert("连接到新配对？",isPresented:$confirmJoin) {
            Button("取消",role:.cancel) {}
            Button("继续") { pairing.join(code:inputCode) }
        } message: {
            Text("完成后替换此电脑当前的配对；还需生成码的电脑确认。")
        }
    }
    private var statusColor: Color {
        switch coordinator.connectionStatus {
        case .connected(let online): return online ? .green : .secondary
        case .revoked,.blocked: return .red
        case .localDemo,.connecting: return .orange
        case .disconnected: return .secondary
        }
    }
    private var isConnected: Bool {
        if case .connected = coordinator.connectionStatus { return true }
        return false
    }
}
