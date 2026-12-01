import SwiftUI
import AppKit
import AVFoundation
import CoreMedia

// Widget "Emulator": layar Android emulator live di desktop + kontrol seperti scrcpy.
//
// Pendekatan: `adb exec-out screenrecord --output-format=h264 -` (stream H.264 dari encoder emulator),
// diurai per NAL lalu ditampilkan lewat AVSampleBufferDisplayLayer (decode hardware VideoToolbox).
// Tidak perlu izin Screen Recording dan jendela emulator boleh tersembunyi/diperkecil.
// Input dikirim lewat satu sesi `adb shell` yang tetap terbuka (input tap/swipe/text/keyevent).

// MARK: - SDK / adb

enum AndroidSDK {
    static let sdkKey = "emulator.sdkPath"         // lama (UserDefaults); sekarang pakai config.json emulator.adbPath
    static let resolvedKey = "emulator.resolvedSdkPath"
    static let avdKey = "emulator.avd"
    static var avd: String {
        let c = AppConfig.shared.value.emulatorAVD
        return c.isEmpty ? (UserDefaults.standard.string(forKey: avdKey) ?? "Pixel_8_API_35") : c
    }

    /// Cari SDK yang punya platform-tools/adb. Urutan: setelan manual, ANDROID_HOME/ANDROID_SDK_ROOT,
    /// hasil deteksi sebelumnya, lalu lokasi umum (Android Studio, Homebrew).
    static func resolve() -> (sdk: String?, adb: String?) {
        let fm = FileManager.default
        // config.json emulator.adbPath menang (…/platform-tools/adb → SDK = dua folder di atasnya).
        let cfgAdb = AppConfig.shared.value.adbPath
        if !cfgAdb.isEmpty, fm.isExecutableFile(atPath: cfgAdb) {
            let pt = (cfgAdb as NSString).deletingLastPathComponent
            let sdk = (pt as NSString).lastPathComponent == "platform-tools" ? (pt as NSString).deletingLastPathComponent : nil
            return (sdk, cfgAdb)
        }
        let env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var candidates: [String] = []
        if let s = UserDefaults.standard.string(forKey: sdkKey), !s.isEmpty { candidates.append((s as NSString).expandingTildeInPath) }
        for k in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] { if let v = env[k], !v.isEmpty { candidates.append(v) } }
        if let s = UserDefaults.standard.string(forKey: resolvedKey) { candidates.append(s) }
        candidates += [
            home + "/Library/Android/sdk",
            "/opt/homebrew/share/android-commandlinetools",
            "/usr/local/share/android-commandlinetools",
            "/opt/homebrew/share/android-sdk",
            "/usr/local/share/android-sdk",
            home + "/Android/Sdk",
        ]
        for c in candidates {
            let adb = c + "/platform-tools/adb"
            if fm.isExecutableFile(atPath: adb) {
                UserDefaults.standard.set(c, forKey: resolvedKey)
                return (c, adb)
            }
        }
        for adb in ["/opt/homebrew/bin/adb", "/usr/local/bin/adb"] where fm.isExecutableFile(atPath: adb) {
            return (nil, adb)
        }
        return (nil, nil)
    }

    /// Jalankan proses dan kembalikan stdout (dengan batas waktu supaya tidak pernah menggantung).
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 6) -> (status: Int32, out: Data)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return (p.terminationStatus, data)
    }
}

// MARK: - Stream H.264

/// Membaca Annex-B H.264 dari stdout adb dan menyerahkan tiap frame ke AVSampleBufferDisplayLayer.
final class H264Stream: @unchecked Sendable {
    private let layer: AVSampleBufferDisplayLayer
    private let queue = DispatchQueue(label: "deskwidgets.emulator.stream")
    private var process: Process?
    private var buffer = Data()
    private var sps: Data?
    private var pps: Data?
    private var format: CMVideoFormatDescription?
    private var flushItem: DispatchWorkItem?
    private var generation = 0
    var onFrame: (() -> Void)?
    var onEnd: (() -> Void)?

    init(layer: AVSampleBufferDisplayLayer) { self.layer = layer }

    var isRunning: Bool { queue.sync { process?.isRunning ?? false } }

    func start(adb: String, serial: String, size: CGSize) {
        queue.async {
            self.stopLocked()
            self.generation += 1
            let gen = self.generation
            self.buffer.removeAll(keepingCapacity: true)
            self.sps = nil; self.pps = nil; self.format = nil
            let w = Int(size.width / 2) & ~1, h = Int(size.height / 2) & ~1
            let p = Process()
            p.executableURL = URL(fileURLWithPath: adb)
            p.arguments = ["-s", serial, "exec-out", "screenrecord", "--output-format=h264",
                           "--size", "\(w)x\(h)", "--bit-rate", "6000000", "--time-limit", "0", "-"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            pipe.fileHandleForReading.readabilityHandler = { fh in
                let d = fh.availableData
                if d.isEmpty { fh.readabilityHandler = nil; return }
                self.queue.async { if gen == self.generation { self.ingest(d) } }
            }
            p.terminationHandler = { _ in
                self.queue.async {
                    guard gen == self.generation else { return }
                    self.process = nil
                    DebugLog.write("emulator stream ended")
                    self.onEnd?()
                }
            }
            do {
                try p.run()
                self.process = p
                DebugLog.write("emulator stream started \(w)x\(h)")
            } catch {
                DebugLog.write("emulator stream failed: \(error)")
                self.onEnd?()
            }
        }
    }

    func stop() { queue.async { self.generation += 1; self.stopLocked() } }
    func stopNow() { queue.sync { self.generation += 1; self.stopLocked() } }

    private func stopLocked() {
        flushItem?.cancel()
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }

    private func ingest(_ d: Data) {
        buffer.append(d)
        flushItem?.cancel()
        // NAL terakhir baru dianggap lengkap saat start code berikutnya datang; kalau tidak ada data
        // baru dalam 25 ms (layar diam), anggap lengkap supaya frame terakhir tetap tampil.
        while let (start, codeLen) = Self.findStartCode(buffer, from: 0),
              let (next, _) = Self.findStartCode(buffer, from: start + codeLen) {
            handleNAL(buffer.subdata(in: (buffer.startIndex + start + codeLen)..<(buffer.startIndex + next)))
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + next))
        }
        let gen = generation
        let item = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, let (start, codeLen) = Self.findStartCode(self.buffer, from: 0),
                  self.buffer.count > start + codeLen else { return }
            self.handleNAL(self.buffer.subdata(in: (self.buffer.startIndex + start + codeLen)..<self.buffer.endIndex))
            self.buffer.removeAll(keepingCapacity: true)
        }
        flushItem = item
        queue.asyncAfter(deadline: .now() + 0.025, execute: item)
    }

    private static func findStartCode(_ d: Data, from: Int) -> (Int, Int)? {
        let n = d.count
        guard n >= 3, from <= n - 3 else { return nil }
        return d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> (Int, Int)? in
            let b = raw.bindMemory(to: UInt8.self)
            for i in from...(n - 3) where b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 {
                return (i > from && b[i - 1] == 0) ? (i - 1, 4) : (i, 3)
            }
            return nil
        }
    }

    private func handleNAL(_ nal: Data) {
        guard let first = nal.first else { return }
        switch first & 0x1F {
        case 7:
            if nal != sps { sps = nal; format = nil }
        case 8:
            if nal != pps { pps = nal; format = nil }
        case 1, 5:
            if format == nil { makeFormat() }
            guard let format else { return }
            enqueue(nal, format: format)
        default:
            break
        }
    }

    private func makeFormat() {
        guard let sps, let pps else { return }
        var desc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                let ptrs: [UnsafePointer<UInt8>] = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
            }
        }
        if status == noErr { format = desc; DispatchQueue.main.async { self.layer.flush() } }
    }

    private func enqueue(_ nal: Data, format: CMVideoFormatDescription) {
        var len = UInt32(nal.count).bigEndian
        var avcc = Data(bytes: &len, count: 4)
        avcc.append(nal)
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: avcc.count, flags: 0, blockBufferOut: &block) == noErr,
              let block else { return }
        let ok = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                                                       offsetIntoDestination: 0, dataLength: avcc.count) }
        guard ok == noErr else { return }
        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return }
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let layer = self.layer
        let onFrame = self.onFrame
        DispatchQueue.main.async {
            if layer.status == .failed { layer.flush() }
            layer.enqueue(sample)
            onFrame?()
        }
    }
}

// MARK: - Sesi adb shell untuk input

/// Satu `adb shell` yang tetap terbuka; perintah ditulis ke stdin-nya sehingga tidak ada biaya koneksi baru tiap tap.
final class AdbShell: @unchecked Sendable {
    private let queue = DispatchQueue(label: "deskwidgets.emulator.shell")
    private var process: Process?
    private var stdin: FileHandle?
    private var key = ""

    func send(_ cmd: String, adb: String, serial: String) {
        queue.async {
            if self.process?.isRunning != true || self.key != adb + serial { self.open(adb: adb, serial: serial) }
            guard let h = self.stdin else { return }
            do { try h.write(contentsOf: Data((cmd + "\n").utf8)) } catch {
                DebugLog.write("adb shell write failed: \(error)")
                self.close()
            }
        }
    }

    func reset() { queue.async { self.close() } }
    func closeNow() { queue.sync { self.close() } }

    private func open(adb: String, serial: String) {
        close()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: adb)
        p.arguments = ["-s", serial, "shell"]
        let inPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return }
        process = p
        stdin = inPipe.fileHandleForWriting
        key = adb + serial
    }

    private func close() {
        try? stdin?.close()
        if let p = process, p.isRunning { p.terminate() }
        process = nil; stdin = nil
    }
}

// MARK: - Store

@MainActor
final class EmulatorStore: ObservableObject {
    enum Phase: Equatable { case searching, noAdb, noDevice, offline, connected }

    @Published var phase: Phase = .searching
    @Published var serial: String?
    @Published var deviceSize = CGSize(width: 1080, height: 2400)
    @Published var fps = 0
    @Published var launching = false
    @Published var flash: String?          // pesan singkat (mis. screenshot tersimpan)
    @Published var focused = false
    @Published var hasFrame = false

    private(set) var adb: String?
    private(set) var sdk: String?
    let layer = AVSampleBufferDisplayLayer()
    private let stream: H264Stream
    private let shell = AdbShell()
    private let work = DispatchQueue(label: "deskwidgets.emulator.work")
    private var poller: Timer?
    private var fpsTimer: Timer?
    private var frames = 0
    private var ticks = 0
    private var polling = false
    private var stopItem: DispatchWorkItem?
    private var lastStreamStart = Date.distantPast
    private var screenshotURL: URL?

    /// Diset oleh view: true kalau jendela widget benar-benar terlihat di layar.
    var visible = false {
        didSet { if visible != oldValue { visibilityChanged() } }
    }
    /// Hanya untuk uji (--debug): paksa stream tetap jalan walau jendela tertutup jendela lain.
    var forceVisible = false {
        didSet { visible = forceVisible || viewVisible }
    }
    var viewVisible = false {
        didSet { visible = forceVisible || viewVisible }
    }
    weak var screenView: EmulatorScreen.V?

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        stream = H264Stream(layer: layer)
        stream.onFrame = { [weak self] in MainActor.assumeIsolated { self?.frames += 1; self?.hasFrame = true } }
        stream.onEnd = { [weak self] in
            Task { @MainActor in
                self?.fps = 0
                self?.refresh()
            }
        }
        refresh()
        EmulatorDebug.start(self)
        poller = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.ticks += 1
                // Saat tersembunyi: cek jauh lebih jarang (hemat CPU).
                if self.visible || self.ticks % 10 == 0 { self.refresh() }
            }
        }
        fpsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.fps != self.frames { self.fps = self.frames }
                self.frames = 0
            }
        }
    }

    var statusText: String {
        switch phase {
        case .searching: return "mencari emulator…"
        case .noAdb: return "adb tidak ditemukan"
        case .noDevice: return launching ? "menyalakan emulator…" : "emulator tidak menyala"
        case .offline: return "emulator belum siap (offline)…"
        case .connected: return "\(serial ?? "")"
        }
    }

    var detailText: String? {
        switch phase {
        case .noAdb: return "Pasang Android SDK atau isi: deskctl config set emulator.adbPath <path adb>"
        case .noDevice: return launching ? "Tunggu ±30 detik sampai Android selesai boot." : "Coba lagi otomatis tiap 3 detik."
        case .offline: return "Coba lagi otomatis tiap 3 detik."
        default: return nil
        }
    }

    /// Widget dimatikan: hentikan polling adb dan proses anak.
    func stop() {
        poller?.invalidate(); poller = nil
        fpsTimer?.invalidate(); fpsTimer = nil
        shutdown()
    }

    /// Dipanggil saat aplikasi keluar: hentikan proses adb anak supaya tidak tertinggal.
    func shutdown() {
        stream.stopNow()
        shell.closeNow()
    }

    // MARK: Status perangkat

    func refresh() {
        guard !polling else { return }
        polling = true
        let cfgDevice = AppConfig.shared.value.emulatorDevice
        let wantSerial = cfgDevice.isEmpty ? UserDefaults.standard.string(forKey: "emulator.serial") : cfgDevice
        let currentSize = deviceSize
        work.async {
            let (sdk, adb) = AndroidSDK.resolve()
            var phase = Phase.noAdb
            var serial: String?
            var size = currentSize
            if let adb {
                phase = .noDevice
                let out = AndroidSDK.run(adb, ["devices"]).map { String(decoding: $0.out, as: UTF8.self) } ?? ""
                var rows: [(String, String)] = []
                for line in out.split(separator: "\n").dropFirst() {
                    let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
                    if parts.count >= 2 { rows.append((parts[0], parts[1])) }
                }
                let pick = rows.first { $0.0 == wantSerial }
                    ?? rows.first { $0.0 == "emulator-5554" }
                    ?? rows.first { $0.0.hasPrefix("emulator-") && $0.1 == "device" }
                    ?? rows.first { $0.0.hasPrefix("emulator-") }
                if let pick {
                    serial = pick.0
                    if pick.1 == "device" {
                        phase = .connected
                        if let r = AndroidSDK.run(adb, ["-s", pick.0, "shell", "wm", "size"]) {
                            size = Self.parseSize(String(decoding: r.out, as: UTF8.self)) ?? size
                        }
                    } else {
                        phase = .offline
                    }
                }
            }
            Task { @MainActor in
                self.polling = false
                self.apply(sdk: sdk, adb: adb, phase: phase, serial: serial, size: size)
            }
        }
    }

    nonisolated static func parseSize(_ s: String) -> CGSize? {
        var found: CGSize?
        for line in s.split(separator: "\n") {
            guard let r = line.range(of: #"(\d+)x(\d+)"#, options: .regularExpression) else { continue }
            let nums = line[r].split(separator: "x").compactMap { Double($0) }
            guard nums.count == 2 else { continue }
            let sz = CGSize(width: nums[0], height: nums[1])
            if line.contains("Override") { return sz }   // ukuran override menang
            found = sz
        }
        return found
    }

    private func apply(sdk: String?, adb: String?, phase: Phase, serial: String?, size: CGSize) {
        let changedDevice = serial != self.serial || adb != self.adb
        self.sdk = sdk
        self.adb = adb
        if self.phase != phase { self.phase = phase }
        if self.serial != serial { self.serial = serial }
        if deviceSize != size { deviceSize = size }
        if phase == .connected { launching = false }
        if phase != .connected {
            stream.stop(); shell.reset(); hasFrame = false; fps = 0
        } else if changedDevice {
            shell.reset()
            stream.stop()
        }
        updateStreaming()
    }

    // MARK: Streaming

    private func visibilityChanged() {
        if visible {
            stopItem?.cancel(); stopItem = nil
            refresh()
            updateStreaming()
        } else {
            // Tunda sebentar supaya kedipan occlusion tidak memutus-sambung stream.
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { if self?.visible == false { self?.stream.stop(); self?.fps = 0 } }
            }
            stopItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
        }
    }

    private func updateStreaming() {
        guard visible, phase == .connected, let adb, let serial else { return }
        guard !stream.isRunning else { return }
        // Jangan memulai ulang terlalu rapat kalau screenrecord langsung mati (mis. device baru boot).
        guard Date().timeIntervalSince(lastStreamStart) > 2.5 else { return }
        lastStreamStart = Date()
        stream.start(adb: adb, serial: serial, size: deviceSize)
    }

    // MARK: Input

    private func send(_ cmd: String) {
        guard phase == .connected, let adb, let serial else { DebugLog.write("emulator input dropped: \(cmd)"); return }
        DebugLog.write("emulator input: \(cmd)")
        shell.send(cmd, adb: adb, serial: serial)
    }

    func tap(_ p: CGPoint) { send("input tap \(Int(p.x)) \(Int(p.y))") }

    func swipe(_ a: CGPoint, _ b: CGPoint, ms: Int) {
        send("input swipe \(Int(a.x)) \(Int(a.y)) \(Int(b.x)) \(Int(b.y)) \(ms)")
    }

    func key(_ code: Int) { send("input keyevent \(code)") }

    /// `input text` tidak menerima spasi; spasi jadi %s. Sisanya dibungkus kutip tunggal untuk shell.
    func type(_ text: String) {
        let ascii = text.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7F }
        guard !ascii.isEmpty else { return }
        var chunk = ""
        for s in ascii {
            switch s {
            case " ": chunk += "%s"
            case "'": chunk += "'\\''"
            default: chunk.unicodeScalars.append(s)
            }
        }
        send("input text '\(chunk)'")
    }

    func back() { key(4) }
    func home() { key(3) }
    func recents() { key(187) }

    // MARK: Screenshot & emulator

    func screenshot() {
        guard phase == .connected, let adb, let serial else { return }
        flash = "mengambil screenshot…"
        work.async {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures/Emulator", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("emulator-\(f.string(from: Date())).png")
            var msg = "screenshot gagal"
            var saved: URL?
            if let r = AndroidSDK.run(adb, ["-s", serial, "exec-out", "screencap", "-p"], timeout: 10),
               r.status == 0, r.out.count > 100 {
                do { try r.out.write(to: url); msg = "tersimpan: ~/Pictures/Emulator/\(url.lastPathComponent)"; saved = url }
                catch { msg = "gagal menyimpan: \(error.localizedDescription)" }
            }
            Task { @MainActor in
                self.flash = msg
                self.screenshotURL = saved
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if self.flash == msg { self.flash = nil } }
            }
        }
    }

    func revealScreenshot() {
        if let u = screenshotURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }

    /// Nyalakan AVD secara terlepas (detached) supaya tetap jalan walau Desk Widgets ditutup.
    func launchEmulator() {
        guard !launching else { return }
        launching = true
        let avd = AndroidSDK.avd
        let sdk = sdk
        work.async {
            var cmd: String
            if let sdk, FileManager.default.isExecutableFile(atPath: sdk + "/emulator/emulator") {
                cmd = "nohup '\(sdk)/emulator/emulator' -avd '\(avd)' >/dev/null 2>&1 &"
            } else {
                cmd = "nohup flutter emulators --launch '\(avd)' >/dev/null 2>&1 &"
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-lc", cmd]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            DebugLog.write("emulator launch: \(cmd)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) { MainActor.assumeIsolated { self.launching = false } }
        }
    }
}

// MARK: - View layar (NSView) + input mouse/keyboard

struct EmulatorScreen: NSViewRepresentable {
    let store: EmulatorStore

    final class V: NSView {
        weak var store: EmulatorStore?
        var synthetic = false     // event uji dari EmulatorDebug: jangan merebut fokus aplikasi lain
        private var downPoint: CGPoint?
        private var downTime = Date()
        private var dragging = false
        private var scrollAcc = CGSize.zero
        private var scrollItem: DispatchWorkItem?
        private var pendingText = ""
        private var textItem: DispatchWorkItem?
        private var occlusionObs: [NSObjectProtocol] = []

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        func attach(_ s: EmulatorStore) {
            store = s
            s.screenView = self
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            if s.layer.superlayer !== layer {
                s.layer.removeFromSuperlayer()
                layer?.addSublayer(s.layer)
            }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            store?.layer.frame = bounds
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            occlusionObs.forEach(NotificationCenter.default.removeObserver)
            occlusionObs = []
            guard let w = window else { updateVisible(); return }
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification] {
                occlusionObs.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateVisible() }
                })
            }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                occlusionObs.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateFocus() }
                })
            }
            updateVisible()
        }

        deinit { occlusionObs.forEach(NotificationCenter.default.removeObserver) }

        private func updateVisible() {
            guard let w = window else { store?.viewVisible = false; return }
            store?.viewVisible = w.isVisible && w.occlusionState.contains(.visible)
        }

        private func updateFocus() {
            store?.focused = window?.isKeyWindow == true && window?.firstResponder === self
        }

        override func becomeFirstResponder() -> Bool { DispatchQueue.main.async { self.updateFocus() }; return true }
        override func resignFirstResponder() -> Bool { DispatchQueue.main.async { self.updateFocus() }; return true }

        /// Titik di view → piksel perangkat (memperhitungkan letterbox).
        private func devicePoint(_ p: CGPoint) -> CGPoint? {
            guard let s = store else { return nil }
            let dev = s.deviceSize
            let rect = AVMakeRect(aspectRatio: dev, insideRect: bounds)
            guard rect.width > 0, rect.height > 0 else { return nil }
            let x = (p.x - rect.minX) / rect.width * dev.width
            let y = (p.y - rect.minY) / rect.height * dev.height
            return CGPoint(x: min(max(x, 0), dev.width - 1), y: min(max(y, 0), dev.height - 1))
        }

        override func mouseDown(with event: NSEvent) {
            if !synthetic {
                NSApp.activate(ignoringOtherApps: true)
                window?.makeKey()
                window?.makeFirstResponder(self)
            }
            flushText()
            downPoint = convert(event.locationInWindow, from: nil)
            downTime = Date()
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let d = downPoint else { return }
            let p = convert(event.locationInWindow, from: nil)
            if hypot(p.x - d.x, p.y - d.y) > 5 { dragging = true }
        }

        override func mouseUp(with event: NSEvent) {
            guard let d = downPoint, let s = store else { return }
            downPoint = nil
            let p = convert(event.locationInWindow, from: nil)
            let held = Date().timeIntervalSince(downTime)
            guard let a = devicePoint(d), let b = devicePoint(p) else { return }
            if dragging {
                s.swipe(a, b, ms: Int(min(max(held, 0.15), 1.5) * 1000))
            } else if held > 0.5 {
                s.swipe(a, a, ms: Int(min(held, 3) * 1000))   // tekan lama
            } else {
                s.tap(a)
            }
        }

        override func rightMouseDown(with event: NSEvent) { store?.back() }

        override func scrollWheel(with event: NSEvent) {
            guard event.momentumPhase.isEmpty else { return }   // abaikan inersia trackpad
            let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            scrollAcc.width += event.scrollingDeltaX * k
            scrollAcc.height += event.scrollingDeltaY * k
            scrollItem?.cancel()
            let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.flushScroll() } }
            scrollItem = item
            let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
            DispatchQueue.main.asyncAfter(deadline: .now() + (ended ? 0.01 : 0.12), execute: item)
        }

        private func flushScroll() {
            guard let s = store else { return }
            var acc = scrollAcc
            scrollAcc = .zero
            // Kunci ke sumbu dominan supaya scroll vertikal tidak ikut bergeser ke samping.
            if abs(acc.height) >= abs(acc.width) * 1.5 { acc.width = 0 } else if abs(acc.width) >= abs(acc.height) * 1.5 { acc.height = 0 }
            guard abs(acc.width) > 2 || abs(acc.height) > 2 else { return }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let mult: CGFloat = 1.6
            let maxDY = bounds.height * 0.42, maxDX = bounds.width * 0.42
            let end = CGPoint(x: center.x + min(max(acc.width * mult, -maxDX), maxDX),
                              y: center.y + min(max(acc.height * mult, -maxDY), maxDY))
            guard let a = devicePoint(center), let b = devicePoint(end) else { return }
            s.swipe(a, b, ms: 220)
        }

        // MARK: Keyboard

        override func keyDown(with event: NSEvent) {
            guard let s = store else { return }
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            if mods == .command, event.charactersIgnoringModifiers == "v" {
                if let str = NSPasteboard.general.string(forType: .string) { flushText(); s.type(str) }
                return
            }
            guard mods.isEmpty || mods == .option else { super.keyDown(with: event); return }
            let map: [UInt16: Int] = [36: 66, 76: 66, 51: 67, 117: 112, 53: 4, 48: 61,
                                      123: 21, 124: 22, 125: 20, 126: 19, 115: 122, 119: 123]
            if let code = map[event.keyCode] {
                flushText()
                s.key(code)
                return
            }
            guard let chars = event.characters, !chars.isEmpty else { return }
            pendingText += chars
            textItem?.cancel()
            let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.flushText() } }
            textItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: item)
        }

        private func flushText() {
            textItem?.cancel(); textItem = nil
            guard !pendingText.isEmpty else { return }
            store?.type(pendingText)
            pendingText = ""
        }
    }

    func makeNSView(context: Context) -> V { let v = V(); v.attach(store); return v }
    func updateNSView(_ v: V, context: Context) { v.attach(store) }
}

// MARK: - Widget

struct EmulatorWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: EmulatorStore

    var body: some View {
        if p.isComic { comicBody } else { classicBody }
    }

    private var aspect: CGFloat { store.deviceSize.width / max(store.deviceSize.height, 1) }

    /// Layar + pesan overlay saat belum tersambung.
    private func screen(radius: CGFloat) -> some View {
        ZStack {
            EmulatorScreen(store: store)
            if store.phase != .connected || !store.hasFrame {
                VStack(spacing: 8) {
                    if store.phase == .connected || store.phase == .searching {
                        ProgressView().controlSize(.small).tint(.white)
                        Text(store.phase == .connected ? "menyambungkan layar…" : "mencari emulator…")
                    } else {
                        Text(store.phase == .noAdb ? "🔌" : "📴").font(.system(size: 30))
                        Text(store.statusText).bold()
                        if let d = store.detailText { Text(d).opacity(0.7) }
                        if store.phase == .noDevice && !store.launching {
                            Button("Nyalakan emulator") { store.launchEmulator() }
                                .buttonStyle(PillButtonStyle(fill: .white))
                        }
                    }
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    private var fpsText: String {
        store.phase == .connected ? (store.fps > 0 ? "\(store.fps) fps" : "diam") : ""
    }

    // MARK: Klasik (Pastel / Anime)

    var classicBody: some View {
        WidgetCard(emoji: p.isAnime ? "🎮" : "📱", title: "Emulator", accent: p.accent) {
            VStack(spacing: 8) {
                screen(radius: 14)
                    .padding(5)
                    .background(RoundedRectangle(cornerRadius: 19, style: .continuous).fill(Color(hex: 0x1B1724)))
                    .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .strokeBorder(store.focused ? p.accent : p.line, lineWidth: store.focused ? 2 : 1.2))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 5) {
                    classicButton("chevron.backward", "Back") { store.back() }
                    classicButton("circle", "Home") { store.home() }
                    classicButton("square", "Recents") { store.recents() }
                    classicButton("camera", "Screenshot ke ~/Pictures/Emulator") { store.screenshot() }
                }
                .disabled(store.phase != .connected)
                HStack(spacing: 5) {
                    Circle().fill(store.phase == .connected ? Color(hex: 0x7BD389) : p.accentSoft).frame(width: 7, height: 7)
                    Text(store.flash ?? store.statusText).lineLimit(1).truncationMode(.middle)
                        .onTapGesture { store.revealScreenshot() }
                    Spacer(minLength: 0)
                    Text(fpsText).monospacedDigit()
                }
                .font(Theme.font(10, .semibold))
                .foregroundStyle(p.inkSoft)
            }
        }
    }

    private func classicButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).frame(maxWidth: .infinity)
        }
        .buttonStyle(PillButtonStyle(fill: p.soft))
        .help(help)
    }

    // MARK: Komik

    var comicBody: some View {
        ComicPanel(caption: "Emulator", captionColor: Comic.cyan, tilt: 0.4,
                   trailing: store.phase == .connected ? fpsText : "OFF!") {
            VStack(spacing: 8) {
                screen(radius: 6)
                    .padding(4)
                    .background(Rectangle().fill(Comic.ink))
                    .overlay(Rectangle().strokeBorder(store.focused ? Comic.red : Comic.ink, lineWidth: 2.5))
                    .background(Rectangle().fill(Comic.ink).offset(x: 4, y: 4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 6) {
                    comicButton("chevron.backward", Comic.yellow) { store.back() }
                    comicButton("circle", .white) { store.home() }
                    comicButton("square", .white) { store.recents() }
                    comicButton("camera.fill", Comic.red) { store.screenshot() }
                }
                .disabled(store.phase != .connected)
                Text((store.flash ?? store.statusText).uppercased())
                    .font(Comic.bold(11)).foregroundStyle(Comic.ink).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture { store.revealScreenshot() }
            }
        }
    }

    private func comicButton(_ icon: String, _ fill: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .black)).padding(.vertical, 3)
        }
        .buttonStyle(StickerButtonStyle(fill: fill, text: fill == Comic.red ? .white : Comic.ink, size: 12, tilt: 0))
    }
}

// MARK: - Uji otomatis (hanya dengan --debug)

/// Membaca AppPaths.support/emulator-test.txt (satu perintah per baris, koordinat dalam point view layar):
/// `force on|off`, `tap x y`, `drag x1 y1 x2 y2`, `scroll dy`, `key back|home|recents`, `type teks`, `screenshot`,
/// `theme pastel|anime|comic` (tanpa mengganti wallpaper).
/// Event mouse disintesis lalu dilewatkan ke handler NSView yang sama dengan klik sungguhan.
@MainActor
enum EmulatorDebug {
    static let url = AppPaths.support.appendingPathComponent("emulator-test.txt")
    private static var timer: Timer?

    static func start(_ store: EmulatorStore) {
        guard DebugLog.enabled, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { poll(store) }
        }
    }

    private static func poll(_ store: EmulatorStore) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: url)
        for line in text.split(separator: "\n") {
            let a = line.split(separator: " ").map(String.init)
            guard let cmd = a.first else { continue }
            let n = a.dropFirst().compactMap { Double($0) }
            DebugLog.write("emulator test: \(line) bounds=\(store.screenView?.bounds.size ?? .zero)")
            switch cmd {
            case "force": store.forceVisible = a.count > 1 && a[1] == "on"
            case "tap" where n.count == 2: mouse(store, [CGPoint(x: n[0], y: n[1])])
            case "drag" where n.count == 4:
                let s = CGPoint(x: n[0], y: n[1]), e = CGPoint(x: n[2], y: n[3])
                mouse(store, (0...10).map { i in CGPoint(x: s.x + (e.x - s.x) * Double(i) / 10, y: s.y + (e.y - s.y) * Double(i) / 10) })
            case "scroll" where n.count == 1:
                if let v = store.screenView, let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                                              wheel1: Int32(n[0]), wheel2: 0, wheel3: 0),
                   let ev = NSEvent(cgEvent: cg) { v.scrollWheel(with: ev) }
            case "key":
                switch a.count > 1 ? a[1] : "" {
                case "back": store.back()
                case "home": store.home()
                case "recents": store.recents()
                default: break
                }
            case "type": store.type(a.dropFirst().joined(separator: " "))
            case "screenshot": store.screenshot()
            case "theme": if a.count > 1, let k = ThemeKind(rawValue: a[1]) { ThemeManager.shared.apply(k, setWallpaper: false) }
            default: break
            }
        }
    }

    /// Titik dalam koordinat view (flipped) → mouseDown, mouseDragged…, mouseUp.
    private static func mouse(_ store: EmulatorStore, _ pts: [CGPoint]) {
        guard let v = store.screenView, let w = v.window else { return }
        func ev(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        v.synthetic = true
        defer { v.synthetic = false }
        if let e = ev(.leftMouseDown, pts[0]) { v.mouseDown(with: e) }
        for p in pts.dropFirst() { if let e = ev(.leftMouseDragged, p) { v.mouseDragged(with: e) } }
        if let e = ev(.leftMouseUp, pts[pts.count - 1]) { v.mouseUp(with: e) }
    }
}
