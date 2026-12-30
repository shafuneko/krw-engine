import Foundation
import Combine
import SwiftUI
import UIKit

struct KREProcessRow: Identifiable {
    let id = UUID()
    let pid: UInt32
    let name: String
    let proc: String
}

struct KRERegionRow: Identifiable {
    let id = UUID()
    let start: UInt64
    let end: UInt64
    let size: UInt64
    let prot: UInt32
    let protString: String
    let isSubMap: Bool
}

struct KREScanCandidateRow: Identifiable {
    let id = UUID()
    let address: UInt64
    let addressHex: String
    let value: String
    let bytes: Data
    let typeIndex: Int
}

struct KREFrozenEntry: Identifiable {
    let id = UUID()
    let pid: Int32
    let address: UInt64
    let typeIndex: Int
    let valueBytes: Data
    let label: String
}

enum KREValueTypeOption: Int, CaseIterable, Identifiable {
    case i32 = 0
    case i64 = 1
    case f32 = 2
    case f64 = 3
    case u8 = 4

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .i32: return "i32"
        case .i64: return "i64"
        case .f32: return "f32"
        case .f64: return "f64"
        case .u8: return "u8"
        }
    }
    var objcType: KREValueType {
        return KREValueType(rawValue: rawValue) ?? KREValueType(rawValue: 0)!
    }
}

final class EngineModel: ObservableObject {
    static let sampleScript = """
    // KRW Engine script sample (runs against the attached process).
    log('attached:', name, 'pid', pid, 'readOnly:', readOnly);
    var regions = mem.regions();
    log('vm_map regions:', regions.length);
    var rwCount = 0;
    for (var i = 0; i < regions.length; i++) {
      if (regions[i].prot === 'rw-') rwCount++;
    }
    log('rw- regions:', rwCount);
    // try { log('bytes@0x100000000:', mem.readHex('0x100000000', 4)); }
    // catch (e) { log('read:', e.message); }
    // var hits = mem.scan(100, 'i32', { maxBytes: 8 * 1024 * 1024 });
    // log('hits:', hits.length, hits.slice(0, 5));
    // mem.write('0x100000000', [0, 0, 0, 0]); // needs write access opt-in
    """

    @Published var ready = false
    @Published var krwSessionActive = false
    @Published var busy = false
    @Published var busyLabel = ""
    @Published var phaseText = ""
    @Published var exploitSummary = ""
    @Published var deviceSummary = ""

    // Read-only mode is the default. Writes require an explicit opt-in.
    @Published var writeEnabled = false
    @Published var writeStatus = "READ-ONLY (default)"

    // Processes / attach
    @Published var processes: [KREProcessRow] = []
    @Published var processSource = "none"
    @Published var processError = ""
    @Published var attachedPid: Int32? = nil
    @Published var attachedName = ""

    // Regions
    @Published var regions: [KRERegionRow] = []
    @Published var regionError = ""
    @Published var selectedRegionId: UUID? = nil

    // Memory
    @Published var memoryInputAddress = "0x100000000"
    @Published var memoryInputLength = "256"
    @Published var memoryWriteHex = ""
    @Published var memoryOutput = ""
    @Published var memoryStatus = ""

    // Scanner
    @Published var scanTypeIndex = 0
    @Published var scanValue = ""
    @Published var scanScopeIndex = 0
    @Published var scanBudgetMiB = "32"
    @Published var scanCandidates: [KREScanCandidateRow] = []
    @Published var scanStatus = ""
    @Published var scanTruncated = false
    @Published var selectedCandidateId: UUID? = nil
    @Published var editValue = ""

    // Freeze (periodic rewrite)
    @Published var frozenEntries: [KREFrozenEntry] = []

    // Script
    @Published var scriptSource = EngineModel.sampleScript
    @Published var scriptStatus = ""
    @Published var scriptResult = ""

    // Overlay
    @Published var overlayEnabled = false
    @Published var overlayBusy = false
    @Published var overlayPhase = ""
    @Published var overlayError = ""

    // Log
    @Published var logLines: [String] = []

    private let workQueue = DispatchQueue(
        label: "com.shafuneko.krwengine.work", qos: .userInitiated)
    private var logObserver: NSObjectProtocol?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var freezeTimer: DispatchSourceTimer?
    private var freezeInFlight = false

    init() {
        deviceSummary = KREDeviceSummary()
        exploitSummary = KREExploitSummary()
        refreshLogs()
        logObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.KRELogDidChange, object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshLogs()
        }
    }

    deinit {
        if let logObserver {
            NotificationCenter.default.removeObserver(logObserver)
        }
        freezeTimer?.cancel()
    }

    // MARK: - Derived state

    var attachedLabel: String {
        if let pid = attachedPid {
            return "\(attachedName) (pid \(pid))"
        }
        return "No process attached"
    }

    var isAttached: Bool { attachedPid != nil }

    var selectedRegion: KRERegionRow? {
        guard let id = selectedRegionId else { return nil }
        return regions.first { $0.id == id }
    }

    var selectedCandidate: KREScanCandidateRow? {
        guard let id = selectedCandidateId else { return nil }
        return scanCandidates.first { $0.id == id }
    }

    var freezeDetail: String {
        if frozenEntries.isEmpty { return "No frozen addresses" }
        if !writeEnabled {
            return "\(frozenEntries.count) frozen – paused (read-only)"
        }
        if !ready { return "\(frozenEntries.count) frozen – paused (KRW stopped)" }
        return "\(frozenEntries.count) frozen – rewriting every 0.5 s"
    }

    var overlayDetail: String {
        if overlayBusy {
            return overlayPhase.isEmpty ? "Working…" : overlayPhase
        }
        if overlayEnabled {
            return krwSessionActive
                ? "ON – SpringBoard overlay active (AXUIPassiveWindow)"
                : "ON – KRW stopped; run exploit again to switch OFF"
        }
        return "OFF"
    }

    // MARK: - Log

    func refreshLogs() {
        logLines = KRELogRecentLines()
    }

    func clearLog() {
        KRELogClear()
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
                UIApplication.shared.isIdleTimerDisabled = false
                if ok {
                    self.refreshProcesses()
                } else {
                    self.phaseText = "Exploit failed – see Log"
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

    func handleScenePhase(_ phase: ScenePhase) {
        if phase == .background {
            handleBackground()
        } else if phase == .active {
            refreshLogs()
            exploitSummary = KREExploitSummary()
            deviceSummary = KREDeviceSummary()
        }
    }

    private func handleBackground() {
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
            let list = KREListProcesses(&error)
            var rows: [KREProcessRow] = []
            if let list {
                rows = list.compactMap { dict in
                    guard let number = dict["pid"] as? NSNumber else { return nil }
                    let name = dict["name"] as? String ?? "?"
                    let proc = dict["proc"] as? String ?? "?"
                    return KREProcessRow(
                        pid: number.uint32Value, name: name, proc: proc)
                }
            }
            let source = KREProcessSnapshotSource()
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

    func attach(_ process: KREProcessRow) {
        guard !busy else { return }
        attachedPid = Int32(process.pid)
        attachedName = process.name
        regions = []
        regionError = ""
        selectedRegionId = nil
        scanCandidates = []
        scanStatus = ""
        scanTruncated = false
        selectedCandidateId = nil
        editValue = ""
        frozenEntries = []
        KREScanReset()
        KRELogWrite("[attach] \(process.name) pid=\(process.pid) proc=\(process.proc)")
        if ready {
            refreshRegions()
        } else {
            regionError = "Run the exploit to list regions."
        }
    }

    // MARK: - Regions

    func refreshRegions() {
        guard !busy else { return }
        guard ready else {
            regionError = "Run the exploit first."
            return
        }
        guard let pid = attachedPid else {
            regionError = "Attach a process first."
            return
        }
        busy = true
        busyLabel = "regions"
        regionError = ""
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let raw = KREListRegions(pid, &error)
            var rows: [KRERegionRow] = []
            if let raw {
                rows = raw.compactMap { dict in
                    guard let start = (dict["start"] as? NSNumber)?.uint64Value,
                          let end = (dict["end"] as? NSNumber)?.uint64Value,
                          let size = (dict["size"] as? NSNumber)?.uint64Value,
                          let prot = (dict["prot"] as? NSNumber)?.uint32Value
                    else { return nil }
                    let protString = dict["protString"] as? String ?? "---"
                    let isSubMap = (dict["isSubMap"] as? NSNumber)?.boolValue ?? false
                    return KRERegionRow(
                        start: start, end: end, size: size, prot: prot,
                        protString: protString, isSubMap: isSubMap)
                }
            }
            let errorText = error.map { $0 as String } ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                if raw != nil {
                    self.regions = rows
                    self.regionError = rows.isEmpty ? "No vm_map regions returned." : ""
                    if let selected = self.selectedRegionId,
                       !rows.contains(where: { $0.id == selected }) {
                        self.selectedRegionId = nil
                    }
                } else {
                    self.regionError = errorText.isEmpty
                        ? "Region listing failed." : errorText
                }
            }
        }
    }

    func selectRegion(_ region: KRERegionRow) {
        selectedRegionId = region.id
        if scanScopeIndex == 2 {
            scanStatus = "Scan range set to \(String(format: "0x%llx-0x%llx", region.start, region.end))."
        }
    }

    // MARK: - Process memory

    private func parseAddressAndLength() -> (UInt64, Int)? {
        var address: UInt64 = 0
        guard KREParseHexUInt64(memoryInputAddress, &address) else {
            memoryStatus = "Invalid hex address."
            return nil
        }
        guard let lengthValue = Int(
            memoryInputLength.trimmingCharacters(in: .whitespacesAndNewlines)),
            lengthValue > 0, lengthValue <= 0x100000 else {
            memoryStatus = "Invalid length (1–1048576 bytes)."
            return nil
        }
        return (address, lengthValue)
    }

    func readMemory() {
        guard !busy else { return }
        guard ready else {
            memoryStatus = "Run the exploit first."
            return
        }
        guard let pid = attachedPid else {
            memoryStatus = "Attach a process first."
            return
        }
        guard let (address, lengthValue) = parseAddressAndLength() else { return }
        busy = true
        busyLabel = "memory"
        memoryStatus = "Reading…"
        workQueue.async { [weak self] in
            var output: NSData? = nil
            var error: NSString? = nil
            let ok = KREReadMemory(
                pid, address, lengthValue, &output, &error)
            let data: Data? = output.map { $0 as Data }
            var dump = ""
            var status = ""
            let addressText = "0x" + String(address, radix: 16)
            if ok, let data {
                let limit = 4096
                let head = data.prefix(limit)
                dump = KREHexDump(Data(head), address)
                status = "Read \(data.count) bytes from pid \(pid) at "
                    + "\(addressText) OK"
                if data.count > limit {
                    status += " (showing first \(limit) bytes)"
                }
                KRELogWrite(
                    "[pm_read] pid=\(pid) addr=\(addressText) "
                    + "len=\(data.count) OK")
                for line in dump.split(separator: "\n").prefix(8) {
                    KRELogWrite(String(line))
                }
            } else {
                let message = error.map { $0 as String } ?? "unknown error"
                status = "Read failed: \(message)"
                KRELogWrite(
                    "[pm_read] pid=\(pid) addr=\(addressText) "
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
        guard let pid = attachedPid else {
            memoryStatus = "Attach a process first."
            return
        }
        guard writeEnabled else {
            memoryStatus = "Read-only mode: enable write access (Exploit tab) first."
            return
        }
        var address: UInt64 = 0
        guard KREParseHexUInt64(memoryInputAddress, &address) else {
            memoryStatus = "Invalid hex address."
            return
        }
        guard let bytes = KREParseHexBytes(memoryWriteHex),
              !bytes.isEmpty else {
            memoryStatus = "Invalid write bytes (hex pairs, e.g. 01 02 0a ff)."
            return
        }
        busy = true
        busyLabel = "memory"
        memoryStatus = "Writing…"
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let ok = KREWriteMemory(pid, address, bytes, &error)
            let message = error.map { $0 as String } ?? "unknown error"
            let addressText = "0x" + String(address, radix: 16)
            if ok {
                KRELogWrite(
                    "[pm_write] pid=\(pid) addr=\(addressText) "
                    + "len=\(bytes.count) OK")
            } else {
                KRELogWrite(
                    "[pm_write] pid=\(pid) addr=\(addressText) "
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

    // MARK: - Scanner

    private func scanType() -> KREValueType {
        return KREValueType(rawValue: scanTypeIndex) ?? KREValueType(rawValue: 0)!
    }

    private func scanScope() -> KREScanScope {
        return KREScanScope(rawValue: scanScopeIndex) ?? KREScanScope(rawValue: 0)!
    }

    private func candidateRows(limit: Int) -> ([KREScanCandidateRow], Bool) {
        var truncated = ObjCBool(false)
        let raw: [[String: Any]] = KREScanCandidates(UInt(limit), &truncated)
        let rows: [KREScanCandidateRow] = raw.compactMap { dict in
            guard let number = dict["address"] as? NSNumber else { return nil }
            let addressHex = dict["addressHex"] as? String
                ?? ("0x" + String(number.uint64Value, radix: 16))
            let value = dict["value"] as? String ?? "?"
            let bytes = (dict["bytes"] as? NSData).map { $0 as Data } ?? Data()
            let typeNumber = dict["type"] as? NSNumber
            let typeIndex = typeNumber?.intValue ?? self.scanTypeIndex
            return KREScanCandidateRow(
                address: number.uint64Value, addressHex: addressHex,
                value: value, bytes: bytes, typeIndex: typeIndex)
        }
        return (rows, truncated.boolValue)
    }

    func newScan() {
        guard !busy else { return }
        guard ready else {
            scanStatus = "Run the exploit first."
            return
        }
        guard let pid = attachedPid else {
            scanStatus = "Attach a process first."
            return
        }
        let typeIndex = scanTypeIndex
        let type = scanType()
        let valueText = scanValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !valueText.isEmpty else {
            scanStatus = "Enter a value to scan for."
            return
        }
        let scopeIndex = scanScopeIndex
        let scope = scanScope()
        let budgetMiB = max(1, min(256, Int(
            scanBudgetMiB.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 32))
        var rangeStart: UInt64 = 0
        var rangeEnd: UInt64 = 0
        if scopeIndex == 2 {
            guard let region = selectedRegion else {
                scanStatus = "Select a region on the Memory tab first."
                return
            }
            rangeStart = region.start
            rangeEnd = region.end
        }
        busy = true
        busyLabel = "scan"
        scanStatus = "Scanning (read-only)…"
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let stats = KREScanStart(
                pid, type, valueText, scope, rangeStart, rangeEnd,
                UInt64(budgetMiB) * 1024 * 1024, &error)
            var rows: [KREScanCandidateRow] = []
            var listTruncated = false
            var status = ""
            var truncated = false
            if let stats {
                (rows, listTruncated) = self?.candidateRows(limit: 5000)
                    ?? ([], false)
                let count = (stats["count"] as? NSNumber)?.intValue ?? 0
                let bytes = (stats["bytesScanned"] as? NSNumber)?.uint64Value ?? 0
                let pagesRead = (stats["pagesRead"] as? NSNumber)?.intValue ?? 0
                let pagesSkipped = (stats["pagesSkipped"] as? NSNumber)?.intValue ?? 0
                let regionCount = (stats["regions"] as? NSNumber)?.intValue ?? 0
                truncated = (stats["truncated"] as? NSNumber)?.boolValue ?? false
                status = "New scan: \(count) candidate(s) · scanned "
                    + "\(bytes) bytes in \(pagesRead) pages "
                    + "(skipped \(pagesSkipped)) · \(regionCount) region(s)"
                if truncated {
                    status += " · incomplete (budget/time/candidate cap reached; raise budget or use a selected region)"
                }
                if listTruncated {
                    status += " · showing first \(rows.count) of \(count)"
                }
                KRELogWrite(
                    "[scan] new pid=\(pid) type=\(typeIndex) value=\(valueText) "
                    + "scope=\(scopeIndex) budget=\(budgetMiB)MiB -> \(count) hits"
                    + (truncated ? " (truncated)" : ""))
            } else {
                let message = error.map { $0 as String } ?? "unknown error"
                status = "Scan failed: \(message)"
                KRELogWrite("[scan] new failed: \(message)")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.scanStatus = status
                self.scanTruncated = truncated
                self.scanCandidates = rows
                self.selectedCandidateId = nil
                self.editValue = ""
            }
        }
    }

    func nextScan() {
        guard !busy else { return }
        guard ready else {
            scanStatus = "Run the exploit first."
            return
        }
        guard let pid = attachedPid else {
            scanStatus = "Attach a process first."
            return
        }
        let type = scanType()
        let valueText = scanValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !valueText.isEmpty else {
            scanStatus = "Enter the new value for the next scan."
            return
        }
        busy = true
        busyLabel = "scan"
        scanStatus = "Filtering candidates…"
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let stats = KREScanNext(pid, type, valueText, &error)
            var rows: [KREScanCandidateRow] = []
            var listTruncated = false
            var status = ""
            if let stats {
                (rows, listTruncated) = self?.candidateRows(limit: 5000)
                    ?? ([], false)
                let count = (stats["count"] as? NSNumber)?.intValue ?? 0
                let truncated = (stats["truncated"] as? NSNumber)?.boolValue ?? false
                status = "Next scan: \(count) candidate(s) remain"
                if truncated {
                    status += " · incomplete (time limit reached)"
                }
                if listTruncated {
                    status += " · showing first \(rows.count) of \(count)"
                }
                KRELogWrite(
                    "[scan] next pid=\(pid) type=\(type) value=\(valueText) -> \(count) hits")
            } else {
                let message = error.map { $0 as String } ?? "unknown error"
                status = "Next scan failed: \(message)"
                KRELogWrite("[scan] next failed: \(message)")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.scanStatus = status
                self.scanTruncated = false
                if stats != nil {
                    self.scanCandidates = rows
                    self.selectedCandidateId = nil
                    self.editValue = ""
                }
            }
        }
    }

    func selectCandidate(_ row: KREScanCandidateRow) {
        selectedCandidateId = row.id
        editValue = row.value
    }

    func editSelectedCandidate() {
        guard !busy else { return }
        guard ready else {
            scanStatus = "Run the exploit first."
            return
        }
        guard let pid = attachedPid else {
            scanStatus = "Attach a process first."
            return
        }
        guard writeEnabled else {
            scanStatus = "Read-only mode: enable write access (Exploit tab) first."
            return
        }
        guard let row = selectedCandidate else {
            scanStatus = "Select a candidate first."
            return
        }
        let type = KREValueType(rawValue: row.typeIndex)
            ?? KREValueType(rawValue: 0)!
        var encodeError: NSString? = nil
        guard let bytes = KREEncodeValue(type, editValue, &encodeError) else {
            let message = encodeError.map { $0 as String } ?? "invalid value"
            scanStatus = "Invalid value: \(message)"
            return
        }
        let rowId = row.id
        busy = true
        busyLabel = "edit"
        scanStatus = "Writing…"
        workQueue.async { [weak self] in
            var error: NSString? = nil
            let ok = KREWriteMemory(pid, row.address, bytes, &error)
            let message = error.map { $0 as String } ?? "unknown error"
            let formatted = KREFormatValue(type, bytes)
            if ok {
                KRELogWrite(
                    "[scan] edit pid=\(pid) addr=\(row.addressHex) "
                    + "value=\(formatted) OK")
            } else {
                KRELogWrite(
                    "[scan] edit pid=\(pid) addr=\(row.addressHex) FAILED: \(message)")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.scanStatus = ok
                    ? "Wrote \(formatted) to \(row.addressHex) OK (readback verified)"
                    : "Write failed: \(message)"
                if ok, let index = self.scanCandidates.firstIndex(
                    where: { $0.id == rowId }) {
                    let old = self.scanCandidates[index]
                    self.scanCandidates[index] = KREScanCandidateRow(
                        address: old.address, addressHex: old.addressHex,
                        value: formatted, bytes: bytes,
                        typeIndex: old.typeIndex)
                }
            }
        }
    }

    func freezeSelectedCandidate() {
        guard !busy else { return }
        guard ready, let pid = attachedPid else {
            scanStatus = "Attach a process and run the exploit first."
            return
        }
        guard writeEnabled else {
            scanStatus = "Read-only mode: freeze needs write access (opt-in)."
            return
        }
        guard let row = selectedCandidate else {
            scanStatus = "Select a candidate to freeze."
            return
        }
        let type = KREValueType(rawValue: row.typeIndex)
            ?? KREValueType(rawValue: 0)!
        let text = editValue.isEmpty ? row.value : editValue
        var encodeError: NSString? = nil
        guard let bytes = KREEncodeValue(type, text, &encodeError) else {
            let message = encodeError.map { $0 as String } ?? "invalid value"
            scanStatus = "Invalid freeze value: \(message)"
            return
        }
        if frozenEntries.contains(where: {
            $0.pid == pid && $0.address == row.address && $0.typeIndex == row.typeIndex
        }) {
            scanStatus = "\(row.addressHex) is already frozen."
            return
        }
        let option = KREValueTypeOption(rawValue: row.typeIndex)?.title ?? "?"
        let formatted = KREFormatValue(type, bytes)
        let entry = KREFrozenEntry(
            pid: pid, address: row.address, typeIndex: row.typeIndex,
            valueBytes: bytes,
            label: "\(row.addressHex) [\(option)] = \(formatted)")
        frozenEntries.append(entry)
        ensureFreezeTimer()
        scanStatus = "Frozen \(row.addressHex) = \(formatted) (rewritten every 0.5 s)"
        KRELogWrite("[freeze] add pid=\(pid) addr=\(row.addressHex) value=\(formatted)")
    }

    func unfreeze(_ entry: KREFrozenEntry) {
        frozenEntries.removeAll { $0.id == entry.id }
        KRELogWrite("[freeze] remove addr=0x" + String(entry.address, radix: 16))
        if frozenEntries.isEmpty {
            freezeTimer?.cancel()
            freezeTimer = nil
        }
    }

    func clearFreeze() {
        frozenEntries.removeAll()
        freezeTimer?.cancel()
        freezeTimer = nil
    }

    private func ensureFreezeTimer() {
        guard freezeTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            self?.freezeTick()
        }
        timer.resume()
        freezeTimer = timer
    }

    private func freezeTick() {
        guard !freezeInFlight, !busy, ready, writeEnabled,
              !frozenEntries.isEmpty else { return }
        let entries = frozenEntries
        freezeInFlight = true
        workQueue.async { [weak self] in
            if KREExploitReady() {
                for entry in entries {
                    var error: NSString? = nil
                    _ = KREWriteMemory(entry.pid, entry.address,
                                       entry.valueBytes, &error)
                }
            }
            DispatchQueue.main.async {
                self?.freezeInFlight = false
            }
        }
    }

    // MARK: - Script

    func runScript() {
        guard !busy else { return }
        guard ready else {
            scriptStatus = "Run the exploit first."
            return
        }
        guard let pid = attachedPid else {
            scriptStatus = "Attach a process first."
            return
        }
        let source = scriptSource
        let name = attachedName
        let writeAllowed = writeEnabled
        busy = true
        busyLabel = "script"
        scriptStatus = "Running…"
        scriptResult = ""
        workQueue.async { [weak self] in
            var result: NSString? = nil
            var error: NSString? = nil
            KRELogWrite(
                "[script] run pid=\(pid) write=\(writeAllowed ? "opt-in" : "read-only")")
            let ok = KRERunScript(
                source, pid, name, writeAllowed,
                { line in KRELogWrite(line) }, &result, &error)
            let resultText = result.map { $0 as String } ?? ""
            let errorText = error.map { $0 as String } ?? "unknown error"
            if ok {
                KRELogWrite("[script] done"
                    + (resultText.isEmpty ? "" : " result=\(resultText)"))
            } else {
                KRELogWrite("[script] failed: \(errorText)")
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.busyLabel = ""
                self.scriptStatus = ok ? "OK" : "Error: \(errorText)"
                self.scriptResult = ok ? resultText : ""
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
            let ok = KRESetOverlayEnabled(enable, { stage in
                DispatchQueue.main.async {
                    self?.overlayPhase = "RemoteCall stage \(stage)"
                }
            }, { line in
                KRELogWrite(line)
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
