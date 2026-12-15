import AVFoundation
import AppKit
import WebKit

/// A briefing as a video for the phone: the page in portrait, moving from sentence to
/// sentence as Yap's voice reads it. An MP4 plays anywhere (Photos, Files, Messages),
/// unlike a page with a player in it.
@MainActor
enum BriefingVideo {
    /// Portrait, 1080 × 1920; the page is laid out 432 points wide, like a large phone.
    static let size = CGSize(width: 1080, height: 1920)
    static let viewport = CGSize(width: 432, height: 768)
    /// The title, before the first sentence.
    static let intro: Double = 1.5

    /// Builds "<name> (Video).mp4" beside the briefing.
    static func make(_ page: URL, sentences: [[String]], progress: @escaping @MainActor (String) -> Void) async throws -> URL {
        let clips = try await BriefingExport.voice(sentences) { progress("Ton wird erstellt … \(Int($0 * 100)) %") }
        defer { for file in clips.joined() { try? FileManager.default.removeItem(at: file) } }

        var durations: [[Double]] = []
        for step in clips {
            var times: [Double] = []
            for clip in step { times.append(try await AVURLAsset(url: clip).load(.duration).seconds) }
            durations.append(times)
        }

        let silent = ClipFiles.newURL("mp4")
        defer { try? FileManager.default.removeItem(at: silent) }
        try await frames(of: page, durations: durations, to: silent) { progress("Bilder … \(Int($0 * 100)) %") }

        progress("Video wird gebaut …")
        let name = page.deletingPathExtension().lastPathComponent
        let target = page.deletingLastPathComponent().appendingPathComponent("\(name) (Video).mp4")
        try? FileManager.default.removeItem(at: target)
        try await join(video: silent, audio: Array(clips.joined()), rate: Settings.shared.speed, to: target)
        return target
    }

    // MARK: Pictures

    /// The page at each sentence, held as long as the sentence is spoken (at normal speed).
    private static func frames(of page: URL, durations: [[Double]], to output: URL,
                               progress: @escaping @MainActor (Double) -> Void) async throws {
        let web = WKWebView(frame: CGRect(origin: .zero, size: viewport))
        // Far off screen: it has to be in a window to draw, but nobody should see it.
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -30000, y: -30000), size: viewport),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.contentView = web
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        while web.isLoading { try await Task.sleep(for: .milliseconds(100)) }
        // As in Yap's window, without the player bar; still pictures, so no animations; room for the dot.
        _ = try? await web.evaluateJavaScript("""
            document.body.classList.add('window','yap');
            const s = document.createElement('style');
            s.textContent = '*{transition:none!important;animation:none!important;scroll-behavior:auto!important}'
              + 'html body.window{padding:28px 18px 40px 40px} .controls{display:none!important}'
              + 'html .bars .row{grid-template-columns:96px 1fr 48px} html header.brief h1{font-size:24px}';
            document.head.appendChild(s); true
            """)
        try await Task.sleep(for: .milliseconds(600))

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width,
            kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? BriefingExport.Failure(errorDescription: "Video ging nicht") }
        writer.startSession(atSourceTime: .zero)

        var time = 0.0
        /// One picture, repeated every half second so every player can jump around in it.
        func hold(_ image: CGImage, for duration: Double) async throws {
            guard let buffer = pixelBuffer(image, pool: adaptor.pixelBufferPool) else { return }
            let end = time + duration
            repeat {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(10)) }
                adaptor.append(buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600))
                time = min(time + 0.5, end)
            } while time < end - 0.001
        }

        try await hold(try await shot(web), for: intro)
        let total = max(durations.joined().count, 1)
        var done = 0
        for (step, times) in durations.enumerated() {
            for (sentence, duration) in times.enumerated() {
                _ = try? await web.evaluateJavaScript("yapGo(\(step), \(sentence)); yapState('speaking'); true")
                // The page scrolls to the step and the dot measures where to go.
                try await Task.sleep(for: .milliseconds(700))
                try await hold(try await shot(web), for: duration)
                done += 1
                progress(Double(done) / Double(total))
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: time, preferredTimescale: 600))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? BriefingExport.Failure(errorDescription: "Video ging nicht") }
    }

    private static func shot(_ web: WKWebView) async throws -> CGImage {
        let configuration = WKSnapshotConfiguration()
        // In points; the picture comes at the screen's scale and is drawn to the video's size anyway.
        configuration.snapshotWidth = NSNumber(value: Double(size.width) / Double(NSScreen.main?.backingScaleFactor ?? 2))
        let image = try await web.takeSnapshot(configuration: configuration)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw BriefingExport.Failure(errorDescription: "Seite liess sich nicht abbilden")
        }
        return cg
    }

    private static func pixelBuffer(_ image: CGImage, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
        if buffer == nil {
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, nil, &buffer)
        }
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 0.047, green: 0.047, blue: 0.051, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return buffer
    }

    // MARK: Sound

    /// The pictures with the sentences after the title, sped up to Yap's tempo (the voice keeps its pitch).
    private static func join(video: URL, audio: [URL], rate: Double, to output: URL) async throws {
        let composition = AVMutableComposition()
        let pictures = AVURLAsset(url: video)
        let length = try await pictures.load(.duration)
        guard let source = try await pictures.loadTracks(withMediaType: .video).first,
              let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw BriefingExport.Failure(errorDescription: "Video ging nicht") }
        try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: .zero)

        var at = CMTime(seconds: intro, preferredTimescale: 600)
        for clip in audio {
            let asset = AVURLAsset(url: clip)
            let duration = try await asset.load(.duration)
            if let clipTrack = try await asset.loadTracks(withMediaType: .audio).first {
                try sound.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: clipTrack, at: at)
            }
            at = at + duration
        }

        if abs(rate - 1) > 0.01 {
            let whole = CMTimeRange(start: .zero, duration: composition.duration)
            composition.scaleTimeRange(whole, toDuration: CMTimeMultiplyByFloat64(composition.duration, multiplier: 1 / rate))
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw BriefingExport.Failure(errorDescription: "Video ging nicht")
        }
        export.audioTimePitchAlgorithm = .spectral
        try await export.export(to: output, as: .mp4)
    }
}
