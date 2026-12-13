# Zyxel Multy M1 (MT7621) için deneysel prplMesh APK'ları

[English (primary)](mt7621-experimental.md) — bu belge ek dil desteğidir; farklılık olursa İngilizce sürüm geçerlidir.

> **DENEYSEL.** Bu paketler henüz hiçbir fiziksel cihazda ve hiçbir EasyMesh
> Controller ile (Huawei dahil) doğrulanmadı. Derlemenin başarılı olması
> uyumluluğun kanıtı değildir. Firmware yazmak veya cihazı yeniden flash etmek
> gerekmez; tüm adımlar `apk` ile geri alınabilir.

Hedef: `ramips/mt7621`, `mipsel_24kc`, OpenWrt 25.12.6 (kernel 6.12, musl, APK).

## İki varyant

| Paket | İçerik | Sıkıştırılmış | Kurulu |
|---|---|---|---|
| `prplmesh-mt7621-agent-6.0.1-r12.apk` | Yalnızca Agent (`BUILD_CONTROLLER=OFF`), boyut için optimize (`-Os`, gc-sections) | ≈ 1,95 MB | ≈ 8,30 MB |
| `prplmesh-mt7621-full-6.0.1-r12.apk` | Controller + Agent | ≈ 3,56 MB | ≈ 14,63 MB |

Kesin SHA256 değerleri her CI derlemesinde (`SHA256SUMS`) ve pre-release notlarında yayınlanır.

İki paket aynı dosyaları kurduğu için birlikte kurulamaz (`apk` bunu
`prplmesh-runtime` çakışması olarak reddeder).

**Depolama uyarısı.** Agent-only paket kurulu ≈ 8,3 MB tutar; kurulu olmayan
bağımlılıklar da eklenir (özellikle `libopenssl3` ≈ 4,6 MB, `libstdcpp6`,
`libnl-route200`). Cihazda `wpad-mbedtls` olduğu için OpenSSL büyük olasılıkla
kurulu değildir. ~17,6 MB overlay ile bu **çok sınırdadır**; kurmadan önce
`df -h /overlay` ve `apk info -e libopenssl3 libstdcpp6 libnl-route200` ile bakın.

## `UPDATE` komutu ve Wi-Fi yapılandırması

prplMesh nl80211 HAL'i, Controller'dan gelen BSS/kanal ayarını hostapd
yapılandırma dosyasına yazıp hostapd'ye `UPDATE ` komutu gönderir. Stock OpenWrt
hostapd'sinde bu komut yoktur (`UNKNOWN COMMAND`), dolayısıyla değişiklik
uygulanamaz ve dosya, çalışan hostapd ile uyumsuz kalır.

Çözüm, `wpad` paketine dokunmadan HAL'de yapılır
(`patches/130-stock-hostapd-reload-config.patch`):

- Stock hostapd'de eşdeğer komut olarak `RELOAD_CONFIG` kullanılır; bu komut,
  netifd'nin ürettiği `/var/run/hostapd-phyN.conf` dosyasını yeniden okur.
- **Varsayılan olarak kapalıdır.** `prplmesh.config.apply_controller_wifi_config=0`
  iken Agent, Controller'dan gelen BSS/kanal ayarlarını **uygulamaz** (loglar) ve
  mevcut Wi-Fi'nize dokunmaz.
- `=1` yapılırsa Controller'ın SSID/şifre/kanal ayarları çalışan Wi-Fi'ye
  uygulanır (BSS kısa süreli yeniden başlayabilir). Servis yeniden başlatılmalıdır.
- Bu değişiklikler yalnızca `/var/run` altındadır: `wifi reload` veya yeniden
  başlatma, UCI'den yeniden üretir ve eski hâle döner.

Bu davranış **cihazda doğrulanmamıştır**.

## Kurulum (her Zyxel için ayrı ayrı)

1. Yedek alın ve bilgileri toplayın:

   ```sh
   sysupgrade -b /tmp/pre-prplmesh-backup.tar.gz   # bilgisayarınıza kopyalayın
   cp /etc/config/wireless /etc/config/wireless.pre-prplmesh
   cp /etc/config/network  /etc/config/network.pre-prplmesh
   df -h /overlay
   ls -l /var/run/hostapd/
   ubus list 'hostapd.*'
   uci show wireless | grep -E "=wifi-(device|iface)|\.device=|\.mode="
   ```

2. Paketi kopyalayıp kurun (cihaz internete erişebiliyorsa bağımlılıklar resmi
   depodan gelir):

   ```sh
   scp -O prplmesh-mt7621-agent-6.0.1-r12.apk root@<AP-IP>:/tmp/
   sha256sum /tmp/prplmesh-mt7621-agent-6.0.1-r12.apk    # SHA256SUMS ile karşılaştırın
   apk update
   apk add --allow-untrusted /tmp/prplmesh-mt7621-agent-6.0.1-r12.apk
   ```

   Kurulum servisi **başlatmaz**: `enabled='0'` olduğu için init betiği hiçbir
   süreç kaydetmez. `wpad`, `hostapd` ve `wpa_supplicant` değiştirilmez.

3. Arayüz adlarını cihazınıza göre ayarlayın. Varsayılanlar `phy0-ap0` /
   `phy1-ap0` ve `default_radio0` / `default_radio1` şeklindedir; 1. adımdaki
   çıktıyla karşılaştırın ve gerekirse değiştirin:

   ```sh
   uci set prplmesh.config.mandatory_interfaces='phy0-ap0,phy1-ap0'
   uci set prplmesh.radio0.hostap_iface='phy0-ap0'
   uci set prplmesh.radio0.hostap_iface_steer_vaps='phy0-ap0'
   uci set prplmesh.radio0.wireless_section='default_radio0'
   uci set prplmesh.radio0.wireless_device='radio0'
   uci set prplmesh.radio1.hostap_iface='phy1-ap0'
   uci set prplmesh.radio1.hostap_iface_steer_vaps='phy1-ap0'
   uci set prplmesh.radio1.wireless_section='default_radio1'
   uci set prplmesh.radio1.wireless_device='radio1'
   uci set prplmesh.config.bridge_iface='br-lan'
   uci set prplmesh.config.backhaul_wire_iface='wan'
   uci commit prplmesh
   ```

### Köprü ve kablolu backhaul portu (r3'te değişti)

İki ayrı seçenektir: `bridge_iface` (mesh'i taşıyan köprü, örn. `br-lan`) ve
`backhaul_wire_iface` (kablolu backhaul portu; köprünün **üyesi** olmalıdır,
Zyxel Multy M1 için `wan`). r2'de ikisi karışmıştı ve süreçler ~24 sn'de bir
yeniden başlıyordu. r3'te init betiği, port boşsa, köprüyle aynıysa veya
`/sys/class/net/<köprü>/brif/` içinde yoksa başlamayı reddeder (`logread`,
etiket `prplmesh`).

### Köprü ve kablolu backhaul portu (r3'te değişti)

İki ayrı seçenektir: `bridge_iface` (mesh'i taşıyan köprü, `br-lan`) ve
`backhaul_wire_iface` (kablolu backhaul portu; köprünün **üyesi** olmalıdır,
Zyxel Multy M1 için `wan`). r2'de ikisi karışmıştı ve fronthaul süreçleri
~24 sn'de bir yeniden başlıyordu. r3'te init betiği, port boşsa, köprüyle aynıysa
veya `/sys/class/net/<köprü>/brif/` içinde yoksa başlamayı reddeder (`logread`,
etiket `prplmesh`). r2 için yazılmış yapılandırmalar güncellenmelidir.

## Birlikte çalışabilirlik deneyleri (r4)

r3 donanım testinde backhaul çalışıyor ve 1905.1 topolojisi kararlı, ancak
controller WSC M1 mesajlarına M2 ile yanıt vermiyor. Nedeni yeniden derleme
olmadan ayırmak için `/etc/config/prplmesh` içinde birbirinden bağımsız
seçenekler eklendi. **Tüm varsayılanlar upstream davranışını korur.** Her
seferinde tek seçeneği değiştirip `/etc/init.d/prplmesh restart` çalıştırın.

- `wsc_uuid_e_mode`: `ff` (varsayılan) veya `derived` (AL MAC'ten türetilen kararlı UUID, RFC 4122 sürüm 5).
- `wsc_serial_mode`: `legacy` (varsayılan) veya `stable` (donanım seri numarası, yoksa `prplmesh-<AL MAC>`).
- `multi_ap_profile`: `2` (varsayılan), `1` (Profile 1 uyumluluk testi) veya `3`.
- `wsc_diagnostics`: `1` ise `[interop]` günlükleri (controller kimliği, profil, M1/M2); gizli anahtarlar yazılmaz.

`wsc_controller_mac_override` (r5, varsayılan boş): **tanı deneyi, doğrulanmış bir
çözüm değil.** Geçerli bir unicast MAC verilirse yalnızca WSC M1 bu adrese
gönderilir; keşfedilen controller kimliği ayrı tutulur ve diğer tüm trafik
değişmez. Sıfır, broadcast, multicast, cihazın kendi adresleri ve hatalı sözdizimi
reddedilir. M2 kaynak MAC'e göre değil, WSC kimlik doğrulamasıyla kabul edilir.

M1 MAC özniteliği AL MAC olarak kalır. Controller hedefi, yanıtın Ethernet kaynak
adresidir ve değiştirilmez. Başarılı onboarding yalnızca M2 alınıp işlendiğinde
raporlanır.

## Çalıştırma ve Controller rolü

`management_mode` ile seçilir; Controller rolü varsayılan olarak **etkin değildir**:

| Değer | Anlamı |
|---|---|
| `Multi-AP-Agent` (varsayılan) | Harici Controller'a (ör. Huawei) Agent olarak bağlanır |
| `Multi-AP-Controller` | Yalnızca Controller (yalnızca `-full` paketinde) |
| `Multi-AP-Controller-and-Agent` | Her ikisi (yalnızca `-full` paketinde) |

```sh
uci set prplmesh.config.management_mode='Multi-AP-Agent'
uci set prplmesh.config.enabled='1'
uci commit prplmesh
/etc/init.d/prplmesh start
logread -e prplmesh; ps w | grep -E '[i]eee1905|[b]eerocks'
```

Başlatma ön kontrolü başarısız olursa (hostapd soketi yok, ikili dosya yok,
geçersiz mod) servis **başlamaz** ve nedeni `logread`'e yazılır.

## Kaldırma ve geri dönüş

```sh
/etc/init.d/prplmesh stop
uci set prplmesh.config.enabled='0'; uci commit prplmesh
wifi reload                          # hostapd yapılandırmasını UCI'den yeniden üretir
apk del prplmesh-mt7621-agent        # (veya prplmesh-mt7621-full)
rm -rf /opt/prplmesh /etc/prplmesh /etc/config/prplmesh   # isteğe bağlı: kalan ayarlar
```

Wi-Fi veya ağ bozulursa:

```sh
cp /etc/config/wireless.pre-prplmesh /etc/config/wireless
cp /etc/config/network.pre-prplmesh  /etc/config/network
/etc/init.d/network restart && wifi
```

Son çare olarak `sysupgrade -r /tmp/pre-prplmesh-backup.tar.gz` ile yedek geri
yüklenir (firmware yazılmaz).

## Bilinen uyumluluk sorunları ve doğrulanamayanlar

- **Cihaz doğrulaması yok:** Zyxel Multy M1 üzerinde hiç çalıştırılmadı.
- **Huawei uyumluluğu bilinmiyor:** Huawei HG8245X6-10 firmware'inin Controller
  olarak prplMesh Agent ile (IEEE 1905.1 / Multi-AP profili, AP-autoconfiguration
  WSC/M2) uyumu doğrulanmadı.
- **Radyo/arayüz adları** `MT7915E` düzeninde (`phy0-ap0`, `phy1-ap0`) varsayıldı;
  gerçek adlar cihazda doğrulanmalıdır.
- **`RELOAD_CONFIG` yolu** (yalnızca `apply_controller_wifi_config=1`) denenmedi;
  BSS'nin yeniden başlaması, istemci kopması veya netifd ile yarışma olabilir.
  Varsayılan kapalı modda Controller'ın BSS/kanal isteği uygulanmadığı için Agent
  Controller'a "yapılandırıldı" yanıtı verebilir ama gerçek durum farklı olabilir.
- **Multi-AP hostapd seçenekleri:** Agent'ın `multi_ap=` BSS ayarları stock
  `wpad-mbedtls` derlemesinde destekleniyor mu, doğrulanmadı.
- **MIPS uyumu:** Tüm ELF'ler MIPS32r2, little-endian, o32, musl soft-float olarak
  doğrulandı (`BUILD-INFO.txt`). Hiçbir ikili çözülmemiş `__atomic`/`__sync`
  sembolü içermiyor ve `libatomic` gerektirmiyor. Çalışma zamanı hizalama ve
  atomik davranışı cihazda denenmedi.
- **Bağımlılık paketleri** (`reference-dependencies-*` artifact'ı) yalnızca
  referanstır; sistem kütüphanelerinin üzerine kurmayın.

Ek bilgi (r2 donanım testi): `radio_max_bss=0`, `Monitor: Couldn't get NL socket`
ve `multi_ap` değeri 0 uyarıları nl80211 HAL'ın yetenekleriyle ilgilidir ve
zararsızdır; `ssid`/`key_passphrase` yer tutucuları agent modunda hostapd'ye
yazılmaz.

## Fiziksel cihazda yapılması gereken testler

1. `apk add` sonrası `ps` ile prplMesh süreçlerinin **çalışmadığını** doğrulayın.
2. `enabled=1` ile başlatın; `logread` içinde hostapd soket, nl80211 ve ubus
   hatası olmadığını, Wi-Fi'nin kesintisiz sürdüğünü doğrulayın.
3. Huawei tarafında Agent'ın 1905.1 topoloji listesinde göründüğünü ve bağlantı
   türünün Ethernet olduğunu doğrulayın.
4. `apply_controller_wifi_config=0` iken SSID/şifre/kanalın **değişmediğini** doğrulayın.
5. (İsteğe bağlı) `=1` ile Controller'ın ayarının uygulanıp uygulanmadığını ve
   `wifi reload` ile eski hâle dönüldüğünü doğrulayın.
6. `free`, `df -h /overlay` ve `top` ile bellek/depolama ve CPU yükünü ölçün.
7. Yeniden başlatma sonrası servisin yalnızca `enabled=1` iken açıldığını doğrulayın.
8. Kaldırma ve geri dönüş prosedürünü deneyin.

## r6: istemci keşfi ve metrikler

r6, hostapd kontrol arayüzü (`STA-FIRST`/`STA-NEXT`) ile ajan başlamadan önce
bağlı olan istemcileri listeler, canlı bağlantı olaylarına BSS'in BSSID'sini ekler,
kanal kullanımı/gönderim süresini survey verisinden hesaplar ve desteklenmeyen
"unassociated STA" yeteneğini artık ilan etmez. Ayrıntılar ve boşluk matrisi için
[nl80211 HAL gap analysis](mt7621-nl80211-hal-gap-analysis.md) (İngilizce).
Donanımda doğrulanmadı.


## r7: pasif istemci metrikleri ve yönlendirme güvenliği

r7, bağlı istemcilerin RSSI, PHY hızı ve trafik değerlerini `NL80211_CMD_GET_STATION`
verisinden alır; IPv4 adresi gerekmez. Geçersiz veya eski ölçümler yönlendirme (roaming,
band steering) kararında kullanılmaz. Association frame'i olmayan istemciler "bilinmeyen"
yeteneklerle kaydedilir ("desteklenmiyor" sayılmaz). Eşlenmemiş istemci ölçümü sadece bu
yeteneği ilan eden ajanlardan istenir. Pasif bir ölçüm hiçbir zaman aktif ölçüm başarısı olarak
bildirilmez. Ayrıntılar: [nl80211 HAL gap analysis](mt7621-nl80211-hal-gap-analysis.md)
(İngilizce). Donanımda doğrulanmadı.

## r8: ölçüm ayrımı ve geçerlilik

r8'de başarısız bir aktif ölçüm (`rx_rssi=-127`, `rx_packets=-1`, PHY 0) artık geçerli RSSI/PHY
değerlerinin üzerine yazmaz; aktif ve pasif RSSI ayrı saklanır; otomatik yönlendirme hem mevcut
hem hedef AP için güvenilir ölçüm gerektirir; yanıtlanmayan 802.11k denemesi "desteklenmiyor"
değil "doğrulanamadı" sayılır; sık tekrarlayan HAL/ARP debug günlükleri dakikada bir ile
sınırlanır. Ayrıntılar İngilizce ana belgede ve gap analysis dosyasındadır. Donanımda doğrulanmadı.

## r9: 802.11k ölçümleri ve merkezi roaming

r9'da monitor, `BEACON-RESP-RX` yanıtını işlemeden düşürüyordu (işleyici erken dönüyordu); HAL
yanıtı ayrıştırsa da controller zaman aşımına uğruyordu. Yanıt artık bekleyen bir istekle sıkı
biçimde eşleştirilip iletiliyor: gerçek dialog token hostapd'nin `REQ_BEACON` yanıtından okunuyor
(önceden 0 sabitti), token 0 yalnızca BSSID ve kanalı eşleşen tek bir istek varsa kabul ediliyor,
geç/yinelenen/ilgisiz yanıtlar reddediliyor. hostapd'nin reddettiği ya da onaylanmayan istekler
bekleyen kayıt oluşturmuyor ve controller'a açık hata olarak bildiriliyor. Rapor alanları
little-endian çözülüyor, istekteki operating class birincil kanalın 20 MHz sınıfı oluyor. Desteklenmeyen
cross ölçümler istenmiyor ve uydurulmuyor. Donanımda doğrulanmadı.

r10 (r9 incelemesi): rapor kanalı artık istenen birincil kanalla ya da rapordaki geniş operating
class'ın merkez kanalıyla (class 128, kanal 122, birincil 116) eşleştiriliyor; token 0 yanıtı,
aynı BSS/kanal için son 10 sn içinde kapanmış önceki bir isteğin geç/yinelenen yanıtı olabileceğinden
kabul edilmiyor; başarılı beacon ölçümü (downlink RCPI) uplink RSSI'dan ayrı saklanıp hedef AP için
güvenilir ölçüm sayılıyor; genel hostapd FAIL yanıtı "802.11k desteklenmiyor" anlamına gelmiyor.

r11 (r10 incelemesi): rapordaki kanal artık istenen BSS'nin gerçek genişliğindeki bloğun merkez
kanalıyla da eşleştiriliyor (istemci 20 MHz sınıfı 121 ile 80 MHz merkez kanalı 122'yi bildiriyor,
birincil 116); genel kanal denetimi gevşetilmedi. İstek ömrü 3 sn; aynı istasyon/BSSID/kanal için yeni
istek eskisinin yerini alıyor, yinelenen geçerli yanıtlar iki kez sayılmıyor. İstemci yetenekleri
(bant genişliği, short GI, VHT/HE akış ve MCS) hostapd `STA <mac>` yanıtından okunuyor; yanıtta
olmayan alanlar (HT MCS kümesi, hızlar) bilinmiyor olarak kalıyor, uydurulmuyor.

r12: yerine geçilen istek de sonlanmış istek gibi karantinaya alınıyor; sonradan geçerli yanıt alan AP başarısız AP kümesinden çıkarılıyor (AP aynı anda hem ölçülmüş hem başarısız sayılmıyor).
