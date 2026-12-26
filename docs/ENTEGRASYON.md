# One Push entegrasyon kılavuzu

Bu kılavuz One Push'ı bir uygulamaya baştan sona kurar: uygulama tarafı (SDK) ve markanın sunucusu (işlemsel gönderim). SDK sürümü 0.4.0. English: [INTEGRATION.md](INTEGRATION.md).

Kılavuzdaki anahtarlar yer tutucudur (`<uygulama anahtarı>`). Gerçek anahtarlar One panelindeki sihirbazdan gelir ve bu depoya yazılmaz.

## Platform durumu

Neyin gerçek cihazda ölçüldüğü, neyin yalnız derlendiği:

| Platform | Durum |
|---|---|
| iOS (Swift) | Üretimde gerçek telefonda ölçüldü: kayıt, teslim (uygulama kapalıyken dahil), açılış, aksiyon düğmeleri, ekran bağlantıları, sunucudan gönderim, otomasyon. Uygulama açılışı olayı (0.4.0) gerçek cihazda henüz ölçülmedi. |
| Android (Kotlin) | Derleniyor, çekirdek testleri JVM'de geçiyor. Gerçek cihazda ölçülmedi. Paket henüz bir depoda yayınlanmadı; modül kaynak olarak eklenir. Aksiyon düğmeleri 0.5.0 ile geldi ve isteğe bağlıdır (3.6). |
| Flutter, React Native | Köprüler yazıldı, derlenmedi. |

Yeni bir kurulumda sırayı buna göre seçin: iOS bugün uçtan uca çalışıyor; Android ve köprülerde ilk kurulum aynı zamanda ilk ölçümdür.

## 1. Başlamadan önce

1. **Firebase.** Uygulama bir Firebase projesine bağlı olmalı ve FCM adresi (token) alabilmeli. iOS için APNs kimlik doğrulama anahtarı Firebase projesine yüklenmiş olmalı; Xcode'da uygulama hedefinde Push Notifications yeteneği açık olmalı.
2. **One panelinde uygulama kaydı.** Sihirbaz şunları üretir ve ister:
   - **Uygulama anahtarı.** Uygulamanın içine yazılır, gizli değildir.
   - **Sunucu anahtarı.** Yalnız markanın sunucusunda durur, gizlidir. Panel onu bir kez gösterir; kaybolursa panelden yenisi üretilir ve eskisi geçersiz olur.
   - **Firebase servis hesabı dosyası.** Panele yüklenir; panel gönderim yetkisini Firebase'e deneme isteğiyle doğrular.
   - **Paket adı / bundle id.** Sihirbaza yazılan değer uygulamanınkiyle birebir aynı olmalı. Farklıysa sunucu SDK isteklerini `403 paket_uyusmuyor` ile reddeder.
3. **Asgari sürümler.** iOS 15, Android 8 (API 26).

One Push başka bir bildirim sağlayıcısıyla (ör. OneSignal) yan yana çalışır. SDK bildirim delegesini ve mesaj servisini ele geçirmez; uygulama kendi işleyicisinden iki satır çağırır. One Push bildirimi `one_push_id` alanı taşır; taşımayan bildirime SDK dokunmaz.

## 2. iOS

### 2.1 Paketi ekleyin

Xcode > File > Add Package Dependencies: `https://github.com/Ad-Venture-Digital/one-push-sdk`

- `OnePush`: çekirdek. Uygulama hedefine ve (2.6'daki) bildirim uzantısı hedefine eklenir.
- `OnePushFirebase`: uygulamada Firebase varsa. Yalnız uygulama hedefine eklenir.

### 2.2 Anahtarı Info.plist'e yazın

Uygulamanın `Info.plist` dosyasına `OnePushAppKey` adıyla uygulama anahtarını ekleyin. Bildirim uzantısı anahtarı aynı yerden okur; anahtar tek yerde durur.

### 2.3 SDK'yı başlatın

`application(_:didFinishLaunchingWithOptions:)` içinde, `FirebaseApp.configure()` çağrısından sonra:

```swift
import OnePush
import OnePushFirebase

guard let key = Bundle.main.object(forInfoDictionaryKey: "OnePushAppKey") as? String, !key.isEmpty else { return true }
OnePush.start(OnePushConfig(appKey: key, screens: [
    OnePushScreen(key: "home", title: "Ana sayfa", link: "uygulamam://home"),
    OnePushScreen(key: "product", title: "Ürün sayfası", link: "uygulamam://product/{deger}"),
]))
OnePushFirebase.connect()
```

`OnePushFirebase.connect()` FCM adresini okur, yenilenmesini dinler ve SDK'ya verir. Firebase'in mesaj delegesine ve bildirim delegesine dokunmaz.

Firebase adaptörünü kullanmıyorsanız adresi kendiniz verin:

```swift
func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
    if let token = fcmToken { OnePush.setPushToken(token) }
}
```

Uygulamada bildirim delegesini saran başka bir SDK varsa APNs adresini Firebase'e açıkça verin; sıraya güvenmeyin:

```swift
func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Messaging.messaging().apnsToken = deviceToken
}
```

### 2.4 Bildirim delegesi

Uygulamanın `UNUserNotificationCenterDelegate` uygulamasına iki çağrı eklenir:

```swift
func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    if OnePush.handle(notification.request.content.userInfo) {   // bizim: teslim kaydedilir
        done([.banner, .list, .sound, .badge]); return
    }
    done([.banner, .list, .sound, .badge])                       // bizim değil: uygulamanın kendi kararı
}

func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                            withCompletionHandler done: @escaping () -> Void) {
    OnePush.didOpen(response)   // açılışı ve dokunulan düğmeyi bildirir; bağlantı varsa onLink kancasını çağırır
    done()
}
```

Uygulamada başka sağlayıcı yoksa delegeyi SDK'ya bırakabilirsiniz: `OnePushFirebase.installNotificationDelegate()`.

**OneSignal 3.x ile yan yana** (3.9.1 ile ölçüldü): kendi delegenizi `OneSignal.initWithLaunchOptions` çağrısından **önce** kurun; OneSignal onu sarar. OneSignal kendi bildiriminde delegenizi çağırdıktan sonra tamamlanma bloğunu kendisi çağırır. Bu yüzden `willPresent` içinde OneSignal bildiriminde (`userInfo["custom"] != nil`) bloğu **çağırmayın**; `didReceive` içinde her zaman çağırın.

### 2.5 Bildirim izni

İzni SDK ile isteyebilirsiniz:

```swift
OnePush.requestPermission(completion: { granted in /* … */ })
```

İzni kendi kodunuzla istiyorsanız, isteğin tamamlanma bloğunda `OnePush.refreshPermissionStatus()` çağırın. Sistem izin sorusunun kapanması uygulamanın öne gelmesi sayılmaz (iOS 27'de ölçüldü); bu çağrı olmazsa izin cevabı sunucuya ancak bir sonraki öne gelişte ulaşır.

### 2.6 Bildirim uzantısı

Uzantı üç şey için gerekir: uygulama kapalıyken teslim bilgisi, bildirimde görsel, aksiyon düğmeleri. Uzantı yoksa bildirim yine gelir; teslim yalnız uygulama öndeyken ölçülür, görsel ve düğme gösterilmez.

1. Xcode > File > New > Target > Notification Service Extension.
2. Uzantı hedefine `OnePush` ürününü ekleyin (Frameworks and Libraries).
3. Uzantının `NotificationService.swift` dosyası:

```swift
import UserNotifications
import OnePush

final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        original = request.content
        guard let key = OnePushNotificationService.hostAppKey else {
            contentHandler(request.content); return              // anahtar yok: SDK devrede değil
        }
        if OnePushNotificationService.process(request, appKey: key, contentHandler: contentHandler) {
            return                                               // bizim: SDK içeriği tam bir kez teslim eder
        }
        contentHandler(request.content)                          // bizim değil: öteki sağlayıcıya devredin ya da olduğu gibi geçirin
    }

    override func serviceExtensionTimeWillExpire() {
        if let handler = contentHandler, let content = original { handler(content) }
    }
}
```

Bir uygulamada tek bildirim uzantısı olur. Öteki sağlayıcının da uzantısı varsa aynı sınıfta zincirleyin: `process` `false` dönerse isteği ötekinin sınıfına verin.

### 2.7 Ekranlar ve bağlantılar

Bildirimin açabileceği ekranlar 2.3'teki `screens` listesiyle bildirilir. Liste kayıtla birlikte panele gider; panelde ekip ekranları onaylar ve kampanyada bağlantı elle yazılmaz, onaylı ekranlardan seçilir.

- `link` uygulamanın kendi adresidir (URL şeması ya da uygulamanın evrensel bağlantısı).
- Bir tane `{deger}` yer tutucusu taşıyabilir. Değeri gönderen verir (ör. ürün kimliği); değer yalnız harf, rakam ve `. _ ~ -` karakterlerinden oluşur, en çok 120 karakterdir.
- En çok 50 ekran bildirilir.

Dokunuşlar tek yerde yönlendirilir:

```swift
OnePush.onLink { link in
    // link.screen?.key == "product", link.value == "12345", link.url tam bağlantı
    Router.open(screen: link.screen?.key, value: link.value)
}
```

SDK bağlantıyı kendisi açmaz. Uygulama bildirimle soğuk açıldığında kanca arayüz hazır olmadan çağrılabilir; hedefi bekletip arayüz göründüğünde uygulayın.

Panelde uygulamanın Adjust bağlantı kodu tanımlıysa bağlantılar `adjust_t`, `adjust_campaign`, `adjust_adgroup`, `adjust_creative` alanlarıyla gelir. `link.url` değerini Adjust SDK'sına verin (v4: `Adjust.appWillOpen(link.url)`, v5: `Adjust.processDeeplink`). Ekran eşleşmesi bu alanları yok sayar.

### 2.8 Kullanıcı kimliği, özellikler, etiketler

```swift
OnePush.setUserId("u-12345")                 // çıkışta: OnePush.clearUserId()
OnePush.setUserAttribute("sehir", "izmir")   // nil değer özelliği siler
OnePush.addTag("vip")                        // OnePush.removeTag("vip")
```

- **Kullanıcı kimliği** sunucudan tek kullanıcıya gönderimin adresidir (bölüm 6). Sunucunuzun bildiği kimlikle aynı değeri verin. E-posta ya da telefon numarası gibi kişisel bir değer vermeyin; iç kimliğiniz yoksa bir kimliğin özetini (ör. SHA-256) kullanın ve sunucuda aynı özeti hesaplayın.
- **Özellikler** tek değerli metinlerdir. Panelde hedefleme süzgeci ve metinde kişiselleştirme (`{ad|yedek}`) için kullanılır.
- **Etiketler** çok değerlidir; panelde ve / veya / değil ile süzülür.

Özelliklere ve etiketlere hassas veri (kimlik numarası, sağlık bilgisi, e-posta, telefon) yazmayın.

### 2.9 Olaylar

```swift
OnePush.track("add_to_cart", ["urun": "Mavi ceket", "tutar": "499.90"])
```

Olaylar iki işe yarar:

- **Dönüşüm.** Kullanıcı bir bildirimi açtıktan sonraki 72 saat içinde gönderilen olay o bildirime bağlanır.
- **Otomasyon.** Paneldeki kurallar olay adıyla tetiklenir (bölüm 7).

Alan değerleri metindir. Sayısal koşul yazılacak alanı ondalık ayracı nokta olacak şekilde gönderin (`"499.90"`). Olay adlarını değiştirmeyin; ad değişirse o ada bağlı kural tetiklenmez.

Uygulama öne geldiğinde SDK `one_app_open` olayını kendiliğinden gönderir (en çok altı saatte bir). Kod gerekmez. Kapatmak için `OnePushConfig(appKey:, autoAppOpen: false)`; panel o zaman bu uygulamada "N gündür açmayan" kullanıcıyı hedefleyemez.

### 2.10 Onay (KVKK)

```swift
OnePush.setConsent(false)   // kayıt sunucudan silinir, olay gönderilmez
OnePush.setConsent(true)    // cihaz yeniden kaydolur
```

Varsayılan açıktır. Uygulamanızda ayrı bir pazarlama izni varsa SDK'yı o izne bağlayın.

### 2.11 Bildirim kutusu

Alınan One Push bildirimleri cihazda saklanır:

```swift
let items = OnePush.inbox            // [InboxItem]: pushId, title, body, deepLink, receivedAt, read
OnePush.markInboxRead(items[0].pushId)
```

Kutu yereldir; cihazlar arasında eşitlenmez.

## 3. Android

**Durum:** derleniyor, gerçek cihazda ölçülmedi.

### 3.1 Modülü ekleyin

Paket henüz bir depoda yayınlanmadı. Bu depoyu projenize alın (ör. git alt modülü) ve modülleri dahil edin:

```kotlin
// settings.gradle.kts
include(":onepush", ":onepush-firebase")
project(":onepush").projectDir = file("one-push-sdk/android/onepush")
project(":onepush-firebase").projectDir = file("one-push-sdk/android/onepush-firebase")

// app/build.gradle.kts
dependencies {
    implementation(project(":onepush"))
    implementation(project(":onepush-firebase"))   // uygulamada Firebase varsa
}
```

### 3.2 Başlatın

`Application.onCreate` içinde:

```kotlin
OnePush.start(this, OnePushConfig(appKey = "<uygulama anahtarı>", screens = listOf(
    OnePushScreen("home", "Ana sayfa", "uygulamam://home"),
    OnePushScreen("product", "Ürün sayfası", "uygulamam://product/{deger}"),
)))
OnePushFirebase.connect(this)   // FCM adresini ve Analytics uygulama örneği kimliğini okur
```

### 3.3 Mesaj servisi

Uygulamanın mevcut `FirebaseMessagingService` sınıfına:

```kotlin
override fun onNewToken(token: String) { OnePush.setPushToken(token) /* öteki sağlayıcı */ }
override fun onMessageReceived(message: RemoteMessage) {
    if (OnePush.handle(message.data)) return   // bizim: teslim kaydedilir
    /* öteki sağlayıcı */
}
```

Uygulamada başka sağlayıcı yoksa kendi servisiniz yerine `OnePushMessagingService` sınıfını manifeste ekleyebilirsiniz:

```xml
<service android:name="com.adventure.onepush.firebase.OnePushMessagingService" android:exported="false">
    <intent-filter><action android:name="com.google.firebase.MESSAGING_EVENT"/></intent-filter>
</service>
```

### 3.4 Açılış ve bağlantı

Başlatıcı (ve bağlantıyı karşılayan) Activity'de:

```kotlin
override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    OnePush.handleIntent(intent)   // açılışı bildirir; bağlantı varsa onLink kancasını çağırır
}
override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); OnePush.handleIntent(intent) }

OnePush.onLink { link -> /* link.screen?.key, link.value, link.url */ }
```

### 3.5 İzin ve öteki çağrılar

```kotlin
OnePush.requestPermission(activity)          // Android 13+: POST_NOTIFICATIONS
OnePush.refreshPermissionStatus(context)     // izin sonucu geldikten sonra
OnePush.setUserId("u-12345")
OnePush.setUserAttribute("sehir", "izmir")
OnePush.addTag("vip")
OnePush.track("add_to_cart", mapOf("tutar" to "499.90"))
OnePush.setConsent(false)
```

Kurallar iOS ile aynıdır (2.8–2.11). Farklar: aksiyon düğmeleri ayrıca açılır (3.6); teslim bilgisi yalnız mesaj servisi çağrıldığında gelir; Play dahili test sürümü mağaza sürümünden ayırt edilemez, o cihazları panelde test cihazı olarak adlandırın.

### 3.6 Aksiyon düğmeleri (isteğe bağlı)

Android, `notification` yüküyle gelen bildirimi kendisi gösterir ve ona düğme ekleyemez. Bu yüzden düğmeli bildirimi sunucu yalnız veriyle gönderir ve bildirimi düğmeleri ve görseliyle SDK çizer. Bu yol, uygulamanız bunu açıkça bildirirse açılır:

```kotlin
OnePush.start(this, OnePushConfig(
    appKey = "<uygulama anahtarı>",
    drawNotifications = true,                 // düğmeli bildirimi SDK çizer
    smallIcon = R.drawable.ic_notification,   // tek renkli simge; verilmezse uygulamanın simgesi
))
```

Açmadan önce iki şeyin doğru olduğundan emin olun:

1. `OnePush.start(...)` `Application.onCreate` içinde çağrılıyor. Mesaj, hiçbir ekran açık değilken uygulama sürecini arka planda uyandırabilir.
2. Gelen her mesaj SDK'ya ulaşıyor: `OnePushMessagingService` kullanıyorsunuz ya da kendi servisiniz her mesajda `OnePush.handle(message.data)` çağırıyor (3.3).

Bu iki şart sağlanmadan açarsanız düğmeli bildirim arka planda hiç görünmez. Açmayan uygulamaya bildirim eskisi gibi, düğmesiz gelir. Düğmesiz bildirimler bu ayardan etkilenmez.

Dokunuş için yeni kod gerekmez: gövde ve her düğme başlatıcı ekranınızı açar, 3.4'teki `OnePush.handleIntent(intent)` çağrısı dokunulan düğmeyi bildirir ve `onLink` kancasını düğmenin bağlantısıyla çağırır. Hangi düğme olduğu `link.buttonId` alanındadır; düğmenin kendi bağlantısı yoksa bildirimin bağlantısı gelir.

Gerçek Android cihazda henüz ölçülmedi.

## 4. Flutter ve React Native

**Durum:** köprüler yazıldı, derlenmedi. Kurulum notları: [Flutter](../flutter/onepush_flutter/README.md), [React Native](../react-native/onepush-react-native/README.md). Köprüler yerel çekirdekleri çağırır; iOS'ta bildirim uzantısı (2.6) yine yerel hedef olarak eklenir.

## 5. Kurulumu doğrulama

Sihirbazın "cihazla doğrula" adımı üç şeyi sırayla ölçer:

1. **Cihaz görüldü.** Uygulamayı test cihazında açın; cihaz panelde belirir.
2. **Test bildirimi teslim edildi.** Panelden test bildirimi gönderin.
3. **Açılış geldi.** Bildirime dokunun.

Üçü yeşil olmadan uygulama ilk kademeye alınmaz. Ek olarak şunları deneyin:

- Uygulama tamamen kapalıyken bildirim gönderin; teslim bilgisi geliyorsa bildirim uzantısı çalışıyor.
- Öteki sağlayıcıdan da bir bildirim gönderin; iki sağlayıcının birbirini bozmadığını görün.
- Bağlantılı bir bildirime dokunun; `onLink` doğru ekranı açıyor mu.

**Ortam.** SDK derleme ortamını kendisi bildirir: `debug`, `test` (TestFlight) ya da `production`. Panelde her gönderim bir hedef ortam seçer; test gönderimi üretim kitlesine gitmez. TestFlight ile kurulan cihaz **test** ortamındadır.

## 6. Sunucudan gönderim

Markanın sunucusu tek kullanıcıya bildirim gönderir (sipariş durumu, sepet hatırlatma, fiyat düşüşü). Onay akışından geçmez.

**Ön koşul:** uygulama Kademe 3'te olmalı. Daha düşük kademede istek yalnız panelde adlandırılmış test cihazına gider; üretim cihazı için `409 kademe` döner.

### 6.1 İstek

```bash
curl -X POST https://one.adventuredigital.com/push/v1/send \
  -H "X-One-App-Key: <uygulama anahtarı>" \
  -H "Authorization: Bearer <sunucu anahtarı>" \
  -H "Content-Type: application/json" \
  -d '{
    "user_id": "u-12345",
    "label": "order_shipped",
    "content": {"tr": {"title": "Siparişin yola çıktı", "body": "{urun|Siparişin} kargoya verildi"}},
    "variables": {"urun": "Mavi ceket"},
    "screen": {"key": "order", "value": "98765"},
    "request_id": "order-98765-shipped"
  }'
```

| Alan | Kural |
|---|---|
| `user_id` ya da `token` | Yalnız biri. `user_id`, uygulamanın `OnePush.setUserId` ile verdiği değerdir; kullanıcının o ortamdaki izinli cihazlarına gider (en çok 10, en yeni önce). |
| `label` | Zorunlu. Gönderimin türü; raporda kırılım olur. Harf, rakam, alt çizgi, tire; en çok 40 karakter. |
| `content` | Zorunlu. `{dil: {title, body, image}}`. Başlık en çok 120, metin en çok 400 karakter. Abonenin diline uyan içerik seçilir. |
| `default_language` | Birden çok dil varsa zorunlu. |
| `variables` | `{ad: değer}`, en çok 20. Metindeki `{ad}` ya da `{ad\|yedek}` alanlarına yazılır. Değer verilmeyen alan abonenin SDK özelliğinden dolar; o da yoksa yedek metin kullanılır. Değer verilmeyen alan yedek taşımıyorsa istek `400` döner. |
| `screen` ya da `link` | Yalnız biri. `screen`: `{key, value}`, panelde onaylı ekranın anahtarı. `link`: tam adres. |
| `ttl_hours` | İsteğe bağlı, 1–672. Bildirim bu süre içinde ulaşmadıysa gösterilmez. |
| `environment` | `production` (varsayılan) ya da `test`. TestFlight ve debug cihazlar `test` ortamındadır. |
| `request_id` | İsteğe bağlı, en çok 64 karakter (harf, rakam, `. _ : -`). Aynı değerle gelen ikinci istek gönderilmez. Yeniden denemelerde aynı değeri kullanın. |

Gövdede bu tablodaki alanların dışında alan olamaz (`400`).

### 6.2 Cevap

```json
{"ok": true, "gonderilen": 1, "tekrar": 0,
 "sonuclar": [{"push_id": "…", "platform": "ios", "sinif": "ok"}]}
```

`sinif` değerleri: `ok` (Firebase kabul etti), `token_gecersiz` (cihaz kaydı düştü), `izin_yok` (servis hesabının gönderim yetkisi yok), `hata`.

| HTTP | `kod` | Anlamı |
|---|---|---|
| 200 | | En az bir cihaza gönderildi ya da istek daha önce gönderilmişti (`tekrar`). |
| 400 | `gecersiz` | Gövde kurala uymuyor; `hata` alanı sebebi yazar. |
| 401 | `app_key_yok`, `sunucu_anahtari_yok` | Başlık eksik. |
| 403 | `app_key_gecersiz`, `sunucu_anahtari_gecersiz` | Anahtar tanınmadı. |
| 404 | `alici_yok` | Kullanıcının o ortamda bildirim izni olan kayıtlı cihazı yok. |
| 409 | `kademe` | Uygulama Kademe 3'te değil ve alıcı adlandırılmış test cihazı değil. |
| 429 | `hiz_siniri` | Uygulama başına dakikada 600 mesaj sınırı aşıldı. Bir dakika sonra yeniden deneyin. |
| 502 | | Hiçbir cihaza gönderilemedi; `sonuclar` her cihazın sebebini taşır. |

### 6.3 Toplu istek

`POST /push/v1/send-batch`, aynı başlıklar. Tek istekte en çok 100 mesaj:

```json
{
  "defaults": {"label": "price_drop", "content": {"tr": {"title": "Fiyat düştü", "body": "{urun|Ürün} indirimde"}}},
  "messages": [
    {"user_id": "u-1", "variables": {"urun": "Ayakkabı"}, "request_id": "pd-1"},
    {"user_id": "u-2"}
  ]
}
```

- `defaults` ortak alanlardır. Mesajın kendi alanı ortak alanı ezer, `variables` birleşir. `user_id`, `token` ve `request_id` ortak yazılamaz.
- Her mesaj kendi sonucuyla döner (`sonuclar[i].index`, `http`, tekil cevabın alanları). Bir mesajın hatası ötekileri durdurmaz.
- Her mesaj hız sınırına ayrı sayılır. Sınır dolunca kalan mesajlar gönderilmez ve `429 hiz_siniri` koduyla döner.
- HTTP kodu: en az bir mesaj kabul edildiyse 200, hiçbiri edilmediyse 422, gövde yapısı bozuksa 400.
- Gönderim eşzamanlıdır: cevap, mesajlar Firebase'e verildikten sonra döner.

## 7. Otomasyon için olaylar

Panelde kurulan otomasyon kuralları uygulamanın `track` ile gönderdiği olayları izler. Uygulama tarafında yapılacak tek iş olayları doğru adla ve alanlarla göndermektir.

| Kural türü | Uygulamadan beklenen |
|---|---|
| Olay gelince gönder (ör. sepete ekledi, 60 dakikada satın almadı) | Tetik olayı ve iptal olayı (`add_to_cart`, `purchase`) |
| Olayın alanına koşul (ör. tutar en az 500) | Alanın olayda bulunması ve sayının nokta ondalıkla yazılması |
| Metne olayın alanını yazma (ör. ürün adı) | Alanın olayda bulunması |
| Ürün ekranını olayın alanıyla açma | Alan değerinin ekran değeri kurallarına uyması (2.7) |
| Olay N gündür gelmeyince gönder | Olayın düzenli gönderilmesi. "Uygulamayı açmadı" kuralı için `one_app_open` (SDK 0.4.0 kendiliğinden gönderir) |

Olay sözlüğünüzü (adlar ve alanlar) bir yerde yazılı tutun ve panel ekibiyle paylaşın.

## 8. SDK'nın gönderdiği veri

**Kayıtta:** FCM adresi, platform, dil, saat dilimi, uygulama sürümü, işletim sistemi sürümü, cihaz modeli, derleme ortamı, onay durumu, bildirim izni durumu, SDK sürümü, bildirilen ekran listesi. Verildiyse: kullanıcı kimliği, özellikler, etiketler, Firebase Analytics uygulama örneği kimliği.

**Olaylarda:** olay türü (teslim, açılış, kapatma, `track`), bildirim kimliği, olay adı ve alanları, zaman, ortam, dokunulan düğme.

SDK reklam kimliği (IDFA / GAID), konum, kişi listesi ya da uygulamanın başka verisini okumaz. Saklama süresi ve veri işleme koşulları sözleşmenin veri ekinde yer alır.

## 9. Sorun giderme

| Belirti | Bakılacak yer |
|---|---|
| Cihaz panelde görünmüyor | FCM adresi geliyor mu (Firebase'de APNs anahtarı, Push Notifications yeteneği). Uygulama anahtarı doğru mu. Paket adı sihirbazdakiyle aynı mı (`403 paket_uyusmuyor`). |
| Bildirim geliyor, teslim bilgisi gelmiyor (iOS) | Bildirim uzantısı kurulu mu, uzantı hedefi `OnePush` ürününe bağlı mı, `OnePushAppKey` uygulamanın Info.plist'inde mi. |
| Görsel ya da düğme görünmüyor (iOS) | Aynı: bildirim uzantısı. |
| Düğme görünmüyor (Android) | `drawNotifications = true` verildi mi ve uygulamanın o sürümü cihazda mı (kayıt bu bilgiyi taşır). SDK 0.5.0 ya da üstü mü. |
| Düğmeli bildirim uygulama kapalıyken hiç gelmiyor (Android) | `OnePush.start` `Application.onCreate` içinde mi; mesaj servisi her mesajı `OnePush.handle` çağrısına veriyor mu (3.6). |
| İzin cevabı panele geç düşüyor | İzin isteğinin tamamlanma bloğunda `OnePush.refreshPermissionStatus()` çağrılıyor mu. |
| Ekran kampanyada seçilemiyor | Ekran panelde onay bekliyor olabilir. Uygulamanın o sürümü ekranı bildiriyor mu. |
| Bağlantıya dokununca ekran açılmıyor | `onLink` kancası `start` çağrısından sonra kuruldu mu. Soğuk açılışta hedef bekletiliyor mu. |
| Sunucudan gönderim `404 alici_yok` | Uygulama `setUserId` ile aynı değeri verdi mi. Cihaz TestFlight ile kuruluysa istekte `"environment": "test"` var mı. Kullanıcı bildirim iznini kapatmış olabilir. |
| Sunucudan gönderim `409 kademe` | Uygulama Kademe 3'te değil; alıcı cihazı panelde test cihazı olarak adlandırın. |
| Otomasyon kuralı hiç tetiklenmiyor | Olay adı kuraldakiyle birebir aynı mı. Koşul yazılan alan olayda var mı (kuralın ayrıntısı "koşul ölçülemedi" sayısını gösterir). |
