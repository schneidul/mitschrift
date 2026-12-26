import Cocoa
import Speech
import AVFoundation

/// Spracherkennung für die Mac-App: Live-Diktat über das Mikrofon und Audiodateien.
/// Nutzt Apples Speech-Framework; wenn möglich läuft alles direkt auf dem Mac (offline).
final class Transcriber {
    typealias Emit = ([String: Any]) -> Void

    private let emit: Emit
    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var onDevice = false
    private var live = false
    private var finishing = false
    private var lastPartial = ""
    private var sammler = Textsammler()
    private var errorsInRow = 0
    private var gen = 0
    private var taskStarted = Date()

    private let reqLock = NSLock()
    private var _request: SFSpeechAudioBufferRecognitionRequest?
    private var request: SFSpeechAudioBufferRecognitionRequest? {
        get { reqLock.lock(); defer { reqLock.unlock() }; return _request }
        set { reqLock.lock(); _request = newValue; reqLock.unlock() }
    }

    private var fileBusy = false
    private var gespraech: Gespraech?
    private let cancelFlag = Flag()

    final class Flag {
        private let l = NSLock()
        private var v = false
        var isSet: Bool { l.lock(); defer { l.unlock() }; return v }
        func set(_ x: Bool) { l.lock(); v = x; l.unlock() }
    }

    init(emit: @escaping Emit) { self.emit = emit }

    func info(lang: String) -> [String: Any] {
        let r = SFSpeechRecognizer(locale: Locale(identifier: lang))
        return ["type": "info", "platform": "mac", "live": true, "fileSupport": true,
                "fileNote": "", "offline": r?.supportsOnDeviceRecognition ?? false]
    }

    // MARK: Erlaubnisse

    private static let deniedText = "Erlaube sie in Systemeinstellungen → Datenschutz & Sicherheit → Spracherkennung → Mitschrift."

    private func authorize(_ done: @escaping (Bool) -> Void) {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: done(true)
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { st in DispatchQueue.main.async { done(st == .authorized) } }
        default: done(false)
        }
    }

    private func micAccess(_ done: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: done(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
        default: done(false)
        }
    }

    private func fail(_ title: String, _ msg: String) {
        emit(["type": "error", "title": title, "msg": msg])
    }

    static func explain(_ e: NSError) -> String {
        if e.domain == "kAFAssistantErrorDomain" && (e.code == 1101 || e.code == 1700 || e.code == 1107) {
            return "Schalte in den Systemeinstellungen → Tastatur → „Diktat“ ein und versuche es nochmal. (\(e.code))"
        }
        return e.localizedDescription + " – Tipp: Prüfe die Internetverbindung oder schalte „offline“ um."
    }

    // MARK: Live-Diktat

    func startLive(lang: String, offline: Bool) {
        guard !live, !finishing, !fileBusy else { return }
        authorize { [weak self] ok in
            guard let self = self else { return }
            guard ok else { self.fail("Spracherkennung ist nicht erlaubt", Transcriber.deniedText); return }
            self.micAccess { ok in
                guard ok else {
                    self.fail("Kein Mikrofon-Zugriff", "Erlaube es in Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon → Mitschrift.")
                    return
                }
                self.beginLive(lang: lang, offline: offline)
            }
        }
    }

    private func beginLive(lang: String, offline: Bool) {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: lang)), r.isAvailable else {
            fail("Sprache nicht verfügbar", "Für diese Sprache ist auf dem Mac gerade keine Erkennung verfügbar.")
            return
        }
        recognizer = r
        onDevice = offline && r.supportsOnDeviceRecognition

        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            fail("Kein Mikrofon gefunden", "Schließe ein Mikrofon an oder wähle eines in den Systemeinstellungen → Ton.")
            return
        }
        input.removeTap(onBus: 0)
        var last = Date.distantPast
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { [weak self] buf, _ in
            guard let self = self else { return }
            self.request?.append(buf)
            let now = Date()
            if now.timeIntervalSince(last) > 0.09 {
                last = now
                self.emit(["type": "level", "value": Transcriber.level(buf)])
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            fail("Mikrofon startet nicht", error.localizedDescription)
            return
        }
        live = true
        errorsInRow = 0
        newTask()
        emit(["type": "state", "state": "listening"])
    }

    private func newTask() {
        guard let r = recognizer else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = onDevice
        if #available(macOS 13.0, *) { req.addsPunctuation = true }
        let old = task
        request = req
        lastPartial = ""
        sammler = Textsammler()
        gen += 1
        let myGen = gen
        taskStarted = Date()
        task = r.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async { self?.handleLive(result, error, myGen) }
        }
        old?.finish()
    }

    private func handleLive(_ result: SFSpeechRecognitionResult?, _ error: Error?, _ g: Int) {
        guard g == gen else { return }
        if let res = result {
            sammler.neu(res.bestTranscription.formattedString, abschnittEnde: Transcriber.abschnittEnde(res))
            let t = sammler.text
            if res.isFinal {
                commit(t)
                errorsInRow = 0
                if live { newTask() } else { finishLive() }
                return
            }
            if !t.isEmpty {
                lastPartial = t
                errorsInRow = 0
                emit(["type": "partial", "text": t])
            }
            // Apple begrenzt die Länge einer Erkennung – rechtzeitig nahtlos neu beginnen
            if live && Date().timeIntervalSince(taskStarted) > 50 && !t.isEmpty {
                commit(t)
                newTask()
            }
        }
        if let err = error as NSError? {
            if !lastPartial.isEmpty { commit(lastPartial) }
            if !live { finishLive(); return }
            if err.code == 1110 || err.code == 216 || err.code == 301 { newTask(); return }   // Stille / abgebrochen
            errorsInRow += 1
            if errorsInRow >= 3 {
                stopEngine()
                live = false
                finishLive()
                fail("Spracherkennung hat aufgehört", Transcriber.explain(err))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                if self?.live == true { self?.newTask() }
            }
        }
    }

    private func commit(_ t: String) {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        lastPartial = ""
        if !s.isEmpty { emit(["type": "final", "text": s]) }
    }

    func stopLive() {
        guard live else { return }
        live = false
        finishing = true
        stopEngine()
        request?.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, self.finishing else { return }
            self.task?.cancel()
            self.finishLive()
        }
    }

    private func stopEngine() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
    }

    private func finishLive() {
        if !lastPartial.isEmpty { commit(lastPartial) }
        finishing = false
        gen += 1
        task = nil
        request = nil
        emit(["type": "state", "state": "idle"])
    }

    static func level(_ b: AVAudioPCMBuffer) -> Double {
        guard let d = b.floatChannelData, b.frameLength > 0 else { return 0 }
        let n = Int(b.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += d[0][i] * d[0][i] }
        let rms = sqrt(sum / Float(n))
        let db = 20 * log10(max(rms, 1e-6))
        return Double(max(0, min(1, (db + 50) / 40)))
    }

    // MARK: Audiodateien

    func cancelFile() { cancelFlag.set(true) }

    func transcribeFile(_ url: URL, lang: String, offline: Bool) {
        if live { stopLive() }
        guard !fileBusy else { emit(["type": "toast", "msg": "Es wird gerade schon eine Datei umgewandelt"]); return }
        if Gespraech.kann(lang), let vad = Bundle.main.url(forResource: "silero_vad", withExtension: "onnx") {
            if Modell.vorhanden { genau(url, lang, vad); return }
            switch frageLaden() {
            case .alertFirstButtonReturn: genau(url, lang, vad); return
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        mitApple(url, lang, offline)
    }

    /// Vor dem einmaligen Download fragen.
    private func frageLaden() -> NSApplication.ModalResponse {
        let a = NSAlert()
        a.messageText = "Genaue Erkennung laden?"
        a.informativeText = "Dafür lädt Mitschrift einmalig etwa 490 MB (danach 670 MB auf dem Mac). "
            + "Die Erkennung läuft dann ganz auf dem Mac und ist für Gespräche deutlich besser."
        a.addButton(withTitle: "Laden")
        a.addButton(withTitle: "Diesmal ohne")
        a.addButton(withTitle: "Abbrechen")
        return a.runModal()
    }

    private func genau(_ url: URL, _ lang: String, _ vad: URL) {
        fileBusy = true
        cancelFlag.set(false)
        emit(["type": "fileStart", "name": url.lastPathComponent])
        DispatchQueue.global(qos: .userInitiated).async {
            let wach = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Audiodatei wird umgewandelt")
            let access = url.startAccessingSecurityScopedResource()
            let outcome = self.genauLauf(url, lang, vad)
            if access { url.stopAccessingSecurityScopedResource() }
            ProcessInfo.processInfo.endActivity(wach)
            DispatchQueue.main.async { self.fertig(outcome) }
        }
    }

    private func genauLauf(_ url: URL, _ lang: String, _ vad: URL) -> Outcome {
        let zeige = { (hinweis: String) in self.emit(["type": "state", "state": "busy", "hint": hinweis]) }
        if !Modell.vorhanden {
            zeige("Genaue Erkennung wird einmalig geladen (490 MB)")
            var letzter = -1.0
            let e = Modell().laden(abbruch: { self.cancelFlag.isSet }, fortschritt: { v in
                if v - letzter >= 0.005 { letzter = v; self.emit(["type": "progress", "value": v]) }
            }, entpacken: { zeige("Wird geprüft und entpackt, das dauert etwas") })
            switch e {
            case .ok: break
            case .abgebrochen: return .cancelled
            case .fehler(let m): return .failed("Die genaue Erkennung ließ sich nicht laden", m + " Versuche es nochmal.")
            }
        }
        emit(["type": "progress", "value": 0])
        zeige("Erkennung wird vorbereitet")
        if gespraech == nil { gespraech = Gespraech(ordner: Modell.ordner, vadDatei: vad) }
        guard let g = gespraech else {
            return .failed("Die genaue Erkennung startet nicht",
                           "Lösche den Ordner „Mitschrift“ in Library → Application Support und versuche es nochmal.")
        }
        zeige("„\(url.lastPathComponent)“")
        var letzter = -1.0
        switch g.umwandeln(url, lang: lang, abbruch: { self.cancelFlag.isSet },
                           text: { self.emit(["type": "final", "text": $0]) },
                           fortschritt: { v in if v - letzter >= 0.005 { letzter = v; self.emit(["type": "progress", "value": v]) } }) {
        case .ok(let n):
            if n == 0 { emit(["type": "toast", "msg": "In der Datei wurde keine Sprache erkannt"]) }
            return .ok
        case .abgebrochen: return .cancelled
        case .fehler(let m): return .failed("Umwandeln hat nicht geklappt", m)
        }
    }

    private func fertig(_ outcome: Outcome) {
        fileBusy = false
        switch outcome {
        case .ok: emit(["type": "fileDone", "cancelled": false])
        case .cancelled: emit(["type": "fileDone", "cancelled": true])
        case .failed(let title, let msg): fail(title, msg)
        }
    }

    private func mitApple(_ url: URL, _ lang: String, _ offline: Bool) {
        authorize { [weak self] ok in
            guard let self = self else { return }
            guard ok else { self.fail("Spracherkennung ist nicht erlaubt", Transcriber.deniedText); return }
            guard let r = SFSpeechRecognizer(locale: Locale(identifier: lang)), r.isAvailable else {
                self.fail("Sprache nicht verfügbar", "Für diese Sprache ist auf dem Mac gerade keine Erkennung verfügbar.")
                return
            }
            r.queue = OperationQueue()
            let od = offline && r.supportsOnDeviceRecognition
            self.fileBusy = true
            self.cancelFlag.set(false)
            self.emit(["type": "fileStart", "name": url.lastPathComponent])
            DispatchQueue.global(qos: .userInitiated).async {
                let access = url.startAccessingSecurityScopedResource()
                // Mac wach halten, solange umgewandelt wird
                let wach = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                 reason: "Audiodatei wird umgewandelt")
                let outcome = self.runFile(url, r, od)
                ProcessInfo.processInfo.endActivity(wach)
                if access { url.stopAccessingSecurityScopedResource() }
                DispatchQueue.main.async { self.fertig(outcome) }
            }
        }
    }

    private enum Outcome { case ok, cancelled, failed(String, String) }
    private enum ChunkResult { case text(String), error(NSError), cancelled }

    private func runFile(_ url: URL, _ r: SFSpeechRecognizer, _ od: Bool) -> Outcome {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            return .failed("Die Datei lässt sich nicht lesen",
                           "Dieses Format kennt der Mac nicht. Gut gehen M4A, MP3, WAV, AIFF und CAF.")
        }
        let pf = file.processingFormat
        let rate = pf.sampleRate
        let total = file.length
        guard total > 0, rate > 0,
              let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
        else { return .failed("Die Datei ist leer", "In dieser Datei ist kein Ton.") }

        // In Stücke von 40–55 Sekunden schneiden, jeweils an der leisesten Stelle
        let chunkMax = AVAudioFramePosition(rate * 55)
        let chunkMin = Int(rate * 40)
        var pos: AVAudioFramePosition = 0
        var anyText = false
        var lastError: NSError?
        var fehlend = 0

        while pos < total {
            if cancelFlag.isSet { return .cancelled }
            let want = min(chunkMax, total - pos)
            guard let buf = AVAudioPCMBuffer(pcmFormat: pf, frameCapacity: AVAudioFrameCount(want)) else { break }
            do {
                file.framePosition = pos
                try file.read(into: buf, frameCount: AVAudioFrameCount(want))
            } catch {
                if anyText { break }
                return .failed("Die Datei lässt sich nicht lesen", error.localizedDescription)
            }
            let got = AVAudioFramePosition(buf.frameLength)
            if got == 0 { break }
            let mono = Transcriber.mono(buf)
            var use = mono.count
            if pos + got < total && mono.count > chunkMin {
                use = Transcriber.quietCut(mono, from: chunkMin, rate: rate)
            }
            let stueck = Array(mono[0..<use])
            var ergebnis = recognize(stueck, monoFmt, r, od)
            if case .error = ergebnis { ergebnis = recognize(stueck, monoFmt, r, od) }
            switch ergebnis {
            case .text(let t):
                let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { anyText = true; emit(["type": "final", "text": s]) }
            case .error(let e): lastError = e; fehlend += 1
            case .cancelled: return .cancelled
            }
            pos += AVAudioFramePosition(use)
            emit(["type": "progress", "value": Double(pos) / Double(total)])
        }
        if !anyText, let e = lastError { return .failed("Umwandeln hat nicht geklappt", Transcriber.explain(e)) }
        if !anyText { emit(["type": "toast", "msg": "In der Datei wurde keine Sprache erkannt"]) }
        if anyText && fehlend > 0 {
            emit(["type": "toast", "msg": "Achtung: \(fehlend) Stück(e) von je knapp einer Minute fehlen im Text"])
        }
        return .ok
    }

    private func recognize(_ samples: [Float], _ fmt: AVAudioFormat, _ r: SFSpeechRecognizer, _ od: Bool) -> ChunkResult {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = od
        if #available(macOS 13.0, *) { req.addsPunctuation = true }

        let slice = 8192
        var i = 0
        samples.withUnsafeBufferPointer { p in
            guard let base = p.baseAddress else { return }
            while i < samples.count {
                let n = min(slice, samples.count - i)
                guard let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)),
                      let dst = b.floatChannelData?[0] else { break }
                b.frameLength = AVAudioFrameCount(n)
                memcpy(dst, base + i, n * MemoryLayout<Float>.size)
                req.append(b)
                i += n
            }
        }
        req.endAudio()

        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var sammler = Textsammler()
        var err: NSError?
        var finished = false
        let task = r.recognitionTask(with: req) { [weak self] res, e in
            lock.lock()
            if finished { lock.unlock(); return }
            var partial: String?
            if let res = res {
                sammler.neu(res.bestTranscription.formattedString, abschnittEnde: Transcriber.abschnittEnde(res))
                if res.isFinal { finished = true; lock.unlock(); sem.signal(); return }
                partial = sammler.text
            }
            if let e = e { err = e as NSError; finished = true; lock.unlock(); sem.signal(); return }
            lock.unlock()
            if let p = partial, !p.isEmpty { self?.emit(["type": "partial", "text": p]) }
        }
        let started = Date()
        while sem.wait(timeout: .now() + 0.25) == .timedOut {
            if cancelFlag.isSet { task.cancel(); return .cancelled }
            if Date().timeIntervalSince(started) > 300 {
                task.cancel()
                return .error(NSError(domain: "Mitschrift", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "Die Erkennung hat zu lange gebraucht"]))
            }
        }
        lock.lock(); defer { lock.unlock() }
        let out = sammler.text
        if let e = err {
            if e.code == 1110 || !out.isEmpty { return .text(out) }   // 1110 = keine Sprache im Stück
            return .error(e)
        }
        return .text(out)
    }

    private static func abschnittEnde(_ r: SFSpeechRecognitionResult) -> Bool {
        if #available(macOS 11.3, *) { return r.speechRecognitionMetadata != nil }
        return false
    }

    static func mono(_ b: AVAudioPCMBuffer) -> [Float] {
        let n = Int(b.frameLength)
        let ch = Int(b.format.channelCount)
        var out = [Float](repeating: 0, count: n)
        guard let d = b.floatChannelData, ch > 0 else { return out }
        for c in 0..<ch {
            let p = d[c]
            for i in 0..<n { out[i] += p[i] }
        }
        if ch > 1 {
            let k = 1 / Float(ch)
            for i in 0..<n { out[i] *= k }
        }
        return out
    }

    /// Sucht ab `from` die leiseste Zehntelsekunde, damit kein Wort zerschnitten wird.
    static func quietCut(_ s: [Float], from: Int, rate: Double) -> Int {
        let win = max(1, Int(rate * 0.1))
        var best = s.count
        var bestE = Float.greatestFiniteMagnitude
        var start = from
        while start + win <= s.count {
            var e: Float = 0
            for i in start..<(start + win) { e += s[i] * s[i] }
            if e < bestE { bestE = e; best = start + win / 2 }
            start += win
        }
        return max(from, min(best, s.count))
    }
}
