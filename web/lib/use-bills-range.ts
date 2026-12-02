"use client";
import { useEffect, useMemo, useState } from "react";
import { hasPermission } from "./auth";
import {
  addDaysYmd,
  fetchMultiStoreBillsInRange,
  fetchMultiStoreShiftsInRange,
  isTodayOnlyRange,
  onRangeBillsInvalidated,
  rangeIncludesToday,
  type StoreRangeDescriptor,
} from "./bill-range";
import { businessDayStartFor, normalizeBusinessDayStart } from "./business-day";
import type { CashShiftItem, HistoryOrder, StoreItem } from "./data-context";
import { db } from "./firebase";
import { deduplicateBills } from "./reports";
import { scopeShifts } from "./shift-scope";
import { businessToday } from "./staff-sales-report";

export type AnyRangePreset =
  | "TODAY"
  | "YESTERDAY"
  | "7DAYS"
  | "7D"
  | "THIS_MONTH"
  | "LAST_MONTH"
  | "CUSTOM"
  | "ALL";

export interface YmdRangeQuery {
  fromYmd?: string;
  toYmd?: string;
  allTime?: boolean;
}

const pad = (n: number) => String(n).padStart(2, "0");

/** Chuyển preset lọc ngày trên các trang báo cáo sang `{ fromYmd, toYmd, allTime }` theo ngày kinh doanh. */
export function presetToYmdRange(
  preset: AnyRangePreset,
  nowMs: number,
  cutoffMinutes = 0,
  opts?: { customStart?: string; customEnd?: string; sevenDaysLookback?: 6 | 7 },
): YmdRangeQuery {
  const cleanCutoff = normalizeBusinessDayStart(cutoffMinutes);
  const today = businessToday(nowMs, cleanCutoff);
  const [y, m] = today.split("-").map(Number);

  switch (preset) {
    case "ALL":
      return { allTime: true };
    case "TODAY":
      return { fromYmd: today, toYmd: today };
    case "YESTERDAY": {
      const d = addDaysYmd(today, -1);
      return { fromYmd: d, toYmd: d };
    }
    case "7DAYS":
    case "7D": {
      const lookback = opts?.sevenDaysLookback ?? 7;
      return { fromYmd: addDaysYmd(today, -lookback), toYmd: today };
    }
    case "THIS_MONTH":
      return { fromYmd: `${y}-${pad(m)}-01`, toYmd: today };
    case "LAST_MONTH": {
      const firstD = new Date(Date.UTC(y, m - 2, 1));
      const lastD = new Date(Date.UTC(y, m - 1, 0));
      const first = `${firstD.getUTCFullYear()}-${pad(firstD.getUTCMonth() + 1)}-${pad(firstD.getUTCDate())}`;
      const last = `${lastD.getUTCFullYear()}-${pad(lastD.getUTCMonth() + 1)}-${pad(lastD.getUTCDate())}`;
      return { fromYmd: first, toYmd: last };
    }
    case "CUSTOM": {
      const from = (opts?.customStart || "").trim();
      const to = (opts?.customEnd || "").trim();
      if (!from) return { allTime: true };
      const cleanTo = to && to >= from ? to : from;
      return { fromYmd: from, toYmd: cleanTo };
    }
  }
}

function resolveTargetStores(
  currentStoreCode: string,
  stores: Array<Pick<StoreItem, "storeCode" | "storeName" | "businessDayStartMinute">>,
): StoreRangeDescriptor[] {
  if (currentStoreCode === "ALL") {
    return stores.map((s) => ({
      storeCode: s.storeCode,
      storeName: s.storeName,
      businessDayStartMinute: s.businessDayStartMinute,
    }));
  }
  const found = stores.find((s) => s.storeCode === currentStoreCode);
  return [
    found
      ? {
          storeCode: found.storeCode,
          storeName: found.storeName,
          businessDayStartMinute: found.businessDayStartMinute,
        }
      : {
          storeCode: currentStoreCode,
          storeName: currentStoreCode,
          businessDayStartMinute: businessDayStartFor(currentStoreCode),
        },
  ];
}

export interface UseRangeBillsParams {
  currentStoreCode: string;
  stores: Array<Pick<StoreItem, "storeCode" | "storeName" | "businessDayStartMinute">>;
  fromYmd?: string;
  toYmd?: string;
  allTime?: boolean;
  liveBills: HistoryOrder[];
  liveLoaded: boolean;
  enabled?: boolean;
}

/**
 * Trả danh sách hóa đơn cho khoảng ngày yêu cầu:
 * - Nếu chỉ là HÔM NAY: dùng thẳng `liveBills` realtime, 0 query thừa.
 * - Nếu là ngày khác / nhiều ngày / "Tất cả": đọc 1 lần theo khoảng ngày từ RTDB (có cache TTL 5 phút cho ngày cũ),
 *   kết hợp lớp `liveBills` mới nhất nếu khoảng lọc có chứa hôm nay.
 */
export function useRangeBills({
  currentStoreCode,
  stores,
  fromYmd,
  toYmd,
  allTime = false,
  liveBills,
  liveLoaded,
  enabled = true,
}: UseRangeBillsParams): { bills: HistoryOrder[]; loading: boolean; error: string } {
  const targetStores = useMemo(
    () => resolveTargetStores(currentStoreCode, stores),
    [currentStoreCode, stores],
  );
  const storesKey = useMemo(
    () =>
      targetStores
        .map(
          (s) =>
            `${s.storeCode}:${normalizeBusinessDayStart(s.businessDayStartMinute ?? businessDayStartFor(s.storeCode))}`,
        )
        .join(","),
    [targetStores],
  );

  const scopedLiveBills = useMemo(() => {
    if (currentStoreCode === "ALL") return liveBills;
    return liveBills.filter((b) => !b.storeCode || b.storeCode === currentStoreCode);
  }, [liveBills, currentStoreCode]);

  const useLiveOnly = useMemo(() => {
    if (!enabled || allTime || !fromYmd || !toYmd || targetStores.length === 0) return false;
    const now = Date.now();
    return targetStores.every((s) =>
      isTodayOnlyRange(
        fromYmd,
        toYmd,
        normalizeBusinessDayStart(s.businessDayStartMinute ?? businessDayStartFor(s.storeCode)),
        now,
      ),
    );
  }, [enabled, allTime, fromYmd, toYmd, targetStores]);

  const includesToday = useMemo(() => {
    if (allTime) return true;
    if (!fromYmd || !toYmd || targetStores.length === 0) return false;
    const now = Date.now();
    return targetStores.some((s) =>
      rangeIncludesToday(
        fromYmd,
        toYmd,
        normalizeBusinessDayStart(s.businessDayStartMinute ?? businessDayStartFor(s.storeCode)),
        now,
      ),
    );
  }, [allTime, fromYmd, toYmd, targetStores]);

  const [rev, setRev] = useState(0);
  useEffect(() => onRangeBillsInvalidated(() => setRev((r) => r + 1)), []);

  const baseKey = enabled && !useLiveOnly ? `${storesKey}|${allTime ? "ALL" : `${fromYmd ?? ""}..${toYmd ?? ""}`}` : "";
  const requestKey = baseKey ? `${baseKey}|${rev}` : "";

  const [fetched, setFetched] = useState<{ baseKey: string; requestKey: string; bills: HistoryOrder[]; error: string }>({
    baseKey: "",
    requestKey: "",
    bills: [],
    error: "",
  });

  useEffect(() => {
    if (!requestKey || targetStores.length === 0) return;
    let alive = true;
    fetchMultiStoreBillsInRange(db, targetStores, {
      fromYmd,
      toYmd,
      allTime,
    })
      .then((list) => {
        if (alive) {
          setFetched({ baseKey, requestKey, bills: list, error: "" });
        }
      })
      .catch((e: unknown) => {
        if (alive) {
          setFetched({
            baseKey,
            requestKey,
            bills: [],
            error: e instanceof Error ? e.message : String(e),
          });
        }
      });
    return () => {
      alive = false;
    };
  }, [baseKey, requestKey, targetStores, fromYmd, toYmd, allTime]);

  const bills = useMemo(() => {
    if (!enabled) return [];
    if (useLiveOnly) return scopedLiveBills;
    if (!baseKey || targetStores.length === 0) return [];
    const baseList = fetched.baseKey === baseKey ? fetched.bills : [];
    if (!includesToday) return baseList;
    if (fetched.baseKey !== baseKey) return scopedLiveBills;
    return deduplicateBills([...baseList, ...scopedLiveBills]);
  }, [enabled, useLiveOnly, scopedLiveBills, baseKey, targetStores.length, fetched, includesToday]);

  const loading = useMemo(() => {
    if (!enabled) return false;
    if (useLiveOnly) return !liveLoaded && scopedLiveBills.length === 0;
    if (targetStores.length === 0) return true;
    return fetched.baseKey !== baseKey;
  }, [enabled, useLiveOnly, liveLoaded, scopedLiveBills.length, targetStores.length, fetched.baseKey, baseKey]);

  const error = useLiveOnly || fetched.baseKey !== baseKey ? "" : fetched.error;
  return { bills, loading, error };
}

export interface ActingUserLike {
  uid?: string;
  username?: string;
  roleId?: string;
  role?: string;
  isRootOwner?: boolean;
  customPermissions?: string[];
}

export interface UseRangeShiftsParams {
  currentStoreCode: string;
  stores: Array<Pick<StoreItem, "storeCode" | "storeName" | "businessDayStartMinute">>;
  fromYmd?: string;
  toYmd?: string;
  allTime?: boolean;
  liveShifts: CashShiftItem[];
  actingUser: ActingUserLike | null | undefined;
  enabled?: boolean;
}

/**
 * Trả danh sách ca két theo khoảng ngày:
 * - Nếu chỉ HÔM NAY: dùng `liveShifts` (giới hạn 100 ca mới nhất trong context).
 * - Nếu khoảng ngày khác / "Tất cả": query `cash_shifts` theo `openedAt` rồi `scopeShifts` đúng phân quyền.
 */
export function useRangeShifts({
  currentStoreCode,
  stores,
  fromYmd,
  toYmd,
  allTime = false,
  liveShifts,
  actingUser,
  enabled = true,
}: UseRangeShiftsParams): { shifts: CashShiftItem[]; loading: boolean } {
  const targetStores = useMemo(
    () => resolveTargetStores(currentStoreCode, stores),
    [currentStoreCode, stores],
  );
  const storesKey = useMemo(
    () =>
      targetStores
        .map(
          (s) =>
            `${s.storeCode}:${normalizeBusinessDayStart(s.businessDayStartMinute ?? businessDayStartFor(s.storeCode))}`,
        )
        .join(","),
    [targetStores],
  );

  const scopedLiveShifts = useMemo(() => {
    if (currentStoreCode === "ALL") return liveShifts;
    return liveShifts.filter((s) => !s.storeCode || s.storeCode === currentStoreCode);
  }, [liveShifts, currentStoreCode]);

  const useLiveOnly = useMemo(() => {
    if (!enabled || allTime || !fromYmd || !toYmd || targetStores.length === 0) return false;
    const now = Date.now();
    return targetStores.every((s) =>
      isTodayOnlyRange(
        fromYmd,
        toYmd,
        normalizeBusinessDayStart(s.businessDayStartMinute ?? businessDayStartFor(s.storeCode)),
        now,
      ),
    );
  }, [enabled, allTime, fromYmd, toYmd, targetStores]);

  const includesToday = useMemo(() => {
    if (allTime) return true;
    if (!fromYmd || !toYmd || targetStores.length === 0) return false;
    const now = Date.now();
    return targetStores.some((s) =>
      rangeIncludesToday(
        fromYmd,
        toYmd,
        normalizeBusinessDayStart(s.businessDayStartMinute ?? businessDayStartFor(s.storeCode)),
        now,
      ),
    );
  }, [allTime, fromYmd, toYmd, targetStores]);

  const [rev, setRev] = useState(0);
  useEffect(() => onRangeBillsInvalidated(() => setRev((r) => r + 1)), []);

  const canViewAll = hasPermission(actingUser as never, "VIEW_ALL_SHIFTS");
  const baseKey = enabled && !useLiveOnly ? `${storesKey}|${allTime ? "ALL" : `${fromYmd ?? ""}..${toYmd ?? ""}`}` : "";
  const requestKey = baseKey ? `${baseKey}|${rev}` : "";

  const [fetched, setFetched] = useState<{ baseKey: string; shifts: CashShiftItem[] }>({
    baseKey: "",
    shifts: [],
  });

  useEffect(() => {
    if (!requestKey || targetStores.length === 0) return;
    let alive = true;
    fetchMultiStoreShiftsInRange(db, targetStores, { fromYmd, toYmd, allTime })
      .then((list) => {
        if (alive) setFetched({ baseKey, shifts: list as CashShiftItem[] });
      })
      .catch(() => {
        if (alive) setFetched({ baseKey, shifts: [] });
      });
    return () => {
      alive = false;
    };
  }, [baseKey, requestKey, targetStores, fromYmd, toYmd, allTime]);

  const shifts = useMemo(() => {
    if (!enabled) return [];
    if (useLiveOnly) return scopedLiveShifts;
    if (!baseKey || targetStores.length === 0 || fetched.baseKey !== baseKey) return scopedLiveShifts;
    const scoped = scopeShifts(
      fetched.shifts,
      { uid: actingUser?.uid, username: actingUser?.username },
      canViewAll,
    );
    if (!includesToday) return scoped;
    const map = new Map<string, CashShiftItem>();
    for (const s of scoped) {
      const k = `${s.storeCode || ""}:${s.id || s.shiftId || s.shiftCode}`;
      map.set(k, s);
    }
    for (const s of scopedLiveShifts) {
      const k = `${s.storeCode || ""}:${s.id || s.shiftId || s.shiftCode}`;
      map.set(k, s);
    }
    const merged = Array.from(map.values());
    merged.sort((a, b) => Number(b.openedAt || b.startTime || 0) - Number(a.openedAt || a.startTime || 0));
    return merged;
  }, [
    enabled,
    useLiveOnly,
    scopedLiveShifts,
    baseKey,
    targetStores.length,
    fetched,
    actingUser?.uid,
    actingUser?.username,
    canViewAll,
    includesToday,
  ]);

  const loading = enabled && !useLiveOnly && targetStores.length > 0 && fetched.baseKey !== baseKey;
  return { shifts, loading };
}
