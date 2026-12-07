import AVFoundation

/// Plays one clip through AVAudioEngine with a time-pitch unit, so speed can go
/// well past AVAudioPlayer's 2× limit while the voice keeps its pitch.
final class ClipPlayer {
    static let speedRange: ClosedRange<Double> = 0.5...4.0

    let duration: TimeInterval
    /// Called on the main thread when the clip has played to the end.
    var onFinish: (() -> Void)?

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let file: AVAudioFile
    private let sampleRate: Double
    private var startFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var paused = true
    /// Where the clip stood when it was paused; the node reports no time then.
    private var pausedAt: TimeInterval?

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url)
        sampleRate = file.processingFormat.sampleRate
        duration = Double(file.length) / sampleRate
        engine.attach(node)
        engine.attach(timePitch)
        engine.connect(node, to: timePitch, format: file.processingFormat)
        engine.connect(timePitch, to: engine.mainMixerNode, format: file.processingFormat)
        try engine.start()
        schedule(from: 0)
    }

    var rate: Float {
        get { timePitch.rate }
        set { timePitch.rate = newValue }
    }

    var isPlaying: Bool { !paused }

    func play() {
        if !engine.isRunning { try? engine.start() }
        pausedAt = nil
        node.play()
        paused = false
    }

    func pause() {
        pausedAt = currentTime
        node.pause()
        paused = true
    }

    func stop() {
        generation += 1
        node.stop()
        engine.stop()
        paused = true
    }

    /// Position in the clip, in seconds of original (unsped) audio.
    var currentTime: TimeInterval {
        get {
            if let pausedAt { return pausedAt }
            guard let renderTime = node.lastRenderTime,
                  let playerTime = node.playerTime(forNodeTime: renderTime) else {
                return Double(startFrame) / sampleRate
            }
            return min(Double(startFrame + playerTime.sampleTime) / sampleRate, duration)
        }
        set {
            pausedAt = nil
            schedule(from: AVAudioFramePosition(max(0, min(newValue, duration)) * sampleRate))
        }
    }

    private func schedule(from frame: AVAudioFramePosition) {
        generation += 1
        let current = generation
        // Stopping the node fires the old segment's completion; the generation
        // check makes sure that doesn't count as finishing.
        node.stop()
        startFrame = min(frame, file.length)
        let remaining = AVAudioFrameCount(file.length - startFrame)
        guard remaining > 0 else {
            DispatchQueue.main.async { [weak self] in self?.onFinish?() }
            return
        }
        node.scheduleSegment(file, startingFrame: startFrame, frameCount: remaining, at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.paused = true
                self.onFinish?()
            }
        }
        if !paused { node.play() }
    }
}
