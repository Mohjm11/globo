//  Audio.swift
//  $0 audio: procedural chimes (AVAudioEngine, no sound files) and on-device speech
//  (AVSpeechSynthesizer using the best installed system voice). Respects Settings toggles.
//  Target membership: App only (widgets can't play audio).

import AVFoundation

@MainActor
final class SoundEngine {
    static let shared = SoundEngine()
    enum Cue: Hashable { case tap, correct, wrong, coin }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var buffers: [Cue: AVAudioPCMBuffer] = [:]
    private var running = false

    var enabled: Bool { UserDefaults.standard.object(forKey: "soundEnabled") as? Bool ?? true }

    /// `.ambient` respects the silent switch and mixes with the user's music.
    func prepareSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    func play(_ cue: Cue) {
        guard enabled else { return }
        if !running { start() }
        guard running else { return }
        let buffer = buffers[cue] ?? render(cue)
        buffers[cue] = buffer
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        if !player.isPlaying { player.play() }
    }

    private func start() {
        prepareSession()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do { try engine.start(); running = true } catch { running = false }
    }

    /// Soft bell tones: a sine plus a quiet octave, with a fast attack and exponential decay.
    private func render(_ cue: Cue) -> AVAudioPCMBuffer {
        let rate = 44_100.0
        let notes: [(freq: Double, start: Double, dur: Double, gain: Float)]
        switch cue {
        case .tap:     notes = [(880, 0, 0.12, 0.35)]
        case .correct: notes = [(784, 0, 0.28, 0.40), (988, 0.09, 0.28, 0.40), (1175, 0.18, 0.50, 0.40)]
        case .wrong:   notes = [(330, 0, 0.30, 0.35), (262, 0.12, 0.40, 0.30)]
        case .coin:    notes = [(1319, 0, 0.12, 0.30), (1760, 0.07, 0.30, 0.30)]
        }
        let total = (notes.map { $0.start + $0.dur }.max() ?? 0.2) + 0.05
        let frames = AVAudioFrameCount(total * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let out = buffer.floatChannelData![0]
        for i in 0..<Int(frames) { out[i] = 0 }

        for note in notes {
            let first = Int(note.start * rate)
            let count = Int(note.dur * rate)
            for k in 0..<count where first + k < Int(frames) {
                let t = Double(k) / rate
                let attack = min(1, t / 0.005)
                let env = attack * exp(-5 * t / note.dur)
                let tone = sin(2 * .pi * note.freq * t) + 0.25 * sin(4 * .pi * note.freq * t) * exp(-8 * t)
                out[first + k] += Float(tone * env) * note.gain * 0.6
            }
        }
        return buffer
    }
}

@MainActor
final class Speaker {
    static let shared = Speaker()
    private let synth = AVSpeechSynthesizer()

    func speak(_ text: String, language: AppLanguage) {
        SoundEngine.shared.prepareSession()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = bestVoice(for: language.speechCode)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.85
        synth.stopSpeaking(at: .immediate)
        synth.speak(utterance)
    }

    /// Prefers premium/enhanced (neural) voices if the user has downloaded them.
    private func bestVoice(for code: String) -> AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == code }
            .max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: code)
    }
}
