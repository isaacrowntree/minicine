// wincap <windowID> <seconds> <out.mov>: records one window at up to 60 fps with ScreenCaptureKit,
// even when it's behind other windows. Frames arrive only when the window changes (variable frame rate).
import AVFoundation
import ScreenCaptureKit

final class Rec: NSObject, SCRecordingOutputDelegate {
    func recordingOutputDidFinishRecording(_ o: SCRecordingOutput) { print("finished") }
    func recordingOutput(_ o: SCRecordingOutput, didFailWithError e: Error) { print("failed: \(e)") }
}

import AppKit
_ = NSApplication.shared   // initialises the window-server connection ScreenCaptureKit needs
let a = CommandLine.arguments
guard a.count == 4, let wid = UInt32(a[1]), let secs = Double(a[2]) else { print("usage: wincap <wid> <secs> <out.mov>"); exit(2) }
let out = URL(fileURLWithPath: a[3])
try? FileManager.default.removeItem(at: out)
let done = DispatchSemaphore(value: 0)
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let w = content.windows.first(where: { $0.windowID == wid }) else { print("no window \(wid)"); exit(1) }
        let cfg = SCStreamConfiguration()
        cfg.width = Int(w.frame.width * 2); cfg.height = Int(w.frame.height * 2)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        cfg.showsCursor = false
        cfg.queueDepth = 8
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg, delegate: nil)
        let rc = SCRecordingOutputConfiguration()
        rc.outputURL = out
        rc.outputFileType = .mov
        rc.videoCodecType = .h264
        let rec = Rec()
        try stream.addRecordingOutput(SCRecordingOutput(configuration: rc, delegate: rec))
        try await stream.startCapture()
        try await Task.sleep(for: .seconds(secs))
        try await stream.stopCapture()
        try await Task.sleep(for: .seconds(1))
    } catch { print("error: \(error)") }
    done.signal()
}
done.wait()
