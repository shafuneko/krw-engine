import Foundation
import Combine
import SwiftUI
import UIKit

final class EngineModel: ObservableObject {
    @Published var ready = false
    @Published var krwSessionActive = false
    @Published var busy = false
    @Published var busyLabel = ""
    @Published var phaseText = ""
    @Published var exploitSummary = ""
    @Published var deviceSummary = ""
    @Published var attachedLabel = "No process attached"

    // Read-only mode is the default. Writes require an explicit opt-in.
    @Published var writeEnabled = false
    @Published var writeStatus = "READ-ONLY (default)"

    // LAN MCP server
    @Published var mcpRunning = false
    @Published var mcpPortText = "8765"
    @Published var mcpEndpoint = ""
    @Published var mcpToken = ""
    @Published var mcpError = ""

    // Native SpringBoard overlay (optional; H5GG hud.* is not wired yet)
    @Published var overlayEnabled = false
    @Published var overlayStatus = ""

    @Published var showSettings = false
    @Published var logLines: [String] = []

    private let workQueue = DispatchQueue(
        label: "com.shafuneko.krwengine.work", qos: .userInitiated)
    private var logObserver: NSObjectProtocol?
    private var attachObserver: NSObjectProtocol?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        deviceSummary = KREDeviceSummary()
        exploitSummary = KREExploitSummary()
        let server = KREMCPServer.sharedServer()
        mcpToken = server.token
        mcpEndpoint = server.endpointURL
        refreshLogs()
        refreshAttach()
        logObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.KRELogDidChange, object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshLogs()
        }
        attachObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.KREAttachDidChange, object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshAttach()
        }
    }

    deinit {
        if let logObserver {
            NotificationCenter.default.removeObserver(logObserver)
        }
        if let attachObserver {
            NotificationCenter.default.removeObserver(attachObserver)
        }
    }

    func refreshLogs() {
        logLines = KRELogRecentLines()
    }

    func refreshAttach() {
        let pid = KREAttachedPID()
        if pid > 0 {
            let name = KREAttachedName()
            attachedLabel = "\(name.isEmpty ? "?" : name) (pid \(pid))"
        } else {
            attachedLabel = "No process attached"
        }
    }

    func clearLog() {
        KRELogClear()
        refreshLogs()
    }

    func reloadUI() {
        KREGetWebViewController()?.loadDefaultPage()
    }

    // MARK: - Exploit lifecycle

    func runExploit() {
        guard !busy else { return }
        busy = true
        busyLabel = "exploit"
        phaseText = "Starting KASLR recovery + exploit…"
        UIApplication.shared.isIdleTimerDisabled = true
        workQueue.async { [weak self] in
            let ok = KRERunExploit { line in
                KRELogWrite(line)
                if let phase = EngineModel.exploitPhaseText(for: line) {
                    DispatchQueue.main.async { self?.phaseText = phase }
                }
            }
            let summary = KREExploitSummary()
            let device = KREDeviceSummary()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.phaseText = ""
                self.ready = ok
                self.krwSessionActive = ok
                self.exploitSummary = summary
                self.deviceSummary = device
                self.writeEnabled = false
                self.writeStatus = "READ-ONLY (default)"
                self.overlayEnabled = false
                UIApplication.shared.isIdleTimerDisabled = false
                if ok {
                    self.phaseText = "KRW ready"
                    KREGetWebViewController()?.handleExploitReady()
                } else {
                    self.phaseText = "Exploit failed – see Settings"
                }
                self.refreshAttach()
            }
        }
    }

    private static func exploitPhaseText(for line: String) -> String? {
        let lower = line.lowercased()
        if lower.contains("kaslr") { return line }
        if lower.contains("krw ready") {
            return "Kernel R/W active — resolving live layout…"
        }
        if lower.contains("layout resolved") {
            return "Layout resolved — running process-memory self-test…"
        }
        if lower.contains("pm self-test") { return line }
        if lower.contains("exploit flow complete") { return "Done" }
        return nil
    }

    func stopExploit() {
        guard !busy else { return }
        busy = true
        busyLabel = "stop"
        UIApplication.shared.isIdleTimerDisabled = true
        workQueue.async { [weak self] in
            let ok = KREStopExploit { line in
                KRELogWrite(line)
            }
            let stillActive = KREExploitReady()
            let summary = KREExploitSummary()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.ready = stillActive
                self.krwSessionActive = stillActive
                self.exploitSummary = summary
                self.writeEnabled = false
                self.writeStatus = "READ-ONLY (default)"
                self.overlayEnabled = false
                self.phaseText = ok ? "" : "Cleanup failed – see Log"
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    func setWriteAccess(_ enabled: Bool) {
        guard !busy else { return }
        if !enabled {
            KRESetWriteAccess(false)
            writeEnabled = false
            writeStatus = "READ-ONLY (default)"
            KRELogWrite("[policy] write access disabled (read-only mode)")
            return
        }
        guard ready else {
            writeStatus = "Run the exploit first"
            return
        }
        busy = true
        busyLabel = "write-opt-in"
        workQueue.async { [weak self] in
            KRESetWriteAccess(true)
            var error: NSString? = nil
            let ok = KREPMWriteSelfTest(&error)
            let message = error.map { $0 as String } ?? "unknown error"
            if !ok {
                KRESetWriteAccess(false)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.writeEnabled = ok
                self.writeStatus = ok
                    ? "WRITE ACCESS ENABLED (opt-in)"
                    : "Write self-test failed: \(message)"
                KRELogWrite(ok
                    ? "[policy] write access enabled (opt-in); write self-test PASS"
                    : "[policy] write opt-in failed: \(message)")
            }
        }
    }

    // MARK: - MCP server

    func setMCPEnabled(_ enabled: Bool) {
        guard !busy else { return }
        if enabled {
            let portText = mcpPortText.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard let port = UInt16(portText), port >= 1024 else {
                mcpError = "Invalid port (1024–65535)"
                return
            }
            busy = true
            busyLabel = "mcp"
            workQueue.async { [weak self] in
                var error: NSString? = nil
                let ok = KREMCPServer.sharedServer().start(onPort: port, error: &error)
                let message = error.map { $0 as String } ?? ""
                let endpoint = KREMCPServer.sharedServer().endpointURL
                let token = KREMCPServer.sharedServer().token
                let running = KREMCPServer.sharedServer().isRunning
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.busy = false
                    self.busyLabel = ""
                    self.mcpRunning = running
                    self.mcpEndpoint = endpoint
                    self.mcpToken = token
                    self.mcpError = ok ? "" : (message.isEmpty ? "MCP start failed" : message)
                }
            }
        } else {
            KREMCPServer.sharedServer().stop()
            mcpRunning = KREMCPServer.sharedServer().isRunning
            mcpError = ""
            refreshLogs()
        }
    }

    // MARK: - SpringBoard overlay (native AXUIPassiveWindow, optional)

    func setOverlayEnabled(_ enabled: Bool) {
        guard !busy else { return }
        guard ready else {
            overlayStatus = "Run the exploit first."
            return
        }
        if overlayEnabled == enabled { return }
        busy = true
        busyLabel = "overlay"
        overlayStatus = enabled ? "Starting overlay ON…" : "Starting overlay OFF…"
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let ok = KRESetOverlayEnabled(enabled, { stage in
                DispatchQueue.main.async {
                    self?.overlayStatus = "RemoteCall stage \(stage)"
                }
            }, { line in
                KRELogWrite(line)
            }, &error)
            let message = error.map { $0 as String } ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                if ok {
                    self.overlayEnabled = enabled
                    self.overlayStatus = enabled ? "ON" : "OFF"
                } else {
                    self.overlayStatus = message.isEmpty ? "Overlay failed" : message
                }
            }
        }
    }

    // MARK: - Lifecycle

    func handleScenePhase(_ phase: ScenePhase) {
        if phase == .background {
            handleBackground()
        } else if phase == .active {
            refreshLogs()
            refreshAttach()
            exploitSummary = KREExploitSummary()
            deviceSummary = KREDeviceSummary()
            if !mcpRunning {
                mcpEndpoint = KREMCPServer.sharedServer().endpointURL
            }
        }
    }

    private func handleBackground() {
        if mcpRunning {
            KREMCPServer.sharedServer().stop()
            mcpRunning = false
        }
        guard krwSessionActive else { return }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "KRWEngine cleanup"
        ) { [weak self] in
            DispatchQueue.main.async { self?.endBackgroundTask() }
        }
        workQueue.async { [weak self] in
            if KREExploitReady() {
                _ = KREStopExploit { line in
                    KRELogWrite(line)
                }
            }
            let stillActive = KREExploitReady()
            let summary = KREExploitSummary()
            DispatchQueue.main.async {
                guard let self else { return }
                self.ready = stillActive
                self.krwSessionActive = stillActive
                self.exploitSummary = summary
                self.writeEnabled = false
                self.writeStatus = "READ-ONLY (default)"
                self.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
