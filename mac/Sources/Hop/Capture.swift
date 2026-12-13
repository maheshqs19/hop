import AppKit
import AVFoundation
import CoreImage
import CoreMedia
import VideoToolbox

/// Where Hop saves what it captures from the phone, with a readable, unique name such as
/// "Phone Recording 2026-12-13 at 10.21.33.mp4".
enum CaptureFiles {
    static func url(in directory: FileManager.SearchPathDirectory, prefix: String, ext: String) -> URL {
        let dir = FileManager.default.urls(for: directory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        var url = dir.appendingPathComponent("\(prefix) \(f.string(from: Date())).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(prefix) \(f.string(from: Date())) \(n).\(ext)")
            n += 1
        }
        return url
    }
}

/// Decodes the phone's video in the background and keeps the latest picture, so a still photo can be saved at any
/// moment (the window itself shows the video without ever giving Hop the pictures). Fed from the stream's thread.
final class FrameDecoder {
    private var session: VTDecompressionSession?
    private var format: CMFormatDescription?
    private let lock = NSLock()
    private var latest: CVPixelBuffer?

    func decode(_ sample: CMSampleBuffer) {
        guard let desc = CMSampleBufferGetFormatDescription(sample) else { return }
        // A new encoder setup (rotation, other camera): start a matching decoder
        if session == nil || format.map({ !CMFormatDescriptionEqual($0, otherFormatDescription: desc) }) ?? true {
            if let old = session { VTDecompressionSessionInvalidate(old) }
            session = nil
            format = desc
            let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
            var s: VTDecompressionSession?
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: desc, decoderSpecification: nil,
                                               imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                               decompressionSessionOut: &s) == noErr, let s else { return }
            session = s
        }
        guard let session else { return }
        _ = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard status == noErr, let image, let self else { return }
            self.lock.lock()
            self.latest = image
            self.lock.unlock()
        }
    }

    /// The latest picture as a JPEG, or nil before the first one has been decoded.
    /// The latest picture as a JPEG, turned clockwise by `rotation` degrees (0, 90, 180 or 270) to stand upright.
    func snapshotJPEG(rotation: Int = 0) -> Data? {
        lock.lock()
        let buffer = latest
        lock.unlock()
        guard let buffer else { return nil }
        var image = CIImage(cvPixelBuffer: buffer)
        switch rotation {
        case 90: image = image.oriented(.right)
        case 180: image = image.oriented(.down)
        case 270: image = image.oriented(.left)
        default: break
        }
        guard let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.92])
    }

    func stop() {
        if let s = session { VTDecompressionSessionInvalidate(s) }
        session = nil
    }
}

/// Records the phone's screen to an MP4 without re-encoding: the phone's own H.264 frames are written as they are,
/// so it costs almost nothing. Starts at the first full picture; ends if the picture changes shape (rotation), since
/// an MP4 track can't change size midway. Fed from the stream's thread.
final class Recorder {
    let url: URL
    /** Called on the main queue when the file is finished; false if nothing could be saved. */
    var onFinished: (URL, Bool) -> Void = { _, _ in }
    private let queue = DispatchQueue(label: "hop.recorder")
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var format: CMFormatDescription?
    private var started = false
    private var finished = false

    init(url: URL) { self.url = url }

    func append(_ sample: CMSampleBuffer, pts: UInt64, keyFrame: Bool) {
        queue.async { [self] in
            guard !finished, let desc = CMSampleBufferGetFormatDescription(sample) else { return }
            let time = CMTime(value: CMTimeValue(pts), timescale: 1_000_000)
            if !started {
                guard keyFrame else { return } // a recording has to begin with a full picture
                guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { finish(); return }
                let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: desc)
                i.expectsMediaDataInRealTime = true
                guard w.canAdd(i) else { finish(); return }
                w.add(i)
                guard w.startWriting() else { finish(); return }
                w.startSession(atSourceTime: time)
                writer = w
                input = i
                format = desc
                started = true
            } else if let f = format {
                let a = CMVideoFormatDescriptionGetDimensions(f), b = CMVideoFormatDescriptionGetDimensions(desc)
                if a.width != b.width || a.height != b.height { finish(); return }
            }
            guard let input, input.isReadyForMoreMediaData else { return }
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
            var timed: CMSampleBuffer?
            guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                                        sampleTimingArray: &timing, sampleBufferOut: &timed) == noErr,
                  let timed else { return }
            input.append(timed)
        }
    }

    func stop() {
        queue.async { [self] in finish() }
    }

    /// On `queue` only.
    private func finish() {
        guard !finished else { return }
        finished = true
        let url = url, done = onFinished
        guard started, let writer, let input, writer.status == .writing else {
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.async { done(url, false) }
            return
        }
        input.markAsFinished()
        writer.finishWriting {
            let ok = writer.status == .completed
            DispatchQueue.main.async { done(url, ok) }
        }
    }
}
