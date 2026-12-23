# wintomac

Aynı monitörlere bağlı bir Mac ile bir Windows PC arasında tek tıkla geçiş: ekranlar, klavye ve mouse birlikte geçer. KVM switch gerekmez.

*One-click switching of monitors, keyboard and mouse between a Mac and a Windows PC that share the same displays. No KVM hardware needed. The UI is in Turkish.*

- **Ekranlar:** Monitöre DDC/CI ile "girişini değiştir" komutu gönderilir. LG'nin özel komutu ve paketin ilk baytını yutan USB-C→HDMI adaptörleri de desteklenir.
- **Klavye ve mouse:** Mac'e bağlı kalır, Windows modundayken yerel ağ üzerinden şifreli olarak PC'ye aktarılır.
- Mac'te menü çubuğunda, Windows'ta sistem tepsisinde durur.

## Gereksinimler

- Apple Silicon Mac, macOS 14 veya üstü, derlemek için Xcode ya da Command Line Tools
- 64 bit Windows 10/11 (derleyici Windows'un içinde gelir, kurulum gerekmez)
- İki bilgisayara da kabloyla bağlı ve DDC/CI'ı açık monitörler
- Klavye ve mouse aktarımı için iki bilgisayarın aynı ağda olması

## Kurulum

### Mac

```bash
git clone https://github.com/ercanulucandev/wintomac.git
cd wintomac
./mac/build.sh
open "mac/build/Ekran Geçişi.app"
```

### Windows

`windows` klasörünü PC'ye kopyala ve `derle.bat` dosyasına çift tıkla. Uygulama derlenir ve saatin yanında açılır. Güvenlik duvarı sorarsa yalnızca **Özel ağlar** için izin ver.

### Klavye ve mouse'u bağlama

1. Windows'ta tepsi simgesinden **Mac bağlantı bilgisi**'ne tıkla.
2. Mac'te **Klavye ve mouse → Windows'a bağla…** menüsüne çıkan adresi ve kodu yaz.
3. Mac'te **Sistem Ayarları → Gizlilik ve Güvenlik → Erişilebilirlik** altında uygulamaya izin ver. Listede yoksa **+** ile `mac/build` klasöründen ekle.

Uygulamayı yeniden derlersen macOS bu izni geçersiz sayabilir. O zaman listeden silip tekrar ekle.

## Kullanım

| İşlem | Menü | Mac klavyesinden kısayol |
|---|---|---|
| Windows'a geç | **Windows'a geç** | Control + Option + Command + W |
| Mac'e geç | **Mac'e geç** | Control + Option + Command + M |

Varsayılan girişler Windows için DisplayPort 1, Mac için HDMI 1'dir. Farklıysa menüde ekranın adının altından doğru girişi seç.

Windows modunda tuşlar PC konumlarına göre çalışır: Command → Alt, Option → Windows tuşu, sağ Command → AltGr, sağ Option → Ctrl.

### Terminalden (Mac)

```bash
APP="mac/build/Ekran Geçişi.app/Contents/MacOS/wintomac"
"$APP" --list                 # ekranlar ve şu anki girişleri
"$APP" --dry-run windows      # gönderilecek paketleri göster, gönderme
"$APP" --switch windows LG    # yalnızca adında LG geçen ekranı geçir
```

## Sınırlamalar

- Klavye ve mouse aktarımı için Mac açık ve uyanık olmalıdır.
- Aktarım Windows giriş ekranında, yönetici onayı (UAC) pencerelerinde ve yönetici olarak çalışan programlarda işlemez. Yedek bir USB klavye bulundur.
- Oyunlarda gecikme hissedilebilir, bazı hile korumaları bu yöntemi engelleyebilir.
- Mac bağlı değilken Windows uygulaması yalnızca standart DDC/CI komutunu gönderir. Bazı LG monitörler buna yanıt vermeyebilir.
- Mac tarafı Apple'ın belgelemediği `IOAVService` çağrılarını kullanır, bir macOS güncellemesiyle bozulabilir.

## Güvenlik

- Bağlantı AES-256-CBC ve HMAC-SHA256 ile korunur. Anahtarlar her bağlantıda, Windows'un rastgele ürettiği 16 karakterlik koddan türetilir.
- Kod iki bilgisayarda da kullanıcı ayarlarında düz metin olarak saklanır. Kodu bilen ve ağına erişebilen biri PC'ye tuş gönderebilir, paylaşma.
- Windows uygulaması TCP 47800 portunu dinler. Bu portu internete açma.
- Mac uygulaması tuşları yalnızca Windows modundayken yakalar. Güvenlik denetiminden geçmemiştir.

## Lisans

[MIT](LICENSE)
