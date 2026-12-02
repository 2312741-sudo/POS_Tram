import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  addDaysYmd,
  buildBusinessRangeBounds,
  clearRangeBillsCacheForTests,
  extractBoundedFromFullNode,
  isTodayOnlyRange,
  mergeRawSnapshots,
  rangeIncludesToday,
  ymdFromEpochMs,
} from "../lib/bill-range";
import { sanitizeHistoryOrder } from "../lib/bill-sanitize";
import { setBusinessDayConfig } from "../lib/business-day";
import { calculateCampaignReport } from "../lib/promotion-report";
import {
  calculateCashShiftReport,
  calculateOverviewReport,
  calculatePaymentMethodsReport,
  calculateProductReport,
  deduplicateBills,
  mergeHistoryAndBills,
  type CashShiftItem,
  type HistoryOrder,
} from "../lib/reports";
import { inReportRange } from "../lib/staff-sales-report";
import { presetToYmdRange } from "../lib/use-bills-range";

function rawBill(opts: {
  id: string;
  createdAt: number;
  closedAt?: number;
  cancelledAt?: number;
  timestamp?: number | string;
  status?: string;
  subTotal?: number;
  totalDiscount?: number;
  finalAmount?: number;
  paymentMethod?: string;
  shiftId?: string;
  storeCode?: string;
  items?: unknown[];
  discounts?: unknown[];
}) {
  const subTotal = opts.subTotal ?? 50_000;
  const totalDiscount = opts.totalDiscount ?? 0;
  const finalAmount = opts.finalAmount ?? subTotal - totalDiscount;
  return {
    id: opts.id,
    billCode: `HD-${opts.id}`,
    tableName: "Bàn 01",
    zone: "Trong",
    status: opts.status ?? "PAID",
    staffUsername: "cashier1",
    staffFullName: "Thu Ngân 1",
    createdAt: opts.createdAt,
    ...(opts.closedAt !== undefined ? { closedAt: opts.closedAt } : {}),
    ...(opts.cancelledAt !== undefined ? { cancelledAt: opts.cancelledAt } : {}),
    ...(opts.timestamp !== undefined ? { timestamp: opts.timestamp } : {}),
    ...(opts.shiftId ? { shiftId: opts.shiftId } : {}),
    ...(opts.storeCode ? { storeCode: opts.storeCode } : {}),
    subTotal,
    totalDiscount,
    discountAmount: totalDiscount,
    finalAmount,
    totalAmount: finalAmount,
    paymentMethod: opts.paymentMethod ?? "CASH",
    ...(opts.discounts ? { discounts: opts.discounts } : {}),
    itemsJson: JSON.stringify(
      opts.items ?? [
        {
          productId: 1,
          name: "Trà chanh",
          price: subTotal,
          quantity: 1,
          orderedBy: "staff1",
          orderedByName: "NV 1",
        },
      ],
    ),
  };
}

describe("bill-range bounds & helpers", () => {
  beforeEach(() => {
    clearRangeBillsCacheForTests();
    setBusinessDayConfig({ TRAM01: 240, TRAM02: 0 }, 0);
  });

  afterEach(() => {
    setBusinessDayConfig({}, 0);
  });

  it("computes UTC+7 business day bounds for 00:00 and 04:00 cutoff", () => {
    const bZero = buildBusinessRangeBounds("2026-12-02", "2026-12-02", 0);
    expect(bZero.fromMs).toBe(Date.UTC(2026, 11, 1, 17, 0, 0, 0));
    expect(bZero.toMs).toBe(Date.UTC(2026, 11, 2, 16, 59, 59, 999));

    const b04 = buildBusinessRangeBounds("2026-12-02", "2026-12-02", 240);
    expect(b04.fromMs).toBe(Date.UTC(2026, 11, 1, 21, 0, 0, 0));
    expect(b04.toMs).toBe(Date.UTC(2026, 11, 2, 20, 59, 59, 999));

    // Swapped bounds normalize cleanly
    const swapped = buildBusinessRangeBounds("2026-12-05", "2026-12-02", 240);
    expect(swapped.fromMs).toBe(b04.fromMs);
    expect(swapped.toMs).toBe(buildBusinessRangeBounds("2026-12-05", "2026-12-05", 240).toMs);

    expect(addDaysYmd("2026-12-02", -6)).toBe("2026-11-26");
    expect(ymdFromEpochMs(Date.UTC(2026, 11, 2, 18, 30), 240)).toBe("2026-12-02"); // 01:30 AM 03/12 UTC+7 -> 02/12
  });

  it("detects today-only & includes-today across rollover", () => {
    // 02:00 AM 03/12 UTC+7 (= 19:00 UTC 02/12) -> business date is still 2026-12-02 when startMinute=240
    const twoAmDec3 = Date.UTC(2026, 11, 2, 19, 0, 0);
    expect(isTodayOnlyRange("2026-12-02", "2026-12-02", 240, twoAmDec3)).toBe(true);
    expect(isTodayOnlyRange("2026-12-02", "2026-12-02", 0, twoAmDec3)).toBe(false);
    expect(rangeIncludesToday("2026-11-25", "2026-12-02", 240, twoAmDec3)).toBe(true);
    expect(rangeIncludesToday("2026-11-01", "2026-11-30", 240, twoAmDec3)).toBe(false);
  });

  it("maps presets consistently with both 6-day and 7-day lookbacks", () => {
    const now = Date.UTC(2026, 11, 2, 10, 0); // 17:00 02/12 UTC+7
    expect(presetToYmdRange("TODAY", now, 240)).toEqual({ fromYmd: "2026-12-02", toYmd: "2026-12-02" });
    expect(presetToYmdRange("YESTERDAY", now, 240)).toEqual({ fromYmd: "2026-12-01", toYmd: "2026-12-01" });
    expect(presetToYmdRange("7DAYS", now, 240, { sevenDaysLookback: 6 })).toEqual({ fromYmd: "2026-11-26", toYmd: "2026-12-02" });
    expect(presetToYmdRange("7DAYS", now, 240, { sevenDaysLookback: 7 })).toEqual({ fromYmd: "2026-11-25", toYmd: "2026-12-02" });
    expect(presetToYmdRange("THIS_MONTH", now, 240)).toEqual({ fromYmd: "2026-12-01", toYmd: "2026-12-02" });
    expect(presetToYmdRange("LAST_MONTH", now, 240)).toEqual({ fromYmd: "2026-11-01", toYmd: "2026-11-30" });
    expect(presetToYmdRange("CUSTOM", now, 240, { customStart: "2026-10-01", customEnd: "2026-10-31" })).toEqual({ fromYmd: "2026-10-01", toYmd: "2026-10-31" });
    expect(presetToYmdRange("CUSTOM", now, 240)).toEqual({ allTime: true });
    expect(presetToYmdRange("ALL", now, 240)).toEqual({ allTime: true });
  });

  it("merges raw snapshots cleanly from maps and arrays", () => {
    const merged = mergeRawSnapshots([
      { B1: { id: "B1", a: 1 }, invalid: "str" },
      [null, { id: "B2", b: 2 }],
    ]);
    expect(Object.keys(merged).sort()).toEqual(["1", "B1"]);
  });

  it("matches full-node vs bounded 6-query + legacy probe on edge cases and ALL stores", () => {
    const dec01Noon = Date.UTC(2026, 11, 1, 5, 0); // 12:00 01/12 UTC+7
    const dec02Day = Date.UTC(2026, 11, 2, 7, 0); // 14:00 02/12 UTC+7
    const dec03At0130 = Date.UTC(2026, 11, 2, 18, 30); // 01:30 03/12 UTC+7 (TRAM01: 02/12, TRAM02: 03/12)
    const nov27 = Date.UTC(2026, 10, 27, 4, 0);

    const tram01Bills: Record<string, Record<string, unknown>> = {
      late_night_dec2: rawBill({
        id: "late_night_dec2",
        storeCode: "TRAM01",
        shiftId: "SHIFT_DEC2",
        createdAt: dec03At0130 - 60_000,
        closedAt: dec03At0130,
        timestamp: dec03At0130,
        subTotal: 65_000,
        totalDiscount: 5_000,
        discounts: [{ campaignId: "CB1", campaignName: "Combo Sáng", campaignType: "BUYXGETY", amount: 5_000, comboCount: 1 }],
      }),
      long_open_paid_dec2: rawBill({
        id: "long_open_paid_dec2",
        storeCode: "TRAM01",
        shiftId: "SHIFT_DEC2",
        createdAt: nov27,
        closedAt: dec02Day,
        timestamp: dec02Day,
        subTotal: 90_000,
        paymentMethod: "TRANSFER_QR",
      }),
      cancelled_next_day: rawBill({
        id: "cancelled_next_day",
        storeCode: "TRAM01",
        shiftId: "SHIFT_DEC1",
        status: "CANCELLED",
        createdAt: dec01Noon - 60_000,
        closedAt: dec01Noon,
        timestamp: dec01Noon,
        cancelledAt: dec02Day + 3600_000, // cancelled on Dec 02!
        subTotal: 40_000,
      }),
      legacy_iso_bill: rawBill({
        id: "legacy_iso_bill",
        storeCode: "TRAM01",
        shiftId: "SHIFT_DEC2",
        createdAt: dec02Day - 10_000,
        closedAt: dec02Day,
        timestamp: "2026-12-02T14:00:00.000+07:00",
        subTotal: 35_000,
      }),
    };

    const tram01History: Record<string, Record<string, unknown>> = {
      late_night_dec2: {
        id: "late_night_dec2",
        storeCode: "TRAM01",
        status: "PAID",
        timestamp: dec03At0130,
        finalAmount: 60_000,
      },
      cancelled_next_day: {
        id: "cancelled_next_day",
        storeCode: "TRAM01",
        status: "CANCELLED",
        timestamp: dec01Noon,
        cancelledAt: dec02Day + 3600_000,
      },
    };

    const tram02Bills: Record<string, Record<string, unknown>> = {
      t2_early_dec3: rawBill({
        id: "t2_early_dec3",
        storeCode: "TRAM02",
        createdAt: dec03At0130 - 5_000,
        closedAt: dec03At0130,
        timestamp: dec03At0130, // TRAM02 has startMinute=0, so this belongs to 2026-12-03!
        subTotal: 70_000,
      }),
      t2_dec2: rawBill({
        id: "t2_dec2",
        storeCode: "TRAM02",
        createdAt: dec02Day - 5_000,
        closedAt: dec02Day,
        timestamp: dec02Day,
        subTotal: 80_000,
      }),
    };

    const parseStore = (
      hist: Record<string, unknown> | null,
      bills: Record<string, unknown> | null,
      storeCode: string,
    ): HistoryOrder[] =>
      deduplicateBills(
        mergeHistoryAndBills(hist, bills).map(([id, rec]) => {
          const s = sanitizeHistoryOrder(rec, id);
          s.storeCode = s.storeCode || storeCode;
          return s;
        }),
      );

    // Compare across single store (TRAM01) and ALL stores (TRAM01 start=240 + TRAM02 start=0)
    for (const [fromYmd, toYmd] of [
      ["2026-12-01", "2026-12-01"],
      ["2026-12-02", "2026-12-02"],
      ["2026-12-03", "2026-12-03"],
      ["2026-12-01", "2026-12-03"],
    ]) {
      const fullAll = deduplicateBills([
        ...parseStore(tram01History, tram01Bills, "TRAM01"),
        ...parseStore(null, tram02Bills, "TRAM02"),
      ]).filter((b) => inReportRange(b, { from: fromYmd, to: toYmd }));

      const b1Bounds = buildBusinessRangeBounds(fromYmd, toYmd, 240);
      const b1Extracted = extractBoundedFromFullNode(tram01Bills, tram01History, b1Bounds.fromMs, b1Bounds.toMs);
      const b2Bounds = buildBusinessRangeBounds(fromYmd, toYmd, 0);
      const b2Extracted = extractBoundedFromFullNode(tram02Bills, null, b2Bounds.fromMs, b2Bounds.toMs);

      const boundedAll = deduplicateBills([
        ...parseStore(b1Extracted.history, b1Extracted.bills, "TRAM01"),
        ...parseStore(b2Extracted.history, b2Extracted.bills, "TRAM02"),
      ]).filter((b) => inReportRange(b, { from: fromYmd, to: toYmd }));

      expect(boundedAll.map((b) => b.id).sort()).toEqual(fullAll.map((b) => b.id).sort());
      expect(calculateOverviewReport(boundedAll)).toEqual(calculateOverviewReport(fullAll));
      expect(calculatePaymentMethodsReport(boundedAll)).toEqual(calculatePaymentMethodsReport(fullAll));
      expect(calculateCampaignReport(boundedAll)).toEqual(calculateCampaignReport(fullAll));
      expect(calculateProductReport(boundedAll)).toEqual(calculateProductReport(fullAll));

      const shifts: CashShiftItem[] = [
        {
          id: "SHIFT_DEC2",
          shiftCode: "C-DEC2",
          storeCode: "TRAM01",
          staffUsername: "cashier1",
          staffFullName: "Thu Ngân 1",
          openedAt: dec02Day - 3600_000,
          closedAt: dec03At0130 + 3600_000,
          initialCash: 250_000,
          cashIn: 0,
          cashOut: 0,
          status: "CLOSED",
        },
      ];
      expect(calculateCashShiftReport(shifts, boundedAll)).toEqual(calculateCashShiftReport(shifts, fullAll));
    }
  });
});
