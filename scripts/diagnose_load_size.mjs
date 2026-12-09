#!/usr/bin/env node
// Đo dung lượng dữ liệu web / app phải tải theo từng chi nhánh — CHỈ ĐỌC, không ghi gì lên Firebase.
// In ra số tổng hợp (số bản ghi, MB), KHÔNG in tên / SĐT / nội dung khách hàng.
//
// Cách chạy (cần quyền đọc RTDB qua ADC, giống scripts/migrate_product_images.mjs):
//   (cd functions && npm ci)
//   node scripts/diagnose_load_size.mjs [--stores TRAM01,TRAM02] [--days 7]
import { createRequire } from "node:module";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");
const DEFAULT_DATABASE_URL = "https://tramapp-36f53-default-rtdb.asia-southeast1.firebasedatabase.app";
const admin = createRequire(path.join(REPO_ROOT, "functions/package.json"))("firebase-admin");

const args = {};
for (let i = 2; i < process.argv.length; i++) {
  const t = process.argv[i];
  if (!t.startsWith("--")) continue;
  const next = process.argv[i + 1];
  if (!next || next.startsWith("--")) args[t.slice(2)] = true;
  else {
    args[t.slice(2)] = next;
    i++;
  }
}
const DAYS = Math.max(1, Number(args.days) || 7);

const DATABASE_URL = process.env.DATABASE_URL || DEFAULT_DATABASE_URL;
const credential = admin.credential.applicationDefault();
admin.initializeApp({ credential, databaseURL: DATABASE_URL });
const db = admin.database();

/** Chỉ lấy danh sách khóa con (không tải nội dung) — firebase-admin không có shallow() nên đọc qua REST */
async function shallowKeys(p) {
  const { access_token: token } = await credential.getAccessToken();
  const res = await fetch(`${DATABASE_URL}/${p}.json?shallow=true&access_token=${encodeURIComponent(token)}`);
  if (!res.ok) throw new Error(`Đọc ${p} lỗi HTTP ${res.status}`);
  const v = await res.json();
  return v && typeof v === "object" ? Object.keys(v) : [];
}

const mb = (bytes) => `${(bytes / 1024 / 1024).toFixed(2)} MB`;
const sizeOf = (v) => (v == null ? 0 : Buffer.byteLength(JSON.stringify(v), "utf8"));
const count = (v) => (v && typeof v === "object" ? Object.keys(v).length : 0);

async function storeCodes() {
  if (typeof args.stores === "string") return args.stores.split(",").map((s) => s.trim()).filter(Boolean);
  try {
    return (await shallowKeys("stores")).sort();
  } catch (e) {
    console.error(`Không tự lấy được danh sách chi nhánh (${e.message}). Chạy lại với --stores TRAM01,TRAM02,…`);
    process.exit(1);
  }
}

async function timed(label, fn) {
  const t0 = Date.now();
  const v = await fn();
  return { v, ms: Date.now() - t0, label };
}

async function diagnoseStore(code) {
  const out = { code };
  const base = `stores/${code}`;

  // Node web / app luôn nghe nguyên cục
  for (const node of ["storeInfo", "users", "products", "categories", "tables"]) {
    const { v, ms } = await timed(node, async () => (await db.ref(`${base}/${node}`).get()).val());
    out[node] = { n: count(v), bytes: sizeOf(v), ms };
    if (node === "products" && v) {
      let b64 = 0;
      let b64Bytes = 0;
      let url = 0;
      let both = 0;
      for (const p of Object.values(v)) {
        if (!p || typeof p !== "object") continue;
        const hasB64 = typeof p.imageBase64 === "string" && p.imageBase64.length > 0;
        const hasUrl = typeof p.imageUrl === "string" && p.imageUrl.trim().length > 0;
        if (hasB64) {
          b64++;
          b64Bytes += p.imageBase64.length;
        }
        if (hasUrl) url++;
        if (hasB64 && hasUrl) both++;
      }
      Object.assign(out.products, { base64: b64, base64Bytes: b64Bytes, imageUrl: url, both });
    }
    if (node === "tables" && v) {
      let orderBytes = 0;
      for (const t of Object.values(v)) {
        if (t && typeof t === "object") orderBytes += sizeOf(t.currentOrderJson) + sizeOf(t.deletedItemsJson);
      }
      out.tables.orderBytes = orderBytes;
    }
  }

  // Hóa đơn N ngày gần nhất: đúng các truy vấn web đang chạy (timestamp / createdAt / cancelledAt × bills / history)
  const toMs = Date.now();
  const fromMs = toMs - DAYS * 86_400_000;
  const q = async (node, field) => {
    const { v, ms } = await timed(`${node}.${field}`, async () =>
      (await db.ref(`${base}/${node}`).orderByChild(field).startAt(fromMs).endAt(toMs).get()).val(),
    );
    return { v: v || {}, ms };
  };
  const res = {};
  for (const node of ["bills", "history"]) for (const f of ["timestamp", "createdAt", "cancelledAt"]) res[`${node}.${f}`] = await q(node, f);
  let downloaded = 0;
  for (const r of Object.values(res)) downloaded += sizeOf(r.v);
  const unionB = { ...res["bills.timestamp"].v, ...res["bills.createdAt"].v, ...res["bills.cancelledAt"].v };
  const unionH = { ...res["history.timestamp"].v, ...res["history.createdAt"].v, ...res["history.cancelledAt"].v };
  const ids = new Set([...Object.keys(unionB), ...Object.keys(unionH)]);
  let onlyB = 0;
  let onlyH = 0;
  let differ = 0;
  let noTs = 0;
  let unique = 0;
  for (const id of ids) {
    const b = unionB[id];
    const h = unionH[id];
    if (b && !h) onlyB++;
    else if (h && !b) onlyH++;
    else if (JSON.stringify(b) !== JSON.stringify(h)) differ++;
    const rec = h || b;
    unique += sizeOf(rec);
    if (!(typeof rec?.timestamp === "number" && rec.timestamp > 0)) noTs++;
  }
  out.range = {
    days: DAYS,
    bills: ids.size,
    downloaded,
    unique,
    onlyInBills: onlyB,
    onlyInHistory: onlyH,
    bothButDiffer: differ,
    missingTimestamp: noTs,
    perQuery: Object.fromEntries(Object.entries(res).map(([k, r]) => [k, { n: count(r.v), bytes: sizeOf(r.v), ms: r.ms }])),
  };

  // Toàn bộ hóa đơn (để biết node lớn cỡ nào) — chỉ đếm số khóa, không tải nội dung
  for (const node of ["bills", "history", "kitchen_orders", "audit_logs", "cash_shifts", "online_orders"]) {
    out[`${node}Count`] = await shallowKeys(`${base}/${node}`).then((k) => k.length).catch(() => "?");
  }
  return out;
}

const codes = await storeCodes();
console.log(`Đo ${codes.length} chi nhánh, hóa đơn ${DAYS} ngày gần nhất (chỉ đọc)\n`);
let grandLight = 0;
for (const code of codes) {
  const d = await diagnoseStore(code);
  const light = ["storeInfo", "users", "products", "categories", "tables"].reduce((s, k) => s + d[k].bytes, 0);
  grandLight += light;
  const p = d.products;
  console.log(`== ${code} ==`);
  for (const k of ["storeInfo", "users", "products", "categories", "tables"]) {
    console.log(`  ${k.padEnd(11)} ${String(d[k].n).padStart(5)} mục  ${mb(d[k].bytes).padStart(10)}  (${d[k].ms} ms)`);
  }
  console.log(
    `  ảnh món: ${p.base64 ?? 0} món còn base64 (${mb(p.base64Bytes ?? 0)}), ${p.imageUrl ?? 0} món có imageUrl, ${p.both ?? 0} món có cả hai`,
  );
  console.log(`  bàn: đơn đang mở + món xóa trong bàn = ${mb(d.tables.orderBytes ?? 0)}`);
  const r = d.range;
  console.log(
    `  hóa đơn ${r.days} ngày: ${r.bills} đơn, dữ liệu thật ${mb(r.unique)}, web đang tải ${mb(r.downloaded)} (gấp ${(r.downloaded / Math.max(1, r.unique)).toFixed(1)} lần)`,
  );
  console.log(
    `    chỉ có ở bills: ${r.onlyInBills}, chỉ có ở history: ${r.onlyInHistory}, có cả 2 nhưng khác nhau: ${r.bothButDiffer}, thiếu timestamp: ${r.missingTimestamp}`,
  );
  for (const [k, v] of Object.entries(r.perQuery)) console.log(`    ${k.padEnd(20)} ${String(v.n).padStart(5)} đơn ${mb(v.bytes).padStart(10)} (${v.ms} ms)`);
  console.log(
    `  tổng số bản ghi: bills ${d.billsCount}, history ${d.historyCount}, kitchen_orders ${d.kitchen_ordersCount}, audit_logs ${d.audit_logsCount}, cash_shifts ${d.cash_shiftsCount}, online_orders ${d.online_ordersCount}`,
  );
  console.log(`  node nghe nguyên cục (thông tin, tài khoản, thực đơn, nhóm món, bàn): ${mb(light)}\n`);
}
console.log(`TỔNG node nghe nguyên cục của mọi chi nhánh: ${mb(grandLight)}`);
process.exit(0);
