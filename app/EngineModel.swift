import Foundation
import Combine
import SwiftUI
import UIKit
import AVFoundation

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

    // Background keep-alive (UIBackgroundModes audio + silent AVAudioPlayer)
    @Published var keepAliveEnabled = false
    @Published var keepAliveStatus = "OFF (KRW deinit in background)"

    // SpringBoard overlay: small H5GG launcher icon + floating H5GG HTML menu
    @Published var floatingIconEnabled = true
    @Published var floatingIconStatus =
        "Not started (run exploit or toggle on)"

    @Published var showSettings = false
    @Published var logLines: [String] = []

    private let workQueue = DispatchQueue(
        label: "com.shafuneko.krwengine.work", qos: .userInitiated)
    private var logObserver: NSObjectProtocol?
    private var attachObserver: NSObjectProtocol?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var audioPlayer: AVAudioPlayer?

    init() {
        deviceSummary = KREDeviceSummary()
        exploitSummary = KREExploitSummary()
        let server = KREMCPServer.shared()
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
        audioPlayer?.stop()
        audioPlayer = nil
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
                    if self.floatingIconEnabled {
                        self.setFloatingIcon(true)
                    }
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
                let ok = KREMCPServer.shared().start(onPort: port, error: &error)
                let message = error.map { $0 as String } ?? ""
                let endpoint = KREMCPServer.shared().endpointURL
                let token = KREMCPServer.shared().token
                let running = KREMCPServer.shared().isRunning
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
            KREMCPServer.shared().stop()
            mcpRunning = KREMCPServer.shared().isRunning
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

    // MARK: - Background keep-alive

    func setKeepAlive(_ enabled: Bool) {
        if enabled {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(
                    .playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                let data = EngineModel.silentWAVData(
                    sampleRate: 44_100, seconds: 1)
                let player = try AVAudioPlayer(data: data)
                player.numberOfLoops = -1
                player.volume = 0.0
                player.prepareToPlay()
                if !player.play() {
                    throw NSError(domain: "KRWEngine", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "AVAudioPlayer.play() failed",
                    ])
                }
                audioPlayer = player
                keepAliveEnabled = true
                keepAliveStatus =
                    "ON: KRW, JS loops and HUD stay alive in background"
                let sessionState = AVAudioSession.sharedInstance()
                KRELogWrite(
                    "[keepalive] enabled: audio background mode, category=\(sessionState.category.rawValue) options=mixWithOthers sampleRate=\(sessionState.sampleRate) otherAudio=\(sessionState.isOtherAudioPlaying ? 1 : 0) playerPlaying=\(player.isPlaying ? 1 : 0)")
            } catch {
                audioPlayer?.stop()
                audioPlayer = nil
                keepAliveEnabled = false
                keepAliveStatus =
                    "Enable failed: \(error.localizedDescription)"
                KRELogWrite(
                    "[keepalive] enable failed: \(error.localizedDescription)")
            }
        } else {
            audioPlayer?.stop()
            audioPlayer = nil
            try? AVAudioSession.sharedInstance().setActive(
                false, options: [.notifyOthersOnDeactivation])
            keepAliveEnabled = false
            keepAliveStatus = "OFF (KRW deinit in background)"
            KRELogWrite("[keepalive] disabled")
        }
    }

    private static func silentWAVData(sampleRate: UInt32, seconds: UInt32)
        -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = byteRate * seconds
        var data = Data()
        func appendString(_ value: String) {
            data.append(contentsOf: Array(value.utf8))
        }
        func appendLE16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendLE32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        data.reserveCapacity(Int(44 + dataSize))
        appendString("RIFF")
        appendLE32(36 + dataSize)
        appendString("WAVE")
        appendString("fmt ")
        appendLE32(16)
        appendLE16(1)                 // PCM
        appendLE16(channels)
        appendLE32(sampleRate)
        appendLE32(byteRate)
        appendLE16(blockAlign)
        appendLE16(bitsPerSample)
        appendString("data")
        appendLE32(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    // MARK: - SpringBoard overlay icon / floating H5GG menu

    func setFloatingIcon(_ enabled: Bool) {
        guard !busy else { return }
        if enabled && !ready {
            floatingIconStatus = "Run the exploit first"
            return
        }
        busy = true
        busyLabel = enabled ? "overlay-icon" : "overlay-icon-off"
        floatingIconStatus = enabled
            ? "Starting SpringBoard icon + H5GG menu WebView…"
            : "Hiding SpringBoard icon + menu…"
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let ok = KREHudShowLauncherIcon(enabled, &error)
            let message = error.map { $0 as String } ?? "unknown error"
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                if ok {
                    self.floatingIconEnabled = enabled
                    self.floatingIconStatus = enabled
                        ? "ON: tap the H5 icon to open/close the H5GG HTML menu"
                        : "OFF"
                    if enabled {
                        let server = KREMCPServer.shared()
                        self.mcpRunning = server.isRunning
                        self.mcpEndpoint = server.endpointURL
                        self.mcpToken = server.token
                    }
                } else {
                    self.floatingIconStatus =
                        "Overlay icon \(enabled ? "start" : "hide") failed: \(message)"
                }
                self.refreshLogs()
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
            if keepAliveEnabled, let player = audioPlayer, !player.isPlaying {
                player.play()
            }
            let server = KREMCPServer.shared()
            if server.isRunning && !mcpRunning {
                mcpRunning = true
                mcpEndpoint = server.endpointURL
                mcpToken = server.token
            }
            if keepAliveEnabled {
                KRELogWrite(
                    "[keepalive] foreground: audioPlaying=\(audioPlayer?.isPlaying == true ? 1 : 0) overlayServer=\(server.isRunning ? 1 : 0) port=\(server.port) krw=\(KREExploitReady() ? 1 : 0) hudReady=\(KREHudReady() ? 1 : 0)")
            }
        }
    }

    private func handleBackground() {
        if keepAliveEnabled {
            if let player = audioPlayer, !player.isPlaying {
                player.play()
            }
            let server = KREMCPServer.shared()
            KRELogWrite(
                "[keepalive] background: keeping KRW/overlay server/WebView menu+icon alive; audioPlaying=\(audioPlayer?.isPlaying == true ? 1 : 0) category=\(AVAudioSession.sharedInstance().category.rawValue) server=\(server.isRunning ? 1 : 0) port=\(server.port) krw=\(KREExploitReady() ? 1 : 0) hudReady=\(KREHudReady() ? 1 : 0) hudMenuVisible=\(KREHudMenuVisible() ? 1 : 0)")
            return
        }
        KRELogWrite(
            "[background] keep-alive OFF: stopping overlay HTTP server, HUD loops and KRW (SpringBoard overlay windows stay but become inert until re-enabled; enable keep-alive for overlay over game); serverWasRunning=\(KREMCPServer.shared().isRunning ? 1 : 0)")
        if mcpRunning {
            KREMCPServer.shared().stop()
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
