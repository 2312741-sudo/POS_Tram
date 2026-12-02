import path from "node:path";

/** Trả về true nếu `targetPath` nằm bên trong hoặc trùng với `rootDir`. */
export function isPathInsideDir(targetPath, rootDir) {
  const rel = path.relative(path.resolve(rootDir), path.resolve(targetPath));
  return rel === "" || (!rel.startsWith("..") && !path.isAbsolute(rel));
}

/** Tách chuỗi `data:image/...;base64,...` hoặc chuỗi base64 thuần thành Buffer ảnh (null nếu rỗng/lỗi). */
export function parseBase64Image(raw) {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;

  let mimeType = "image/jpeg";
  let payload = trimmed;
  const match = /^data:(image\/[a-zA-Z0-9.+-]+);base64,(.+)$/s.exec(trimmed);
  if (match) {
    mimeType = match[1].toLowerCase();
    payload = match[2].trim();
  }
  const cleanPayload = payload.replace(/\s+/g, "");
  if (!cleanPayload) return null;

  const buffer = Buffer.from(cleanPayload, "base64");
  if (!buffer || buffer.length < 12) return null;
  return { mimeType, buffer };
}

/** Chuẩn hóa tên file an toàn ASCII cho Storage object. */
export function sanitizeStorageSlug(input) {
  const ascii = String(input || "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[đĐ]/g, "d");
  const slug = ascii
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 48);
  return slug || "product";
}

/** Ghép URL tải Firebase Storage có download token (không cần auth SDK cho `/order`). */
export function buildFirebaseDownloadUrl(bucket, objectPath, token) {
  return `https://firebasestorage.googleapis.com/v0/b/${bucket}/o/${encodeURIComponent(objectPath)}?alt=media&token=${encodeURIComponent(token)}`;
}

/**
 * Lập kế hoạch chuyển ảnh cho danh sách món của 1 chi nhánh.
 * Mặc định giữ nguyên món đã có `imageUrl` (trừ khi `force: true`).
 */
export function planStoreMigration(storeCode, rawProducts, opts = {}) {
  const force = opts.force === true;
  const products = rawProducts && typeof rawProducts === "object" ? rawProducts : {};

  let totalProducts = 0;
  let withBase64 = 0;
  let alreadyMigrated = 0;
  let totalBase64Bytes = 0;
  const toMigrate = [];

  for (const [productKey, raw] of Object.entries(products)) {
    if (!raw || typeof raw !== "object") continue;
    totalProducts++;

    const rec = raw;
    const rawBase64 = typeof rec.imageBase64 === "string" ? rec.imageBase64.trim() : "";
    const existingUrl = typeof rec.imageUrl === "string" ? rec.imageUrl.trim() : "";
    if (!rawBase64) continue;

    withBase64++;
    totalBase64Bytes += Buffer.byteLength(rawBase64, "utf8");

    if (existingUrl && !force) {
      alreadyMigrated++;
      continue;
    }

    const hint = rec.code || rec.productCode || rec.name || productKey;
    toMigrate.push({
      storeCode,
      productKey,
      productName: String(rec.name || productKey),
      hint: String(hint),
      base64Length: rawBase64.length,
    });
  }

  return {
    storeCode,
    totalProducts,
    withBase64,
    alreadyMigrated,
    toMigrate,
    totalBase64Bytes,
  };
}
