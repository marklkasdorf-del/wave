import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers
import WaveCore

struct SettingsView: View {
    @ObservedObject var state: AppState
    let controller: AppController
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @State private var showingNew = false

    var body: some View {
        Form {
            Section {
                Picker("Which hand do you wave with?", selection: $state.dominantHand) {
                    Text("Left").tag(WaveCore.Chirality.left)
                    Text("Right").tag(WaveCore.Chirality.right)
                }
                .pickerStyle(.segmented)
                Text("\(Brand.name) only watches this hand, so the other one is free for the trackpad.")
                    .font(.caption).foregroundStyle(.secondary)
                if state.showDebug || state.swapHands {
                    Toggle("Left and right are swapped (camera reports them reversed)", isOn: $state.swapHands)
                        .font(.callout)
                }
            } header: { Text("Your hand") }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(teachSummary).font(.callout)
                        Text("Wave learns what your hand looks like, so it recognises you better.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Teach Wave…") { controller.showTeach(kinds: nil, includeRest: true) }
                }
                if state.poseModel != nil {
                    HStack {
                        Spacer()
                        Button("Forget what I taught", role: .destructive) { controller.forgetTaught() }
                    }
                }
            } header: { Text("Teach Wave") }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Slider(value: $state.sensitivity, in: 0...1) {
                        Text("Sensitivity")
                    } minimumValueLabel: { Text("Relaxed").font(.caption) } maximumValueLabel: { Text("Snappy").font(.caption) }
                    Text("Relaxed asks for longer holds. Snappy reacts faster.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach(state.allInfo) { info in
                    GestureMappingRow(state: state, controller: controller, info: info)
                }
                HStack {
                    Button { showingNew = true } label: { Label("New gesture", systemImage: "plus") }
                        .disabled(state.customGestures.count >= CustomGesture.limit)
                    if state.customGestures.count >= CustomGesture.limit {
                        Text("Up to \(CustomGesture.limit)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset to defaults") { state.mapping = .defaults }
                        .disabled(state.mapping == .defaults)
                }
            } header: { Text("What each gesture does") }

            Section {
                Toggle("Show pose bubble", isOn: $state.showBubble)
                Toggle("Sounds", isOn: $state.sounds)
                Toggle("Show a small label when a gesture works", isOn: $state.showHUD)
                Toggle("Reverse scroll direction", isOn: $state.reverseScroll)
                if state.showDebug || state.showTiming {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Show timing (frame to action, ms)", isOn: $state.showTiming)
                        Text("Adds the delay to the on-screen label and logs to ~/Library/Logs/Wave.log").font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Open \(Brand.name) when I log in", isOn: Binding(
                        get: { launchAtLogin },
                        set: { setLaunchAtLogin($0) }))
                    if let err = state.launchAtLoginError {
                        Text(err).font(.caption).foregroundStyle(.orange)
                    }
                }
                LabeledContent("Shortcut") {
                    Text(state.hotkeyRegistered ? "\(Brand.hotkeyGlyphs) turns \(Brand.name) on or off"
                                                : "\(Brand.hotkeyGlyphs) is used by another app")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            Text("\(Brand.name) \(Self.version)").font(.caption).foregroundStyle(.tertiary).padding(.bottom, 8)
        }
        .frame(width: 500, height: 720)
        .onAppear { launchAtLogin = (SMAppService.mainApp.status == .enabled) }
        .sheet(isPresented: $showingNew) { NewGestureSheet(controller: controller, isPresented: $showingNew) }
    }

    private var teachSummary: String {
        guard let m = state.poseModel, !m.isEmpty else { return "Not taught yet. Wave uses its built-in rules." }
        let n = state.allKinds.filter { m.has($0.modelLabel) }.count
        return "Wave knows your hand: \(n) gesture\(n == 1 ? "" : "s") learned" + (m.has(PoseModel.restLabel) ? " + rest." : ".")
    }

    static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { "v" + $0 } ?? "dev build"
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            state.launchAtLoginError = nil
        } catch {
            state.launchAtLoginError = "Couldn't change this. Try moving \(Brand.name) into Applications first."
        }
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }
}

/// One gesture: icon + name, an action dropdown, and (when needed) its website / app setting.
private struct GestureMappingRow: View {
    @ObservedObject var state: AppState
    let controller: AppController
    let info: GestureInfo

    private var action: GestureAction { state.mapping[info.kind] }

    private var choice: Binding<ActionChoice> {
        Binding(get: { action.choice }, set: { new in
            guard new != action.choice else { return }
            if new == .openWebsite, info.kind != .openPalm {
                state.mapping[info.kind] = .openWebsite(url: "", fullScreenSafari: false)
            } else {
                state.mapping[info.kind] = new.defaultAction
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(info.emoji)
                Text(info.name)
                if info.custom && !state.isTaught(info.kind) {
                    Text("not taught yet").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                if info.custom {
                    Button("Re-teach") { controller.showTeach(kinds: [info.kind], includeRest: false) }
                        .controlSize(.small)
                    Button { controller.deleteCustom(info.kind) } label: { Image(systemName: "trash") }
                        .controlSize(.small).help("Delete this gesture")
                }
                Picker("", selection: choice) {
                    ForEach(ActionChoice.choices(for: info.kind)) { Text($0.title).tag($0) }
                }
                .labelsHidden().frame(width: info.custom ? 160 : 190)
            }
            switch action {
            case .openWebsite(let url, let fs):
                websiteFields(url: url, fullScreen: fs)
            case .openApp(let path):
                HStack {
                    Text(path.isEmpty ? "No app chosen" : ((path as NSString).lastPathComponent as NSString).deletingPathExtension)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose App…") { chooseApp() }
                }.font(.callout)
            default:
                EmptyView()
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func websiteFields(url: String, fullScreen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Website", text: Binding(
                get: { url },
                set: { state.mapping[info.kind] = .openWebsite(url: $0, fullScreenSafari: fullScreen) }),
                      prompt: Text("example.com"))
                .textFieldStyle(.roundedBorder)
            HStack {
                Toggle("New full-screen Safari window", isOn: Binding(
                    get: { fullScreen },
                    set: { state.mapping[info.kind] = .openWebsite(url: url, fullScreenSafari: $0) }))
                    .font(.callout)
                Spacer()
                if info.kind == .openPalm {
                    Button("Test") { controller.testPanic() }
                }
            }
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose the app this gesture should open"
        if panel.runModal() == .OK, let url = panel.url {
            state.mapping[info.kind] = .openApp(path: url.path)
        }
    }
}


/// "+ New gesture": name it, pick an emoji and an action, then teach it.
private struct NewGestureSheet: View {
    let controller: AppController
    @Binding var isPresented: Bool
    @State private var name = ""
    @State private var emoji = CustomGesture.emojiChoices[0]
    @State private var choice: ActionChoice = .playPause

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New gesture").font(.system(size: 22, weight: .bold, design: .rounded))
            TextField("Name", text: $name, prompt: Text("Rock on")).textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 6) {
                Text("Emoji").font(.callout).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 6), count: 8), spacing: 6) {
                    ForEach(CustomGesture.emojiChoices, id: \.self) { e in
                        Button { emoji = e } label: {
                            Text(e).font(.system(size: 22)).frame(width: 36, height: 36)
                                .background(emoji == e ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }.buttonStyle(.plain)
                    }
                }
            }
            Picker("Does", selection: $choice) {
                ForEach(ActionChoice.allCases.filter { $0 != .none }) { Text($0.title).tag($0) }
            }
            Text("Next you'll show Wave the shape. Use something clearly different from the other gestures.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Teach it") {
                    let action: GestureAction = choice == .openWebsite
                        ? .openWebsite(url: "", fullScreenSafari: false) : choice.defaultAction
                    controller.createCustom(name: name.trimmingCharacters(in: .whitespaces), emoji: emoji, action: action)
                    isPresented = false
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 380)
    }
}
