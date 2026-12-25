# SDK ↔ sözleşme eşlemesi (docs/ONE_PUSH_PLANI.md bölüm 4–6)

| Sözleşme | iOS | Android | Durum |
|---|---|---|---|
| `start(appKey, options)` | `OnePush.start(OnePushConfig)` | `OnePush.start(context, OnePushConfig)` | var |
| `setUserId / clearUserId` | var | var | var |
| `setUserAttribute(key, value)` | var (string) | var (string) | sayı/bool/tarih değer türleri 0.2 |
| `addTag / removeTag` | var | var | var |
| `requestPermission(softPrompt)` | var (kanca) | `requestPermission(activity)` (ön ekran uygulamada) | ön ekran arayüzü 0.2 |
| `track(event, params)` | var, 72 s atıf penceresi | var | var |
| `setConsent(granted)` | var: kapanınca DELETE register | var | var |
| `inbox.list / markRead` | yerel | yerel | sunucu kutusu 0.2 |
| `handle(remoteMessage \| userInfo)` | `handle` / `didOpen` | `handle(data)` / `didOpen` / `handleIntent` | var |
| `isOnePushMessage` | var | var | var |
| Ortam bildirimi | makbuz + DEBUG | debuggable + yükleyici | var (Android sınırı yazılı) |
| Teslim (delivered) | NSE `OnePushNotificationService.process` | yalnız servis çağrılınca (data mesajı / ön plan) | var |
| GA4 köprüsü `one_push_open` | `analyticsLogger` kancası; `OnePushFirebase.connect()` bağlar | aynı; `OnePushFirebase.connect(context)` | var |
| Sessiz push ile kaldırma tespiti | — | — | 0.2 (sunucu tarafı) |
| Kayıt gövdesi (`POST register`) | bölüm 5 alanları | bölüm 5 alanları | var |
| Token değişimi (`previous_token`) | token değişince sunucunun bildiği son token bildirilir; onaylanınca bildirilmez; yeniden açılışta unutulmaz | aynı | 0.1.1 (sunucu eski kaydı yenisiyle değiştirir) |
| Cihaz bilgisi değişimi | token aynıyken uygulama sürümü, işletim sistemi, dil ya da saat dilimi değişirse kayıt yeniden gider (son gönderilen gövdenin özeti saklanır); değişmediyse gitmez; onay kapalıyken gitmez | aynı | 0.1.2 |
| Bildirim uzantısı (iOS) | içerik tam bir kez teslim edilir; başlıktaki paket kimliği UYGULAMANINKİ; `hostAppKey` anahtarı uygulamanın Info.plist'inden okur; uzantısız görsel adresinde içerik türünden uzantı | — | 0.1.2 |
| Aksiyon düğmeleri (`data.one_dugmeler`) | uzantı düğmeleri bildirim kategorisi olarak kaydeder (aynı düğmeler için kayıtlı kategori yeniden kullanılır; başkasının kategorilerine dokunulmaz; bizimkiler 24'ü aşarsa en eskisi düşer), yazdıktan sonra kümeyi yeniden okur, sonra içeriği teslim eder; `didOpen(response)` dokunulan düğmeyi `opened` olayının `action` alanında bildirir; `link(for:)` düğmenin ya da bildirimin bağlantısını verir | 0.5.0: uygulama `drawNotifications` ile çizimi beyan eder, kayıt `capabilities: ["buttons"]` taşır; sunucu o cihaza düğmeli bildirimi YALNIZ VERİYLE gönderir (`data.one_goster = "1"`, görsel `data.one_image`, yüksek öncelik) ve `OnePush.handle` içinde çekirdek `displayer` kancasıyla `OnePushNotifications.show` çizer (kanal `one_push`, en çok 3 düğme); gövde ve her düğme başlatıcı ekranı ayrı istek koduyla açar, düğme kimliği `one_dugme` ekstra alanındadır; `handleIntent` açılışı `action` ile bildirir, `onLink`e düğmenin bağlantısını verir ve bildirimi kapatır; beyan etmeyen cihaza eski yol (sistem çizer, düğmesiz). Cihazda ölçülmedi | 0.2.0 iOS, 0.5.0 Android (sunucu: dil başına en çok 3 düğme, kimlik `d1`–`d3`) |
| Ekran bildirimi (`register.screens`: `[{key, title, link}]`) | `OnePushConfig.screens`; liste boşsa alan gövdeye yazılmaz; liste kayıt özetine girer (değişince yeniden kayıt) | aynı | 0.3.0 (sunucu: yeni ekran onay bekler; ekran başına bildiren sürümler tutulur; en çok 50 ekran) |
| Bağlantı kancası | `OnePush.onLink`; `didOpen` bağlantı varsa çağırır (onay kapalıyken de); `OnePushLink{url, screen, value, buttonId}`; `openedLink(for:)` kancasız okuma | `OnePush.onLink`; `didOpen` / `handleIntent` çağırır; `OnePushLink{url, screen, value, buttonId}`; `linkFor(data, action)` (düğmenin bağlantısı, yoksa bildiriminki) | 0.3.0 (düğme kimliği: iOS 0.2.0, Android 0.5.0) |
| Açılışın bir kez işlenmesi | gerekmez: sistem dokunuş yanıtını bir kez verir | aynı bildirimin açılışı ikinci kez gelirse (ekran döndü, uygulama Son kullanılanlar'dan yeniden açıldı: Android aynı niyeti yeniden verir) `opened` olayı, `one_push_open` kaydı ve `onLink` YENİDEN tetiklenmez; dönüşüm penceresi ilk açılıştan sayılır. Açılışı işlenmiş son 20 bildirimin kimliği durum dosyasında tutulur (yalnız cihazda; onay kapalıyken de). `handle` / `handleIntent` tekrar için de `true` döner | 0.5.0 |
| Görselin adresi | uzantı önce `data.one_image`, yoksa `fcm_options.image` alanını okur (0.5.x yalnız ilkini okuyordu; sunucu o alanı iOS'a göndermediği için görsel eklenmiyordu) | sistemin çizdiği bildirimde FCM'in `notification.image` alanı; SDK'nın çizdiği bildirimde `data.one_image` | 0.6.0 |
| Ses eki (`data.one_audio`) | uzantı dosyayı indirir ve `one_audio` kimliğiyle ekler; uzantı adresten, yoksa içerik türünden (`mp3`, `m4a`, `wav`, `aiff`); 5 MB'ı aşan dosya eklenmez ve geçici dosya silinir; ses eki varsa görsel eklenmez (iOS tek ek gösterir) | yok | 0.6.0 |
| Bildirim sesi | sistem çalar (`aps.sound`: `default`, paket içindeki dosyanın adı ya da hiç); SDK kodu yok | yalnız SDK'nın çizdiği bildirimde: `data.one_ses` = `sessiz` ya da `res/raw` kaynağının adı; her seçim kendi kanalında (`one_push_sessiz`, `one_push_ses_<ad>`), kaynak yoksa varsayılan kanal (`one_push`); biçime uymayan değer varsayılan sestir | 0.6.0 |
| Hazır ve yüklenen sesler (`GET /sounds`) | uygulama öne gelince liste alınır (en çok 12 saatte bir, onay açıkken); eksik dosya `Library/Sounds/onepush_<ad>` olarak indirilir (en çok 20 dosya, dosya başına 3 MB), listeden çıkan `onepush_` dosyası silinir; liste alınamazsa dosyalara dokunulmaz; indirme eksik kaldıysa bir sonraki açılışta yeniden denenir; adres yalnız SDK'nın konuştuğu sunucudadır | hazır sesler SDK'nın içinde (`res/raw/onepush_hazir_*`, küçültmeye karşı `onepush_keep.xml`); yüklenen ses çalınmaz (varsayılan ses); liste istenmez | 0.6.0 |
| İzleme alanları (`adjust_*` sorgu alanları) | ekran eşleşmesinden önce ayıklanır; `link.url` tam bağlantıyı taşır (atıf SDK'sına verilir) | aynı | 0.3.0 (sunucu: uygulamanın Adjust bağlantı kodu tanımlıysa ekler) |
| Uygulama açılışı (`one_app_open` track olayı) | uygulama öne gelince (`didBecomeActive`; `start` uygulama öndeyken çağrıldıysa o an) en çok `appOpenInterval`de (6 saat) bir; alan ve `push_id` taşımaz; token yokken bekler, token gelince kayıttan sonra bir kez gider; olayın zamanı açılış anı değil gönderildiği andır (sunucu sessizlik kuralında kendi alış zamanına bakar, sonuç değişmez) (bekleme durum dosyasına yazılır: token o oturumda gelmeden uygulama kapanırsa açılış kaybolmaz; onay kapatılınca bekleme düşer); onay ya da `autoAppOpen` kapalıyken gitmez; son gönderim anı durum dosyasında saklanır | ilk ekran başlayınca (ekran yaşam döngüsü dinlenir, süreç önceliğine bakılmaz: bildirim alan arka plan süreci açılış sayılmaz); `start` bir Activity ile çağrıldıysa o an; Flutter / React Native adaptörleri ekran açıkken `appOpened()` çağırır; kalan kurallar aynı | 0.4.0 (sunucu: otomasyonda hareketsizlik tetiği bu olayı izler; olayı hiç göndermemiş cihaz hedeflenmez) |
| Kampanya kimliği (`data.one_kampanya`) | `one_kampanya` okunur, `one_kampanya_id` yedek (0.1.x yalnız eski adı okuyordu; sunucu o adı hiç göndermedi) | aynı | 0.2.0 |
| Kayıt uçuştayken gelen değişiklik | kaybolmaz: cevap yalnız gönderilen hâl güncelse "bekleyen yok" yazar; uçuşta istenen flush bitince koşar | kaybolmaz (aynı kural; yürütücü sıraya koyar) | 0.1.1 |
| Olay gövdesi (`POST event`) | `{events: [...]}` parti | aynı | var |

## Köprüler

| Yüzey | Flutter (`onepush_flutter`) | React Native (`@adventure/onepush-react-native`) |
|---|---|---|
| Tüm çekirdek çağrıları | MethodChannel `com.adventure.onepush/flutter` | NativeModule `OnePushModule`, Promise |
| `isOnePushMessage` | saf Dart (natife gitmez) | saf TS |
| İzin | iOS sistem izni / Android 13 `POST_NOTIFICATIONS` | aynı; Android sonucu Activity'ye düşer |
| Durum | yazıldı, derlenmedi (Flutter SDK yok) | yazıldı, derlenmedi (RN araç zinciri yok) |
