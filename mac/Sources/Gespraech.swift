import Foundation
import AVFoundation

/// Genaue Erkennung für Audiodateien (Parakeet v3 über sherpa-onnx), läuft ganz auf dem Mac.
final class Gespraech {
    /// Sprachen aus der Auswahl, die das Modell kann. Türkisch fehlt dort.
    static func kann(_ lang: String) -> Bool {
        ["de", "en", "fr", "es", "it", "nl", "pl"].contains(String(lang.prefix(2)))
    }

    enum Ergebnis { case ok(Int), abgebrochen, fehler(String) }

    private let erkenner: OpaquePointer
    private let vad: OpaquePointer
    private static let rate = 16000

    init?(ordner: URL, vadDatei: URL) {
        var halter: [UnsafeMutablePointer<CChar>] = []
        func c(_ s: String) -> UnsafePointer<CChar>? {
            guard let p = strdup(s) else { return nil }
            halter.append(p); return UnsafePointer(p)
        }
        defer { halter.forEach { free($0) } }
        func datei(_ n: String) -> UnsafePointer<CChar>? { c(ordner.appendingPathComponent(n).path) }

        let kerne = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2)))
        var k = SherpaOnnxOfflineRecognizerConfig()
        k.feat_config.sample_rate = Int32(Gespraech.rate)
        k.feat_config.feature_dim = 80
        k.model_config.transducer.encoder = datei("encoder.int8.onnx")
        k.model_config.transducer.decoder = datei("decoder.int8.onnx")
        k.model_config.transducer.joiner = datei("joiner.int8.onnx")
        k.model_config.tokens = datei("tokens.txt")
        k.model_config.num_threads = kerne
        k.model_config.provider = c("cpu")
        k.model_config.model_type = c("nemo_transducer")
        k.decoding_method = c("greedy_search")
        guard let e = SherpaOnnxCreateOfflineRecognizer(&k) else { return nil }

        var v = SherpaOnnxVadModelConfig()
        v.silero_vad.model = c(vadDatei.path)
        v.silero_vad.threshold = 0.35
        v.silero_vad.min_silence_duration = 0.4
        v.silero_vad.min_speech_duration = 0.2
        v.silero_vad.window_size = 512
        v.silero_vad.max_speech_duration = 25
        v.sample_rate = Int32(Gespraech.rate)
        v.num_threads = 1
        v.provider = c("cpu")
        guard let d = SherpaOnnxCreateVoiceActivityDetector(&v, 120) else {
            SherpaOnnxDestroyOfflineRecognizer(e); return nil
        }
        erkenner = e
        vad = d
    }

    deinit {
        SherpaOnnxDestroyVoiceActivityDetector(vad)
        SherpaOnnxDestroyOfflineRecognizer(erkenner)
    }

    func umwandeln(_ url: URL, lang: String, abbruch: () -> Bool, text: (String) -> Void,
                   fortschritt: (Double) -> Void) -> Ergebnis {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            return .fehler("Dieses Format kennt der Mac nicht. Gut gehen M4A, MP3, WAV, AIFF und CAF.")
        }
        let von = file.processingFormat
        guard file.length > 0, von.sampleRate > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: von.sampleRate, channels: 1, interleaved: false),
              let nach = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Gespraech.rate), channels: 1, interleaved: false),
              let wandler = AVAudioConverter(from: mono, to: nach)
        else { return .fehler("In dieser Datei ist kein Ton.") }

        SherpaOnnxVoiceActivityDetectorReset(vad)
        var anzahl = 0
        var rest: [Float] = []
        var leseFehler: Error?
        var dateiEnde = false
        let block: AVAudioFrameCount = 32768

        func leeren() -> Bool {
            while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
                if abbruch() { return false }
                guard let s = SherpaOnnxVoiceActivityDetectorFront(vad) else { break }
                let proben = Array(UnsafeBufferPointer(start: s.pointee.samples, count: Int(s.pointee.n)))
                SherpaOnnxDestroySpeechSegment(s)
                SherpaOnnxVoiceActivityDetectorPop(vad)
                let t = abschnitt(proben, englisch: lang.hasPrefix("en"))
                if !t.isEmpty { anzahl += 1; text(t) }
            }
            return true
        }

        while true {
            if abbruch() { return .abgebrochen }
            let weiter: Bool = autoreleasepool {
                guard let aus = AVAudioPCMBuffer(pcmFormat: nach, frameCapacity: 16384) else { return false }
                var fehler: NSError?
                let st = wandler.convert(to: aus, error: &fehler) { _, status in
                    guard !dateiEnde, file.framePosition < file.length,
                          let roh = AVAudioPCMBuffer(pcmFormat: von, frameCapacity: block),
                          let ein = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: block)
                    else { dateiEnde = true; status.pointee = .endOfStream; return nil }
                    do { try file.read(into: roh, frameCount: block) } catch { leseFehler = error }
                    if leseFehler != nil || roh.frameLength == 0 { dateiEnde = true; status.pointee = .endOfStream; return nil }
                    let m = Transcriber.mono(roh)
                    ein.frameLength = AVAudioFrameCount(m.count)
                    m.withUnsafeBufferPointer { p in
                        if let q = ein.floatChannelData?[0], let b = p.baseAddress { q.update(from: b, count: m.count) }
                    }
                    status.pointee = .haveData
                    return ein
                }
                if let e = fehler { leseFehler = e }
                if aus.frameLength > 0, let p = aus.floatChannelData?[0] {
                    rest.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(aus.frameLength)))
                }
                return st == .haveData || st == .inputRanDry
            }
            var i = 0
            rest.withUnsafeBufferPointer { p in
                guard let b = p.baseAddress else { return }
                while i + 512 <= p.count { SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, b + i, 512); i += 512 }
            }
            rest.removeFirst(i)
            if !leeren() { return .abgebrochen }
            fortschritt(Double(file.framePosition) / Double(file.length))
            if !weiter { break }
        }
        if !rest.isEmpty {
            rest.append(contentsOf: [Float](repeating: 0, count: 512 - rest.count))
            SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, rest, 512)
        }
        SherpaOnnxVoiceActivityDetectorFlush(vad)
        if !leeren() { return .abgebrochen }
        if let e = leseFehler {
            return .fehler("Die Datei ließ sich nicht bis zum Ende lesen, der Text kann unvollständig sein. " + e.localizedDescription)
        }
        return .ok(anzahl)
    }

    /// Das Modell rutscht manchmal ins Englische. Dann den Abschnitt kleiner geschnitten nochmal versuchen.
    private func abschnitt(_ s: [Float], englisch: Bool) -> String {
        var best = erkenne(s)
        let laenge = Gespraech.woerter(best).count
        var wert = Gespraech.englischAnteil(best)
        guard !englisch, laenge >= 4, wert >= 0.15 else { return best }
        for teile in 2...4 where s.count / teile > 2 * Gespraech.rate {
            let t = Gespraech.schneiden(s, teile).map { erkenne($0) }.filter { !$0.isEmpty }.joined(separator: " ")
            let w = Gespraech.englischAnteil(t)
            if Gespraech.woerter(t).count * 10 >= laenge * 6, w < wert - 0.02 { best = t; wert = w }
            if wert < 0.05 { break }
        }
        return best
    }

    private func erkenne(_ s: [Float]) -> String {
        guard let st = SherpaOnnxCreateOfflineStream(erkenner) else { return "" }
        defer { SherpaOnnxDestroyOfflineStream(st) }
        SherpaOnnxAcceptWaveformOffline(st, Int32(Gespraech.rate), s, Int32(s.count))
        SherpaOnnxDecodeOfflineStream(erkenner, st)
        guard let r = SherpaOnnxGetOfflineStreamResult(st) else { return "" }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(r) }
        guard let t = r.pointee.text else { return "" }
        return String(cString: t).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func schneiden(_ s: [Float], _ teile: Int) -> [[Float]] {
        var grenzen = [0]
        let fenster = rate / 10
        for i in 1..<teile {
            let mitte = s.count * i / teile
            var best = mitte, leise = Float.greatestFiniteMagnitude
            var p = max(grenzen.last! + rate / 2, mitte - rate)
            while p + fenster < min(s.count, mitte + rate) {
                var e: Float = 0
                for j in p..<(p + fenster) { e += abs(s[j]) }
                if e < leise { leise = e; best = p + fenster / 2 }
                p += fenster / 2
            }
            grenzen.append(best)
        }
        grenzen.append(s.count)
        return zip(grenzen, grenzen.dropFirst()).map { Array(s[$0..<$1]) }
    }

    private static let englischeWoerter: Set<String> = ["the", "and", "is", "that", "this", "it", "you", "of", "to", "not", "but",
        "with", "for", "have", "we", "they", "are", "what", "then", "if", "from", "can", "there", "his", "my", "be", "or",
        "yes", "very", "when", "how", "which", "because", "would", "only"]
    private static func woerter(_ t: String) -> [String] {
        t.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
    }
    private static func englischAnteil(_ t: String) -> Double {
        let w = woerter(t)
        return w.isEmpty ? 0 : Double(w.filter { englischeWoerter.contains($0) }.count) / Double(w.count)
    }
}
