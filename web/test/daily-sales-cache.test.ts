import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { invalidateRangeBillsCache } from "../lib/bill-range";
import { setBusinessDayConfig } from "../lib/business-day";
import {
  aggregateDailySummaries,
  clearDailySalesCacheForTests,
  comparePercent,
  enumerateYmdRange,
  loadDailySalesStoreCache,
  saveDailySalesStoreCache,
  summarizeDailySales,
  emptyDailySalesSummary,
} from "../lib/daily-sales-cache";
import { calculateRevenueByPeriod, type HistoryOrder } from "../lib/reports";

function vnEpochMs(y: number, m: number, d: number, h: number, min: number): number {
  return Date.UTC(y, m - 1, d, h, min) - 7 * 3600_000;
}

describe("D.1 — daily-sales-cache (Web)", () => {
  beforeEach(() => {
    setBusinessDayConfig({ TRAM01: 0 }, 0);
    clearDailySalesCacheForTests();
  });

  afterEach(() => {
    setBusinessDayConfig({ TRAM01: 0 }, 0);
    clearDailySalesCacheForTests();
  });

  it("summarizeDailySales khớp 100% với calculateRevenueByPeriod(DAY) (hỗn hợp, giảm giá, cutoff 04:00, khử trùng)", () => {
    const startMinute = 240;
    setBusinessDayConfig({ TRAM01: startMinute }, startMinute);

    const bills: HistoryOrder[] = [
      {
        id: "B1",
        billCode: "HD-01",
        storeCode: "TRAM01",
        tableName: "Bàn 1",
        createdAt: vnEpochMs(2026, 12, 1, 10, 0),
        timestamp: vnEpochMs(2026, 12, 1, 10, 5),
        status: "PAID",
        items: [],
        subTotal: 150000,
        totalDiscount: 20000,
        vatAmount: 5000,
        finalAmount: 135000,
        totalAmount: 135000,
        paymentMethod: "CASH",
      },
      {
        id: "B1",
        billCode: "HD-01",
        storeCode: "TRAM01",
        tableName: "Bàn 1",
        createdAt: vnEpochMs(2026, 12, 1, 10, 0),
        timestamp: vnEpochMs(2026, 12, 1, 10, 5),
        status: "PAID",
        items: [],
        subTotal: 150000,
        totalDiscount: 20000,
        vatAmount: 5000,
        finalAmount: 135000,
        totalAmount: 135000,
        paymentMethod: "CASH",
      },
      {
        id: "B2",
        billCode: "HD-02",
        storeCode: "TRAM01",
        tableName: "Bàn 2",
        createdAt: vnEpochMs(2026, 12, 2, 1, 20),
        timestamp: vnEpochMs(2026, 12, 2, 1, 30), // trước 04:00 -> thuộc 2026-12-01
        status: "PAID",
        items: [],
        subTotal: 200000,
        totalDiscount: 10000,
        vatAmount: 0,
        finalAmount: 190000,
        totalAmount: 190000,
        paymentMethod: "SPLIT",
        paymentSplits: [
          { method: "CASH", amount: 70000 },
          { method: "TRANSFER_QR", amount: 120000 },
        ],
      },
      {
        id: "B3",
        billCode: "HD-03",
        storeCode: "TRAM01",
        tableName: "Bàn 3",
        createdAt: vnEpochMs(2026, 12, 2, 14, 0),
        timestamp: vnEpochMs(2026, 12, 2, 14, 15),
        status: "PAID",
        items: [],
        subTotal: 300000,
        totalDiscount: 0,
        vatAmount: 0,
        finalAmount: 300000,
        totalAmount: 300000,
        paymentMethod: "CARD",
      },
      {
        id: "B4",
        billCode: "HD-04",
        storeCode: "TRAM01",
        tableName: "Bàn 4",
        createdAt: vnEpochMs(2026, 12, 2, 15, 0),
        cancelledAt: vnEpochMs(2026, 12, 2, 15, 10),
        timestamp: vnEpochMs(2026, 12, 2, 15, 10),
        status: "CANCELLED",
        items: [],
        subTotal: 80000,
        totalDiscount: 0,
        vatAmount: 0,
        finalAmount: 80000,
        totalAmount: 80000,
        paymentMethod: "CASH",
      },
    ];

    const periodItems = calculateRevenueByPeriod(bills, "DAY");
    const periodByYmd = new Map(periodItems.map((i) => [i.periodKey, i]));

    const dailyMap = summarizeDailySales(bills, startMinute);
    expect(dailyMap.size).toBe(2);
    expect(Array.from(dailyMap.keys()).sort()).toEqual(["2026-12-01", "2026-12-02"]);

    for (const [ymd, summary] of dailyMap.entries()) {
      const expected = periodByYmd.get(ymd)!;
      expect(summary.paidBillsCount).toBe(expected.billCount);
      expect(summary.grossRevenue).toBe(expected.grossRevenue);
      expect(summary.totalDiscount).toBe(expected.discountAmount);
      expect(summary.vatAmount).toBe(expected.vatAmount);
      expect(summary.netRevenue).toBe(expected.netRevenue);
      expect(summary.cashRevenue).toBe(expected.cashRevenue);
      expect(summary.qrRevenue).toBe(expected.qrRevenue);
      expect(summary.cardRevenue).toBe(expected.cardRevenue);
    }

    expect(dailyMap.get("2026-12-02")?.cancelledBillsCount).toBe(1);

    const totals = aggregateDailySummaries(Array.from(dailyMap.values()), 2);
    expect(totals.netRevenue).toBe(625000);
    expect(totals.paidBillsCount).toBe(3);
    expect(comparePercent(625000, 500000)).toBe(25);
    expect(comparePercent(100000, 0)).toBeNull();
    expect(enumerateYmdRange("2026-12-01", "2026-12-03")).toEqual([
      "2026-12-01",
      "2026-12-02",
      "2026-12-03",
    ]);
  });

  it("chỉ cache ngày đã qua (< todayYmd) và invalidateRangeBillsCache xóa luôn daily cache", () => {
    saveDailySalesStoreCache(
      "TRAM01",
      240,
      {
        "2026-12-01": {
          ...emptyDailySalesSummary("2026-12-01", 240),
          paidBillsCount: 15,
          netRevenue: 1500000,
        },
        "2026-12-03": {
          ...emptyDailySalesSummary("2026-12-03", 240),
          paidBillsCount: 4,
          netRevenue: 400000,
        },
      },
      "2026-12-03",
    );

    const cached = loadDailySalesStoreCache("TRAM01", 240);
    expect(cached["2026-12-01"]?.netRevenue).toBe(1500000);
    expect(cached["2026-12-03"]).toBeUndefined();

    invalidateRangeBillsCache("TRAM01");
    expect(loadDailySalesStoreCache("TRAM01", 240)).toEqual({});
  });
});
