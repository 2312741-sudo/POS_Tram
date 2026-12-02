import { httpsCallable } from "firebase/functions";
import { getDownloadURL, ref as storageRef, uploadBytes } from "firebase/storage";
import { auth, functions, storage } from "./firebase";

const DEFAULT_MAX_DIM = 800;
const DEFAULT_TARGET_MAX_BYTES = 80 * 1024;

export interface ProductImageLike {
  imageUrl?: string | null;
  imageBase64?: string | null;
}

/** Ưu tiên `imageUrl` (Firebase Storage), dự phòng về `imageBase64` khi món chưa chuyển ảnh. */
export function resolveProductImageSrc(p: ProductImageLike | null | undefined): string {
  const url = String(p?.imageUrl ?? "").trim();
  if (url) return url;
  return String(p?.imageBase64 ?? "").trim();
}

/** Tính kích thước mới giữ nguyên tỉ lệ, cạnh dài nhất không vượt quá `maxDim`. */
export function computeScaledDimensions(
  width: number,
  height: number,
  maxDim = DEFAULT_MAX_DIM,
): { width: number; height: number } {
  const w = Math.max(1, Math.round(width));
  const h = Math.max(1, Math.round(height));
  if (w <= maxDim && h <= maxDim) return { width: w, height: h };
  if (w >= h) {
    return { width: maxDim, height: Math.max(1, Math.round((h * maxDim) / w)) };
  }
  return { width: Math.max(1, Math.round((w * maxDim) / h)), height: maxDim };
}

/** Tạo đường dẫn lưu trữ chuẩn trên Firebase Storage: `stores/{storeCode}/products/{slug}_{ts}.{ext}`. */
export function buildProductStoragePath(
  storeCode: string,
  productHint: string,
  nowMs = Date.now(),
  ext = "webp",
): string {
  const cleanStore = (storeCode || "").trim().replace(/[^A-Za-z0-9_-]/g, "_") || "TRAM01";
  const slug = (productHint || "")
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 40) || "product";
  const cleanExt = ext.replace(/[^a-z0-9]/gi, "").toLowerCase() || "jpg";
  return `stores/${cleanStore}/products/${slug}_${nowMs}.${cleanExt}`;
}

function canvasToBlob(canvas: HTMLCanvasElement, mime: string, quality: number): Promise<Blob | null> {
  return new Promise((resolve) => canvas.toBlob((b) => resolve(b), mime, quality));
}

function loadImageElement(file: File): Promise<{ img: HTMLImageElement; cleanup: () => void }> {
  return new Promise((resolve, reject) => {
    const objectUrl = URL.createObjectURL(file);
    const img = new window.Image();
    img.onload = () => resolve({ img, cleanup: () => URL.revokeObjectURL(objectUrl) });
    img.onerror = () => {
      URL.revokeObjectURL(objectUrl);
      reject(new Error("Không thể đọc tệp ảnh đã chọn."));
    };
    img.src = objectUrl;
  });
}

/**
 * Thu nhỏ & nén ảnh bằng Canvas trên trình duyệt về tối đa 800px, dung lượng ~40–80 KB (ưu tiên WebP, fallback JPEG).
 */
export async function compressImageFileToBlob(
  file: File,
  opts?: { maxDim?: number; targetMaxBytes?: number },
): Promise<{ blob: Blob; contentType: string; ext: string; width: number; height: number }> {
  const maxDim = opts?.maxDim ?? DEFAULT_MAX_DIM;
  const targetMaxBytes = opts?.targetMaxBytes ?? DEFAULT_TARGET_MAX_BYTES;
  const { img, cleanup } = await loadImageElement(file);
  try {
    const dims = computeScaledDimensions(img.naturalWidth || img.width, img.naturalHeight || img.height, maxDim);
    const canvas = document.createElement("canvas");
    canvas.width = dims.width;
    canvas.height = dims.height;
    const ctx = canvas.getContext("2d");
    if (!ctx) {
      throw new Error("Trình duyệt không hỗ trợ xử lý ảnh Canvas.");
    }
    ctx.drawImage(img, 0, 0, dims.width, dims.height);

    const formats: Array<{ mime: string; ext: string }> = [
      { mime: "image/webp", ext: "webp" },
      { mime: "image/jpeg", ext: "jpg" },
    ];
    let bestBlob: Blob | null = null;
    let bestMime = "image/jpeg";
    let bestExt = "jpg";

    for (const fmt of formats) {
      let formatBlob: Blob | null = null;
      for (const q of [0.82, 0.72, 0.62, 0.52]) {
        const candidate = await canvasToBlob(canvas, fmt.mime, q);
        if (!candidate || candidate.type !== fmt.mime) {
          formatBlob = null;
          break;
        }
        formatBlob = candidate;
        if (candidate.size <= targetMaxBytes) break;
      }
      if (formatBlob) {
        bestBlob = formatBlob;
        bestMime = fmt.mime;
        bestExt = fmt.ext;
        break;
      }
    }

    if (!bestBlob) {
      throw new Error("Không thể nén ảnh đã chọn.");
    }
    return {
      blob: bestBlob,
      contentType: bestMime,
      ext: bestExt,
      width: dims.width,
      height: dims.height,
    };
  } finally {
    cleanup();
  }
}

/**
 * Nén ảnh món ăn và tải lên Firebase Storage; tự đồng bộ custom claim `menuEditStores`
 * và thử lại 1 lần nếu gặp `storage/unauthorized`.
 */
export async function uploadProductImageWeb(
  file: File,
  storeCode: string,
  productHint: string,
): Promise<string> {
  const compressed = await compressImageFileToBlob(file);
  const path = buildProductStoragePath(storeCode, productHint, Date.now(), compressed.ext);
  const fileRef = storageRef(storage, path);
  const metadata = {
    contentType: compressed.contentType,
    cacheControl: "public, max-age=31536000, immutable",
  };

  try {
    await uploadBytes(fileRef, compressed.blob, metadata);
  } catch (err) {
    const code = (err as { code?: string } | null)?.code ?? "";
    if (code === "storage/unauthorized") {
      await httpsCallable(functions, "syncStoragePermissions")();
      await auth.currentUser?.getIdToken(true);
      await uploadBytes(fileRef, compressed.blob, metadata);
    } else {
      throw err;
    }
  }
  return getDownloadURL(fileRef);
}
