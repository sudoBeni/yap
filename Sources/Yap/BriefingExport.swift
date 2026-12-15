import AVFoundation
import AppKit

/// Briefings outlive the chat that made them, and travel to people without Yap.
///
/// - Every briefing Yap opens is kept as a self-contained copy (local images inlined)
///   in ~/Documents/Yap Briefings.
/// - "Teilen" renders each sentence in Yap's voice and builds one HTML file with the
///   audio inside: opened in any browser, play reads it aloud and the page follows,
///   as in Yap's window.
enum BriefingExport {
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Yap Briefings", isDirectory: true)

    // MARK: Keep

    /// Copies a briefing into the archive (once per source file) and returns the copy.
    static func keep(_ source: URL) -> URL {
        if source.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { return source }
        guard var html = try? String(contentsOf: source, encoding: .utf8) else { return source }
        html = inlineImages(html, base: source.deletingLastPathComponent())
        let title = pageTitle(html) ?? source.deletingPathExtension().lastPathComponent
        let day = Date().formatted(.iso8601.year().month().day())
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The same page again (opened twice, Yap restarted) keeps its one copy.
        let marker = "<!-- yap-source: \(source.path) -->"
        if let existing = archived().first(where: { (try? String(contentsOf: $0, encoding: .utf8))?.contains(marker) == true }) {
            try? (html + "\n" + marker).write(to: existing, atomically: true, encoding: .utf8)
            return existing
        }
        let target = unique(folder.appendingPathComponent("\(day) \(fileName(title)).html"))
        do {
            try (html + "\n" + marker).write(to: target, atomically: true, encoding: .utf8)
            return target
        } catch {
            return source
        }
    }

    private static func archived() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "html" && !$0.lastPathComponent.contains("(mit Ton)") }
    }

    // MARK: Share

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Builds "<name> (mit Ton).html" beside the briefing: each sentence's audio inside,
    /// and a small player that drives the page the way Yap does.
    /// - Parameter sentences: per step, the sentences as the page splits them.
    static func withVoice(_ page: URL, sentences: [[String]], progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        guard var html = try? String(contentsOf: page, encoding: .utf8) else { throw Failure(errorDescription: "Seite nicht lesbar") }
        html = inlineImages(html, base: page.deletingLastPathComponent())
        let clips = try await voice(sentences, progress: progress)
        defer { for file in clips.joined() { try? FileManager.default.removeItem(at: file) } }
        let audio = try clips.map { try $0.map { "data:audio/mp4;base64," + (try Data(contentsOf: $0)).base64EncodedString() } }
        let rate = await MainActor.run { Settings.shared.speed }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: audio), as: UTF8.self)
        let player = playerScript(json: json, rate: rate)
        if let head = html.range(of: "<head>", options: .caseInsensitive) {
            html.insert(contentsOf: "\n" + player, at: head.upperBound)
        } else {
            html = player + html
        }
        html = html.replacingOccurrences(of: #"\n<!-- yap-source: .* -->"#, with: "", options: .regularExpression)
        let name = page.deletingPathExtension().lastPathComponent
        let target = page.deletingLastPathComponent().appendingPathComponent("\(name) (mit Ton).html")
        try html.write(to: target, atomically: true, encoding: .utf8)
        return target
    }

    /// Each sentence in Yap's voice, as a small AAC file per sentence (the caller removes them).
    static func voice(_ sentences: [[String]], progress: @escaping @MainActor (Double) -> Void) async throws -> [[URL]] {
        let engine = await MainActor.run { Settings.shared.makeEngine(rewrite: false) }
        let total = max(sentences.joined().count, 1)
        var done = 0
        var made: [URL] = []
        var audio: [[URL]] = []
        do {
            for step in sentences {
                var clips: [URL] = []
                for sentence in step {
                    let chunks = Chunker.chunks(from: sentence, firstLimit: 2000, limit: 2000)
                    var files: [URL] = []
                    defer { for file in files { try? FileManager.default.removeItem(at: file) } }
                    for chunk in chunks { files.append(try await engine.synthesize(chunk).url) }
                    let m4a = ClipFiles.newURL("m4a")
                    made.append(m4a)
                    try encode(files, to: m4a)
                    clips.append(m4a)
                    done += 1
                    await progress(Double(done) / Double(total))
                }
                audio.append(clips)
            }
        } catch {
            for file in made { try? FileManager.default.removeItem(at: file) }
            throw error
        }
        return audio
    }

    /// Stands in for Yap's message handler before the page's own script runs, so every
    /// briefing page (from any template version) plays the audio as it would ask Yap to.
    private static func playerScript(json: String, rate: Double) -> String {
        """
        <style>
        /* (Before the page's own styles, so "html" in front wins.) On a phone: less margin, room for the dot on the left, the player clear of the home bar. */
        @media (max-width: 640px) {
          html body.window { padding: 20px 16px calc(110px + env(safe-area-inset-bottom)) 36px; }
          html body.window .controls { bottom: calc(14px + env(safe-area-inset-bottom)); }
          html .bars .row { grid-template-columns: 96px 1fr 48px; }
          html header.brief h1 { font-size: 24px; }
        }
        </style>
        <script>
        /* Yap's voice, built in: play reads the sentences aloud and moves the page (yapGo/yapState). */
        (() => {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.yap) return;
          const audio = \(json);
          const player = new Audio();
          player.preservesPitch = true;
          player.setAttribute('playsinline', '');
          let step = 0, sentence = 0, active = false;
          const state = s => window.yapState && window.yapState(s);
          function at(i, s) {
            while (i < audio.length && s >= audio[i].length) { i += 1; s = 0; }
            step = i; sentence = s;
            if (i >= audio.length) { active = false; state('done'); return; }
            window.yapGo && window.yapGo(i, s);
            player.src = audio[i][s];
            player.playbackRate = \(rate);
            active = true;
            state('loading');
            player.play().then(() => state('speaking')).catch(() => state('paused'));
          }
          player.addEventListener('ended', () => at(step, sentence + 1));
          const handler = { postMessage(message) {
            if (message.action === 'play') {
              if (message.step == null && active && player.paused) { player.play(); state('speaking'); }
              else at(message.step == null ? 0 : message.step, 0);
            } else if (message.action === 'pause') { player.pause(); state('paused'); }
          } };
          try { window.webkit = { messageHandlers: { yap: handler } }; } catch (e) {}
          document.addEventListener('DOMContentLoaded', () => document.body.classList.add('window', 'yap'));
        })();
        </script>
        """
    }

    /// Joins clips into one small AAC file (mono, 64 kbit/s).
    private static func encode(_ inputs: [URL], to output: URL) throws {
        var file: AVAudioFile?
        for input in inputs {
            let source = try AVAudioFile(forReading: input)
            let format = source.processingFormat
            if file == nil {
                file = try AVAudioFile(forWriting: output, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: format.sampleRate,
                    AVNumberOfChannelsKey: format.channelCount,
                    AVEncoderBitRateKey: 64_000,
                ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(source.length)) else { continue }
            try source.read(into: buffer)
            try file?.write(from: buffer)
        }
    }

    // MARK: Helpers

    /// Local images as data URIs, so the page is one file that works anywhere.
    static func inlineImages(_ html: String, base: URL) -> String {
        let pattern = #"(src|href)=(["'])([^"':]+\.(png|jpe?g|gif|webp|svg|avif))\2"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return html }
        var result = html
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
            guard let whole = Range(match.range, in: html), let pathRange = Range(match.range(at: 3), in: html),
                  let attribute = Range(match.range(at: 1), in: html), let quote = Range(match.range(at: 2), in: html) else { continue }
            let path = String(html[pathRange])
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url) else { continue }
            let ext = url.pathExtension.lowercased()
            let mime = ext == "svg" ? "image/svg+xml" : ext == "jpg" ? "image/jpeg" : "image/" + ext
            let q = html[quote]
            result.replaceSubrange(whole, with: "\(html[attribute])=\(q)data:\(mime);base64,\(data.base64EncodedString())\(q)")
        }
        return result
    }

    static func pageTitle(_ html: String) -> String? {
        guard let range = html.range(of: #"(?<=<title>)[^<]+(?=</title>)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let title = html[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    private static func fileName(_ title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
        return String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
    }

    private static func unique(_ url: URL) -> URL {
        let stem = url.deletingPathExtension().lastPathComponent
        var candidate = url
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(stem) \(n).html")
            n += 1
        }
        return candidate
    }
}
