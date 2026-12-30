import SwiftUI
import UIKit

private func formatByteCount(_ bytes: UInt64) -> String {
    if bytes >= 1024 * 1024 * 1024 {
        return String(format: "%.2f GiB", Double(bytes) / Double(1024 * 1024 * 1024))
    }
    if bytes >= 1024 * 1024 {
        return String(format: "%.2f MiB", Double(bytes) / Double(1024 * 1024))
    }
    if bytes >= 1024 {
        return String(format: "%.1f KiB", Double(bytes) / 1024.0)
    }
    return "\(bytes) B"
}

struct ContentView: View {
    @EnvironmentObject private var model: EngineModel

    var body: some View {
        TabView {
            ExploitView()
                .tabItem { Label("Exploit", systemImage: "bolt.shield") }
            ProcessListView()
                .tabItem { Label("Process", systemImage: "list.bullet.rectangle") }
            MemoryView()
                .tabItem { Label("Memory", systemImage: "memorychip") }
            ScannerView()
                .tabItem { Label("Scanner", systemImage: "magnifyingglass") }
            ToolsView()
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
        }
    }
}

// MARK: - Shared banner

private struct AttachedBanner: View {
    @EnvironmentObject private var model: EngineModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.isAttached ? "link.circle.fill" : "link.circle")
                .foregroundColor(model.isAttached ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.attachedLabel)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(model.writeEnabled
                     ? "WRITE ACCESS ENABLED (opt-in)"
                     : "READ-ONLY mode (default)")
                    .font(.caption2)
                    .foregroundColor(model.writeEnabled ? .orange : .secondary)
            }
            Spacer()
            Text(model.ready ? "KRW READY" : "KRW OFF")
                .font(.caption2.bold())
                .foregroundColor(model.ready ? .green : .secondary)
        }
    }
}

// MARK: - Exploit

private struct ExploitView: View {
    @EnvironmentObject private var model: EngineModel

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
                            .foregroundColor(.accentColor)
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
                    Text("KASLR → krw_init → layout resolution. The first run downloads and caches the exact kernelcache, so it needs network access. Moving KRW Engine to the background restores kernel state; a SpringBoard overlay stays visible.")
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
                    Text("Read-only is the default: pm_write, scanner edits, freeze rewrites and JS mem.write are all refused while this is off. Enabling runs a write/readback self-test on this app's own marker. No code is ever injected into the target process; all access is kernel R/W from outside.")
                }
                Section("How to") {
                    Text("1. Run Exploit and wait for KRW ready.")
                    Text("2. Process tab: refresh and tap a process to attach.")
                    Text("3. Memory tab: inspect vm_map regions, read/write hex, or pick a region for scanning.")
                    Text("4. Scanner tab: exact scan (i32/i64/f32/f64/u8), change the value in the game, Next Scan, edit/freeze a candidate.")
                    Text("5. Tools tab: JavaScriptCore scripts, SpringBoard overlay switch, full log.")
                }
            }
            .navigationTitle("KRW Engine")
        }
    }
}

// MARK: - Processes

private struct ProcessListView: View {
    @EnvironmentObject private var model: EngineModel
    @State private var filter = ""

    private var filtered: [KREProcessRow] {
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
                Section("Attached") {
                    AttachedBanner()
                }
                if !model.processError.isEmpty {
                    Section {
                        Text(model.processError).foregroundColor(.red)
                    }
                }
                Section {
                    ForEach(filtered) { row in
                        Button(action: { model.attach(row) }) {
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
                                if let attached = model.attachedPid,
                                   attached == Int32(bitPattern: row.pid) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("\(model.processes.count) processes · source \(model.processSource)")
                } footer: {
                    Text("Tap a row to attach. The target process is only ever read/written through kernel R/W — no injection, threads, hooks or RemoteCall in the target.")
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
    @EnvironmentObject private var model: EngineModel

    var body: some View {
        NavigationStack {
            List {
                Section("Attached") {
                    AttachedBanner()
                }
                Section {
                    Button(action: { model.refreshRegions() }) {
                        HStack {
                            Image(systemName: "arrow.clockwise")
                            Text("Refresh vm_map regions")
                        }
                    }
                    .disabled(model.busy || !model.ready || !model.isAttached)
                    if !model.regionError.isEmpty {
                        Text(model.regionError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                    ForEach(Array(model.regions.prefix(500))) { region in
                        Button(action: { model.selectRegion(region) }) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(region.protString)
                                        .font(.system(.caption, design: .monospaced))
                                        .frame(width: 34, alignment: .leading)
                                    Text(String(format: "0x%llx - 0x%llx",
                                                region.start, region.end))
                                        .font(.system(.caption, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    if model.selectedRegionId == region.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                                Text("size \(formatByteCount(region.size))"
                                     + (region.isSubMap ? " · submap" : ""))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    if model.regions.count > 500 {
                        Text("Showing first 500 of \(model.regions.count) regions.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } header: {
                    Text("vm_map regions (\(model.regions.count))")
                } footer: {
                    Text("Tap a region to use it as the Scanner's scan range (scope: selected region).")
                }
                Section("Read") {
                    TextField("address (hex, e.g. 0x100000000)", text: $model.memoryInputAddress)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("length in bytes (max 1 MiB)", text: $model.memoryInputLength)
                        .keyboardType(.numberPad)
                    Button("Read Memory") { model.readMemory() }
                        .disabled(model.busy || !model.ready || !model.isAttached)
                }
                Section("Write (opt-in)") {
                    TextField("hex bytes, e.g. 01 02 0a ff", text: $model.memoryWriteHex)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Write Memory") { model.writeMemory() }
                        .disabled(
                            model.busy || !model.ready || !model.isAttached ||
                            !model.writeEnabled ||
                            model.memoryWriteHex.trimmingCharacters(
                                in: .whitespacesAndNewlines).isEmpty)
                }
                Section("Result") {
                    Text(model.memoryStatus.isEmpty ? "No read yet." : model.memoryStatus)
                        .font(.footnote)
                        .foregroundColor(
                            model.memoryStatus.contains("failed") ||
                            model.memoryStatus.contains("Invalid") ||
                            model.memoryStatus.contains("FAILED") ||
                            model.memoryStatus.contains("refused")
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

// MARK: - Scanner

private struct ScannerView: View {
    @EnvironmentObject private var model: EngineModel

    var body: some View {
        NavigationStack {
            List {
                Section("Attached") {
                    AttachedBanner()
                }
                Section {
                    Picker("Type", selection: $model.scanTypeIndex) {
                        ForEach(KREValueTypeOption.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    TextField("value (e.g. 100, 0x64, 1.5)", text: $model.scanValue)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Scope", selection: $model.scanScopeIndex) {
                        Text("rw- regions").tag(0)
                        Text("all readable").tag(1)
                        Text("selected region").tag(2)
                    }
                    TextField("budget in MiB (1-256)", text: $model.scanBudgetMiB)
                        .keyboardType(.numberPad)
                    HStack {
                        Button("New Scan") { model.newScan() }
                            .buttonStyle(.borderless)
                        Spacer()
                        Button("Next Scan") { model.nextScan() }
                            .buttonStyle(.borderless)
                    }
                    .disabled(model.busy || !model.ready || !model.isAttached)
                    if !model.scanStatus.isEmpty {
                        Text(model.scanStatus)
                            .font(.footnote)
                            .foregroundColor(
                                model.scanStatus.contains("failed") ||
                                model.scanStatus.contains("Invalid") ||
                                model.scanStatus.contains("read-only") ||
                                model.scanStatus.contains("Attach") ||
                                model.scanStatus.contains("Run the")
                                ? .red : .secondary)
                    }
                } header: {
                    Text("Exact scan (read-only)")
                } footer: {
                    Text("New Scan reads \(model.scanScopeIndex == 0 ? "rw- regions" : model.scanScopeIndex == 1 ? "all readable regions" : "the selected region") page by page through kernel R/W. Change the value in the game (or let it change), enter the new value and tap Next Scan to filter candidates. Budget bounds successfully read bytes; scanning stops with an incomplete warning when reached.")
                }
                Section {
                    if model.scanCandidates.isEmpty {
                        Text("No candidates yet.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(model.scanCandidates) { row in
                            Button(action: { model.selectCandidate(row) }) {
                                HStack(spacing: 8) {
                                    Text(row.addressHex)
                                        .font(.system(.caption, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(row.value)
                                        .font(.system(.caption, design: .monospaced))
                                        .lineLimit(1)
                                    if model.selectedCandidateId == row.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("Candidates (\(model.scanCandidates.count) shown)")
                } footer: {
                    if model.scanTruncated {
                        Text("Incomplete scan: not all regions/bytes were scanned. Raise the budget or pick a smaller region.")
                    } else {
                        Text("Tap a candidate to select it for editing or freezing.")
                    }
                }
                Section("Selected candidate") {
                    if let candidate = model.selectedCandidate {
                        Text(candidate.addressHex)
                            .font(.system(.body, design: .monospaced))
                        Text("current value: \(candidate.value)")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        TextField("new value", text: $model.editValue)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        HStack {
                            Button("Write Value") { model.editSelectedCandidate() }
                                .buttonStyle(.borderless)
                                .disabled(model.busy || !model.ready || !model.writeEnabled)
                            Spacer()
                            Button("Freeze") { model.freezeSelectedCandidate() }
                                .buttonStyle(.borderless)
                                .disabled(model.busy || !model.ready || !model.writeEnabled)
                        }
                    } else {
                        Text("Tap a candidate above to select it.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                Section("Freeze (periodic rewrite)") {
                    Text(model.freezeDetail)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    ForEach(model.frozenEntries) { entry in
                        HStack(spacing: 8) {
                            Text(entry.label)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            Button("Unfreeze") { model.unfreeze(entry) }
                                .font(.footnote)
                                .buttonStyle(.borderless)
                        }
                    }
                    if !model.frozenEntries.isEmpty {
                        Button("Clear all frozen", role: .destructive) {
                            model.clearFreeze()
                        }
                    }
                }
            }
            .navigationTitle("Scanner")
        }
    }
}

// MARK: - Tools

private struct ToolsView: View {
    @EnvironmentObject private var model: EngineModel

    var body: some View {
        NavigationStack {
            List {
                Section("Attached") {
                    AttachedBanner()
                }
                Section("Tools") {
                    NavigationLink("Script (JavaScriptCore)") {
                        ScriptView()
                    }
                    NavigationLink("Overlay (SpringBoard AXUIPassiveWindow + preview)") {
                        OverlayView()
                    }
                    NavigationLink("Log") {
                        LogView()
                    }
                }
                Section("Policy") {
                    Text("Target processes are never injected. Game/process access is kernel R/W external reads by default (read-only). Writes require the opt-in toggle on the Exploit tab.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Tools")
        }
    }
}

// MARK: - Script

private struct ScriptView: View {
    @EnvironmentObject private var model: EngineModel

    var body: some View {
        List {
            Section("Attached") {
                AttachedBanner()
            }
            Section("JavaScript") {
                TextEditor(text: $model.scriptSource)
                    .font(.system(.caption, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 280)
            }
            Section {
                Button("Run Script") { model.runScript() }
                    .disabled(model.busy || !model.ready || !model.isAttached)
                if !model.scriptStatus.isEmpty {
                    Text(model.scriptStatus)
                        .font(.footnote)
                        .foregroundColor(
                            model.scriptStatus.hasPrefix("Error") ? .red : .secondary)
                }
                if !model.scriptResult.isEmpty {
                    Text("result: \(model.scriptResult)")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            } footer: {
                Text("Runs on the host against the attached process. Output goes to log() and the Log screen. Writes (mem.write) throw in read-only mode.")
            }
            Section("API") {
                Text("""
                log(...)
                mem.read(addr, size) -> [bytes]
                mem.readHex(addr, size) -> "hex"
                mem.write(addr, bytes | hex)  (opt-in)
                mem.scan(value, type, {maxBytes}) -> [{address, addressHex, value}]
                mem.regions() -> [{start, end, size, prot}]
                pid, name, readOnly
                """)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
            }
        }
        .navigationTitle("Script")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Overlay

private struct OverlayView: View {
    @EnvironmentObject private var model: EngineModel

    var body: some View {
        List {
            Section("In-app preview (v0.1)") {
                ZStack {
                    LinearGradient(
                        colors: [Color.blue.opacity(0.35), Color.black],
                        startPoint: .top, endPoint: .bottom)
                    Color.red.opacity(0.28)
                    VStack(spacing: 0) {
                        HStack {
                            ZStack {
                                Color.red
                                Text("EXIT")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            .frame(width: 46, height: 46)
                            Spacer()
                        }
                        Spacer()
                        Text("KRW Engine")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        ZStack {
                            Color.black.opacity(0.55)
                            Text("KRW Engine v0.1 - overlay ON")
                                .font(.system(size: 14))
                                .foregroundColor(.white)
                        }
                        .frame(height: 44)
                    }
                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.green, lineWidth: 1.5)
                        Text("ESP sample")
                            .font(.caption2)
                            .foregroundColor(.green)
                    }
                    .frame(width: 84, height: 44)
                    .offset(x: 70, y: -60)
                }
                .frame(height: 320)
                .clipped()
                .cornerRadius(12)
                Text("Static mock of the native overlay. The SpringBoard overlay renders the same tint, center label and bottom bar; ESP boxes over games are planned for v0.2 on the same AXUIPassiveWindow + RemoteCall pipeline.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Section {
                Toggle(isOn: Binding(
                    get: { model.overlayEnabled },
                    set: { newValue in model.requestOverlay(newValue) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Overlay + EXIT button").font(.headline)
                        Text(model.overlayDetail)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(model.busy || !model.ready)
                if !model.overlayPhase.isEmpty {
                    Text(model.overlayPhase)
                        .font(.footnote)
                        .foregroundColor(.accentColor)
                }
                if !model.overlayError.isEmpty {
                    Text(model.overlayError)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            } header: {
                Text("SpringBoard overlay")
            } footer: {
                Text("ON installs a full-screen AXUIPassiveWindow in SpringBoard via RemoteCall (windowLevel 1000000 via KVC + NSNumber): translucent red tint, centered “KRW Engine” label, bottom bar, plus a small interactive 80×80 EXIT window whose button calls [UIApplication sharedApplication] terminateWithSuccess (respring). AXUIPassiveWindow is required for touch-through on the validated iOS 27.2.1 device. Overlay is allowed in read-only mode; it only touches SpringBoard windows.")
            }
            Section("Notes") {
                Text("The overlay remains after KRW Engine exits or moves to the background. OFF finds the tagged windows (KRWEngineOverlay / KRWEngineExit) and hides them; it needs KRW active, so after a relaunch run Exploit again first.")
                Text("RemoteCall borrows SpringBoard’s main thread and services its run loop between phases. ON typically takes 15–30 seconds.")
            }
        }
        .navigationTitle("Overlay")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Log

private struct LogView: View {
    @EnvironmentObject private var model: EngineModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Documents/krw-engine.log")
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
                        ForEach(Array(model.logLines.enumerated()), id: \.offset) { item in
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
        .navigationBarTitleDisplayMode(.inline)
    }
}
