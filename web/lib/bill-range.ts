import { endAt, get, orderByChild, query, ref, startAt, type Database } from "firebase/database";
import { sanitizeHistoryOrder } from "./bill-sanitize";
import { invalidateDailySalesCache } from "./daily-sales-cache";
import {
  businessDateOf,
  businessDayRange,
  businessDayStartFor,
  normalizeBusinessDayStart,
} from "./business-day";
import { deduplicateBills, mergeHistoryAndBills, type CashShiftItem, type HistoryOrder } from "./reports";
import { businessToday } from "./staff-sales-report";

export interface StoreRangeDescriptor {
  storeCode: string;
  storeName?: string;
  businessDayStartMinute?: number;
}

const PAST_RANGE_CACHE_TTL_MS = 5 * 60_000;
const ALL_TIME_CACHE_TTL_MS = 60_000;
const DAY_MS = 86_400_000;

interface CachedBillsEntry {
  fetchedAt: number;
  ttlMs: number;
  bills: HistoryOrder[];
}

interface LegacyProbeEntry {
  bills: Record<string, Record<string, unknown>>;
  history: Record<string, Record<string, unknown>>;
}

const rangeBillsCache = new Map<string, CachedBillsEntry>();
const legacyProbeCache = new Map<string, LegacyProbeEntry>();
const invalidationListeners = new Set<() => void>();

export function onRangeBillsInvalidated(cb: () => void): () => void {
  invalidationListeners.add(cb);
  return () => {
    invalidationListeners.delete(cb);
  };
}

export function invalidateRangeBillsCache(storeCode?: string): void {
  if (!storeCode) {
    rangeBillsCache.clear();
    legacyProbeCache.clear();
  } else {
    const prefix = `${storeCode}|`;
    for (const key of Array.from(rangeBillsCache.keys())) {
      if (key.startsWith(prefix)) rangeBillsCache.delete(key);
    }
    legacyProbeCache.delete(storeCode);
  }
  invalidateDailySalesCache(storeCode);
  for (const cb of Array.from(invalidationListeners)) {
    try {
      cb();
    } catch {
      // ignore listener errors
    }
  }
}

export function clearRangeBillsCacheForTests(): void {
  rangeBillsCache.clear();
  legacyProbeCache.clear();
}

const pad = (n: number) => String(n).padStart(2, "0");

/** Cộng/trừ ngày dương lịch thuần UTC trên chuỗi `YYYY-MM-DD`. */
export function addDaysYmd(ymd: string, delta: number): string {
  const [y, m, d] = ymd.split("-").map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d + delta));
  return `${dt.getUTCFullYear()}-${pad(dt.getUTCMonth() + 1)}-${pad(dt.getUTCDate())}`;
}

/** Chuyển mốc epoch ms bất kỳ thành ngày kinh doanh `YYYY-MM-DD` (UTC+7 lùi `startMinute`). */
export function ymdFromEpochMs(ms: number, startMinute = 0): string {
  return businessDateOf(ms, normalizeBusinessDayStart(startMinute));
}

/** Khoảng `[fromMs, toMs]` inclusive theo NGÀY KINH DOANH (khớp `BillQueryWindow.forBusinessDates`). */
export function buildBusinessRangeBounds(
  fromYmd: string,
  toYmd: string,
  startMinute: number,
): { fromMs: number; toMs: number } {
  const cleanStart = normalizeBusinessDayStart(startMinute);
  const first = fromYmd <= toYmd ? fromYmd : toYmd;
  const last = fromYmd <= toYmd ? toYmd : fromYmd;
  const fromMs = businessDayRange(first, cleanStart).start;
  const toMs = businessDayRange(last, cleanStart).end - 1;
  return { fromMs, toMs };
}

export function isTodayOnlyRange(
  fromYmd: string,
  toYmd: string,
  startMinute: number,
  nowMs = Date.now(),
): boolean {
  const today = businessToday(nowMs, normalizeBusinessDayStart(startMinute));
  return fromYmd === today && toYmd === today;
}

export function rangeIncludesToday(
  fromYmd: string,
  toYmd: string,
  startMinute: number,
  nowMs = Date.now(),
): boolean {
  const today = businessToday(nowMs, normalizeBusinessDayStart(startMinute));
  const first = fromYmd <= toYmd ? fromYmd : toYmd;
  const last = fromYmd <= toYmd ? toYmd : fromYmd;
  return first <= today && last >= today;
}

/** Gộp nhiều snapshot thô (`bills` hoặc `history`) theo khóa bản ghi. */
export function mergeRawSnapshots(
  snapshots: Array<unknown>,
): Record<string, Record<string, unknown>> {
  const merged: Record<string, Record<string, unknown>> = {};
  for (const snap of snapshots) {
    if (!snap || typeof snap !== "object") continue;
    if (Array.isArray(snap)) {
      snap.forEach((v, idx) => {
        if (v && typeof v === "object" && !Array.isArray(v)) {
          merged[String(idx)] = v as Record<string, unknown>;
        }
      });
    } else {
      for (const [k, v] of Object.entries(snap as Record<string, unknown>)) {
        const key = String(k).trim();
        if (key && v && typeof v === "object" && !Array.isArray(v)) {
          merged[key] = v as Record<string, unknown>;
        }
      }
    }
  }
  return merged;
}

function inNumericRange(v: unknown, fromMs: number, toMs: number): boolean {
  return typeof v === "number" && Number.isFinite(v) && v >= fromMs && v <= toMs;
}

function isLegacyTimestampValue(v: unknown): boolean {
  if (v === undefined || v === null) return true;
  if (typeof v === "boolean" || typeof v === "string") return true;
  if (typeof v === "number") return !Number.isFinite(v) || v <= 0;
  return true;
}

/**
 * Mô phỏng thuần kết quả 6 truy vấn có biên (`timestamp`/`createdAt`/`cancelledAt` trên `bills` & `history`)
 * cộng thêm 4 truy vấn bản ghi cũ (`timestamp <= 0`/thiếu/chuỗi) trên snapshot JSON đầy đủ trong RAM.
 */
export function extractBoundedFromFullNode(
  rawBills: Record<string, unknown> | null | undefined,
  rawHistory: Record<string, unknown> | null | undefined,
  fromMs: number,
  toMs: number,
): {
  bills: Record<string, Record<string, unknown>>;
  history: Record<string, Record<string, unknown>>;
} {
  const pickNode = (src: Record<string, unknown> | null | undefined): Record<string, Record<string, unknown>> => {
    const out: Record<string, Record<string, unknown>> = {};
    if (!src || typeof src !== "object") return out;
    for (const [id, v] of Object.entries(src)) {
      if (!v || typeof v !== "object" || Array.isArray(v)) continue;
      const rec = v as Record<string, unknown>;
      if (
        inNumericRange(rec.timestamp, fromMs, toMs) ||
        inNumericRange(rec.createdAt, fromMs, toMs) ||
        inNumericRange(rec.cancelledAt, fromMs, toMs) ||
        isLegacyTimestampValue(rec.timestamp)
      ) {
        out[id] = rec;
      }
    }
    return out;
  };
  return {
    bills: pickNode(rawBills),
    history: pickNode(rawHistory),
  };
}

function snapToRawVal(snap: { exists: () => boolean; val: () => unknown } | null): unknown {
  if (!snap || !snap.exists()) return null;
  return snap.val();
}

function sortBillsDescending(list: HistoryOrder[]): HistoryOrder[] {
  list.sort((a, b) => {
    const ta = typeof a.timestamp === "number" ? a.timestamp : new Date(a.timestamp || 0).getTime();
    const tb = typeof b.timestamp === "number" ? b.timestamp : new Date(b.timestamp || 0).getTime();
    return tb - ta;
  });
  return list;
}

function sanitizeAndDeduplicateMerged(
  rawHistory: Record<string, unknown> | null | undefined,
  rawBills: Record<string, unknown> | null | undefined,
  storeCode: string,
  storeName: string,
): HistoryOrder[] {
  const merged = mergeHistoryAndBills(rawHistory, rawBills);
  const out: HistoryOrder[] = [];
  for (const [id, rec] of merged) {
    const sanitized = sanitizeHistoryOrder(rec, id);
    sanitized.storeCode = sanitized.storeCode || storeCode;
    sanitized.storeName = sanitized.storeName || storeName || storeCode;
    out.push(sanitized);
  }
  return sortBillsDescending(deduplicateBills(out));
}

/** 01/11/2026 00:00 giờ VN: từ đây app + web luôn ghi `timestamp` số cho hóa đơn. */
export const LEGACY_CUTOFF_MS = Date.UTC(2026, 9, 31, 17);

/**
 * 03/12/2026 00:00 giờ VN: từ đây (đo trên dữ liệu thật 09/12, scripts/diagnose_load_size.mjs) mọi hóa đơn đều có
 * `timestamp` số và `bills` / `history` giống hệt nhau (ghi cùng một lệnh). Đoạn từ mốc này chỉ cần đọc `history`
 * theo `timestamp` + `cancelledAt` — trước đây đọc cả 2 node × 3 trường = tải mỗi hóa đơn ~4 lần.
 */
export const SINGLE_NODE_FROM_MS = Date.UTC(2026, 11, 2, 17);

async function fetchLegacyProbeForStore(db: Database, storeCode: string): Promise<LegacyProbeEntry> {
  const cached = legacyProbeCache.get(storeCode);
  if (cached) return cached;

  const billsRef = ref(db, `stores/${storeCode}/bills`);
  const historyRef = ref(db, `stores/${storeCode}/history`);
  const [bZero, bStr, hZero, hStr] = await Promise.all([
    get(query(billsRef, orderByChild("timestamp"), endAt(0))).catch(() => null),
    get(query(billsRef, orderByChild("timestamp"), startAt(""))).catch(() => null),
    get(query(historyRef, orderByChild("timestamp"), endAt(0))).catch(() => null),
    get(query(historyRef, orderByChild("timestamp"), startAt(""))).catch(() => null),
  ]);

  const entry: LegacyProbeEntry = {
    bills: mergeRawSnapshots([snapToRawVal(bZero), snapToRawVal(bStr)]),
    history: mergeRawSnapshots([snapToRawVal(hZero), snapToRawVal(hStr)]),
  };
  legacyProbeCache.set(storeCode, entry);
  return entry;
}

/**
 * Đọc hóa đơn một lần theo khoảng ngày kinh doanh của 1 chi nhánh từ RTDB (6 query có biên + 1 lần thăm dò bản ghi cũ),
 * hoặc đọc toàn bộ node nếu `opts.allTime === true`.
 */
export async function fetchStoreBillsInRange(
  db: Database,
  storeCode: string,
  storeName: string,
  fromYmd: string,
  toYmd: string,
  startMinute: number,
  opts?: { allTime?: boolean; forceRefresh?: boolean },
): Promise<HistoryOrder[]> {
  const allTime = opts?.allTime === true;
  const cleanStart = normalizeBusinessDayStart(startMinute);
  const cacheKey = `${storeCode}|${allTime ? "ALL" : `${fromYmd}|${toYmd}|${cleanStart}`}`;
  const now = Date.now();
  const isPastOnly = !allTime && toYmd < businessToday(now, cleanStart);

  if (!opts?.forceRefresh && (isPastOnly || allTime)) {
    const cached = rangeBillsCache.get(cacheKey);
    if (cached && now - cached.fetchedAt < cached.ttlMs) {
      return cached.bills;
    }
  }

  let bills: HistoryOrder[];
  if (allTime) {
    const [bSnap, hSnap] = await Promise.all([
      get(ref(db, `stores/${storeCode}/bills`)),
      get(ref(db, `stores/${storeCode}/history`)),
    ]);
    bills = sanitizeAndDeduplicateMerged(
      mergeRawSnapshots([snapToRawVal(hSnap)]),
      mergeRawSnapshots([snapToRawVal(bSnap)]),
      storeCode,
      storeName,
    );
  } else {
    const { fromMs, toMs } = buildBusinessRangeBounds(fromYmd, toYmd, cleanStart);
    const billsRef = ref(db, `stores/${storeCode}/bills`);
    const historyRef = ref(db, `stores/${storeCode}/history`);
    const range = (r: typeof billsRef, field: string, a: number, b: number) =>
      get(query(r, orderByChild(field), startAt(a), endAt(b))).then(snapToRawVal);

    const plan = splitRangeAtSingleNode(fromMs, toMs);
    const [oldPart, newPart, legacy] = await Promise.all([
      // Đoạn cũ: đọc đủ 2 node × (timestamp, createdAt, cancelledAt) — dữ liệu cũ có đơn thiếu timestamp
      plan.full
        ? Promise.all([
            range(billsRef, "timestamp", plan.full[0], plan.full[1]),
            range(billsRef, "createdAt", plan.full[0], plan.full[1]),
            range(billsRef, "cancelledAt", plan.full[0], plan.full[1]),
            range(historyRef, "timestamp", plan.full[0], plan.full[1]),
            range(historyRef, "createdAt", plan.full[0], plan.full[1]),
            range(historyRef, "cancelledAt", plan.full[0], plan.full[1]),
          ])
        : Promise.resolve([]),
      // Đoạn mới: chỉ history theo giờ thanh toán + giờ hủy
      plan.single
        ? Promise.all([
            range(historyRef, "timestamp", plan.single[0], plan.single[1]),
            range(historyRef, "cancelledAt", plan.single[0], plan.single[1]),
          ])
        : Promise.resolve([]),
      // Hóa đơn thiếu `timestamp` số chỉ có trước 01/11/2026 → chỉ quét khi khoảng xem bắt đầu trước mốc đó
      // (quét = tải toàn bộ hóa đơn cũ, rất nặng).
      fromMs < LEGACY_CUTOFF_MS
        ? fetchLegacyProbeForStore(db, storeCode)
        : Promise.resolve<LegacyProbeEntry>({ bills: {}, history: {} }),
    ]);

    const mergedBills = mergeRawSnapshots([...oldPart.slice(0, 3), legacy.bills]);
    const mergedHistory = mergeRawSnapshots([...oldPart.slice(3), ...newPart, legacy.history]);

    bills = sanitizeAndDeduplicateMerged(mergedHistory, mergedBills, storeCode, storeName);
  }

  if (isPastOnly || allTime) {
    rangeBillsCache.set(cacheKey, {
      fetchedAt: Date.now(),
      ttlMs: allTime ? ALL_TIME_CACHE_TTL_MS : PAST_RANGE_CACHE_TTL_MS,
      bills,
    });
  }
  return bills;
}

/**
 * Chia khoảng [fromMs, toMs] tại SINGLE_NODE_FROM_MS: `full` = đoạn trước mốc (đọc đủ), `single` = đoạn từ mốc (chỉ
 * history). Đoạn nào không có thì null.
 */
export function splitRangeAtSingleNode(
  fromMs: number,
  toMs: number,
  cutoffMs: number = SINGLE_NODE_FROM_MS,
): { full: [number, number] | null; single: [number, number] | null } {
  if (toMs < fromMs) return { full: null, single: null };
  return {
    full: fromMs < cutoffMs ? [fromMs, Math.min(toMs, cutoffMs - 1)] : null,
    single: toMs >= cutoffMs ? [Math.max(fromMs, cutoffMs), toMs] : null,
  };
}

/** Đọc hóa đơn một lần qua nhiều chi nhánh — mỗi chi nhánh dùng đúng `businessDayStartMinute` riêng. */
export async function fetchMultiStoreBillsInRange(
  db: Database,
  stores: StoreRangeDescriptor[],
  opts: { fromYmd?: string; toYmd?: string; allTime?: boolean; forceRefresh?: boolean },
): Promise<HistoryOrder[]> {
  const uniqueStores = new Map<string, StoreRangeDescriptor>();
  for (const s of stores) {
    if (s.storeCode && s.storeCode !== "ALL" && !uniqueStores.has(s.storeCode)) {
      uniqueStores.set(s.storeCode, s);
    }
  }
  if (uniqueStores.size === 0) return [];

  const todayFallback = businessToday(Date.now(), businessDayStartFor());
  const parts = await Promise.all(
    Array.from(uniqueStores.values()).map((st) => {
      const startMin = normalizeBusinessDayStart(
        st.businessDayStartMinute ?? businessDayStartFor(st.storeCode),
      );
      const fromYmd = opts.fromYmd || businessToday(Date.now(), startMin) || todayFallback;
      const toYmd = opts.toYmd || fromYmd;
      return fetchStoreBillsInRange(
        db,
        st.storeCode,
        st.storeName || st.storeCode,
        fromYmd,
        toYmd,
        startMin,
        { allTime: opts.allTime, forceRefresh: opts.forceRefresh },
      );
    }),
  );

  return sortBillsDescending(deduplicateBills(parts.flat()));
}

/** Đọc ca két một lần theo khoảng ngày kinh doanh (có lùi 24h theo `openedAt` để không sót ca mở đêm trước). */
export async function fetchMultiStoreShiftsInRange(
  db: Database,
  stores: StoreRangeDescriptor[],
  opts: { fromYmd?: string; toYmd?: string; allTime?: boolean },
): Promise<Array<CashShiftItem & { id: string }>> {
  const uniqueStores = new Map<string, StoreRangeDescriptor>();
  for (const s of stores) {
    if (s.storeCode && s.storeCode !== "ALL" && !uniqueStores.has(s.storeCode)) {
      uniqueStores.set(s.storeCode, s);
    }
  }
  if (uniqueStores.size === 0) return [];

  const parts = await Promise.all(
    Array.from(uniqueStores.values()).map(async (st) => {
      const shiftsRef = ref(db, `stores/${st.storeCode}/cash_shifts`);
      let snap;
      if (opts.allTime || !opts.fromYmd || !opts.toYmd) {
        snap = await get(shiftsRef);
      } else {
        const startMin = normalizeBusinessDayStart(
          st.businessDayStartMinute ?? businessDayStartFor(st.storeCode),
        );
        const { fromMs, toMs } = buildBusinessRangeBounds(opts.fromYmd, opts.toYmd, startMin);
        snap = await get(
          query(shiftsRef, orderByChild("openedAt"), startAt(fromMs - DAY_MS), endAt(toMs)),
        );
      }

      const list: Array<CashShiftItem & { id: string }> = [];
      if (snap && snap.exists()) {
        const raw = snap.val();
        if (raw && typeof raw === "object") {
          for (const [id, v] of Object.entries(raw as Record<string, unknown>)) {
            if (v && typeof v === "object") {
              const s = v as Record<string, unknown>;
              list.push({
                ...(s as unknown as CashShiftItem),
                id,
                storeCode: String(s.storeCode || st.storeCode),
              });
            }
          }
        }
      }
      return list;
    }),
  );

  const flat = parts.flat();
  flat.sort((a, b) => Number(b.openedAt || b.startTime || 0) - Number(a.openedAt || a.startTime || 0));
  return flat;
}
