import { describe, expect, it } from "vitest";
import { calculateCategoryReport, calculateOverviewReport, calculateProductReport, type HistoryOrder } from "../lib/reports";
import { allocateOrderDiscount, splitBillLines } from "../lib/topping-split";
import { soldItemRows } from "../lib/staff-sales-report";

const line = (productId: number, name: string, price: number, quantity: number, extra: Record<string, unknown> = {}) =>
  ({ productId, name, price, quantity, category: "TRÀ TRÁI CÂY", ...extra });

// Hóa đơn giảm 10% cả đơn + 1 hóa đơn có giảm tay trên món + 1 hóa đơn đổi điểm
const bills: HistoryOrder[] = [
  { id: "b1", status: "PAID", subTotal: 50000, totalDiscount: 5000, afterDiscount: 45000, finalAmount: 45000,
    discounts: [{ promoCode: "G10", amount: 5000 }],
    items: [line(1, "Trà Olong Chanh", 20000, 1), line(2, "Trà Olong Xoài", 30000, 1)] },
  { id: "b2", status: "PAID", subTotal: 60000, totalDiscount: 15000, itemDiscounts: 15000, finalAmount: 45000,
    items: [line(2, "Trà Olong Xoài", 30000, 2, { lineDiscountTotal: 15000 })] },
  { id: "b3", status: "PAID", subTotal: 30000, totalDiscount: 10000, pointsDiscount: 10000, finalAmount: 20000,
    items: [line(1, "Trà Olong Chanh", 20000, 1), line(3, "Thạch dừa", 5000, 2, { category: "THẠCH" })] },
  { id: "b4", status: "CANCELLED", subTotal: 99000, totalDiscount: 9000, items: [line(1, "Trà Olong Chanh", 99000, 1)] },
];

describe("Hiệu suất món ăn: giảm giá = giảm giá món + giảm giá đơn", () => {
  it("doanh thu thuần các món cộng lại = doanh thu sau giảm giá của tổng quan", () => {
    const products = calculateProductReport(bills);
    const o = calculateOverviewReport(bills);
    const sum = (k: "grossRevenue" | "totalDiscount" | "netRevenue") => products.reduce((s, p) => s + p[k], 0);
    expect(sum("grossRevenue")).toBe(140000);
    expect(sum("totalDiscount")).toBe(o.totalDiscount);
    expect(sum("netRevenue")).toBe(o.afterDiscount);
    for (const p of products) expect(p.totalDiscount).toBe(p.itemDiscount + p.orderDiscount);
  });

  it("giảm giá đơn chia theo tiền sau giảm món", () => {
    const products = calculateProductReport(bills);
    const chanh = products.find((p) => p.productName === "Trà Olong Chanh")!;
    const xoai = products.find((p) => p.productName === "Trà Olong Xoài")!;
    const thach = products.find((p) => p.productName === "Thạch dừa")!;
    // b1: 5.000 chia 20k/30k → 2.000 / 3.000; b3: 10.000 chia 20k/10k → 6.667 / 3.333
    expect(chanh.orderDiscount).toBe(2000 + 6667);
    expect(xoai.itemDiscount).toBe(15000);
    expect(xoai.orderDiscount).toBe(3000);
    expect(xoai.netRevenue).toBe(90000 - 18000);
    expect(thach.orderDiscount).toBe(3333);
    expect(thach.netRevenue).toBe(10000 - 3333);
  });

  it("nhóm hàng và dòng món bán theo nhân viên cũng trừ giảm giá đơn", () => {
    const cats = calculateCategoryReport(bills);
    expect(cats.reduce((s, c) => s + c.netRevenue, 0)).toBe(calculateOverviewReport(bills).afterDiscount);
    const rows = soldItemRows(bills);
    expect(rows.reduce((s, r) => s + r.netAmount, 0)).toBe(calculateOverviewReport(bills).afterDiscount);
    for (const r of rows) expect(r.discountAmount).toBe(r.itemDiscount + r.orderDiscount);
  });

  it("không có giảm giá đơn thì không chia; giảm giá không vượt tiền món", () => {
    expect(allocateOrderDiscount([{ grossRevenue: 10000, itemDiscount: 2000 }], 2000)).toEqual([0]);
    expect(allocateOrderDiscount([{ grossRevenue: 10000, itemDiscount: 0 }, { grossRevenue: 5000, itemDiscount: 0 }], 999999)).toEqual([10000, 5000]);
    expect(allocateOrderDiscount([], 5000)).toEqual([]);
    // Hóa đơn cũ không có totalDiscount: dùng giảm món + discounts + đổi điểm
    const legacy = splitBillLines({ id: "x", subTotal: 40000, discounts: [{ amount: 4000 }], pointsDiscount: 2000, items: [line(1, "A", 40000, 1)] });
    expect(legacy[0].parts[0].orderDiscount).toBe(6000);
    expect(legacy[0].parts[0].netRevenue).toBe(34000);
  });
});
