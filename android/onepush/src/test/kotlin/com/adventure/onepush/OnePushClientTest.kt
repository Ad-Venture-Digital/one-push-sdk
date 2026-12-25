package com.adventure.onepush

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.util.concurrent.Executor

/** Sahte taşıma: çağrıları kaydeder (path, method, body, headers — gerçeğin yüzeyi). */
class FakeTransport : OnePushTransport {
    data class Call(val path: String, val method: String, val body: JSONObject, val headers: Map<String, String>)
    val calls = ArrayList<Call>()
    var failNext = 0
    /** İstek UÇUŞTAYKEN çalışır (başka iş parçacığından gelen değişikliği taklit eder); bir kez. */
    var onSend: (() -> Unit)? = null
    override fun send(path: String, method: String, body: JSONObject, headers: Map<String, String>): TransportResult {
        calls.add(Call(path, method, body, headers))
        onSend?.let { h -> onSend = null; h() }
        if (failNext > 0) { failNext--; return TransportResult.Failure(503, "HTTP 503") }
        return TransportResult.Success(JSONObject().put("ok", true))
    }
    fun paths() = calls.map { "${it.method} ${it.path}" }
    fun lastEvents(): List<JSONObject> {
        val arr = calls.last().body.getJSONArray("events")
        return List(arr.length()) { arr.getJSONObject(it) }
    }
}

class OnePushClientTest {
    private lateinit var dir: File
    private lateinit var transport: FakeTransport
    private var clock = 1_800_000_000_000L
    private val direct = Executor { it.run() }
    /** Gerçek yürütücü gibi SIRAYA koyar: uçuş sırasında istenen flush, uçuş bitince koşar. */
    private val kuyruk = ArrayDeque<Runnable>()
    private val sirali = Executor { kuyruk.addLast(it) }
    private fun bosalt() { while (kuyruk.isNotEmpty()) kuyruk.removeFirst().run() }

    @Before fun setUp() {
        dir = File(System.getProperty("java.io.tmpdir"), "onepush-test-" + System.nanoTime()).apply { mkdirs() }
        transport = FakeTransport()
    }

    private fun client(env: OnePushEnvironment = OnePushEnvironment.TEST, executor: Executor = direct,
                       appVersion: String = "1.2 (34)", locale: String = "tr_TR",
                       screens: List<OnePushScreen> = emptyList(), autoAppOpen: Boolean = true,
                       drawNotifications: Boolean = false): OnePushClient = OnePushClient(
        config = OnePushConfig(appKey = "app_abc", environment = env, attributionWindowMs = 3_600_000, screens = screens,
            autoAppOpen = autoAppOpen, appOpenIntervalMs = 6L * 3_600_000, drawNotifications = drawNotifications),
        transport = transport, storageDir = dir,
        device = DeviceInfo(appVersion, "14", "Samsung SM-S911B", locale, "Europe/Istanbul"),
        environment = env, bundleId = "com.lumvio.app", now = { clock }, executor = executor,
    )

    @Test fun payload_isareti_ve_oteki_saglayici() {
        val p = OnePushPayload.from(mapOf("one_push_id" to "p1", "one_push_turu" to "promosyon", "one_baslik" to "B"))!!
        assertEquals("p1", p.pushId); assertEquals("promosyon", p.pushType); assertEquals("B", p.title)
        assertFalse(OnePushPayload.isOnePush(mapOf("custom" to "{\"i\":\"onesignal\"}")))
        assertNull(OnePushPayload.from(mapOf("one_push_id" to " ")))
        assertNull(OnePushPayload.from(null))
    }

    @Test fun kampanya_kimligi_SUNUCUNUN_adindan_okunur_eski_ad_yedek() {
        assertEquals("kmp_1", OnePushPayload.from(mapOf("one_push_id" to "p1", "one_kampanya" to "kmp_1"))!!.campaignId)
        assertEquals("eski", OnePushPayload.from(mapOf("one_push_id" to "p1", "one_kampanya_id" to "eski"))!!.campaignId)
        assertEquals("yeni", OnePushPayload.from(mapOf("one_push_id" to "p1", "one_kampanya" to "yeni", "one_kampanya_id" to "eski"))!!.campaignId)
        assertNull(OnePushPayload.from(mapOf("one_push_id" to "p1"))!!.campaignId)
    }

    @Test fun ortam_tespiti() {
        assertEquals(OnePushEnvironment.DEBUG, EnvironmentDetector.detect(true, EnvironmentDetector.PLAY_STORE))
        assertEquals(OnePushEnvironment.TEST, EnvironmentDetector.detect(false, null))
        assertEquals(OnePushEnvironment.TEST, EnvironmentDetector.detect(false, "com.google.android.apps.nbu.files"))
        assertEquals(OnePushEnvironment.PRODUCTION, EnvironmentDetector.detect(false, EnvironmentDetector.PLAY_STORE))
        assertEquals("production", OnePushEnvironment.PRODUCTION.wire)
    }

    @Test fun kuyruk_diske_yazar_yeniden_okur() {
        val q = EventQueue(dir)
        q.append(PushEvent(EventKind.DELIVERED, "a", null, null, clock, OnePushEnvironment.PRODUCTION))
        q.append(PushEvent(EventKind.TRACK, null, "purchase", mapOf("v" to "9"), clock, OnePushEnvironment.PRODUCTION))
        val q2 = EventQueue(dir)
        assertEquals(2, q2.count); assertEquals("a", q2.peek(1)[0].pushId)
        assertEquals(mapOf("v" to "9"), q2.peek(2)[1].params)
        q2.commit(1); assertEquals(1, EventQueue(dir).count)
    }

    @Test fun token_gelmeden_kayit_gitmez_gelince_basliklarla_gider() {
        val c = client(); c.setUserId("u1")
        assertTrue(transport.calls.isEmpty())
        c.setPushToken("tok1")
        assertEquals(listOf("POST register"), transport.paths())
        val call = transport.calls[0]
        assertEquals("app_abc", call.headers["X-One-App-Key"]); assertEquals("com.lumvio.app", call.headers["X-One-Bundle-Id"])
        assertEquals("tok1", call.body.getString("token")); assertEquals("u1", call.body.getString("user_id"))
        assertEquals("test", call.body.getString("environment")); assertEquals("android", call.body.getString("platform"))
        assertTrue(call.body.getBoolean("consent")); assertFalse(c.snapshot.registrationPending)
    }

    @Test fun ozellik_ve_etiket_degisince_yeniden_kayit_ayni_deger_gondermez() {
        val c = client(); c.setPushToken("tok1")
        c.setUserAttribute("plan", "pro"); c.addTag("vip"); c.addTag("vip")
        assertEquals(3, transport.paths().count { it == "POST register" })
        assertEquals("pro", transport.calls.last().body.getJSONObject("attributes").getString("plan"))
        assertEquals("vip", transport.calls.last().body.getJSONArray("tags").getString(0))
        c.removeTag("vip"); c.setUserAttribute("plan", null)
        assertEquals(0, transport.calls.last().body.getJSONArray("tags").length())
        assertEquals(0, transport.calls.last().body.getJSONObject("attributes").length())
    }

    @Test fun kayit_dusunce_bekler_sonraki_flush_yeniden_dener() {
        transport.failNext = 1
        val c = client(); c.setPushToken("tok1")
        assertTrue(c.snapshot.registrationPending)
        c.flush()
        assertFalse(c.snapshot.registrationPending)
        assertEquals(listOf("POST register", "POST register"), transport.paths())
    }

    @Test fun bizim_olmayan_payload_dokunulmaz() {
        val c = client(); c.setPushToken("t"); val n = transport.calls.size
        assertFalse(c.handle(mapOf("custom" to "x"), opened = false))
        assertEquals(n, transport.calls.size); assertTrue(c.inboxItems().isEmpty())
    }

    @Test fun alindi_olayi_kutuya_ve_sunucuya() {
        val c = client(); c.setPushToken("t")
        assertTrue(c.handle(mapOf("one_push_id" to "p9", "one_baslik" to "Kampanya"), opened = false))
        assertEquals("POST event", transport.paths().last())
        assertEquals("t", transport.calls.last().headers["X-One-Device-Token"])
        val e = transport.lastEvents()
        assertEquals(1, e.size); assertEquals("delivered", e[0].getString("type")); assertEquals("p9", e[0].getString("push_id"))
        assertEquals("test", e[0].getString("environment"))
        assertEquals("Kampanya", c.inboxItems()[0].title); assertFalse(c.inboxItems()[0].read)
        assertEquals(0, c.queue.count)
    }

    @Test fun acilis_GA4_koprusu_ve_kutu_okundu() {
        val c = client(); c.setPushToken("t")
        var logged: Pair<String, Map<String, String>>? = null
        c.analyticsLogger = { n, p -> logged = n to p }
        val d = mapOf("one_push_id" to "p1", "one_push_turu" to "geri_kazanim", "one_kampanya_id" to "k7")
        c.handle(d, opened = false); c.handle(d, opened = true)
        assertEquals("one_push_open", logged!!.first)
        assertEquals(mapOf("push_id" to "p1", "push_turu" to "geri_kazanim", "kampanya_id" to "k7"), logged!!.second)
        assertEquals(1, c.inboxItems().size); assertTrue(c.inboxItems()[0].read)
    }

    @Test fun track_pencere_icinde_baglanir_disinda_baglanmaz() {
        val c = client(); c.setPushToken("t")
        c.handle(mapOf("one_push_id" to "p1"), opened = true)
        c.track("purchase", mapOf("value" to "199"))
        var e = transport.lastEvents()[0]
        assertEquals("track", e.getString("type")); assertEquals("p1", e.getString("push_id"))
        assertEquals("199", e.getJSONObject("params").getString("value"))
        clock += 3_600_001
        c.track("purchase")
        e = transport.lastEvents()[0]
        assertFalse(e.has("push_id"))
    }

    @Test fun onay_kapaninca_kayit_silinir_olay_gitmez() {
        val c = client(); c.setPushToken("t")
        c.setConsent(false)
        assertEquals("DELETE register", transport.paths().last()); assertEquals("t", transport.calls.last().body.getString("token"))
        val n = transport.calls.size
        assertTrue(c.handle(mapOf("one_push_id" to "p1"), opened = true)); c.track("purchase")
        assertEquals(n, transport.calls.size); assertEquals(0, c.queue.count)
        c.setConsent(true)
        assertEquals("POST register", transport.paths().last()); assertTrue(transport.calls.last().body.getBoolean("consent"))
    }

    @Test fun gonderim_dusunce_olaylar_kuyrukta_kalir_sonra_bosalir() {
        val c = client(); c.setPushToken("t")
        transport.failNext = 1
        c.handle(mapOf("one_push_id" to "p1"), opened = false)
        assertEquals(1, c.queue.count)
        c.handle(mapOf("one_push_id" to "p2"), opened = false)
        assertEquals(0, c.queue.count)
        assertEquals(listOf("p1", "p2"), transport.lastEvents().map { it.getString("push_id") })
    }

    @Test fun durum_diske_yazilir_yeniden_acilinca_durur() {
        val c = client(); c.setPushToken("t"); c.setUserId("u")
        val c2 = client()
        assertEquals("t", c2.snapshot.token); assertEquals("u", c2.snapshot.userId)
    }

    @Test fun kayit_UCUSTAYKEN_gelen_degisiklik_KAYBOLMAZ() {
        val c = client(executor = sirali)
        transport.onSend = { c.setPermission("granted") }      // cevap gelmeden değişiklik
        c.setPushToken("tok1"); bosalt()
        assertEquals(listOf("POST register", "POST register"), transport.paths())
        assertEquals("granted", transport.calls.last().body.getString("permission"))
        assertFalse(c.snapshot.registrationPending)
    }

    @Test fun token_degisince_ESKI_token_bildirilir_onaydan_sonra_bildirilmez() {
        val c = client(); c.setPushToken("tok1")
        assertFalse(transport.calls[0].body.has("previous_token"))
        c.setPushToken("tok2")
        assertEquals("tok2", transport.calls.last().body.getString("token"))
        assertEquals("tok1", transport.calls.last().body.getString("previous_token"))
        c.addTag("vip")                                         // değişim onaylandı
        assertFalse(transport.calls.last().body.has("previous_token"))
    }

    @Test fun token_degisimi_ONAYLANMADAN_yine_degisirse_sunucunun_BILDIGI_token_bildirilir() {
        val c = client(); c.setPushToken("tok1")
        transport.failNext = 2
        c.setPushToken("tok2"); c.setPushToken("tok3")          // ikisi de sunucuya ulaşmadı
        c.flush()
        assertEquals("tok3", transport.calls.last().body.getString("token"))
        assertEquals("tok1", transport.calls.last().body.getString("previous_token"))
        assertFalse(c.snapshot.registrationPending)
    }

    @Test fun token_ESKISINE_donerse_kendini_eski_token_diye_bildirmez() {
        val c = client(); c.setPushToken("tok1")
        transport.failNext = 1
        c.setPushToken("tok2"); c.setPushToken("tok1")
        assertEquals("tok1", transport.calls.last().body.getString("token"))
        assertFalse(transport.calls.last().body.has("previous_token"))
    }

    @Test fun eski_token_yeniden_acilista_UNUTULMAZ() {
        var c = client(); c.setPushToken("tok1")
        transport.failNext = 1
        c.setPushToken("tok2")                                  // düşer
        c = client(); c.flush()                                 // uygulama yeniden açıldı
        assertEquals("tok1", transport.calls.last().body.getString("previous_token"))
    }

    @Test fun token_AYNIYKEN_surum_ya_da_dil_degisirse_YENIDEN_kayit_gider_degismezse_GITMEZ() {
        var c = client(); c.setPushToken("tok1")
        assertEquals(1, transport.calls.size)
        c = client(); c.flush()                                  // yeniden açılış, hiçbir şey değişmedi
        assertEquals(1, transport.calls.size)
        c = client(appVersion = "1.3 (40)"); c.flush()           // uygulama güncellendi, token aynı
        assertEquals(2, transport.calls.size)
        assertEquals("1.3 (40)", transport.calls.last().body.getString("app_version"))
        c.flush(); c = client(appVersion = "1.3 (40)"); c.flush()
        assertEquals(2, transport.calls.size)
        c = client(appVersion = "1.3 (40)", locale = "en_US"); c.flush()
        assertEquals(3, transport.calls.size)
        assertEquals("en_US", transport.calls.last().body.getString("locale"))
    }

    @Test fun cihaz_bilgisi_degisimi_sunucuya_ULASMADIYSA_sonraki_acilista_yeniden_denenir() {
        var c = client(); c.setPushToken("tok1")
        transport.failNext = 1
        c = client(appVersion = "1.3 (40)"); c.flush()           // düşer
        c = client(appVersion = "1.3 (40)"); c.flush()
        assertEquals(3, transport.calls.size)
        c.flush(); assertEquals(3, transport.calls.size)
    }

    @Test fun ONAY_KAPALIYKEN_cihaz_bilgisi_degisse_de_kayit_GITMEZ() {
        var c = client(); c.setPushToken("tok1"); c.setConsent(false)
        val once = transport.calls.size
        c = client(appVersion = "1.3 (40)"); c.flush()
        assertEquals(once, transport.calls.size)                 // silinen kayıt geri DOĞMAZ (K7)
    }

    @Test fun token_degisimi_onaylaninca_IKINCI_kayit_URETMEZ() {
        val c = client(); c.setPushToken("tok1"); c.setPushToken("tok2")
        assertEquals(2, transport.calls.size)
        c.flush(); c.flush()
        assertEquals(2, transport.calls.size)
    }

    // ---- ekranlar ve bağlantı (0.3.0)
    private val ekranlar = listOf(OnePushScreen("home", "Ana sayfa", "app://home"), OnePushScreen("product", "Ürün", "app://urun/{deger}"),
        OnePushScreen("campaign", "Kampanya", "https://s.com/k/{deger}/detay?x=1"))

    @Test fun ekranlar_kayitla_gider_BOS_liste_alani_YAZMAZ_liste_degisince_yeniden_kayit() {
        var c = client(); c.setPushToken("t1")
        assertFalse(transport.calls.last().body.has("screens"))              // bildirmeyen uygulama paneldeki listeyi değiştirmez
        assertEquals("0.6.0", transport.calls.last().body.getString("sdk_version"))
        c = client(screens = ekranlar); c.flush()                            // uygulama güncellendi: ekran bildiriyor
        assertEquals(listOf("POST register", "POST register"), transport.paths())
        val giden = transport.calls.last().body.getJSONArray("screens")
        assertEquals(3, giden.length())
        assertEquals("product", giden.getJSONObject(1).getString("key"))
        assertEquals("Ürün", giden.getJSONObject(1).getString("title"))
        assertEquals("app://urun/{deger}", giden.getJSONObject(1).getString("link"))
        assertEquals("1.2 (34)", transport.calls.last().body.getString("app_version"))
        client(screens = ekranlar).flush()                                   // aynı liste: yeniden gitmez
        assertEquals(2, transport.calls.size)
        client(screens = ekranlar.take(2)).flush()                           // liste değişti
        assertEquals(3, transport.calls.size)
        assertEquals(2, transport.calls.last().body.getJSONArray("screens").length())
    }

    @Test fun ekran_eslesmesi_degeri_ayiklar_GUVENSIZ_degeri_ve_baska_adresi_ESLESTIRMEZ() {
        val ana = ekranlar[0]; val urun = ekranlar[1]; val kamp = ekranlar[2]
        assertEquals("", ana.valueFor("app://home"))
        assertNull(ana.valueFor("app://home/")); assertNull(ana.valueFor("APP://home"))
        assertEquals("123", urun.valueFor("app://urun/123"))
        assertEquals("a.b-c_d~9", urun.valueFor("app://urun/a.b-c_d~9"))
        assertEquals(120, urun.valueFor("app://urun/" + "x".repeat(120))!!.length)
        for (kotu in listOf("app://urun/", "app://urun/" + "x".repeat(121), "app://urun/1?x=1", "app://urun/1/2", "app://urun/1&a=b",
            "app://urun/1 2", "app://urun/ş", "app://urun/{deger}", "app://baska/1", "xyz://urun/123", "")) assertNull(kotu, urun.valueFor(kotu))
        assertEquals("yaz", kamp.valueFor("https://s.com/k/yaz/detay?x=1"))
        assertNull(kamp.valueFor("https://s.com/k/yaz/detay")); assertNull(kamp.valueFor("https://s.com/k//detay?x=1"))
        val ust = OnePushScreen("u", "Ü", "app://ab{deger}b")                 // yer tutucunun iki yanı üst üste binemez
        assertNull(ust.valueFor("app://ab")); assertNull(ust.valueFor("app://abb")); assertNull(ust.valueFor("app://abxc"))
        assertEquals("x", ust.valueFor("app://abxb"))
    }

    @Test fun izleme_alanlari_AYIKLANIR_oteki_sorgu_ve_kare_KORUNUR() {
        val iz = "adjust_t=abc123&adjust_campaign=Yaz%20%28kmp_1%29&adjust_adgroup=tr%2FB&adjust_creative=govde"
        assertEquals("app://home", OnePushLinks.stripTracking("app://home?$iz"))
        assertEquals("app://urun/1?renk=mavi#ust", OnePushLinks.stripTracking("app://urun/1?renk=mavi&$iz#ust"))
        assertEquals("https://s.com/k/yaz/detay?x=1", OnePushLinks.stripTracking("https://s.com/k/yaz/detay?x=1&$iz"))
        assertEquals("app://home", OnePushLinks.stripTracking("app://home"))
        assertEquals("app://home#adjust_t=1", OnePushLinks.stripTracking("app://home#adjust_t=1"))
        assertEquals("app://home?xadjust_t=1&deger=adjust_t", OnePushLinks.stripTracking("app://home?xadjust_t=1&deger=adjust_t"))
    }

    @Test fun baglanti_kancasi_EKRANI_degeri_ve_TAM_baglantiyi_verir_alindi_olayinda_CAGRILMAZ() {
        val c = client(screens = ekranlar); c.setPushToken("t1")
        val gelen = ArrayList<OnePushLink>()
        c.onLink = { gelen.add(it) }
        val iz = "adjust_t=abc123&adjust_campaign=K%20%28k1%29&adjust_adgroup=tr&adjust_creative=govde"
        val urun = mapOf("one_push_id" to "p1", "one_deeplink" to "app://urun/42?$iz")
        assertTrue(c.handle(urun, opened = false)); assertEquals(0, gelen.size)
        assertTrue(c.handle(urun, opened = true))
        assertEquals("product", gelen.last().screen?.key); assertEquals("42", gelen.last().value)
        assertEquals("app://urun/42?$iz", gelen.last().url)                  // atıf SDK'sına giden tam bağlantı
        c.handle(mapOf("one_push_id" to "p2", "one_deeplink" to "app://home"), opened = true)
        assertEquals("home", gelen.last().screen?.key); assertNull(gelen.last().value)
        c.handle(mapOf("one_push_id" to "p3", "one_deeplink" to "https://baska.com/x"), opened = true)
        assertNull(gelen.last().screen); assertEquals("https://baska.com/x", gelen.last().url)   // bildirilmemiş adres: bağlantı yine verilir
        assertEquals(3, gelen.size)
        assertEquals("42", c.linkFor(urun)?.value)                           // kancasız okuma aynı sonucu verir
        assertNull(c.linkFor(mapOf("x" to "y"))); assertNull(c.linkFor(mapOf("one_push_id" to "p4")))
    }

    @Test fun baglanti_kancasi_BAGLANTISIZ_bildirimde_cagrilmaz_ONAY_KAPALIYKEN_de_cagrilir() {
        var c = client(screens = ekranlar); c.setPushToken("t1")
        var sayac = 0
        c.onLink = { sayac++ }
        assertTrue(c.handle(mapOf("one_push_id" to "p1"), opened = true))
        assertTrue(c.handle(mapOf("one_push_id" to "p1", "one_deeplink" to " "), opened = true))
        assertFalse(c.handle(mapOf("baska" to "x", "one_deeplink" to "app://home"), opened = true))   // bizim değil
        assertEquals(0, sayac)
        c.setConsent(false)
        c = client(screens = ekranlar)
        val kapali = ArrayList<OnePushLink>()
        c.onLink = { kapali.add(it) }
        val once = transport.calls.size
        assertTrue(c.handle(mapOf("one_push_id" to "p2", "one_deeplink" to "app://urun/7"), opened = true))
        assertEquals("7", kapali.first().value)                               // yönlendirme bir ölçüm değildir
        assertEquals(once, transport.calls.size)                             // olay gitmez
    }

    // ---- uygulama açılışı (0.4.0)
    private fun olaySayisi() = transport.calls.count { it.path == "event" }

    @Test fun acilis_olayi_ALANSIZ_gider_ve_bir_bildirime_BAGLANMAZ() {
        val c = client(); c.setPushToken("t")
        c.handle(mapOf("one_push_id" to "p1"), opened = true)        // dönüşüm penceresi açık: track olsa p1'e bağlanırdı
        val once = transport.calls.size
        c.appOpened()
        assertEquals(once + 1, transport.calls.size)
        val e = transport.lastEvents()
        assertEquals(1, e.size)
        assertEquals("track", e[0].getString("type")); assertEquals("one_app_open", e[0].getString("event_name"))
        assertEquals("one_app_open", ONE_PUSH_APP_OPEN_EVENT)
        assertFalse(e[0].has("push_id")); assertFalse(e[0].has("params"))
        assertEquals("t", transport.calls.last().headers["X-One-Device-Token"])
        assertEquals(1, transport.calls.count { it.path == "register" })   // açılış yeniden kayıt doğurmaz
    }

    @Test fun acilis_olayi_ARALIK_dolmadan_yinelenmez_dolunca_gider_yeniden_baslatmada_HATIRLANIR() {
        val c = client(); c.setPushToken("t")
        c.appOpened()
        val ilk = transport.calls.size
        c.appOpened()
        clock += 6L * 3_600_000 - 1; c.appOpened()
        assertEquals(ilk, transport.calls.size)                      // aralık dolmadı
        val yeniden = client()                                       // süreç yeniden başladı: an diskten okunur
        yeniden.appOpened()
        assertEquals(ilk, transport.calls.size)
        clock += 1; yeniden.appOpened()
        assertEquals(ilk + 1, transport.calls.size)
        assertEquals("one_app_open", transport.lastEvents()[0].getString("event_name"))
        yeniden.appOpened()
        assertEquals(ilk + 1, transport.calls.size)                  // yeni an yazıldı
        assertEquals(1, transport.calls.count { it.path == "register" })   // an kaydı yeniden kayıt doğurmaz
    }

    @Test fun acilis_olayi_TOKEN_gelmeden_GITMEZ_gelince_KAYITTAN_SONRA_bir_kez_gider() {
        val c = client()
        c.appOpened()
        assertTrue(transport.calls.isEmpty()); assertEquals(0, c.queue.count)
        assertNull(c.snapshot.lastAppOpenAtMs)                       // gönderilmeyen açılış "gönderildi" yazılmaz
        c.setPushToken("t")
        assertEquals(listOf("POST register", "POST event"), transport.paths())
        assertEquals("one_app_open", transport.lastEvents()[0].getString("event_name"))
        clock += 7L * 3_600_000
        c.setPushToken("t2")                                         // bekleyen açılış bir kez kullanılır: arka plandaki
        assertEquals(1, olaySayisi())                                // token yenilemesi "açtı" sayılmaz
    }

    @Test fun bekleyen_acilis_YENIDEN_BASLATMADA_kaybolmaz_token_gelince_bir_kez_gider() {
        val c = client()
        c.appOpened()                                                // token yok: beklemeye alınır
        assertTrue(c.snapshot.appOpenPending); assertTrue(transport.calls.isEmpty())
        c.setConsent(true)                                           // onayı yeniden bildirmek beklemeyi düşürmez
        assertTrue(c.snapshot.appOpenPending)
        val yeniden = client()                                       // uygulama kapandı; sonraki oturumda açılış çağrısı yok (arka plan)
        assertTrue(yeniden.snapshot.appOpenPending)
        yeniden.setPushToken("t")
        assertEquals(listOf("POST register", "POST event"), transport.paths())
        assertEquals("one_app_open", transport.lastEvents()[0].getString("event_name"))
        assertFalse(yeniden.snapshot.appOpenPending)
        val ucuncu = client()                                        // gönderilen bekleme diskte kalmaz
        assertFalse(ucuncu.snapshot.appOpenPending)
        clock += 7L * 3_600_000
        ucuncu.setPushToken("t2")
        assertEquals(1, olaySayisi())
    }

    @Test fun bekleyen_acilis_ONAY_KAPANINCA_duser_sonradan_bildirilmez() {
        val c = client()
        c.appOpened()
        assertTrue(c.snapshot.appOpenPending)
        c.setConsent(false)
        assertFalse(c.snapshot.appOpenPending)
        val yeniden = client()                                       // düşen bekleme diske de yazıldı
        assertFalse(yeniden.snapshot.appOpenPending)
        yeniden.setConsent(true)
        yeniden.setPushToken("t")
        assertEquals(0, olaySayisi())
    }

    @Test fun acilis_olayi_ONAY_ya_da_AYAR_KAPALIYKEN_gitmez_ve_BEKLEMEYE_alinmaz() {
        val kapali = client(autoAppOpen = false)
        kapali.appOpened()                                           // token yok + ayar kapalı: beklemeye alınmaz
        kapali.setPushToken("t"); kapali.appOpened()
        assertEquals(listOf("POST register"), transport.paths())
        setUp()
        val c = client(); c.setPushToken("t"); c.setConsent(false)
        val once = transport.calls.size
        c.appOpened()
        assertEquals(once, transport.calls.size); assertEquals(0, c.queue.count)
        assertNull(c.snapshot.lastAppOpenAtMs)
        c.setConsent(true); c.appOpened()                            // onay açılınca sıradaki açılış gider
        assertEquals("one_app_open", transport.lastEvents()[0].getString("event_name"))
    }

    @Test fun saat_GERI_alinirsa_acilis_olayi_yine_gider() {
        val c = client(); c.setPushToken("t")
        c.appOpened()
        val ilk = transport.calls.size
        clock -= 86_400_000L; c.appOpened()
        assertEquals(ilk + 1, transport.calls.size)
    }

    // ---- aksiyon düğmeleri (0.5.0)
    private val dugmeler = """[{"id":"d1","baslik":"Dinle","hedef":"app://urun/42?adjust_t=x"},{"id":"d2","baslik":"Sonra"}]"""
    private fun dugmeli(vararg ek: Pair<String, String?>): Map<String, String?> =
        mapOf("one_push_id" to "p9", "one_baslik" to "B", "one_metin" to "M", "one_deeplink" to "app://home", "one_dugmeler" to dugmeler) + ek

    @Test fun dugmeler_AYRISTIRILIR_bozuk_alan_DUGMESIZ_yarim_satir_ATLANIR() {
        val b = OnePushButton.parse(dugmeler)
        assertEquals(listOf(OnePushButton("d1", "Dinle", "app://urun/42?adjust_t=x"), OnePushButton("d2", "Sonra", null)), b)
        assertTrue(OnePushButton.parse(null).isEmpty()); assertTrue(OnePushButton.parse("  ").isEmpty())
        assertTrue(OnePushButton.parse("{bozuk").isEmpty()); assertTrue(OnePushButton.parse("{\"id\":\"d1\"}").isEmpty())
        val yarim = OnePushButton.parse("""[{"id":"d1"},{"baslik":"x"},"dize",{"id":"d3","baslik":"Tam","hedef":" "}]""")
        assertEquals(listOf(OnePushButton("d3", "Tam", null)), yarim)             // boş bağlantı bağlantı sayılmaz
        val p = OnePushPayload.from(dugmeli())!!
        assertEquals(b, p.buttons); assertEquals(dugmeler, p.buttonsRaw)
        val duz = OnePushPayload.from(mapOf("one_push_id" to "p1"))!!
        assertTrue(duz.buttons.isEmpty()); assertNull(duz.buttonsRaw)
    }

    @Test fun goster_isareti_YALNIZ_bir_ise_ve_baglanti_DUGMENINKI_yoksa_BILDIRIMINKI() {
        assertTrue(OnePushPayload.from(dugmeli("one_goster" to "1"))!!.display)
        assertFalse(OnePushPayload.from(dugmeli())!!.display)
        assertFalse(OnePushPayload.from(dugmeli("one_goster" to "0"))!!.display)
        assertFalse(OnePushPayload.from(dugmeli("one_goster" to "true"))!!.display)
        val p = OnePushPayload.from(dugmeli())!!
        assertEquals("app://urun/42?adjust_t=x", p.linkFor("d1"))
        assertEquals("app://home", p.linkFor("d2"))                                // düğmenin bağlantısı yok: bildiriminki
        assertEquals("app://home", p.linkFor(null)); assertEquals("app://home", p.linkFor("d9"))
        assertNull(OnePushPayload.from(mapOf("one_push_id" to "p1", "one_deeplink" to " "))!!.linkFor(null))
    }

    @Test fun dokunus_niyetlerinin_istek_kodu_GOVDE_ve_HER_DUGME_icin_AYRI() {
        val p = OnePushPayload.from(dugmeli())!!
        val kodlar = listOf(p.requestCode(null), p.requestCode("d1"), p.requestCode("d2"), p.requestCode("d3"))
        assertEquals(4, kodlar.toSet().size)                                       // aynı kod: her dokunuş son düğme sayılırdı
        assertEquals(p.requestCode("d1"), OnePushPayload.from(dugmeli())!!.requestCode("d1"))   // belirlenimli
        val baska = OnePushPayload.from(dugmeli("one_push_id" to "p10"))!!
        assertTrue(baska.requestCode("d1") != p.requestCode("d1"))                 // başka bildirimin düğmesi ayrı niyet
        assertEquals("p9".hashCode(), p.notificationId)
        assertTrue(baska.notificationId != p.notificationId)
    }

    @Test fun acilis_DOKUNULAN_dugmeyi_action_olarak_bildirir_TANINMAYAN_kimligi_YAZMAZ() {
        val c = client(); c.setPushToken("t")
        assertTrue(c.handle(dugmeli(), opened = true, action = "d2"))
        val e = transport.lastEvents().single { it.getString("type") == "opened" }
        assertEquals("d2", e.getString("action")); assertEquals("p9", e.getString("push_id"))
        c.handle(dugmeli("one_push_id" to "p10"), opened = true, action = "d9")    // bildirimin düğmesi değil: gövde sayılır
        assertFalse(transport.lastEvents().single { it.getString("type") == "opened" }.has("action"))
        c.handle(dugmeli("one_push_id" to "p11"), opened = true)
        assertFalse(transport.lastEvents().single { it.getString("type") == "opened" }.has("action"))
        c.handle(dugmeli(), opened = false, action = "d1")                         // alındı olayı düğme taşımaz
        assertFalse(transport.lastEvents().single().has("action"))
    }

    @Test fun baglanti_kancasi_DUGMENIN_baglantisini_ve_kimligini_verir() {
        val c = client(screens = ekranlar); c.setPushToken("t")
        val gelen = ArrayList<OnePushLink>()
        c.onLink = { gelen.add(it) }
        c.handle(dugmeli(), opened = true, action = "d1")
        c.handle(dugmeli("one_push_id" to "p10"), opened = true, action = "d2")
        c.handle(dugmeli("one_push_id" to "p11"), opened = true)
        assertEquals(3, gelen.size)
        assertEquals("app://urun/42?adjust_t=x", gelen[0].url); assertEquals("product", gelen[0].screen?.key)
        assertEquals("42", gelen[0].value); assertEquals("d1", gelen[0].buttonId)
        assertEquals("app://home", gelen[1].url); assertEquals("d2", gelen[1].buttonId)   // bağlantısız düğme: bildirimin bağlantısı, düğmenin kimliği
        assertEquals("app://home", gelen[2].url); assertNull(gelen[2].buttonId)
        assertEquals("d1", c.linkFor(dugmeli(), "d1")?.buttonId); assertEquals("product", c.linkFor(dugmeli(), "d1")?.screen?.key)
        assertNull(c.linkFor(dugmeli())?.buttonId); assertEquals("home", c.linkFor(dugmeli())?.screen?.key)
        assertNull(c.linkFor(dugmeli(), "d9")?.buttonId)
    }

    @Test fun goster_isaretli_bildirimi_CIZEN_kanca_ALINDI_aninda_bir_kez_cagrilir() {
        val c = client(); c.setPushToken("t")
        val cizilen = ArrayList<OnePushPayload>()
        c.displayer = { cizilen.add(it) }
        assertTrue(c.handle(dugmeli("one_goster" to "1"), opened = false))
        assertEquals(1, cizilen.size); assertEquals(2, cizilen[0].buttons.size); assertEquals("B", cizilen[0].title)
        assertEquals("delivered", transport.lastEvents().single().getString("type"))   // çizim teslim kaydının yerine geçmez
        c.handle(dugmeli(), opened = false)                                        // işaretsiz: sistem gösterdi, biz çizmeyiz (çift bildirim olurdu)
        c.handle(dugmeli("one_goster" to "1"), opened = true)                      // dokunuş yeniden çizdirmez
        assertFalse(c.handle(mapOf("custom" to "x", "one_goster" to "1"), opened = false))   // bizim değil
        assertEquals(1, cizilen.size)
    }

    @Test fun goster_isaretli_bildirim_ONAY_KAPALIYKEN_de_cizilir_olay_GITMEZ_kanca_YOKSA_cokmez() {
        val c = client(); c.setPushToken("t"); c.setConsent(false)
        val once = transport.calls.size
        var sayac = 0
        c.displayer = { sayac++ }
        assertTrue(c.handle(dugmeli("one_goster" to "1"), opened = false))
        assertEquals(1, sayac)                                                     // cihaza ulaşan bildirim görünmeden kaybolmaz
        assertEquals(once, transport.calls.size); assertEquals(0, c.queue.count)
        val kancasiz = client()
        assertTrue(kancasiz.handle(dugmeli("one_goster" to "1"), opened = false))
    }

    @Test fun dugmeli_acilis_olayi_KUYRUKTA_saklanir_ve_geri_okunur() {
        val e = PushEvent(EventKind.OPENED, "p9", null, null, 1_800_000_000_000L, OnePushEnvironment.TEST, action = "d3")
        val geri = PushEvent.fromJson(JSONObject(e.toJson().toString()))
        assertEquals(e, geri)
        val duz = PushEvent(EventKind.OPENED, "p9", null, null, 1_800_000_000_000L, OnePushEnvironment.TEST)
        assertFalse(duz.toJson().has("action")); assertNull(PushEvent.fromJson(duz.toJson()).action)
    }

    @Test fun cizim_beyani_KAYITTA_yetenek_olarak_gider_KAPALIYKEN_alan_YAZILMAZ_degisince_yeniden_kayit() {
        var c = client(); c.setPushToken("t1")
        assertFalse(transport.calls.last().body.has("capabilities"))               // beyan etmeyen cihaza sunucu yalnız veriyle göndermez
        c = client(drawNotifications = true); c.flush()                            // uygulama güncellendi: çizimi beyan ediyor
        assertEquals(listOf("POST register", "POST register"), transport.paths())
        val y = transport.calls.last().body.getJSONArray("capabilities")
        assertEquals(1, y.length()); assertEquals("buttons", y.getString(0))
        c = client(drawNotifications = true); c.flush()
        assertEquals(2, transport.calls.size)                                      // değişmediyse yeniden kayıt yok
        c = client(); c.flush()                                                    // beyan geri alındı: sunucu öğrenir
        assertEquals(3, transport.calls.size); assertFalse(transport.calls.last().body.has("capabilities"))
    }

    // ---- aynı bildirimin açılışı bir kez işlenir (Android aynı niyeti yeniden verebilir)
    @Test fun ayni_bildirimin_IKINCI_acilisi_olay_gondermez_yonlendirmez_donusum_penceresini_YENILEMEZ() {
        val c = client(screens = ekranlar); c.setPushToken("t")
        val gelen = ArrayList<OnePushLink>(); val kayit = ArrayList<String>()
        c.onLink = { gelen.add(it) }; c.analyticsLogger = { ad, _ -> kayit.add(ad) }
        val d = mapOf("one_push_id" to "p1", "one_deeplink" to "app://urun/7")
        assertTrue(c.handle(d, opened = true))
        val ilk = transport.calls.size; val ilkAn = c.snapshot.lastOpenedAtMs
        clock += 60_000
        assertTrue(c.handle(d, opened = true))                                     // ekran döndü: aynı niyet yeniden geldi
        assertTrue(c.handle(d, opened = true, action = "d1"))
        assertEquals(ilk, transport.calls.size); assertEquals(0, c.queue.count)    // ikinci açılış olayı yok
        assertEquals(1, gelen.size); assertEquals(listOf("one_push_open"), kayit)  // yeniden yönlendirme ve analitik kaydı yok
        assertEquals(ilkAn, c.snapshot.lastOpenedAtMs)                             // dönüşüm penceresi ilk açılıştan sayılır
        assertTrue(c.handle(mapOf("one_push_id" to "p2", "one_deeplink" to "app://home"), opened = true))   // başka bildirim etkilenmez
        assertEquals(2, gelen.size)
        assertEquals("opened", transport.lastEvents().single().getString("type"))
        assertTrue(c.handle(d, opened = false))                                    // teslim olayı bu kapıya girmez
        assertEquals("delivered", transport.lastEvents().single().getString("type"))
    }

    @Test fun islenen_acilis_YENIDEN_BASLATMADAN_sonra_da_hatirlanir_ONAY_KAPALIYKEN_de_ve_eski_durum_dosyasi_okunur() {
        var c = client(screens = ekranlar); c.setPushToken("t")
        c.handle(mapOf("one_push_id" to "p1", "one_deeplink" to "app://home"), opened = true)
        c = client(screens = ekranlar)                                             // süreç öldü, uygulama Son kullanılanlar'dan açıldı
        var sayac = 0; c.onLink = { sayac++ }
        val once = transport.calls.size
        assertTrue(c.handle(mapOf("one_push_id" to "p1", "one_deeplink" to "app://home"), opened = true))
        assertEquals(0, sayac); assertEquals(once, transport.calls.size)
        c.setConsent(false)
        c.handle(mapOf("one_push_id" to "p5", "one_deeplink" to "app://home"), opened = true)   // onay kapalı: yönlendirir, olay göndermez
        c.handle(mapOf("one_push_id" to "p5", "one_deeplink" to "app://home"), opened = true)
        assertEquals(1, sayac)                                                     // onay kapalıyken de tekrar yönlendirmez
        c = client(screens = ekranlar); c.onLink = { sayac++ }
        c.handle(mapOf("one_push_id" to "p5", "one_deeplink" to "app://home"), opened = true)
        assertEquals(1, sayac)
        val dosya = File(dir, "onepush_state.json").takeIf { it.exists() } ?: dir.listFiles()!!.first { it.readText().contains("handled_opens") }
        val o = JSONObject(dosya.readText()); o.remove("handled_opens"); dosya.writeText(o.toString())   // 0.5.0 öncesi durum dosyası: alan yok
        c = client(screens = ekranlar); c.onLink = { sayac++ }
        assertTrue(c.snapshot.handledOpens.isEmpty())
        c.setConsent(true)
        c.handle(mapOf("one_push_id" to "p5", "one_deeplink" to "app://home"), opened = true)
        assertEquals(2, sayac)
    }

    @Test fun islenen_acilis_listesi_SINIRLIDIR_en_eski_duser_son_yirmi_HATIRLANIR() {
        val c = client(); c.setPushToken("t")
        for (i in 1..OnePushClient.HANDLED_OPENS_MAX + 1) c.handle(mapOf("one_push_id" to "p$i"), opened = true)
        assertEquals(OnePushClient.HANDLED_OPENS_MAX, c.snapshot.handledOpens.size)
        assertEquals("p2", c.snapshot.handledOpens.first()); assertEquals("p${OnePushClient.HANDLED_OPENS_MAX + 1}", c.snapshot.handledOpens.last())
        val once = transport.calls.size
        c.handle(mapOf("one_push_id" to "p2"), opened = true)                      // listede: tekrar
        c.handle(mapOf("one_push_id" to "p${OnePushClient.HANDLED_OPENS_MAX}"), opened = true)
        assertEquals(once, transport.calls.size)
        c.handle(mapOf("one_push_id" to "p1"), opened = true)                      // listeden düşmüş en eski: yeniden işlenir (sınırın bedeli)
        assertEquals(once + 1, transport.calls.size)
    }

    // ---- bildirim sesi (0.6.0)
    @Test fun ses_secimi_OKUNUR_bos_ve_bicime_uymayan_deger_VARSAYILAN_sestir() {
        fun ses(v: String?) = OnePushPayload.from(mapOf("one_push_id" to "p1", "one_ses" to v))!!.sound
        assertEquals("sessiz", ses("sessiz")); assertEquals("ding", ses(" ding ")); assertEquals("zil_2", ses("zil_2"))
        assertNull(ses(null)); assertNull(ses("")); assertNull(ses("  "))
        assertNull(ses("Ding")); assertNull(ses("ding.mp3")); assertNull(ses("../ding")); assertNull(ses("2ding"))
        assertNull(ses("a".repeat(61))); assertEquals("a".repeat(60), ses("a".repeat(60)))
        assertNull(OnePushPayload.from(mapOf("one_push_id" to "p1"))!!.sound)
        // SDK'nın içindeki hazır sesler (res/raw/onepush_hazir_*): sunucu bu adları gönderir
        for (ad in listOf("onepush_hazir_ding", "onepush_hazir_cift", "onepush_hazir_melodi", "onepush_hazir_pop", "onepush_hazir_zil")) {
            assertEquals(ad, ses(ad)); assertEquals("one_push_ses_$ad", OnePushSound.channelId(ad, true))
        }
    }

    @Test fun ses_kanali_SECIME_gore_kaynak_BULUNAMAZSA_varsayilan_kanal() {
        assertEquals("one_push", OnePushSound.channelId(null, false)); assertEquals("one_push", OnePushSound.channelId(null, true))
        assertEquals("one_push_sessiz", OnePushSound.channelId("sessiz", false)); assertEquals("one_push_sessiz", OnePushSound.channelId("sessiz", true))
        assertEquals("one_push_ses_ding", OnePushSound.channelId("ding", true))
        assertEquals("one_push", OnePushSound.channelId("ding", false))          // dosya uygulamada yok: bildirim sessiz kalmaz
        assertEquals(OnePushSound.DEFAULT_CHANNEL, "one_push"); assertEquals("sessiz", OnePushSound.SILENT)
    }

    @Test fun cizilen_bildirim_ses_secimini_TASIR_dokunus_ve_olaylar_DEGISMEZ() {
        val c = client(); c.setPushToken("t")
        val cizilen = ArrayList<OnePushPayload>(); c.displayer = { cizilen.add(it) }
        assertTrue(c.handle(mapOf("one_push_id" to "p1", "one_goster" to "1", "one_ses" to "ding", "one_baslik" to "B"), opened = false))
        assertTrue(c.handle(mapOf("one_push_id" to "p2", "one_goster" to "1", "one_baslik" to "B"), opened = false))
        assertEquals(listOf("ding", null), cizilen.map { it.sound })
        assertEquals(listOf("delivered", "delivered"), transport.calls.filter { it.path == "event" }.flatMap { c2 ->
            val a = c2.body.getJSONArray("events"); (0 until a.length()).map { a.getJSONObject(it).getString("type") } })
    }
}
