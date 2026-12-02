/**
 * Đường dẫn tải APK cho Tram Payment Bot (đã đưa khỏi `web/public/` để không tốn dung lượng/băng thông Firebase Hosting).
 * Có thể ghi đè qua biến môi trường `NEXT_PUBLIC_PAYMENT_BOT_APK_URL` (vd. GitHub Releases hoặc Firebase Storage).
 */
export const DEFAULT_PAYMENT_BOT_APK_URL =
  "https://firebasestorage.googleapis.com/v0/b/tramapp-36f53.firebasestorage.app/o/releases%2FTram_Payment_Bot.apk?alt=media";

export function resolvePaymentBotApkUrl(envUrl?: string): string {
  const clean = (envUrl ?? process.env.NEXT_PUBLIC_PAYMENT_BOT_APK_URL ?? "").trim();
  return clean || DEFAULT_PAYMENT_BOT_APK_URL;
}
