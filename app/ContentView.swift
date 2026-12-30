import SwiftUI
import UIKit

private struct WebShellView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> KREWebViewController {
        return KREWebViewController()
    }

    func updateUIViewController(_ uiViewController: KREWebViewController,
                                context: Context) {
    }
}

struct ContentView: View {
    @StateObject private var model = EngineModel()

    var body: some View {
        VStack(spacing: 0) {
            topBar
            WebShellView()
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $model.showSettings) {
            SettingsView().environmentObject(model)
        }
    }

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Circle()
                    .fill(model.ready ? Color.green : Color.gray)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.ready ? "KRW READY" : "KRW OFF")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                    Text(model.writeEnabled ? "WRITE (opt-in)" : "READ-ONLY")
                        .font(.caption2)
                        .foregroundColor(model.writeEnabled ? .orange : .secondary)
                }
                if model.busy && !model.busyLabel.isEmpty {
                    Text(model.busyLabel)
                        .font(.caption2)
                        .foregroundColor(.accentColor)
                        .lineLimit(1)
                }
                Spacer()
                Button(model.ready ? "KRW Active" : "Run Exploit") {
                    model.runExploit()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.busy || model.ready)
                Button {
                    model.showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if !model.phaseText.isEmpty {
                Text(model.phaseText)
                    .font(.caption2)
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
            }
            if model.mcpRunning {
                HStack(spacing: 6) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.caption2)
                        .foregroundColor(.green)
                    Text("MCP \(model.mcpEndpoint)  token=\(model.mcpToken)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(red: 0.09, green: 0.10, blue: 0.13))
    }
}

private struct SettingsView: View {
    @EnvironmentObject private var model: EngineModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Status") {
                    LabeledContent("Device", value: model.deviceSummary)
                    LabeledContent("KRW", value: model.ready ? "READY" : "not running")
                    LabeledContent("Attached", value: model.attachedLabel)
                    Text(model.exploitSummary)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button(role: .destructive) {
                        model.stopExploit()
                    } label: {
                        Text("Stop KRW (cleanup)")
                    }
                    .disabled(model.busy || !model.krwSessionActive)
                }
                Section {
                    Toggle(isOn: Binding(
                        get: { model.writeEnabled },
                        set: { newValue in model.setWriteAccess(newValue) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Memory writes (opt-in)").font(.headline)
                            Text(model.writeStatus)
                                .font(.caption)
                                .foregroundColor(model.writeEnabled ? .orange : .secondary)
                        }
                    }
                    .disabled(model.busy || !model.ready)
                } header: {
                    Text("Write policy")
                } footer: {
                    Text("Read-only is the default: H5GG setValue/editAll, MCP write_memory/set_value and any other write are refused while this is off. Enabling runs a write/readback self-test on this app's own marker. Target processes are never injected; all access is kernel R/W from outside.")
                }
                Section {
                    Toggle("LAN MCP server", isOn: Binding(
                        get: { model.mcpRunning },
                        set: { newValue in model.setMCPEnabled(newValue) }
                    ))
                    .disabled(model.busy)
                    HStack {
                        Text("Port")
                        TextField("8765", text: $model.mcpPortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .disabled(model.mcpRunning)
                    }
                    if model.mcpRunning {
                        Text(model.mcpEndpoint)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Text("token: \(model.mcpToken)")
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Button("Copy endpoint + token") {
                            UIPasteboard.general.string =
                                "\(model.mcpEndpoint) \(model.mcpToken)"
                        }
                    }
                    if !model.mcpError.isEmpty {
                        Text(model.mcpError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                } header: {
                    Text("MCP (LAN agents)")
                } footer: {
                    Text("POST JSON-RPC 2.0 to /mcp with Authorization: Bearer <token> or X-API-Key. The token is random per launch. Write tools return errors while read-only mode is active. The server stops when the app goes to the background.")
                }
                Section("Overlay") {
                    Toggle("SpringBoard overlay (AXUIPassiveWindow + EXIT)", isOn: Binding(
                        get: { model.overlayEnabled },
                        set: { newValue in model.setOverlayEnabled(newValue) }
                    ))
                    .disabled(model.busy || !model.ready)
                    if !model.overlayStatus.isEmpty {
                        Text(model.overlayStatus)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                Section {
                    Toggle(isOn: Binding(
                        get: { model.floatingIconEnabled },
                        set: { newValue in model.setFloatingIcon(newValue) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Floating H5 icon + H5GG menu").font(.headline)
                            Text(model.floatingIconStatus)
                                .font(.caption)
                                .foregroundColor(model.floatingIconEnabled ? .green : .secondary)
                        }
                    }
                    .disabled(model.busy || !model.ready)
                } header: {
                    Text("SpringBoard overlay menu (GlobalView-style)")
                } footer: {
                    Text("Creates interactive SpringBoard UIWindows: a 56×56 H5 icon (level 1000002) and a 370×600 floating menu (level 1000001) hosting a WKWebView (UIWebView fallback) that loads H5GG Index.html from the local 127.0.0.1 HTTP server. Tap the icon to toggle the menu over the game; h5gg.* calls are forwarded by synchronous XHR to the app's kernel R/W engine. HUD ESP drawing stays on the touch-through AXUIPassiveWindow (level 1000000). Keep-alive ON is required for this to keep working while the game is in front.")
                }
                Section {
                    Toggle(isOn: Binding(
                        get: { model.keepAliveEnabled },
                        set: { newValue in model.setKeepAlive(newValue) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep alive in background").font(.headline)
                            Text(model.keepAliveStatus)
                                .font(.caption)
                                .foregroundColor(model.keepAliveEnabled ? .green : .secondary)
                        }
                    }
                } header: {
                    Text("Background keep-alive")
                } footer: {
                    Text("ON plays a silent audio loop (AVAudioSession playback + mixWithOthers, UIBackgroundModes audio) so KRW, the overlay 127.0.0.1 HTTP server, the SpringBoard menu/icon WebViews and native HUD loops keep working while the game is in front. OFF is the safe default: backgrounding stops the server/loops and deinitializes KRW (static SpringBoard windows remain but are inert).")
                }
                Section("Web UI") {
                    Button("Reload bundled H5GG Index.html") {
                        model.reloadUI()
                    }
                    Button("Clear log") {
                        model.clearLog()
                    }
                }
                Section("Log") {
                    ScrollView {
                        Text(model.logLines.joined(separator: "\n"))
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 320)
                    Button("Copy log") {
                        UIPasteboard.general.string =
                            model.logLines.joined(separator: "\n")
                    }
                }
            }
            .navigationTitle("KRW Engine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
