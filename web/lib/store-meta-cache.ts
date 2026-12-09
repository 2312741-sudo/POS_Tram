// Bộ nhớ danh sách chi nhánh trên trình duyệt (xem data-context.tsx).
// ==================== BỘ NHỚ DANH SÁCH CHI NHÁNH ====================
// Lưu danh sách chi nhánh + thông tin chi nhánh (tên, giờ sang ngày…) của lần vào trước để mở web là hiện đủ chi nhánh
// ngay, không phải chờ tải xong — máy chủ trả bản mới thì thay. Bỏ chuỗi dài (ảnh logo…) cho nhẹ.
const STORE_META_CACHE_PREFIX = "tram_store_meta_v1:";

export interface StoreMetaCache {
  codes: string[];
  infos: Record<string, Record<string, unknown>>;
}

export function readStoreMetaCache(uid: string): StoreMetaCache | null {
  try {
    const raw = localStorage.getItem(STORE_META_CACHE_PREFIX + uid);
    if (!raw) return null;
    const v = JSON.parse(raw) as StoreMetaCache;
    if (!v || !Array.isArray(v.codes) || v.codes.length === 0) return null;
    return { codes: v.codes.filter((c) => typeof c === "string" && c), infos: v.infos && typeof v.infos === "object" ? v.infos : {} };
  } catch {
    return null;
  }
}

export function writeStoreMetaCache(uid: string, codes: string[], infos: Record<string, Record<string, unknown>>) {
  try {
    const picked: Record<string, Record<string, unknown>> = {};
    for (const c of codes) if (infos[c]) picked[c] = infos[c];
    const json = JSON.stringify({ codes, infos: picked }, (_k, v) => (typeof v === "string" && v.length > 2000 ? undefined : v));
    if (json.length < 300_000) localStorage.setItem(STORE_META_CACHE_PREFIX + uid, json);
  } catch {
    /* hết chỗ / chặn lưu trữ: bỏ qua, chỉ chậm hơn lần sau */
  }
}
