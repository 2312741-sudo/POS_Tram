import { describe, it, expect } from "vitest";
import {
  evaluateGoodsCheck,
  soldQtyLookup,
  goodsCheckId,
  parseQty,
  diffLabel,
  linesFromDoc,
  conversionsFromRaw,
  conversionKey,
  parseFactor,
  fmtQty,
  soldSourcesFor,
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

  it("bộ quy đổi: Chanh 1L3 = 2 Túi chanh tươi → số bán của túi chanh gồm cả món gộp", () => {
    const b = [
      bill("c1", [{ productId: 20, name: "Chanh 1L3", quantity: 4 }, { productId: 21, name: "Túi chanh tươi", quantity: 1 }]),
      bill("c2", [{ productId: 22, name: "Trà chanh ly", quantity: 3 }]),
    ];
    const conversions = conversionsFromRaw({
      p_20: { productId: "20", productName: "Chanh 1L3", components: [{ name: "Túi chanh tươi", productId: "21", qty: 2 }] },
      p_22: { productId: "22", productName: "Trà chanh ly", components: [{ name: "Túi chanh tươi", productId: "21", qty: 0.5 }] },
      bad: { productId: "9", productName: "X", components: [{ name: "Y", qty: 0 }] },
    });
    expect(conversions.length).toBe(2);
    const sold = soldQtyLookup(b, { conversions });
    const r = evaluateGoodsCheck(
      [
        { productId: "21", productName: "Túi chanh tươi", outQty: 12, returnQty: 1 },
        { productId: "20", productName: "Chanh 1L3", outQty: 0, returnQty: 0 },
      ],
      sold,
    );
    expect(r.rows[0]).toMatchObject({ soldQty: 10.5, usedQty: 11, diff: 0.5 });
    // món gộp không còn tự tính số bán cho chính nó
    expect(r.rows[1].soldQty).toBe(0);
    expect(diffLabel(r.rows[0].diff)).toBe("Thiếu 0,5");
    expect(soldSourcesFor({ productId: "21", productName: "Túi chanh tươi" }, sold).map((x) => [x.name, x.qty, x.factor])).toEqual([
      ["Chanh 1L3", 4, 2],
      ["Túi chanh tươi", 1, 1],
      ["Trà chanh ly", 3, 0.5],
    ]);
    // hàng ngoài thực đơn (không mã) khớp theo tên
    const r2 = evaluateGoodsCheck([{ productId: "", productName: "túi chanh tươi", outQty: 11, returnQty: 0 }], soldQtyLookup(b.slice(0, 1), {
      conversions: conversionsFromRaw([{ productName: "Chanh 1L3", components: [{ name: "Túi Chanh Tươi", qty: 2 }] }]),
    }));
    expect(r2.rows[0]).toMatchObject({ soldQty: 9, diff: 2 });
  });

  it("tiện ích quy đổi", () => {
    expect(conversionKey("20", "Chanh 1L3")).toBe("p_20");
    expect(conversionKey("", "Chanh 1L3")).toBe("n_chanh 1l3");
    expect(parseFactor("0,5")).toBe(0.5);
    expect(parseFactor("2")).toBe(2);
    expect(parseFactor("abc")).toBe(0);
    expect(fmtQty(10.5)).toBe("10,5");
    expect(fmtQty(3)).toBe("3");
    expect(fmtQty(1 / 3)).toBe("0,33");
  });
});
