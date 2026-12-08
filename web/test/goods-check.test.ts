import { describe, it, expect } from "vitest";
import {
  evaluateGoodsCheck,
  soldQtyLookup,
  goodsCheckId,
  parseQty,
  diffLabel,
  linesFromDoc,
} from "../lib/goods-check";
import type { HistoryOrder } from "../lib/reports";

const bill = (id: string, items: Array<{ productId?: number | string; name: string; quantity: number }>, extra: Partial<HistoryOrder> = {}) =>
  ({ id, status: "PAID", finalAmount: 10000, timestamp: 1000, items: items.map((i) => ({ price: 10000, ...i })), ...extra }) as unknown as HistoryOrder;

describe("goods-check", () => {
  const bills = [
    bill("b1", [{ productId: 5, name: "Trà chanh", quantity: 3 }, { productId: 7, name: "Trà tắc", quantity: 1 }], { shiftId: "S1" }),
    bill("b2", [{ productId: 5, name: "Trà chanh", quantity: 2 }], { shiftId: "S2" }),
    bill("b3", [{ productId: 5, name: "Trà chanh", quantity: 10 }], { status: "CANCELLED", shiftId: "S1" }),
    bill("b4", [{ name: "Bánh tráng", quantity: 4 }], { shiftId: "S1" }),
  ];

  it("cả ngày: đã dùng = ra − về, chênh lệch = đã dùng − bán, bỏ đơn hủy", () => {
    const sold = soldQtyLookup(bills);
    const r = evaluateGoodsCheck(
      [
        { productId: "5", productName: "Trà chanh", outQty: 20, returnQty: 13 },
        { productId: "", productName: "bánh  tráng", outQty: 4, returnQty: 0 },
        { productId: "7", productName: "Trà tắc", outQty: 0, returnQty: 0 },
      ],
      sold,
    );
    expect(r.rows[0]).toMatchObject({ usedQty: 7, soldQty: 5, diff: 2 });
    expect(r.rows[1]).toMatchObject({ usedQty: 4, soldQty: 4, diff: 0 });
    expect(r.rows[2]).toMatchObject({ usedQty: 0, soldQty: 1, diff: -1 });
    expect(r.totalDiff).toBe(1);
  });

  it("theo ca: chỉ đếm hóa đơn của ca đó", () => {
    const shifts = [{ id: "S1", staffUsername: "a" }, { id: "S2", staffUsername: "b" }];
    const sold = soldQtyLookup(bills, { shiftId: "S1", shifts });
    const r = evaluateGoodsCheck([{ productId: "5", productName: "Trà chanh", outQty: 10, returnQty: 7 }], sold);
    expect(r.rows[0]).toMatchObject({ soldQty: 3, diff: 0 });
  });

  it("tiện ích", () => {
    expect(goodsCheckId("2026-12-08", null)).toBe("2026-12-08_DAY");
    expect(goodsCheckId("2026-12-08", "-Oab.c")).toBe("2026-12-08_-Oab_c");
    expect(parseQty("1.200")).toBe(1200);
    expect(parseQty("")).toBe(0);
    expect(diffLabel(0)).toBe("Khớp");
    expect(diffLabel(3)).toBe("Thiếu 3");
    expect(diffLabel(-2)).toBe("Dư 2");
    expect(linesFromDoc({ a: { productId: 5, productName: "X", outQty: "3", returnQty: 1 }, b: { productName: "" } })).toEqual([
      { productId: "5", productName: "X", unit: undefined, outQty: 3, returnQty: 1 },
    ]);
  });
});
