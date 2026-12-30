import Foundation
import Combine
import SwiftUI
import UIKit

struct HudProcessRow: Identifiable {
    let id = UUID()
    let pid: UInt32
    let name: String
    let proc: String
}

final class AppModel: ObservableObject {
    @Published var ready = false
    @Published var krwSessionActive = false
    @Published var busy = false
    @Published var busyLabel = ""
    @Published var phaseText = ""
    @Published var exploitSummary = ""
    @Published var deviceSummary = ""
    @Published var processes: [HudProcessRow] = []
    @Published var processSource = "none"
    @Published var processError = ""
    @Published var memoryInputPid = ""
    @Published var memoryInputAddress = "0x100000000"
    @Published var memoryInputLength = "256"
    @Published var memoryWriteHex = ""
    @Published var memoryOutput = ""
    @Published var memoryStatus = ""
    @Published var overlayEnabled = false
    @Published var overlayBusy = false
    @Published var overlayPhase = ""
    @Published var overlayError = ""
    @Published var logLines: [String] = []

    private let workQueue = DispatchQueue(
        label: "com.shafuneko.kniveshud.work", qos: .userInitiated)
    private var logObserver: NSObjectProtocol?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        deviceSummary = HudDeviceSummary()
        exploitSummary = HudExploitSummary()
        refreshLogs()
        logObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.HudLogDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshLogs()
        }
    }

    deinit {
        if let logObserver {
            NotificationCenter.default.removeObserver(logObserver)
        }
    }

    var overlayDetail: String {
        if overlayBusy {
            return overlayPhase.isEmpty ? "Working…" : overlayPhase
        }
        if overlayEnabled {
            return krwSessionActive
                ? "ON – visible in SpringBoard"
                : "ON – KRW stopped; run exploit again to switch OFF"
        }
        return "OFF"
    }

    func refreshLogs() {
        logLines = HudLogRecentLines()
    }

    func clearLog() {
        HudLogClear()
        refreshLogs()
    }

    // MARK: - Exploit lifecycle

    func runExploit() {
        guard !busy else { return }
        busy = true
        busyLabel = "exploit"
        phaseText = "Starting KASLR recovery + exploit…"
        overlayError = ""
        UIApplication.shared.isIdleTimerDisabled = true
        workQueue.async { [weak self] in
            let ok = HudRunExploit { line in
                HudLogWrite(line)
                if let phase = AppModel.exploitPhaseText(for: line) {
                    DispatchQueue.main.async { self?.phaseText = phase }
                }
            }
            let summary = HudExploitSummary()
            let device = HudDeviceSummary()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.phaseText = ""
                self.ready = ok
                self.krwSessionActive = ok
                self.exploitSummary = summary
                self.deviceSummary = device
                UIApplication.shared.isIdleTimerDisabled = false
                if ok {
                    self.refreshProcesses()
                } else {
                    self.phaseText = "Exploit failed – see Log tab"
                }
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
            let ok = HudStopExploit { line in
                HudLogWrite(line)
            }
            let stillActive = HudExploitReady()
            let summary = HudExploitSummary()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.ready = stillActive
                self.krwSessionActive = stillActive
                self.exploitSummary = summary
                self.phaseText = ok ? "" : "Cleanup failed – see Log tab"
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        if phase == .background {
            handleBackground()
        } else if phase == .active {
            refreshLogs()
            exploitSummary = HudExploitSummary()
            deviceSummary = HudDeviceSummary()
        }
    }

    private func handleBackground() {
        guard krwSessionActive else { return }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "KnivesHUD cleanup"
        ) { [weak self] in
            DispatchQueue.main.async { self?.endBackgroundTask() }
        }
        workQueue.async { [weak self] in
            if HudExploitReady() {
                _ = HudStopExploit { line in
                    HudLogWrite(line)
                }
            }
            let stillActive = HudExploitReady()
            let summary = HudExploitSummary()
            DispatchQueue.main.async {
                guard let self else { return }
                self.ready = stillActive
                self.krwSessionActive = stillActive
                self.exploitSummary = summary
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

    // MARK: - Processes

    func refreshProcesses() {
        guard !busy else { return }
        guard ready else {
            processError = "Run the exploit first."
            return
        }
        busy = true
        busyLabel = "processes"
        processError = ""
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let list = HudListProcesses(&error)
            var rows: [HudProcessRow] = []
            if let list {
                rows = list.compactMap { dict in
                    guard let number = dict["pid"] as? NSNumber else { return nil }
                    let name = dict["name"] as? String ?? "?"
                    let proc = dict["proc"] as? String ?? "?"
                    return HudProcessRow(
                        pid: number.uint32Value, name: name, proc: proc)
                }
            }
            let source = HudProcessSnapshotSource()
            let errorText = error.map { $0 as String } ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                if list != nil {
                    self.processes = rows
                    self.processSource = source
                    self.processError = ""
                } else {
                    self.processError = errorText.isEmpty
                        ? "Process list failed." : errorText
                }
            }
        }
    }

    func useProcessForMemory(pid: UInt32) {
        memoryInputPid = String(pid)
        memoryStatus = "PID \(pid) selected. Enter an address and tap Read Memory."
    }

    // MARK: - Process memory

    func readMemory() {
        guard !busy else { return }
        guard ready else {
            memoryStatus = "Run the exploit first."
            return
        }
        let pidText = memoryInputPid.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard let pidValue = Int32(pidText) else {
            memoryStatus = "Invalid pid."
            return
        }
        var address: UInt64 = 0
        guard HudParseHexUInt64(memoryInputAddress, &address) else {
            memoryStatus = "Invalid hex address."
            return
        }
        guard let lengthValue = Int(
            memoryInputLength.trimmingCharacters(in: .whitespacesAndNewlines)),
            lengthValue > 0, lengthValue <= 0x100000 else {
            memoryStatus = "Invalid length (1–1048576 bytes)."
            return
        }
        busy = true
        busyLabel = "memory"
        memoryStatus = "Reading…"
        workQueue.async { [weak self] in
            var output: NSData? = nil
            var error: NSString? = nil
            let ok = HudReadMemory(
                pidValue, address, lengthValue, &output, &error)
            let data: Data? = output.map { $0 as Data }
            var dump = ""
            var status = ""
            let addressText = "0x" + String(address, radix: 16)
            if ok, let data {
                let limit = 4096
                let head = data.prefix(limit)
                dump = HudHexDump(Data(head), address)
                status = "Read \(data.count) bytes from pid \(pidValue) at "
                    + "\(addressText) OK"
                if data.count > limit {
                    status += " (showing first \(limit) bytes)"
                }
                HudLogWrite(
                    "[pm_read] pid=\(pidValue) addr=\(addressText) "
                    + "len=\(data.count) OK")
                for line in dump.split(separator: "\n").prefix(8) {
                    HudLogWrite(String(line))
                }
            } else {
                let message = error.map { $0 as String } ?? "unknown error"
                status = "Read failed: \(message)"
                HudLogWrite(
                    "[pm_read] pid=\(pidValue) addr=\(addressText) "
                    + "len=\(lengthValue) FAILED: \(message)")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.memoryStatus = status
                self.memoryOutput = dump
            }
        }
    }

    func writeMemory() {
        guard !busy else { return }
        guard ready else {
            memoryStatus = "Run the exploit first."
            return
        }
        let pidText = memoryInputPid.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard let pidValue = Int32(pidText) else {
            memoryStatus = "Invalid pid."
            return
        }
        var address: UInt64 = 0
        guard HudParseHexUInt64(memoryInputAddress, &address) else {
            memoryStatus = "Invalid hex address."
            return
        }
        guard let bytes = HudParseHexBytes(memoryWriteHex),
              !bytes.isEmpty else {
            memoryStatus = "Invalid write bytes (hex pairs, e.g. 01 02 0a ff)."
            return
        }
        busy = true
        busyLabel = "memory"
        memoryStatus = "Writing…"
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let ok = HudWriteMemory(pidValue, address, bytes, &error)
            let message = error.map { $0 as String } ?? "unknown error"
            let addressText = "0x" + String(address, radix: 16)
            if ok {
                HudLogWrite(
                    "[pm_write] pid=\(pidValue) addr=\(addressText) "
                    + "len=\(bytes.count) OK")
            } else {
                HudLogWrite(
                    "[pm_write] pid=\(pidValue) addr=\(addressText) "
                    + "len=\(bytes.count) FAILED: \(message)")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.memoryStatus = ok
                    ? "Wrote \(bytes.count) bytes to \(addressText) OK (readback verified)"
                    : "Write failed: \(message)"
            }
        }
    }

    // MARK: - SpringBoard overlay

    func requestOverlay(_ enable: Bool) {
        guard !busy else { return }
        guard ready else {
            overlayError = "Run the exploit first."
            return
        }
        if overlayEnabled == enable { return }
        busy = true
        busyLabel = "overlay"
        overlayBusy = true
        overlayError = ""
        overlayPhase = enable ? "Starting overlay ON…" : "Starting overlay OFF…"
        UIApplication.shared.isIdleTimerDisabled = true
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let ok = HudSetOverlayEnabled(enable, { stage in
                DispatchQueue.main.async {
                    self?.overlayPhase = "RemoteCall stage \(stage)"
                }
            }, { line in
                HudLogWrite(line)
            }, &error)
            let message = error.map { $0 as String } ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.overlayBusy = false
                self.overlayPhase = ""
                UIApplication.shared.isIdleTimerDisabled = false
                if ok {
                    self.overlayEnabled = enable
                    self.overlayError = ""
                } else {
                    self.overlayError = message.isEmpty
                        ? "Overlay \(enable ? "ON" : "OFF") failed." : message
                }
            }
        }
    }
}
