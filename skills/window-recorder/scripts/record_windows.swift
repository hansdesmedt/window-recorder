import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - AppKit bootstrap
// ──────────────────────────────────────────────────────────────────────────────

class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        return .terminateCancel
    }
}

let nsApp = NSApplication.shared
nsApp.setActivationPolicy(.prohibited)
let nsDelegate = Delegate()
nsApp.delegate = nsDelegate

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Helpers
// ──────────────────────────────────────────────────────────────────────────────

func evenUp(_ n: Int) -> Int { n % 2 == 0 ? n : n + 1 }

let processStart = CFAbsoluteTimeGetCurrent()
let logFileHandle: FileHandle? = {
    let p = "/tmp/record_windows.log"
    FileManager.default.createFile(atPath: p, contents: nil)
    return FileHandle(forWritingAtPath: p)
}()

func dbg(_ msg: String) {
    let ts = String(format: "%.3f", CFAbsoluteTimeGetCurrent() - processStart)
    let line = "[\(ts)] \(msg)\n"
    print(line, terminator: ""); fflush(stdout)
    if let fh = logFileHandle { fh.write(Data(line.utf8)); fh.synchronizeFile() }
}

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Arguments
// ──────────────────────────────────────────────────────────────────────────────

// Usage: record_windows --list                              (list available windows)
//        record_windows <App1> <output1.mov> [App2 out2] …  (record)

let args = Array(CommandLine.arguments.dropFirst())

// --list mode: print available windows as tab-separated lines and exit
// Format per line: appName<TAB>bundleId<TAB>title<TAB>width<TAB>height
if args.first == "--list" {
    func listWindows() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            var seen = Set<String>()
            for w in content.windows {
                guard let appName = w.owningApplication?.applicationName, !appName.isEmpty else { continue }
                guard w.frame.width >= 200, w.frame.height >= 200 else { continue }
                if seen.contains(appName) { continue }
                seen.insert(appName)
                let bundleId = w.owningApplication?.bundleIdentifier ?? ""
                let title = w.title ?? ""
                let width = Int(w.frame.width)
                let height = Int(w.frame.height)
                print("\(appName)\t\(bundleId)\t\(title)\t\(width)\t\(height)")
            }
        } catch {
            fputs("ERROR: \(error.localizedDescription)\n", stderr)
        }
        exit(0)
    }
    DispatchQueue.main.async { Task { await listWindows() } }
    nsApp.run()
}

guard args.count >= 2, args.count % 2 == 0 else {
    fputs("Usage: record_windows --list | <App1> <out1.mov> [<App2> <out2.mov> ...]\n", stderr)
    exit(1)
}

struct RecordJob {
    let appName: String
    let outputPath: String
    let label: String
}

var jobs: [RecordJob] = []
for i in stride(from: 0, to: args.count, by: 2) {
    let app = args[i]
    let out = args[i + 1]
    let label = app.lowercased().replacingOccurrences(of: " ", with: "_")
    jobs.append(RecordJob(appName: app, outputPath: out, label: label))
}

// PID file
let pidFilePath = "/tmp/record_windows.pid"
try! String(ProcessInfo.processInfo.processIdentifier)
    .write(toFile: pidFilePath, atomically: true, encoding: .utf8)

dbg("=== record_windows gestart ===")
dbg("PID: \(ProcessInfo.processInfo.processIdentifier)")
dbg("Jobs: \(jobs.map { "\($0.appName) → \($0.outputPath)" }.joined(separator: ", "))")

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Stream delegate
// ──────────────────────────────────────────────────────────────────────────────

final class StreamWatcher: NSObject, SCStreamDelegate {
    let label: String
    init(_ label: String) { self.label = label }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        dbg("⚠️  [\(label)] SCStream error: \(error.localizedDescription)")
    }
}

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Frame writer
// ──────────────────────────────────────────────────────────────────────────────

final class FrameWriter: NSObject, SCStreamOutput {
    let label: String
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    var started = false
    var count = 0

    init(_ label: String, _ w: AVAssetWriter, _ i: AVAssetWriterInput) {
        self.label = label; writer = w; input = i
    }

    func stream(_ s: SCStream, didOutputSampleBuffer buf: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferDataIsReady(buf) else { return }
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(buf, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = arr.first?[.status] as? Int,
              let st = SCFrameStatus(rawValue: raw), st == .complete
        else { return }
        guard input.isReadyForMoreMediaData else { return }

        if !started {
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(buf))
            started = true
            dbg("📹 [\(label)] Eerste frame!")
        }
        input.append(buf)
        count += 1

        if count <= 3 || count % 60 == 0 {
            dbg("📹 [\(label)] Frame \(count)")
        }
    }
}

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Active recordings (global state)
// ──────────────────────────────────────────────────────────────────────────────

struct ActiveRecording {
    let label: String
    let outputPath: String
    let stream: SCStream
    let writer: FrameWriter
    let assetWriter: AVAssetWriter
    let videoInput: AVAssetWriterInput
}

var gRecordings: [ActiveRecording] = []
var gStopping = false

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Stop handler
// ──────────────────────────────────────────────────────────────────────────────

func stopAllRecordings() {
    guard !gStopping else { return }
    gStopping = true

    dbg("⏹  STOP — \(gRecordings.count) opnames afsluiten")
    for r in gRecordings {
        dbg("   [\(r.label)] \(r.writer.count) frames")
    }

    Task {
        for r in gRecordings {
            // Stop stream
            do {
                try await r.stream.stopCapture()
                dbg("   [\(r.label)] stream gestopt ✓")
            } catch {
                dbg("   [\(r.label)] stream stop error: \(error.localizedDescription)")
            }

            // Finalize file
            r.videoInput.markAsFinished()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                r.assetWriter.finishWriting { c.resume() }
            }

            if r.assetWriter.status == .completed {
                let sz = (try? FileManager.default.attributesOfItem(atPath: r.outputPath)[.size] as? Int) ?? 0
                dbg("✅ [\(r.label)] Opgeslagen: \(r.outputPath) (\(sz / 1024) KB, \(r.writer.count) frames)")
                // Write tracking file
                let trackFile = "/tmp/record_window_\(r.label)_outputpath"
                try? r.outputPath.write(toFile: trackFile, atomically: true, encoding: .utf8)
            } else {
                dbg("❌ [\(r.label)] Writer mislukt: \(r.assetWriter.error?.localizedDescription ?? "?")")
            }
        }

        try? FileManager.default.removeItem(atPath: pidFilePath)
        dbg("=== record_windows afgerond ===")
        exit(0)
    }
}

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Signal handling
// ──────────────────────────────────────────────────────────────────────────────

signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
let sig1 = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
let sig2 = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sig1.setEventHandler { dbg("🔔 SIGINT"); stopAllRecordings() }
sig2.setEventHandler { dbg("🔔 SIGTERM"); stopAllRecordings() }
sig1.resume()
sig2.resume()

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Main
// ──────────────────────────────────────────────────────────────────────────────

func run() async {
    // ── Get shareable content ONCE ───────────────────────────────────────
    dbg("🔍 SCShareableContent ophalen…")
    let content: SCShareableContent
    do {
        content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    } catch {
        dbg("❌ SCShareableContent mislukt: \(error.localizedDescription)")
        exit(1)
    }

    let allApps = Set(content.windows.compactMap { $0.owningApplication?.applicationName }).sorted()
    dbg("   \(content.displays.count) displays, \(content.windows.count) vensters")
    dbg("   Apps: \(allApps.joined(separator: ", "))")

    guard let display = content.displays.first else {
        dbg("❌ Geen display"); exit(1)
    }

    // ── Set up each recording ────────────────────────────────────────────
    for job in jobs {
        dbg("")
        dbg("── Setup: \(job.appName) ──")

        let search = job.appName.lowercased()
        let wins = content.windows.filter { w in
            let n = w.owningApplication?.applicationName.lowercased() ?? ""
            if n.contains(search) { return true }
            let b = (w.owningApplication?.bundleIdentifier).map { $0.lowercased() } ?? ""
            if b.contains(search) { return true }
            if search == "code" && b.contains("vscode") { return true }
            return false
        }

        if wins.isEmpty {
            dbg("❌ [\(job.label)] '\(job.appName)' niet gevonden — overgeslagen")
            continue
        }

        let sizable = wins.filter { $0.frame.width >= 200 && $0.frame.height >= 200 }
        guard let mainWin = sizable.max(by: { a, b in
            a.frame.width * a.frame.height < b.frame.width * b.frame.height
        }) else {
            dbg("❌ [\(job.label)] Geen venster ≥ 200×200")
            continue
        }

        let f = mainWin.frame
        dbg("   [\(job.label)] Venster: '\(mainWin.title ?? "")' [\(Int(f.width))×\(Int(f.height))]")

        // Find which display contains this window
        let winDisplay = content.displays.first(where: { d in
            f.midX >= d.frame.minX && f.midX <= d.frame.maxX &&
            f.midY >= d.frame.minY && f.midY <= d.frame.maxY
        }) ?? display

        // Retina scale factor (2x on Retina Macs)
        let scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0
        let vidW = evenUp(max(Int((f.width * scale).rounded()), 2))
        let vidH = evenUp(max(Int((f.height * scale).rounded()), 2))
        dbg("   [\(job.label)] Capture: \(vidW)×\(vidH) (scale \(scale)x)")

        // Stream config — full Retina resolution, cropped to window
        let cfg = SCStreamConfiguration()
        cfg.width = vidW; cfg.height = vidH
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.scalesToFit = true

        // Crop to exactly the window area on the display (removes black border)
        let displayOrigin = winDisplay.frame.origin
        cfg.sourceRect = CGRect(
            x: f.origin.x - displayOrigin.x,
            y: f.origin.y - displayOrigin.y,
            width: f.width,
            height: f.height
        )
        cfg.destinationRect = CGRect(x: 0, y: 0, width: CGFloat(vidW), height: CGFloat(vidH))
        dbg("   [\(job.label)] sourceRect: \(cfg.sourceRect), destRect: \(cfg.destinationRect)")

        let filter = SCContentFilter(display: winDisplay, including: [mainWin])

        // AVAssetWriter — high quality for presentation
        let url = URL(fileURLWithPath: job.outputPath)
        try? FileManager.default.removeItem(at: url)

        let aw: AVAssetWriter
        do { aw = try AVAssetWriter(outputURL: url, fileType: .mov) }
        catch { dbg("❌ [\(job.label)] AVAssetWriter: \(error)"); continue }

        // H.264 High Profile, 20 Mbps — sharp enough for projection
        let bitsPerPixel: Double = 4.0
        let bitrate = Int(Double(vidW * vidH) * bitsPerPixel * 30.0 / 1000.0) * 1000
        let cappedBitrate = min(bitrate, 40_000_000) // cap at 40 Mbps
        dbg("   [\(job.label)] Bitrate: \(cappedBitrate / 1_000_000) Mbps")

        let vi = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: vidW, AVVideoHeightKey: vidH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: cappedBitrate,
                AVVideoMaxKeyFrameIntervalKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ] as [String: Any])
        vi.expectsMediaDataInRealTime = true
        aw.add(vi)

        guard aw.startWriting() else {
            dbg("❌ [\(job.label)] startWriting mislukt: \(aw.error?.localizedDescription ?? "?")")
            continue
        }

        let fw = FrameWriter(job.label, aw, vi)
        let watcher = StreamWatcher(job.label)

        // Start capture
        do {
            let stream = SCStream(filter: filter, configuration: cfg, delegate: watcher)
            try stream.addStreamOutput(fw, type: .screen,
                sampleHandlerQueue: DispatchQueue(label: "rec.\(job.label)", qos: .userInteractive))
            try await stream.startCapture()

            gRecordings.append(ActiveRecording(
                label: job.label, outputPath: job.outputPath,
                stream: stream, writer: fw, assetWriter: aw, videoInput: vi
            ))
            dbg("✅ [\(job.label)] Opname gestart → \(job.outputPath)")
        } catch {
            dbg("❌ [\(job.label)] startCapture mislukt: \(error.localizedDescription)")
        }
    }

    if gRecordings.isEmpty {
        dbg("❌ Geen enkele opname gelukt — exit")
        try? FileManager.default.removeItem(atPath: pidFilePath)
        exit(1)
    }

    dbg("")
    dbg("🎬 \(gRecordings.count) opnames actief — stop met SIGINT")

    // Health checks
    for delay in [2, 5, 10, 30, 60] {
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) {
            guard !gStopping else { return }
            for r in gRecordings {
                let sz = (try? FileManager.default.attributesOfItem(atPath: r.outputPath)[.size] as? Int) ?? 0
                dbg("⏱  @\(delay)s [\(r.label)] frames=\(r.writer.count), file=\(sz / 1024)KB")
            }
        }
    }
}

// ──────────────────────────────────────────────────────────────────────────────
// MARK: - Entry
// ──────────────────────────────────────────────────────────────────────────────

DispatchQueue.main.async { Task { await run() } }
nsApp.run()
