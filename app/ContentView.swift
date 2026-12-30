import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView {
            ExploitView()
                .tabItem { Label("Exploit", systemImage: "bolt.shield") }
            ProcessListView()
                .tabItem { Label("Processes", systemImage: "list.bullet.rectangle") }
            MemoryView()
                .tabItem { Label("Memory", systemImage: "memorychip") }
            OverlayView()
                .tabItem { Label("Overlay", systemImage: "rectangle.on.rectangle") }
            LogView()
                .tabItem { Label("Log", systemImage: "doc.text") }
        }
    }
}

// MARK: - Exploit

private struct ExploitView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section("Status") {
                    LabeledContent("Device", value: model.deviceSummary)
                    LabeledContent("KRW", value: model.ready ? "READY" : "not running")
                    Text(model.exploitSummary)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    if !model.phaseText.isEmpty {
                        Text(model.phaseText)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                Section {
                    Button(action: { model.runExploit() }) {
                        HStack {
                            Image(systemName: "play.circle.fill")
                            Text(model.ready ? "KRW Active" : "Run Exploit")
                        }
                    }
                    .disabled(model.busy || model.ready)
                    Button(role: .destructive, action: { model.stopExploit() }) {
                        HStack {
                            Image(systemName: "stop.circle")
                            Text("Stop KRW (cleanup)")
                        }
                    }
                    .disabled(model.busy || !model.krwSessionActive)
                } footer: {
                    Text("KASLR → krw_init → layout resolution. The first run downloads and caches the exact kernelcache, so it needs network access. Moving KnivesHUD to the background restores kernel state; a SpringBoard overlay stays visible.")
                }
                Section("How to") {
                    Text("1. Run Exploit and wait for KRW ready.")
                    Text("2. Check Processes, or read/write process memory in Memory.")
                    Text("3. Enable the Overlay switch, then open the game and confirm the red tint and labels are on top.")
                    Text("4. Switch Overlay OFF while KnivesHUD is in the foreground with KRW active.")
                }
            }
            .navigationTitle("KnivesHUD")
        }
    }
}

// MARK: - Processes

private struct ProcessListView: View {
    @EnvironmentObject private var model: AppModel
    @State private var filter = ""

    private var filtered: [HudProcessRow] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if query.isEmpty { return model.processes }
        return model.processes.filter {
            $0.name.lowercased().contains(query) || String($0.pid).contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !model.processError.isEmpty {
                    Section {
                        Text(model.processError).foregroundColor(.red)
                    }
                }
                Section {
                    ForEach(filtered) { row in
                        Button(action: {
                            model.useProcessForMemory(pid: row.pid)
                        }) {
                            HStack(spacing: 8) {
                                Text(String(row.pid))
                                    .font(.system(.body, design: .monospaced))
                                    .frame(width: 64, alignment: .leading)
                                Text(row.name)
                                    .lineLimit(1)
                                Spacer()
                                Text(row.proc)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("\(model.processes.count) processes · source \(model.processSource)")
                } footer: {
                    Text("Tap a row to use its PID on the Memory tab.")
                }
            }
            .searchable(text: $filter, prompt: "Filter by name or pid")
            .navigationTitle("Processes")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Refresh") { model.refreshProcesses() }
                        .disabled(model.busy || !model.ready)
                }
            }
            .onAppear {
                if model.processes.isEmpty && model.ready && !model.busy {
                    model.refreshProcesses()
                }
            }
        }
    }
}

// MARK: - Memory

private struct MemoryView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("pid (e.g. 1234, 0 = kernel_task)", text: $model.memoryInputPid)
                        .keyboardType(.numberPad)
                } header: {
                    Text("Process")
                }
                Section("Read") {
                    TextField("address (hex)", text: $model.memoryInputAddress)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("length in bytes (max 1 MiB)", text: $model.memoryInputLength)
                        .keyboardType(.numberPad)
                    Button("Read Memory") { model.readMemory() }
                        .disabled(model.busy || !model.ready)
                }
                Section("Write") {
                    TextField("hex bytes, e.g. 01 02 0a ff", text: $model.memoryWriteHex)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Write Memory") { model.writeMemory() }
                        .disabled(
                            model.busy || !model.ready ||
                            model.memoryWriteHex.trimmingCharacters(
                                in: .whitespacesAndNewlines).isEmpty)
                }
                Section("Result") {
                    Text(model.memoryStatus.isEmpty ? "No read yet." : model.memoryStatus)
                        .font(.footnote)
                        .foregroundColor(
                            model.memoryStatus.contains("failed") ||
                            model.memoryStatus.contains("Invalid") ||
                            model.memoryStatus.contains("FAIL")
                            ? .red : .secondary)
                    if !model.memoryOutput.isEmpty {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(model.memoryOutput)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 360)
                    }
                }
            }
            .navigationTitle("Memory")
        }
    }
}

// MARK: - Overlay

private struct OverlayView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section("SpringBoard Overlay") {
                    Toggle(isOn: Binding(
                        get: { model.overlayEnabled },
                        set: { newValue in model.requestOverlay(newValue) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Overlay").font(.headline)
                            Text(model.overlayDetail)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .disabled(model.busy || !model.ready)
                }
                if !model.overlayPhase.isEmpty {
                    Section("Progress") {
                        Text(model.overlayPhase)
                            .font(.footnote)
                            .foregroundColor(.accentColor)
                    }
                }
                if !model.overlayError.isEmpty {
                    Section("Error") {
                        Text(model.overlayError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
                Section("Notes") {
                    Text("ON installs a window (windowLevel 1000000) in SpringBoard through RemoteCall: full-screen translucent red tint, centered “KnivesHUD” label, and a bottom black bar with a label. Touches pass through to the app underneath.")
                    Text("The overlay remains after KnivesHUD exits or moves to the background, matching the Terminus Demo overlay lifetime.")
                    Text("OFF asks SpringBoard to hide the tagged overlay window. It needs KRW active, so after a relaunch run Exploit again first.")
                    Text("RemoteCall borrows SpringBoard’s main thread and services its run loop between phases. ON typically takes 15–30 seconds.")
                }
            }
            .navigationTitle("Overlay")
        }
    }
}

// MARK: - Log

private struct LogView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("Documents/knives-hud.log")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Copy") {
                        UIPasteboard.general.string =
                            model.logLines.joined(separator: "\n")
                    }
                    .font(.footnote)
                    Button("Clear") { model.clearLog() }
                        .font(.footnote)
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(
                                Array(model.logLines.enumerated()),
                                id: \.offset
                            ) { item in
                                Text(item.element)
                                    .font(.system(size: 10, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(8)
                    }
                    .onChange(of: model.logLines.count) { _ in
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
            .navigationTitle("Log")
        }
    }
}
