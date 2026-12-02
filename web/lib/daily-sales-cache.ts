import type { Database } from "firebase/database";
import { fetchStoreBillsInRange, type StoreRangeDescriptor } from "./bill-range";
import { businessDateOf, businessDayStartFor, normalizeBusinessDayStart } from "./business-day";
import {
  billPaymentPortions,
  billStatusOf,
  deduplicateBills,
  getBillTimestamp,
  type HistoryOrder,
} from "./reports";
import { businessToday } from "./staff-sales-report";

export interface DailySalesSummary {
  ymd: string;
  paidBillsCount: number;
  cancelledBillsCount: number;
  grossRevenue: number;
  totalDiscount: number;
  vatAmount: number;
  netRevenue: number;
  cashRevenue: number;
  qrRevenue: number;
  cardRevenue: number;
  businessDayStartMinute: number;
}

export interface DailySalesTotals {
  paidBillsCount: number;
  cancelledBillsCount: number;
  grossRevenue: number;
  totalDiscount: number;
  vatAmount: number;
  netRevenue: number;
  cashRevenue: number;
  qrRevenue: number;
  cardRevenue: number;
  dayCount: number;
  activeDayCount: number;
  avgPerOrder: number;
  avgPerDay: number;
}

export const DAILY_SALES_CACHE_PREFIX = "tram_daily_sales_v1_";
const MAX_CACHED_DAYS_PER_STORE = 400;
const memoryFallbackStorage = new Map<string, string>();

function getStorage(): Pick<Storage, "getItem" | "setItem" | "removeItem" | "key" | "length"> | null {
  try {
    if (typeof window !== "undefined" && window.localStorage) {
      return window.localStorage;
    }
    if (typeof globalThis !== "undefined" && "localStorage" in globalThis && globalThis.localStorage) {
      return globalThis.localStorage;
    }
  } catch {
    // ignore SecurityError in private mode
  }
  return null;
}

function cacheKeyForStore(storeCode: string, startMinute: number): string {
  return `${DAILY_SALES_CACHE_PREFIX}${storeCode.trim().toUpperCase()}_${normalizeBusinessDayStart(startMinute)}`;
}

export function emptyDailySalesSummary(ymd: string, startMinute = 0): DailySalesSummary {
  return {
    ymd,
    paidBillsCount: 0,
    cancelledBillsCount: 0,
    grossRevenue: 0,
    totalDiscount: 0,
    vatAmount: 0,
    netRevenue: 0,
    cashRevenue: 0,
    qrRevenue: 0,
    cardRevenue: 0,
    businessDayStartMinute: normalizeBusinessDayStart(startMinute),
  };
}

/**
 * Tổng hợp hóa đơn theo từng ngày kinh doanh `YYYY-MM-DD`.
 * Logic cộng dồn khớp 100% với `calculateRevenueByPeriod(bills, "DAY")` trong `web/lib/reports.ts`.
 */
export function summarizeDailySales(
  bills: HistoryOrder[],
  startMinute = 0,
): Map<string, DailySalesSummary> {
  const cleanStart = normalizeBusinessDayStart(startMinute);
  const deduped = deduplicateBills(bills);
  const byYmd = new Map<string, DailySalesSummary>();

  for (const b of deduped) {
    const status = billStatusOf(b);
    if (status !== "PAID" && status !== "CANCELLED") continue;
    const ts = getBillTimestamp(b);
    const ymd = businessDateOf(ts, cleanStart);

    let entry = byYmd.get(ymd);
    if (!entry) {
      entry = emptyDailySalesSummary(ymd, cleanStart);
      byYmd.set(ymd, entry);
    }

    if (status === "PAID") {
      entry.paidBillsCount += 1;
      entry.grossRevenue += Number(b.subTotal != null ? b.subTotal : (b.totalAmount || 0));
      entry.totalDiscount += Number(b.totalDiscount != null ? b.totalDiscount : (b.discountAmount || 0));
      entry.vatAmount += Number(b.vatAmount || 0);
      entry.netRevenue += Number(b.finalAmount != null ? b.finalAmount : (b.totalAmount || 0));

      const portions = billPaymentPortions(b);
      entry.cashRevenue += portions.CASH;
      entry.qrRevenue += portions.TRANSFER_QR;
      entry.cardRevenue += portions.CARD;
    } else if (status === "CANCELLED") {
      entry.cancelledBillsCount += 1;
    }
  }

  return byYmd;
}

const pad = (n: number) => String(n).padStart(2, "0");

export function enumerateYmdRange(fromYmd: string, toYmd: string): string[] {
  const cleanFrom = fromYmd.trim();
  const cleanTo = toYmd.trim();
  if (!cleanFrom || !cleanTo) return [];
  const first = cleanFrom <= cleanTo ? cleanFrom : cleanTo;
  const last = cleanFrom <= cleanTo ? cleanTo : cleanFrom;
  const [fy, fm, fd] = first.split("-").map(Number);
  const [ly, lm, ld] = last.split("-").map(Number);
  if (!fy || !fm || !fd || !ly || !lm || !ld) return [];

  const cur = new Date(Date.UTC(fy, fm - 1, fd));
  const end = new Date(Date.UTC(ly, lm - 1, ld));
  const out: string[] = [];
  while (cur.getTime() <= end.getTime()) {
    out.push(`${cur.getUTCFullYear()}-${pad(cur.getUTCMonth() + 1)}-${pad(cur.getUTCDate())}`);
    cur.setUTCDate(cur.getUTCDate() + 1);
  }
  return out;
}

export function aggregateDailySummaries(
  items: DailySalesSummary[],
  totalDaysInRange?: number,
): DailySalesTotals {
  let paidBillsCount = 0;
  let cancelledBillsCount = 0;
  let grossRevenue = 0;
  let totalDiscount = 0;
  let vatAmount = 0;
  let netRevenue = 0;
  let cashRevenue = 0;
  let qrRevenue = 0;
  let cardRevenue = 0;
  let activeDayCount = 0;

  for (const item of items) {
    paidBillsCount += item.paidBillsCount;
    cancelledBillsCount += item.cancelledBillsCount;
    grossRevenue += item.grossRevenue;
    totalDiscount += item.totalDiscount;
    vatAmount += item.vatAmount;
    netRevenue += item.netRevenue;
    cashRevenue += item.cashRevenue;
    qrRevenue += item.qrRevenue;
    cardRevenue += item.cardRevenue;
    if (item.paidBillsCount > 0 || item.netRevenue > 0) activeDayCount += 1;
  }

  const dayCount = totalDaysInRange ?? items.length;
  return {
    paidBillsCount,
    cancelledBillsCount,
    grossRevenue,
    totalDiscount,
    vatAmount,
    netRevenue,
    cashRevenue,
    qrRevenue,
    cardRevenue,
    dayCount,
    activeDayCount,
    avgPerOrder: paidBillsCount > 0 ? Math.round(netRevenue / paidBillsCount) : 0,
    avgPerDay: dayCount > 0 ? Math.round(netRevenue / dayCount) : 0,
  };
}

export function comparePercent(current: number, previous: number): number | null {
  if (previous === 0) return null;
  return Math.round(((current - previous) / previous) * 1000) / 10;
}

export function loadDailySalesStoreCache(
  storeCode: string,
  startMinute: number,
): Record<string, DailySalesSummary> {
  const key = cacheKeyForStore(storeCode, startMinute);
  try {
    const storage = getStorage();
    const raw = storage ? storage.getItem(key) : memoryFallbackStorage.get(key) ?? null;
    if (!raw) return {};
    const parsed = JSON.parse(raw) as unknown;
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return {};
    const result: Record<string, DailySalesSummary> = {};
    for (const [k, v] of Object.entries(parsed as Record<string, unknown>)) {
      if (v && typeof v === "object" && !Array.isArray(v)) {
        const item = v as Partial<DailySalesSummary>;
        if (typeof item.ymd === "string" && item.ymd.length > 0) {
          result[k] = {
            ...emptyDailySalesSummary(item.ymd, startMinute),
            ...item,
          };
        }
      }
    }
    return result;
  } catch {
    return {};
  }
}

export function saveDailySalesStoreCache(
  storeCode: string,
  startMinute: number,
  entries: Record<string, DailySalesSummary>,
  todayYmd: string,
): void {
  const cleanStart = normalizeBusinessDayStart(startMinute);
  const pastOnly: Record<string, DailySalesSummary> = {};
  let hasAny = false;
  for (const [ymd, summary] of Object.entries(entries)) {
    if (ymd < todayYmd) {
      pastOnly[ymd] = summary;
      hasAny = true;
    }
  }
  if (!hasAny) return;

  const key = cacheKeyForStore(storeCode, cleanStart);
  const existing = loadDailySalesStoreCache(storeCode, cleanStart);
  const merged: Record<string, DailySalesSummary> = { ...existing, ...pastOnly };

  const keys = Object.keys(merged).sort();
  if (keys.length > MAX_CACHED_DAYS_PER_STORE) {
    const drop = keys.length - MAX_CACHED_DAYS_PER_STORE;
    for (let i = 0; i < drop; i++) {
      delete merged[keys[i]];
    }
  }

  const serialized = JSON.stringify(merged);
  try {
    const storage = getStorage();
    if (storage) {
      storage.setItem(key, serialized);
    } else {
      memoryFallbackStorage.set(key, serialized);
    }
  } catch {
    // ignore quota errors
  }
}

export function invalidateDailySalesCache(storeCode?: string): void {
  const prefix = storeCode
    ? `${DAILY_SALES_CACHE_PREFIX}${storeCode.trim().toUpperCase()}_`
    : DAILY_SALES_CACHE_PREFIX;

  for (const key of Array.from(memoryFallbackStorage.keys())) {
    if (key.startsWith(prefix)) memoryFallbackStorage.delete(key);
  }

  try {
    const storage = getStorage();
    if (!storage) return;
    const toRemove: string[] = [];
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i);
      if (k && k.startsWith(prefix)) toRemove.push(k);
    }
    for (const k of toRemove) storage.removeItem(k);
  } catch {
    // ignore storage errors
  }
}

export function clearDailySalesCacheForTests(): void {
  invalidateDailySalesCache();
}

export async function fetchDailySalesRange(
  db: Database,
  stores: StoreRangeDescriptor[],
  fromYmd: string,
  toYmd: string,
  opts?: { forceRefresh?: boolean; nowMs?: number },
): Promise<DailySalesSummary[]> {
  const yms = enumerateYmdRange(fromYmd, toYmd);
  if (yms.length === 0) return [];

  const uniqueStores = new Map<string, StoreRangeDescriptor>();
  for (const s of stores) {
    if (s.storeCode && s.storeCode !== "ALL" && !uniqueStores.has(s.storeCode)) {
      uniqueStores.set(s.storeCode, s);
    }
  }
  if (uniqueStores.size === 0) return [];

  const nowMs = opts?.nowMs ?? Date.now();
  const perStoreMaps = await Promise.all(
    Array.from(uniqueStores.values()).map(async (st) => {
      const startMin = normalizeBusinessDayStart(
        st.businessDayStartMinute ?? businessDayStartFor(st.storeCode),
      );
      const todayYmd = businessToday(nowMs, startMin);
      const cached = opts?.forceRefresh ? {} : loadDailySalesStoreCache(st.storeCode, startMin);

      const storeMap = new Map<string, DailySalesSummary>();
      const missing: string[] = [];
      for (const ymd of yms) {
        if (ymd < todayYmd && cached[ymd]) {
          storeMap.set(ymd, cached[ymd]);
        } else {
          missing.push(ymd);
        }
      }

      if (missing.length > 0) {
        const bills = await fetchStoreBillsInRange(
          db,
          st.storeCode,
          st.storeName || st.storeCode,
          missing[0],
          missing[missing.length - 1],
          startMin,
          { forceRefresh: opts?.forceRefresh },
        );
        const summarized = summarizeDailySales(bills, startMin);
        const toCache: Record<string, DailySalesSummary> = {};
        for (const ymd of missing) {
          const item = summarized.get(ymd) ?? emptyDailySalesSummary(ymd, startMin);
          storeMap.set(ymd, item);
          if (ymd < todayYmd) toCache[ymd] = item;
        }
        saveDailySalesStoreCache(st.storeCode, startMin, toCache, todayYmd);
      }

      return storeMap;
    }),
  );

  return yms.map((ymd) => {
    const merged = emptyDailySalesSummary(ymd, 0);
    for (const storeMap of perStoreMaps) {
      const s = storeMap.get(ymd);
      if (!s) continue;
      merged.paidBillsCount += s.paidBillsCount;
      merged.cancelledBillsCount += s.cancelledBillsCount;
      merged.grossRevenue += s.grossRevenue;
      merged.totalDiscount += s.totalDiscount;
      merged.vatAmount += s.vatAmount;
      merged.netRevenue += s.netRevenue;
      merged.cashRevenue += s.cashRevenue;
      merged.qrRevenue += s.qrRevenue;
      merged.cardRevenue += s.cardRevenue;
    }
    return merged;
  });
}
