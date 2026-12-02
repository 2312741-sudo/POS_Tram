import { describe, expect, it, vi } from "vitest";
import type { HistoryOrder } from "../lib/reports";

// Giả lập nguồn hóa đơn theo khoảng ngày (máy khác hủy hóa đơn ngày cũ giữa 2 lần xem)
let serverBills: HistoryOrder[] = [];
vi.mock("../lib/bill-range", () => ({
  fetchStoreBillsInRange: vi.fn(async () => serverBills),
}));

import { fetchDailySalesRange, loadDailySalesStoreCache } from "../lib/daily-sales-cache";
import { setBusinessDayConfig } from "../lib/business-day";

const vn = (y: number, m: number, d: number, h: number) => Date.UTC(y, m - 1, d, h) - 7 * 3600_000;
const bill = (id: string, status: string, amount: number): HistoryOrder =>
  ({ id, status, storeCode: "TRAM01", paymentMethod: "CASH", subTotal: amount, finalAmount: amount, totalAmount: amount, timestamp: vn(2026, 12, 1, 10), createdAt: vn(2026, 12, 1, 10) }) as unknown as HistoryOrder;

describe("Tổng doanh số ngày cũ (target / so sánh tháng) không bị lưu cũ trong trình duyệt", () => {
  it("hóa đơn ngày cũ bị hủy ở máy khác → lần xem sau ra số mới; không ghi localStorage", async () => {
    setBusinessDayConfig({ TRAM01: 0 }, 0);
    const stores = [{ storeCode: "TRAM01", businessDayStartMinute: 0 }];
    serverBills = [bill("B1", "PAID", 50000), bill("B2", "PAID", 30000)];
    const first = await fetchDailySalesRange({} as never, stores, "2026-12-01", "2026-12-01", { nowMs: vn(2026, 12, 3, 10) });
    expect(first[0].netRevenue).toBe(80000);

    serverBills = [bill("B1", "PAID", 50000), bill("B2", "CANCELLED", 30000)]; // máy khác hủy B2
    const second = await fetchDailySalesRange({} as never, stores, "2026-12-01", "2026-12-01", { nowMs: vn(2026, 12, 3, 11) });
    expect(second[0].netRevenue).toBe(50000);
    expect(Object.keys(loadDailySalesStoreCache("TRAM01", 0))).toHaveLength(0);
  });
});
