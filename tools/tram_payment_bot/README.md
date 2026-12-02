# tram_payment_bot

Ứng dụng Android hỗ trợ đọc thông báo chuyển khoản ngân hàng cho hệ thống POS Trạm.

## Phát hành & phân phối APK (không để trong Firebase Hosting)

File `Tram_Payment_Bot.apk` (~44 MB) đã được chuyển ra khỏi `web/public/` (và `**/*.apk` đã được thêm vào `hosting.ignore` trong `firebase.json`) để không làm phình dung lượng và băng thông Firebase Hosting mỗi lần deploy web.

File APK bản dựng hiện giữ cục bộ tại `tools/tram_payment_bot/releases/Tram_Payment_Bot.apk` (không commit vào git vì `*.apk` đang được ignore).

### Cách đưa bản APK lên Firebase Storage hoặc GitHub Releases

1. **Tải lên Firebase Storage (`releases/Tram_Payment_Bot.apk`)** — `storage.rules` đã mở quyền đọc công khai cho đường dẫn `releases/{fileName}`:
   - Trên Firebase Console → **Storage** → tạo thư mục `releases` → upload `tools/tram_payment_bot/releases/Tram_Payment_Bot.apk`.
   - Đường dẫn tải mặc định được khai báo trong `web/lib/release-links.ts`:
     `https://firebasestorage.googleapis.com/v0/b/tramapp-36f53.firebasestorage.app/o/releases%2FTram_Payment_Bot.apk?alt=media`

2. **Hoặc phát hành qua GitHub Releases**:
   - Đính kèm `tools/tram_payment_bot/releases/Tram_Payment_Bot.apk` vào một GitHub Release.
   - Đặt biến môi trường `NEXT_PUBLIC_PAYMENT_BOT_APK_URL` khi build web (nếu muốn trỏ sang link GitHub Releases).
