import Foundation

/// Çekirdek durum makinesi. `OnePush` yüzeyi bunun üstündeki ince kabuktur;
/// testler bunu sahte taşıma ve geçici dizinle kurar.
public final class OnePushClient {
    struct State: Codable, Equatable {
        var token: String?
        /// Sunucunun bildiği SON token; token değişince dolar, değişim sunucuda onaylanınca boşalır.
        /// Sunucu bununla eski kaydı yenisiyle DEĞİŞTİRİR (yoksa her yeniden kurulum ikinci bir kayıt bırakırdı).
        var previousToken: String?
        var appInstanceId: String?
        var userId: String?
        var attributes: [String: String] = [:]
        var tags: [String] = []
        var consent: Bool = true
        var permission: String = "unknown"
        var lastOpenedPushId: String?
        var lastOpenedAt: Date?
        var registrationPending: Bool = false
        /// Sunucuya en son BAŞARIYLA giden kayıt gövdesinin özeti. Token aynıyken uygulama sürümü,
        /// işletim sistemi, dil ya da saat dilimi değişirse gövde değişir; özet tutmadığında kayıt
        /// yeniden gider. Eskiden kayıt yalnız durum (token, kullanıcı, etiket…) değişince gidiyordu
        /// ve sunucu güncellenen uygulamanın eski sürümünü göstermeye devam ediyordu (28 Kas 2026).
        var lastSentDigest: String?
        /// Son gönderilen (kuyruğa giren) `one_app_open` olayının anı; aralık dolmadan yenisi gönderilmez.
        var lastAppOpenAt: Date?
        /// Ses listesinin sunucudan en son BAŞARIYLA alındığı an; `OnePushSounds.syncInterval` dolmadan yeniden sorulmaz.
        var lastSoundSyncAt: Date?
        /// Uygulama açıldı ama token henüz yoktu: olay token gelince gönderilir (tokensiz olay sunucuda hiçbir
        /// cihaza bağlanamaz). Diskte tutulur: token o oturumda gelmeden uygulama kapanırsa açılış kaybolmaz,
        /// token sonraki bir oturumda (arka planda da olsa) gelince gider. Eski durum dosyasında yoktur (nil = yok).
        var appOpenPending: Bool?
    }

    public let config: OnePushConfig
    let transport: OnePushTransport
    let queue: EventQueue
    let inbox: InboxStore
    private let stateURL: URL
    private let deviceInfo: DeviceInfo
    private let environment: OnePushEnvironment
    private let bundleId: String
    private let now: () -> Date
    private let lock = NSLock()
    private var state: State
    private var inFlight = false
    /// Uçuş sırasında yeni bir `flush` istendi: bitince bir kez daha koşulur.
    private var rerun = false
    /// Durum her değiştiğinde artar; kayıt cevabı geldiğinde gönderilen hâlin hâlâ güncel olup olmadığı bununla anlaşılır.
    private var revision = 0
    /// GA4 köprüsü: açılışta `one_push_open{push_id, push_turu, kampanya_id}` yazılır.
    /// Firebase adaptörü bunu `Analytics.logEvent` ile bağlar; çekirdek Firebase bilmez.
    public var analyticsLogger: ((String, [String: String]) -> Void)?
    /// Bildirim seslerinin yazıldığı dizin ve indirici; testler ikisini de değiştirir.
    var soundDirectory: URL = OnePushSounds.directory()
    var soundDownload: OnePushSounds.Downloader = OnePushSounds.defaultDownload

    /// Bağlantı kancası: kullanıcı bağlantısı olan bir bildirime (ya da düğmesine) dokununca çağrılır.
    /// SDK bağlantıyı AÇMAZ; uygulama burada kendi ekranına gider ve bağlantıyı atıf SDK'sına verir.
    /// Onay kapalıyken de çağrılır: yönlendirme bir ölçüm değildir.
    public var onLink: ((OnePushLink) -> Void)?

    init(config: OnePushConfig, transport: OnePushTransport, storageDirectory: URL,
         deviceInfo: DeviceInfo = .current(), environment: OnePushEnvironment? = nil,
         bundleId: String = Bundle.main.bundleIdentifier ?? "unknown",
         now: @escaping () -> Date = Date.init) {
        self.config = config
        self.transport = transport
        self.deviceInfo = deviceInfo
        self.bundleId = bundleId
        self.now = now
        self.environment = environment ?? (config.environment == .auto ? EnvironmentDetector.current() : config.environment)
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        stateURL = storageDirectory.appendingPathComponent("state.json")
        queue = EventQueue(directory: storageDirectory)
        inbox = InboxStore(directory: storageDirectory)
        if let d = try? Data(contentsOf: stateURL), let s = try? JSONDecoder.onePush.decode(State.self, from: d) {
            state = s
        } else {
            state = State()
        }
    }

    public var currentEnvironment: OnePushEnvironment { environment }

    // MARK: - kimlik ve özellikler

    /// FCM token'ı. Misafir modunda uygulamanın mevcut `didReceiveRegistrationToken`
    /// işleyicisinden gelir; token ortaktır, sağlayıcılar yarışmaz (K12).
    public func setPushToken(_ token: String) {
        mutate {
            if let old = $0.token, $0.previousToken == nil { $0.previousToken = old }
            $0.token = token
            if $0.previousToken == token { $0.previousToken = nil }
        }
        if lock.withLock({ state.appOpenPending == true }) { appOpened() }
    }
    public func setAppInstanceId(_ id: String) { mutate { $0.appInstanceId = id } }
    public func setUserId(_ id: String?) { mutate { $0.userId = id } }
    public func setUserAttribute(_ key: String, _ value: String?) {
        mutate { if let v = value { $0.attributes[key] = v } else { $0.attributes.removeValue(forKey: key) } }
    }
    public func addTag(_ tag: String) { mutate { if !$0.tags.contains(tag) { $0.tags.append(tag) } } }
    public func removeTag(_ tag: String) { mutate { $0.tags.removeAll { $0 == tag } } }
    public func setPermission(_ status: String) { mutate { $0.permission = status } }

    /// KVKK onayı. Kapatılınca kayıt sunucudan SİLİNİR, olay gönderilmez (K7).
    public func setConsent(_ granted: Bool) {
        let token = lock.withLock { state.token }
        if !granted, let t = token {
            lock.withLock { state.consent = false; state.registrationPending = false; persistLocked() }
            queue.removeAll()
            transport.send(path: "register", method: "DELETE", body: ["token": t], headers: headers()) { _ in }
            return
        }
        // Onay kapanınca bekleyen açılış da düşer: onay geri gelince eski açılış bildirilmez. (Bekleyen açılış
        // yalnız token yokken olur; token varken yukarıdaki dal çalışır ve orada bekleyen bir şey bulunmaz.)
        mutate { $0.consent = granted; if !granted { $0.appOpenPending = nil } }
    }

    private func mutate(_ change: (inout State) -> Void) {
        lock.lock()
        let before = state
        change(&state)
        let changed = state != before
        if changed { revision += 1; state.registrationPending = true; persistLocked() }
        lock.unlock()
        if changed { flush() }
    }

    // MARK: - push olayları

    /// Gelen bildirim bizimse işler ve `true` döner; değilse DOKUNMAZ ve `false` döner —
    /// uygulama onu öteki sağlayıcıya verir (misafir modu).
    @discardableResult
    public func handle(_ userInfo: [AnyHashable: Any], opened: Bool, action: String? = nil) -> Bool {
        guard let p = OnePushPayload(userInfo: userInfo) else { return false }
        // Düğme kimliği yalnız bu bildirimin taşıdığı bir düğmeyse yazılır.
        let button = p.buttons.first(where: { $0.id == action })?.id
        defer { if opened, let link = openedLink(p, button: button) { onLink?(link) } }
        guard lock.withLock({ state.consent }) else { return true }
        let t = now()
        if opened {
            lock.withLock { state.lastOpenedPushId = p.pushId; state.lastOpenedAt = t; persistLocked() }
            inbox.upsert(p, at: t, read: true)
            queue.append(PushEvent(kind: .opened, pushId: p.pushId, eventName: nil, params: nil, ts: t,
                                   environment: environment, action: button))
            var params = ["push_id": p.pushId]
            if let k = p.pushType { params["push_turu"] = k }
            if let c = p.campaignId { params["kampanya_id"] = c }
            if let b = button { params["dugme"] = b }
            analyticsLogger?("one_push_open", params)
        } else {
            inbox.upsert(p, at: t, read: false)
            queue.append(PushEvent(kind: .delivered, pushId: p.pushId, eventName: nil, params: nil, ts: t, environment: environment))
        }
        flush()
        return true
    }

    /// Dokunulan yerin bağlantısı ve eşleştiği ekran; bildirim bağlantı taşımıyorsa nil.
    func openedLink(_ p: OnePushPayload, button: String?) -> OnePushLink? {
        p.link(forButton: button).map { OnePushLinks.resolve($0, screens: config.screens, buttonId: button) }
    }

    /// Bildirimin (ya da `action` kimlikli düğmesinin) bağlantısı; bizim bildirimimiz değilse ya da bağlantı yoksa nil.
    public func link(for userInfo: [AnyHashable: Any], action: String? = nil) -> OnePushLink? {
        guard let p = OnePushPayload(userInfo: userInfo) else { return nil }
        return openedLink(p, button: p.buttons.first(where: { $0.id == action })?.id)
    }

    /// Dönüşüm kancası: son açılıştan `attributionWindow` içindeyse o push'a bağlanır.
    public func track(_ event: String, params: [String: String] = [:]) {
        guard lock.withLock({ state.consent }) else { return }
        let t = now()
        let pid: String? = lock.withLock {
            guard let at = state.lastOpenedAt, t.timeIntervalSince(at) <= config.attributionWindow else { return nil }
            return state.lastOpenedPushId
        }
        queue.append(PushEvent(kind: .track, pushId: pid, eventName: event, params: params.isEmpty ? nil : params,
                               ts: t, environment: environment))
        flush()
    }

    /// Uygulama öne geldi: `one_app_open` olayı gönderilir. En çok `appOpenInterval`de bir; onay kapalıyken
    /// ya da `autoAppOpen` kapalıyken gönderilmez. Olay alan taşımaz ve bir bildirime BAĞLANMAZ (bir
    /// dönüşüm değildir; bağlansaydı her açılış son bildirimin dönüşümü sayılırdı). `OnePush` bunu
    /// kendisi çağırır; uygulamanın çağırması gerekmez.
    public func appOpened() {
        guard config.autoAppOpen else { return }
        let t = now()
        let due: Bool = lock.withLock {
            guard state.consent else { return false }
            guard state.token != nil else {
                if state.appOpenPending != true { state.appOpenPending = true; persistLocked() }
                return false
            }
            // Saat geri alındıysa (son > şimdi) aralık ölçülemez: olay gönderilir.
            if let last = state.lastAppOpenAt, t >= last, t.timeIntervalSince(last) < config.appOpenInterval { return false }
            // Bekleyen açılış yalnız hiç gönderim yapılmamışken olur (token bir kez gelince geri gitmez),
            // yani buraya ulaşır ve aşağıdaki yazımla birlikte diskten de düşer.
            state.appOpenPending = nil
            state.lastAppOpenAt = t
            persistLocked()
            return true
        }
        guard due else { return }
        queue.append(PushEvent(kind: .track, pushId: nil, eventName: onePushAppOpenEvent, params: nil, ts: t,
                               environment: environment))
        flush()
    }

    /// Bildirim seslerini cihaza indirir (0.6.0): sunucudan liste alınır, eksik dosyalar `Library/Sounds` altına
    /// yazılır, listeden çıkan dosyalarımız silinir. En çok `OnePushSounds.syncInterval`de bir sorulur; onay
    /// kapalıyken sorulmaz (kayıtsız cihaza bildirim gitmez). Liste alınamazsa hiçbir dosyaya dokunulmaz ve bir
    /// sonraki açılışta yeniden denenir. `OnePush` bunu uygulama öne geldiğinde kendisi çağırır.
    public func syncSounds(force: Bool = false, completion: ((_ downloaded: [String], _ deleted: [String]) -> Void)? = nil) {
        let t = now()
        let due: Bool = lock.withLock {
            guard state.consent else { return false }
            if !force, let last = state.lastSoundSyncAt, t >= last, t.timeIntervalSince(last) < OnePushSounds.syncInterval { return false }
            return true
        }
        guard due else { completion?([], []); return }
        transport.send(path: "sounds", method: "GET", body: [:], headers: headers()) { [weak self] result in
            guard let self = self, case .success(let body) = result, let listed = OnePushSounds.parse(body) else { completion?([], []); return }
            OnePushSounds.apply(listed, endpoint: self.config.endpoint, directory: self.soundDirectory, download: self.soundDownload) { indirilen, silinen in
                // İndirme yarım kaldıysa damga vurulmaz: eksik dosya bir sonraki açılışta yeniden denenir.
                let eksik = OnePushSounds.plan(listed: listed, existing: (try? FileManager.default.contentsOfDirectory(atPath: self.soundDirectory.path)) ?? []).download
                if eksik.isEmpty { self.lock.withLock { self.state.lastSoundSyncAt = t; self.persistLocked() } }
                completion?(indirilen, silinen)
            }
        }
    }

    public func inboxItems(limit: Int = 50) -> [InboxItem] { inbox.list(limit: limit) }
    public func markInboxRead(_ pushId: String) { inbox.markRead(pushId) }

    // MARK: - gönderim

    /// Kayıt dışındaki her çağrıda cihaz token'ı başlıkta gider: sunucu olayı
    /// aboneliğe böyle bağlar (push_api `X-One-Device-Token`).
    func headers() -> [String: String] {
        var h = ["X-One-App-Key": config.appKey, "X-One-Bundle-Id": bundleId, "X-One-SDK": "ios/\(onePushSDKVersion)"]
        if let t = lock.withLock({ state.token }) { h["X-One-Device-Token"] = t }
        return h
    }

    func registrationPayload() -> RegistrationPayload? {
        lock.withLock {
            guard let t = state.token else { return nil }
            return RegistrationPayload(token: t, previousToken: state.previousToken,
                                       appInstanceId: state.appInstanceId, userId: state.userId,
                                       attributes: state.attributes, tags: state.tags,
                                       locale: deviceInfo.locale, timeZone: deviceInfo.timeZone,
                                       appVersion: deviceInfo.appVersion, osVersion: deviceInfo.osVersion,
                                       deviceModel: deviceInfo.deviceModel, environment: environment,
                                       consent: state.consent, permission: state.permission,
                                       screens: config.screens)
        }
    }

    /// Önce bekleyen kayıt, sonra olay partileri. Başarısız parti kuyrukta kalır.
    ///
    /// İki yarış kapalı (27 Kas 2026, testle ölçüldü): (a) kayıt uçuştayken gelen değişiklik
    /// eskiden kayboluyordu — cevap gelince "bekleyen kayıt yok" yazılıyor, yeni hâl hiç
    /// gönderilmiyordu; artık yalnız gönderilen hâl hâlâ güncelse temizlenir. (b) uçuş sırasında
    /// istenen `flush` eskiden düşüyordu; artık bitince bir kez daha koşulur.
    public func flush(completion: (() -> Void)? = nil) {
        let shouldRun: Bool = lock.withLock {
            if inFlight { rerun = true; return false }
            inFlight = true; return true
        }
        guard shouldRun else { completion?(); return }
        let finish = { [weak self] in
            let again: Bool = self?.lock.withLock {
                self?.inFlight = false
                let a = self?.rerun ?? false
                self?.rerun = false
                return a
            } ?? false
            completion?()
            if again { self?.flush() }
        }
        let sent: (payload: RegistrationPayload, revision: Int, digest: String)? = {
            guard let p = registrationPayload() else { return nil }
            let d = p.digest()
            // Onay kapalıyken kayıt sunucudan silinmiştir (K7): cihaz bilgisi değişti diye geri doğmaz.
            let rev: Int? = lock.withLock {
                (state.registrationPending || (state.consent && state.lastSentDigest != d)) ? revision : nil
            }
            guard let r = rev else { return nil }
            return (p, r, d)
        }()
        if let sent = sent {
            transport.send(path: "register", method: "POST", body: sent.payload.json(), headers: headers()) { [weak self] r in
                guard let self = self else { return }
                if case .success = r {
                    self.lock.withLock {
                        if self.revision == sent.revision { self.state.registrationPending = false }
                        if self.state.previousToken == sent.payload.previousToken { self.state.previousToken = nil }
                        self.state.lastSentDigest = sent.digest
                        self.persistLocked()
                    }
                }
                else { self.config.logger?("One Push: kayıt gönderilemedi, yeniden denenecek") }
                self.drain(finish)
            }
        } else {
            drain(finish)
        }
    }

    private func drain(_ done: @escaping () -> Void) {
        let batch = queue.peek(config.batchSize)
        guard !batch.isEmpty else { done(); return }
        let body: [String: Any] = ["events": batch.map { e -> [String: Any] in
            var d: [String: Any] = ["type": e.kind.rawValue, "ts": ISO8601DateFormatter().string(from: e.ts),
                                    "environment": e.environment.rawValue]
            if let p = e.pushId { d["push_id"] = p }
            if let n = e.eventName { d["event_name"] = n }
            if let pr = e.params { d["params"] = pr }
            if let a = e.action { d["action"] = a }
            return d
        }]
        transport.send(path: "event", method: "POST", body: body, headers: headers()) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success:
                self.queue.commit(batch.count)
                if self.queue.count > 0 { self.drain(done) } else { done() }
            case .failure:
                self.config.logger?("One Push: \(batch.count) olay gönderilemedi, kuyrukta")
                done()
            }
        }
    }

    private func persistLocked() {
        if let d = try? JSONEncoder.onePush.encode(state) { try? d.write(to: stateURL, options: .atomic) }
    }

    // test ve teşhis
    var snapshot: State { lock.withLock { state } }
}

extension NSLock {
    func withLock<T>(_ body: () -> T) -> T { lock(); defer { unlock() }; return body() }
}
