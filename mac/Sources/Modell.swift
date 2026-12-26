import Foundation
import CryptoKit

/// Lädt das Sprachmodell einmalig herunter und legt es unter
/// ~/Library/Application Support/Mitschrift ab.
final class Modell: NSObject, URLSessionDownloadDelegate {
    static let name = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
    static let adresse = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/\(name).tar.bz2")!
    static let pruefsumme = "45894326b0394a80b928be7f80dad937e94275acd0ebbd8de356c95f4d539f9d"
    static let groesse: Int64 = 488_140_948
    private static let platzbedarf: Int64 = 1_800_000_000

    static var basis: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mitschrift", isDirectory: true)
    }
    static var ordner: URL { basis.appendingPathComponent(name, isDirectory: true) }
    /// Der Ordner bekommt seinen Namen erst, wenn alles geprüft und entpackt ist.
    static var vorhanden: Bool {
        FileManager.default.fileExists(atPath: ordner.appendingPathComponent("encoder.int8.weights").path)
    }

    enum Ergebnis { case ok, abgebrochen, fehler(String) }

    private var fortschritt: (Double) -> Void = { _ in }
    private var ziel = URL(fileURLWithPath: "/")
    private var fehler: String?
    private var geladen = false
    private let sem = DispatchSemaphore(value: 0)

    /// Blockiert, deshalb nie auf dem Haupt-Thread aufrufen.
    func laden(abbruch: () -> Bool, fortschritt: @escaping (Double) -> Void, entpacken: () -> Void) -> Ergebnis {
        let fm = FileManager.default
        self.fortschritt = fortschritt
        let tmp = Modell.basis.appendingPathComponent("laden-\(UUID().uuidString)", isDirectory: true)
        do { try fm.createDirectory(at: tmp, withIntermediateDirectories: true) }
        catch { return .fehler(error.localizedDescription) }
        defer { try? fm.removeItem(at: tmp) }
        if let v = try? tmp.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let frei = v.volumeAvailableCapacityForImportantUsage, frei < Modell.platzbedarf {
            return .fehler("Auf dem Mac ist zu wenig Platz. Gebraucht werden kurzzeitig etwa 1,8 GB.")
        }

        ziel = tmp.appendingPathComponent("modell.tar.bz2")
        let sitzung = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let aufgabe = sitzung.downloadTask(with: Modell.adresse)
        aufgabe.resume()
        while sem.wait(timeout: .now() + 0.25) == .timedOut {
            if abbruch() { sitzung.invalidateAndCancel(); return .abgebrochen }
        }
        sitzung.finishTasksAndInvalidate()
        if let f = fehler { return .fehler(f) }
        guard geladen else { return .fehler("Der Download ist nicht angekommen.") }

        entpacken()
        guard Modell.sha256(ziel) == Modell.pruefsumme else { return .fehler("Der Download ist beschädigt angekommen.") }
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xf", ziel.path, "-C", tmp.path]
        do { try tar.run() } catch { return .fehler(error.localizedDescription) }
        while tar.isRunning {
            if abbruch() { tar.terminate(); tar.waitUntilExit(); return .abgebrochen }
            Thread.sleep(forTimeInterval: 0.2)
        }
        guard tar.terminationStatus == 0 else { return .fehler("Das Modell ließ sich nicht entpacken.") }
        do {
            if fm.fileExists(atPath: Modell.ordner.path) { try fm.removeItem(at: Modell.ordner) }
            try fm.moveItem(at: tmp.appendingPathComponent(Modell.name), to: Modell.ordner)
        } catch { return .fehler(error.localizedDescription) }
        return .ok
    }

    private static func sha256(_ u: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: u) else { return nil }
        defer { try? h.close() }
        var s = SHA256()
        while true {
            let ende: Bool = autoreleasepool {
                guard let d = try? h.read(upToCount: 4 << 20), !d.isEmpty else { return true }
                s.update(data: d)
                return false
            }
            if ende { break }
        }
        return s.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                    totalBytesWritten n: Int64, totalBytesExpectedToWrite: Int64) {
        fortschritt(min(1, Double(n) / Double(Modell.groesse)))
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo ort: URL) {
        if let r = downloadTask.response as? HTTPURLResponse, r.statusCode != 200 {
            fehler = "Der Server antwortet mit \(r.statusCode)."; return
        }
        do { try FileManager.default.moveItem(at: ort, to: ziel); geladen = true }
        catch { fehler = error.localizedDescription }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        if let e = e { fehler = e.localizedDescription }
        sem.signal()
    }
}
