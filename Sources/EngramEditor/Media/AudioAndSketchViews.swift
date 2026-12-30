import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import AVFoundation
import Speech
import ImageIO
import UniformTypeIdentifiers
import EngramCore

// MARK: - Audio Recording & On-Device Transcription

public enum AudioRecorderError: Error, Sendable {
    case failedToInitialize
    case failedToStart
    case permissionDenied
}

/// Wraps `AVAudioRecorder` to record `.m4a` (AAC 44.1 kHz mono) to a temporary URL
/// and return the encoded audio `Data` upon stopping.
public final class EngramAudioRecorder: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var recorder: AVAudioRecorder?
    private var _outputURL: URL?

    public override init() {
        super.init()
    }

    public var isRecording: Bool {
        lock.withLock { recorder?.isRecording ?? false }
    }

    public var currentTime: TimeInterval {
        lock.withLock { recorder?.currentTime ?? 0 }
    }

    public var outputURL: URL? {
        lock.withLock { _outputURL }
    }

    /// Checks and, if undetermined, requests microphone recording permission on iOS 17+ / macOS 14+.
    public static func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    /// Starts recording AAC 44.1 kHz mono `.m4a` audio to a unique temporary file URL.
    @discardableResult
    public func startRecording() throws -> URL {
        try lock.withLock {
            if AVAudioApplication.shared.recordPermission == .denied {
                throw AudioRecorderError.permissionDenied
            }
            if let existing = recorder, existing.isRecording {
                existing.stop()
            }
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            #endif
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("engram-audio-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            guard let rec = try? AVAudioRecorder(url: url, settings: settings) else {
                throw AudioRecorderError.failedToInitialize
            }
            rec.isMeteringEnabled = true
            guard rec.prepareToRecord(), rec.record() else {
                throw AudioRecorderError.failedToStart
            }
            recorder = rec
            _outputURL = url
            return url
        }
    }

    /// Stops recording and returns the recorded `.m4a` audio bytes, or `nil` if idle or unreadable.
    public func stopRecording() -> Data? {
        let url: URL? = lock.withLock {
            guard let rec = recorder else { return nil }
            rec.stop()
            recorder = nil
            return _outputURL
        }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        guard let url else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Stops recording and deletes any temporary audio file.
    public func cancelRecording() {
        let url: URL? = lock.withLock {
            recorder?.stop()
            recorder = nil
            let u = _outputURL
            _outputURL = nil
            return u
        }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Returns a normalized `[0, 1]` audio input amplitude level for waveform pulsing.
    public func sampleMeterLevel() -> CGFloat {
        lock.withLock {
            guard let rec = recorder, rec.isRecording else { return 0 }
            rec.updateMeters()
            let db = rec.averagePower(forChannel: 0) // typically -60...0 dB
            let normalized = max(0.0, min(1.0, (Double(db) + 55.0) / 55.0))
            return CGFloat(normalized)
        }
    }
}

/// On-device speech transcription using `Speech.SFSpeechRecognizer`.
/// Never crashes when unauthorized, unavailable, or lacking speech privacy usage description.
public enum SpeechTranscriber {
    public static func transcribe(audioURL: URL) async -> String? {
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            return nil
        }

        let currentStatus = SFSpeechRecognizer.authorizationStatus()
        let authorized: Bool
        switch currentStatus {
        case .authorized:
            authorized = true
        case .notDetermined:
            // Avoid TCC abort in headless/test hosts without NSSpeechRecognitionUsageDescription.
            guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
                return nil
            }
            authorized = await requestAuthorization()
        case .denied, .restricted:
            authorized = false
        @unknown default:
            authorized = false
        }

        guard authorized,
              let recognizer = SFSpeechRecognizer(),
              recognizer.isAvailable else {
            return nil
        }

        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        return await withCheckedContinuation { continuation in
            let box = SpeechRecognitionBox(continuation: continuation)
            let task = recognizer.recognitionTask(with: request) { result, error in
                if error != nil {
                    box.finish(nil)
                    return
                }
                if let result, result.isFinal {
                    let transcript = result.bestTranscription.formattedString
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    box.finish(transcript.isEmpty ? nil : transcript)
                }
            }
            box.setTask(task)
        }
    }

    private final class SpeechRecognitionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        private var task: SFSpeechRecognitionTask?

        init(continuation: CheckedContinuation<String?, Never>) {
            self.continuation = continuation
        }

        func setTask(_ task: SFSpeechRecognitionTask) {
            let shouldCancel = lock.withLock { () -> Bool in
                if continuation == nil {
                    return true
                }
                self.task = task
                return false
            }
            if shouldCancel {
                task.cancel()
            }
        }

        func finish(_ value: String?) {
            let (cont, activeTask): (CheckedContinuation<String?, Never>?, SFSpeechRecognitionTask?) = lock.withLock {
                let c = continuation
                continuation = nil
                let t = task
                task = nil
                return (c, t)
            }
            if value == nil {
                activeTask?.cancel()
            }
            cont?.resume(returning: value)
        }
    }

    private static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
}

// MARK: - Inline Audio Player Card

@MainActor
private final class InlineAudioPlayerController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isPlaying = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var isLoaded = false

    private var player: AVAudioPlayer?
    private var timer: Timer?

    func load(url: URL) {
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else {
            isLoaded = false
            duration = 0
            currentTime = 0
            return
        }
        p.delegate = self
        p.prepareToPlay()
        player = p
        duration = p.duration
        currentTime = 0
        isLoaded = true
    }

    func togglePlayPause() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
        } else {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default)
            try? session.setActive(true)
            #endif
            if player.currentTime >= player.duration {
                player.currentTime = 0
                currentTime = 0
            }
            player.play()
            isPlaying = true
            startTimer()
        }
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = max(0, min(duration, time))
        player.currentTime = clamped
        currentTime = clamped
    }

    func stop() {
        stopTimer()
        player?.stop()
        player = nil
        isPlaying = false
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                if !player.isPlaying {
                    self.isPlaying = false
                    self.stopTimer()
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPlaying = false
            self.currentTime = 0
            self.stopTimer()
        }
    }
}

/// Compact native inline audio player with play/pause, scrubber, elapsed/duration readout,
/// and an optional collapsible transcript drawer.
@MainActor
public struct InlineAudioCardView: View {
    public let url: URL
    public let filename: String
    public let transcript: String?
    public let theme: EngramTheme
    public let onToggleTranscript: (@MainActor (Bool) -> Void)?

    @StateObject private var controller = InlineAudioPlayerController()
    @State private var showTranscript: Bool
    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0

    public init(
        url: URL,
        filename: String,
        transcript: String? = nil,
        theme: EngramTheme = .graphite,
        initialShowTranscript: Bool = false,
        onToggleTranscript: (@MainActor (Bool) -> Void)? = nil
    ) {
        self.url = url
        self.filename = filename
        self.transcript = transcript
        self.theme = theme
        self.onToggleTranscript = onToggleTranscript
        _showTranscript = State(initialValue: initialShowTranscript)
    }

    public var body: some View {
        let accent = Color(engramHex: theme.palette.accent)
        let accentInk = Self.contrastingInkColor(forHex: theme.palette.accent)
        let textCol = Color(engramHex: theme.palette.text)
        let dimCol = Color(engramHex: theme.palette.dimText)
        let bgCol = Color(engramHex: theme.palette.codeBg)
        let hairline = Color(engramHex: theme.palette.hairline)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    controller.togglePlayPause()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(controller.isLoaded ? accentInk : textCol.opacity(0.6))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(controller.isLoaded ? accent : dimCol.opacity(0.4)))
                }
                .buttonStyle(.plain)
                .disabled(!controller.isLoaded)
                .accessibilityLabel(controller.isPlaying ? "Pause audio" : "Play audio")

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(filename)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(textCol)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(formatDuration(isScrubbing ? scrubTime : controller.currentTime)) / \(formatDuration(controller.duration))")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(dimCol)
                    }

                    Slider(
                        value: Binding(
                            get: { isScrubbing ? scrubTime : controller.currentTime },
                            set: { newValue in
                                scrubTime = newValue
                                if !isScrubbing {
                                    controller.seek(to: newValue)
                                }
                            }
                        ),
                        in: 0...max(0.01, controller.duration),
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                controller.seek(to: scrubTime)
                            }
                        }
                    )
                    .controlSize(.mini)
                    .tint(accent)
                    .disabled(!controller.isLoaded || controller.duration <= 0)
                }

                if let transcript, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        showTranscript.toggle()
                        onToggleTranscript?(showTranscript)
                    } label: {
                        Image(systemName: showTranscript ? "text.bubble.fill" : "text.bubble")
                            .font(.system(size: 13))
                            .foregroundStyle(showTranscript ? accent : dimCol)
                            .frame(minWidth: 28, minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showTranscript ? "Hide Transcript" : "Show Transcript")
                    .accessibilityLabel(showTranscript ? "Hide Transcript" : "Show Transcript")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            if showTranscript, let transcript, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider().overlay(hairline)
                Text(transcript)
                    .font(.system(size: 12))
                    .foregroundStyle(dimCol)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(bgCol))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(hairline, lineWidth: 1))
        .onAppear { controller.load(url: url) }
        .onChange(of: url) { _, newURL in controller.load(url: newURL) }
        .onDisappear { controller.stop() }
    }

    private static func contrastingInkColor(forHex hex: String) -> Color {
        let (r, g, b, _) = SketchDocument.parseHexRGBA(hex)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.62 ? Color(red: 0.1, green: 0.1, blue: 0.1) : Color.white
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Minimal Audio Recorder Sheet

/// Minimal native recording sheet with live timer, amplitude waveform pulse, and Stop & Insert / Cancel.
@MainActor
public struct AudioRecorderSheet: View {
    public let theme: EngramTheme
    public let transcribeOnStop: Bool
    public let onComplete: @MainActor (Data, String?) -> Void
    public let onCancel: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var recorder = EngramAudioRecorder()
    @State private var elapsed: TimeInterval = 0
    @State private var levels: [CGFloat] = Array(repeating: 0.08, count: 24)
    @State private var isRecordingActive = false
    @State private var isFinalizing = false
    @State private var errorMessage: String? = nil
    @State private var sampleTask: Task<Void, Never>? = nil

    public init(
        theme: EngramTheme = .graphite,
        transcribeOnStop: Bool = true,
        onComplete: @escaping @MainActor (Data, String?) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.theme = theme
        self.transcribeOnStop = transcribeOnStop
        self.onComplete = onComplete
        self.onCancel = onCancel
    }

    public var body: some View {
        let danger = Color(engramHex: theme.palette.danger)
        let textCol = Color(engramHex: theme.palette.text)
        let dimCol = Color(engramHex: theme.palette.dimText)
        let bgCol = Color(engramHex: theme.palette.editorBg)

        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isRecordingActive && errorMessage == nil ? danger : dimCol)
                    .frame(width: 8, height: 8)
                Text(formatClock(elapsed))
                    .font(.system(size: 18, weight: .medium).monospacedDigit())
                    .foregroundStyle(textCol)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12.5))
                    .foregroundStyle(danger)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !isRecordingActive {
                Text("Requesting microphone access…")
                    .font(.system(size: 12))
                    .foregroundStyle(dimCol)
                    .frame(height: 36)
            } else {
                HStack(alignment: .center, spacing: 3) {
                    ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                        Capsule()
                            .fill(danger.opacity(0.75))
                            .frame(width: 3, height: max(4, (reduceMotion ? 0.3 : level) * 34))
                    }
                }
                .frame(height: 36)
            }

            HStack(spacing: 10) {
                Button("Cancel") {
                    sampleTask?.cancel()
                    recorder.cancelRecording()
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button(isFinalizing ? "Saving…" : "Stop & Insert") {
                    finishRecording()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isFinalizing || !isRecordingActive || errorMessage != nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        #if os(iOS)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(bgCol.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        #else
        .padding(20)
        .frame(width: 280)
        .background(bgCol)
        #endif
        .onAppear { startRecording() }
        .onDisappear {
            sampleTask?.cancel()
            if recorder.isRecording {
                recorder.cancelRecording()
            }
        }
    }

    private func startRecording() {
        sampleTask?.cancel()
        errorMessage = nil
        isRecordingActive = false
        elapsed = 0

        sampleTask = Task { @MainActor in
            let granted = await EngramAudioRecorder.requestMicrophonePermission()
            guard !Task.isCancelled else { return }
            guard granted else {
                errorMessage = "Microphone access is required to record audio. Enable it in Settings."
                return
            }

            do {
                _ = try recorder.startRecording()
                isRecordingActive = true
            } catch AudioRecorderError.permissionDenied {
                isRecordingActive = false
                errorMessage = "Microphone access is required to record audio. Enable it in Settings."
                return
            } catch {
                isRecordingActive = false
                errorMessage = "Microphone unavailable."
                return
            }

            while !Task.isCancelled && recorder.isRecording {
                elapsed = recorder.currentTime
                let level = max(0.08, recorder.sampleMeterLevel())
                levels.removeFirst()
                levels.append(level)
                try? await Task.sleep(for: .milliseconds(75))
            }
        }
    }

    private func finishRecording() {
        guard !isFinalizing else { return }
        isFinalizing = true
        sampleTask?.cancel()
        let recordedURL = recorder.outputURL
        let data = recorder.stopRecording()

        Task { @MainActor in
            defer {
                if let recordedURL {
                    try? FileManager.default.removeItem(at: recordedURL)
                }
            }
            guard let data else {
                onCancel()
                return
            }
            var transcript: String? = nil
            if transcribeOnStop, let recordedURL {
                transcript = await SpeechTranscriber.transcribe(audioURL: recordedURL)
            }
            onComplete(data, transcript)
        }
    }

    private func formatClock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - Freehand Sketch Data Model & Retina Renderer

public struct SketchStroke: Codable, Sendable, Equatable {
    public var points: [CGPoint]
    public var colorHex: String
    public var width: CGFloat
    public var isHighlighter: Bool

    public init(
        points: [CGPoint],
        colorHex: String,
        width: CGFloat,
        isHighlighter: Bool = false
    ) {
        self.points = points
        self.colorHex = colorHex
        self.width = width
        self.isHighlighter = isHighlighter
    }
}

public struct SketchDocument: Codable, Sendable, Equatable {
    public var version: Int
    public var canvasWidth: CGFloat
    public var canvasHeight: CGFloat
    public var strokes: [SketchStroke]

    public init(
        version: Int = 1,
        canvasWidth: CGFloat = 640,
        canvasHeight: CGFloat = 400,
        strokes: [SketchStroke] = []
    ) {
        self.version = version
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.strokes = strokes
    }

    public func encodedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decodedJSON(_ data: Data) throws -> SketchDocument {
        try JSONDecoder().decode(SketchDocument.self, from: data)
    }

    /// Renders all strokes to a Retina `@2x` PNG using CoreGraphics.
    public func renderPNG(scale: CGFloat = 2.0, backgroundColorHex: String? = "#FFFFFF") -> Data? {
        let safeScale = max(1.0, scale)
        let widthPt = max(1.0, canvasWidth)
        let heightPt = max(1.0, canvasHeight)
        let pixelWidth = max(1, Int((widthPt * safeScale).rounded()))
        let pixelHeight = max(1, Int((heightPt * safeScale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Flip to top-left origin matching SwiftUI Canvas coordinates
        ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
        ctx.scaleBy(x: safeScale, y: -safeScale)

        if let bgHex = backgroundColorHex {
            let (r, g, b, a) = Self.parseHexRGBA(bgHex)
            ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
            ctx.fill(CGRect(x: 0, y: 0, width: widthPt, height: heightPt))
        }

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for stroke in strokes where !stroke.points.isEmpty {
            let (r, g, b, a) = Self.parseHexRGBA(stroke.colorHex)
            let alpha = stroke.isHighlighter ? min(a, 0.32) : a
            let lineWidth = stroke.isHighlighter ? max(4.0, stroke.width * 2.6) : max(0.5, stroke.width)

            if stroke.points.count == 1 {
                let p = stroke.points[0]
                let radius = lineWidth / 2.0
                ctx.setFillColor(red: r, green: g, blue: b, alpha: alpha)
                ctx.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: lineWidth, height: lineWidth))
                continue
            }

            let cgPath = Self.smoothedCGPath(for: stroke.points)
            ctx.setStrokeColor(red: r, green: g, blue: b, alpha: alpha)
            ctx.setLineWidth(lineWidth)
            ctx.addPath(cgPath)
            ctx.strokePath()
        }

        guard let cgImage = ctx.makeImage() else { return nil }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let dpi = 72.0 * safeScale
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    internal static func smoothedCGPath(for points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
            path.addQuadCurve(to: mid, control: prev)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }

    internal static func parseHexRGBA(_ hex: String) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value) else {
            return (0.14, 0.15, 0.16, 1.0)
        }
        switch cleaned.count {
        case 6:
            return (
                CGFloat((value >> 16) & 0xFF) / 255.0,
                CGFloat((value >> 8) & 0xFF) / 255.0,
                CGFloat(value & 0xFF) / 255.0,
                1.0
            )
        case 8:
            return (
                CGFloat((value >> 24) & 0xFF) / 255.0,
                CGFloat((value >> 16) & 0xFF) / 255.0,
                CGFloat((value >> 8) & 0xFF) / 255.0,
                CGFloat(value & 0xFF) / 255.0
            )
        default:
            return (0.14, 0.15, 0.16, 1.0)
        }
    }
}

// MARK: - Freehand Sketch Canvas Sheet & Inline Card

public enum SketchTool: String, CaseIterable, Sendable {
    case pen
    case highlighter
    case eraser

    public var symbolName: String {
        switch self {
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        }
    }

    public var label: String {
        switch self {
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .eraser: "Eraser"
        }
    }
}

/// Smooth trackpad/stylus freehand drawing sheet with Pen, Highlighter, Eraser,
/// 6 muted ink swatches, 3 stroke weights, Undo/Clear, and Save/Cancel.
@MainActor
public struct SketchCanvasSheet: View {
    public static let mutedInkSwatches: [String] = [
        "#232529", // Ink charcoal
        "#6E737D", // Slate graphite
        "#C84B31", // Vermilion ink
        "#2B6CB0", // Cobalt ink
        "#2C7A4B", // Moss ink
        "#C67108"  // Ochre ink
    ]

    public static let strokeWeights: [CGFloat] = [2.0, 4.0, 7.5]

    public let theme: EngramTheme
    public let onSave: @MainActor (SketchDocument, Data?) -> Void
    public let onCancel: @MainActor () -> Void

    @State private var document: SketchDocument
    @State private var activeTool: SketchTool = .pen
    @State private var selectedColorHex: String = SketchCanvasSheet.mutedInkSwatches[0]
    @State private var selectedWeight: CGFloat
    @State private var currentStroke: SketchStroke? = nil

    public init(
        initialDocument: SketchDocument = SketchDocument(),
        theme: EngramTheme = .graphite,
        onSave: @escaping @MainActor (SketchDocument, Data?) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.theme = theme
        self.onSave = onSave
        self.onCancel = onCancel
        _document = State(initialValue: initialDocument)
        _selectedWeight = State(initialValue: SketchCanvasSheet.strokeWeights[1])
    }

    public var body: some View {
        let hairline = Color(engramHex: theme.palette.hairline)
        let accent = Color(engramHex: theme.palette.accent)
        let bgCol = Color(engramHex: theme.palette.codeBg)
        let editorBg = Color(engramHex: theme.palette.editorBg)

        #if os(iOS)
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    drawingToolsRow(accent: accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
                .background(bgCol)

                Divider().overlay(hairline)

                GeometryReader { geo in
                    let logicalW = max(1, document.canvasWidth)
                    let logicalH = max(1, document.canvasHeight)
                    let availW = max(1, geo.size.width - 24)
                    let availH = max(1, geo.size.height - 24)
                    let scale = min(availW / logicalW, availH / logicalH)
                    let fittedW = logicalW * scale
                    let fittedH = logicalH * scale

                    ZStack {
                        editorBg
                        drawingSurface(
                            logicalWidth: logicalW,
                            logicalHeight: logicalH,
                            fittedWidth: fittedW,
                            fittedHeight: fittedH,
                            scale: scale
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(hairline, lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(theme.isDark ? 0.25 : 0.08), radius: 6, y: 2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(editorBg)
            .navigationTitle("Sketch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let png = document.renderPNG(scale: 2.0, backgroundColorHex: "#FFFFFF")
                        onSave(document, png)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .interactiveDismissDisabled()
        #else
        VStack(spacing: 0) {
            // Clean single-row drawing toolbar
            HStack(spacing: 12) {
                drawingToolsRow(accent: accent)

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button("Save") {
                    let png = document.renderPNG(scale: 2.0, backgroundColorHex: "#FFFFFF")
                    onSave(document, png)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(bgCol)

            Divider().overlay(hairline)

            // Freehand drawing surface
            drawingSurface(
                logicalWidth: max(1, document.canvasWidth),
                logicalHeight: max(1, document.canvasHeight),
                fittedWidth: max(1, document.canvasWidth),
                fittedHeight: max(1, document.canvasHeight),
                scale: 1.0
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .interactiveDismissDisabled()
        #endif
    }

    @ViewBuilder
    private func drawingToolsRow(accent: Color) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(SketchTool.allCases, id: \.self) { tool in
                    Button {
                        activeTool = tool
                    } label: {
                        Image(systemName: tool.symbolName)
                            .font(.system(size: 13))
                            #if os(iOS)
                            .frame(width: 34, height: 32)
                            #else
                            .frame(width: 26, height: 24)
                            #endif
                            .background(
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(activeTool == tool ? accent.opacity(0.16) : Color.clear)
                            )
                            .foregroundStyle(activeTool == tool ? accent : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .help(tool.label)
                    .accessibilityLabel(tool.label)
                }
            }

            Divider().frame(height: 16)

            HStack(spacing: 8) {
                ForEach(Self.mutedInkSwatches, id: \.self) { hex in
                    Button {
                        selectedColorHex = hex
                        if activeTool == .eraser { activeTool = .pen }
                    } label: {
                        Circle()
                            .fill(Color(engramHex: hex))
                            #if os(iOS)
                            .frame(width: 20, height: 20)
                            #else
                            .frame(width: 15, height: 15)
                            #endif
                            .overlay(
                                Circle()
                                    .stroke(selectedColorHex == hex ? accent : Color.clear, lineWidth: 2)
                                    .padding(-2.5)
                            )
                            #if os(iOS)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                            #endif
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().frame(height: 16)

            HStack(spacing: 6) {
                ForEach(Self.strokeWeights, id: \.self) { weight in
                    Button {
                        selectedWeight = weight
                    } label: {
                        Circle()
                            .fill(selectedWeight == weight ? accent : Color.secondary)
                            .frame(width: max(5, weight * 1.4), height: max(5, weight * 1.4))
                            #if os(iOS)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                            #else
                            .frame(width: 18, height: 18)
                            #endif
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().frame(height: 16)

            Button {
                if !document.strokes.isEmpty {
                    document.strokes.removeLast()
                }
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 13))
                    #if os(iOS)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    #endif
            }
            .buttonStyle(.plain)
            .disabled(document.strokes.isEmpty)
            .help("Undo")
            .accessibilityLabel("Undo")

            Button {
                document.strokes.removeAll()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    #if os(iOS)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    #endif
            }
            .buttonStyle(.plain)
            .disabled(document.strokes.isEmpty)
            .help("Clear")
            .accessibilityLabel("Clear")
        }
    }

    private func drawingSurface(
        logicalWidth: CGFloat,
        logicalHeight: CGFloat,
        fittedWidth: CGFloat,
        fittedHeight: CGFloat,
        scale: CGFloat
    ) -> some View {
        Canvas { ctx, size in
            let scaleX = size.width / logicalWidth
            let scaleY = size.height / logicalHeight
            ctx.scaleBy(x: scaleX, y: scaleY)
            for stroke in document.strokes {
                drawStroke(stroke, in: &ctx)
            }
            if let currentStroke {
                drawStroke(currentStroke, in: &ctx)
            }
        }
        .frame(width: fittedWidth, height: fittedHeight)
        .background(Color.white)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    let invScale = scale > 0 ? (1.0 / scale) : 1.0
                    let pt = CGPoint(
                        x: max(0, min(logicalWidth, value.location.x * invScale)),
                        y: max(0, min(logicalHeight, value.location.y * invScale))
                    )
                    if activeTool == .eraser {
                        eraseStrokes(near: pt, radius: max(12, selectedWeight * 2.5))
                    } else if var active = currentStroke {
                        if let last = active.points.last, hypot(last.x - pt.x, last.y - pt.y) >= 1.2 {
                            active.points.append(pt)
                            currentStroke = active
                        }
                    } else {
                        currentStroke = SketchStroke(
                            points: [pt],
                            colorHex: selectedColorHex,
                            width: selectedWeight,
                            isHighlighter: activeTool == .highlighter
                        )
                    }
                }
                .onEnded { _ in
                    if let finished = currentStroke, !finished.points.isEmpty {
                        document.strokes.append(finished)
                    }
                    currentStroke = nil
                }
        )
    }

    private func drawStroke(_ stroke: SketchStroke, in ctx: inout GraphicsContext) {
        guard !stroke.points.isEmpty else { return }
        let color = Color(engramHex: stroke.colorHex)
            .opacity(stroke.isHighlighter ? 0.32 : 1.0)
        let lineWidth = stroke.isHighlighter ? max(4.0, stroke.width * 2.6) : max(0.5, stroke.width)

        if stroke.points.count == 1 {
            let p = stroke.points[0]
            let rect = CGRect(x: p.x - lineWidth / 2, y: p.y - lineWidth / 2, width: lineWidth, height: lineWidth)
            ctx.fill(Path(ellipseIn: rect), with: .color(color))
            return
        }

        let path = Path(SketchDocument.smoothedCGPath(for: stroke.points))
        ctx.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    private func eraseStrokes(near point: CGPoint, radius: CGFloat) {
        let r2 = radius * radius
        document.strokes.removeAll { stroke in
            stroke.points.contains { p in
                let dx = p.x - point.x
                let dy = p.y - point.y
                return (dx * dx + dy * dy) <= r2
            }
        }
    }
}

/// Inline sketch preview card with a hover-only `"Edit"` button that re-opens `SketchCanvasSheet`.
@MainActor
public struct InlineSketchCardView: View {
    public let theme: EngramTheme
    public let onUpdate: (@MainActor (SketchDocument, Data?) -> Void)?

    @State private var document: SketchDocument
    @State private var renderedImage: PlatformImage?
    @State private var isHovering = false
    @State private var isEditing = false

    public init(
        document: SketchDocument,
        previewPNGData: Data? = nil,
        theme: EngramTheme = .graphite,
        onUpdate: (@MainActor (SketchDocument, Data?) -> Void)? = nil
    ) {
        self.theme = theme
        self.onUpdate = onUpdate
        _document = State(initialValue: document)
        if let previewPNGData, let img = PlatformImage(data: previewPNGData) {
            _renderedImage = State(initialValue: img)
        } else if let data = document.renderPNG(scale: 2.0, backgroundColorHex: "#FFFFFF"),
                  let img = PlatformImage(data: data) {
            _renderedImage = State(initialValue: img)
        } else {
            _renderedImage = State(initialValue: nil)
        }
    }

    public var body: some View {
        let hairline = Color(engramHex: theme.palette.hairline)
        let bgCol = Color(engramHex: theme.palette.codeBg)

        ZStack(alignment: .topTrailing) {
            Group {
                if let renderedImage {
                    Image(platformImage: renderedImage)
                        .resizable()
                        .scaledToFit()
                } else {
                    Color.white
                        .aspectRatio(
                            max(0.2, document.canvasWidth / max(1, document.canvasHeight)),
                            contentMode: .fit
                        )
                }
            }
            .frame(maxWidth: .infinity)
            .background(Color.white)

            #if os(iOS)
            let showEditButton = true
            #else
            let showEditButton = isHovering
            #endif
            if showEditButton {
                Button("Edit") {
                    isEditing = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(engramHex: theme.palette.text))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(bgCol.opacity(0.92))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(hairline, lineWidth: 1))
                )
                .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(hairline, lineWidth: 1))
        .onHover { isHovering = $0 }
        .sheet(isPresented: $isEditing) {
            SketchCanvasSheet(
                initialDocument: document,
                theme: theme,
                onSave: { updatedDoc, pngData in
                    document = updatedDoc
                    if let pngData, let img = PlatformImage(data: pngData) {
                        renderedImage = img
                    }
                    isEditing = false
                    onUpdate?(updatedDoc, pngData)
                },
                onCancel: {
                    isEditing = false
                }
            )
            .preferredColorScheme(theme.isDark ? .dark : .light)
            .tint(Color(engramHex: theme.palette.accent))
        }
    }
}
