import Foundation

/// Sunucunun cihaza indirilmesini istediği bildirim sesi.
public struct OnePushSoundFile: Equatable {
    public let name: String
    public let path: String
}

/// Bildirim sesleri (0.6.0). iOS bildirim sesini uygulama paketinde ya da uygulamanın `Library/Sounds`
/// dizininde arar. Panelden seçilen hazır ve yüklenen sesler pakette olmadığı için SDK onları sunucudan
/// indirir ve `Library/Sounds` altına yazar; bildirim `aps.sound` alanında dosyanın adını taşır. Dosyası
/// henüz inmemiş cihazda iOS varsayılan sesi çalar.
///
/// SDK yalnız kendi önekini (`onepush_`) taşıyan dosyalara dokunur: uygulamanın kendi ses dosyaları silinmez.
enum OnePushSounds {
    static let prefix = "onepush_"
    static let maxFiles = 20
    static let maxBytes = 3 * 1024 * 1024
    /// Liste en çok bu sıklıkta yeniden sorulur.
    static let syncInterval: TimeInterval = 12 * 3600

    /// Dosyayı indirir: geçici dosya yolu (indirilemezse nil).
    typealias Downloader = (URL, @escaping (URL?) -> Void) -> Void

    static let defaultDownload: Downloader = { url, done in
        URLSession.shared.downloadTask(with: url) { tmp, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            done((200..<300).contains(code) ? tmp : nil)
        }.resume()
    }

    /// Uygulamanın `Library/Sounds` dizini.
    static func directory() -> URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Sounds", isDirectory: true)
    }

    /// Ad yalnız bizim önekimizle başlayan, dizin taşımayan bir ses dosyası adı olabilir.
    static func valid(name: String) -> Bool {
        guard name.hasPrefix(prefix), name.count <= 80 else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, ["wav", "caf", "aiff", "aif"].contains(String(parts[1])) else { return false }
        let stem = parts[0].dropFirst(prefix.count)
        return !stem.isEmpty && stem.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "_" }
    }

    /// Sunucu cevabı → ses listesi. Biçime uymayan satır atlanır; aynı ad bir kez alınır; en çok `maxFiles`.
    /// Cevapta `sounds` alanı yoksa nil döner: liste OKUNAMADI demektir, "ses yok" değil (dosyalar silinmez).
    static func parse(_ body: [String: Any]) -> [OnePushSoundFile]? {
        guard let rows = body["sounds"] as? [Any] else { return nil }
        var out: [OnePushSoundFile] = []
        for row in rows {
            guard let d = row as? [String: Any], let name = d["name"] as? String, let path = d["path"] as? String,
                  valid(name: name), path.hasPrefix("/"), !path.hasPrefix("//"), !out.contains(where: { $0.name == name }) else { continue }
            out.append(OnePushSoundFile(name: name, path: path))
            if out.count == maxFiles { break }
        }
        return out
    }

    /// İndirilecek ve silinecek dosyalar. Yalnız bizim önekimizi taşıyan dosya silinir.
    static func plan(listed: [OnePushSoundFile], existing: [String]) -> (download: [OnePushSoundFile], delete: [String]) {
        let have = Set(existing), want = Set(listed.map { $0.name })
        return (listed.filter { !have.contains($0.name) },
                existing.filter { $0.hasPrefix(prefix) && !want.contains($0) }.sorted())
    }

    /// Dosyanın adresi: SDK'nın konuştuğu sunucunun kökü + sunucunun verdiği yol. Başka bir sunucuya gidilmez.
    static func url(for path: String, endpoint: URL) -> URL? {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), var c = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        c.path = path; c.query = nil; c.fragment = nil
        return c.url
    }

    /// Listeyi uygular: eksikleri indirir, listeden çıkanları siler. `completion` indirilen ve silinen adları verir.
    static func apply(_ listed: [OnePushSoundFile], endpoint: URL, directory: URL, download: @escaping Downloader,
                      completion: @escaping (_ downloaded: [String], _ deleted: [String]) -> Void) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let existing = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        let p = plan(listed: listed, existing: existing)
        for name in p.delete { try? fm.removeItem(at: directory.appendingPathComponent(name)) }
        let group = DispatchGroup(), lock = NSLock()
        var done: [String] = []
        for file in p.download {
            guard let url = url(for: file.path, endpoint: endpoint) else { continue }
            group.enter()
            download(url) { tmp in
                defer { group.leave() }
                guard let tmp = tmp else { return }
                let size = ((try? fm.attributesOfItem(atPath: tmp.path))?[.size] as? NSNumber)?.intValue ?? 0
                guard size > 0, size <= maxBytes else { try? fm.removeItem(at: tmp); return }
                let dest = directory.appendingPathComponent(file.name)
                try? fm.removeItem(at: dest)
                guard (try? fm.moveItem(at: tmp, to: dest)) != nil else { return }
                lock.lock(); done.append(file.name); lock.unlock()
            }
        }
        group.notify(queue: .main) { completion(done.sorted(), p.delete) }
    }
}
