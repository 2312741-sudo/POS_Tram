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
  goodsItemsFromRaw,
  goodsItemKey,
  goodsItemLabel,
  fmtQty,
  soldQtyFor,
  soldSourcesFor,
  unitInfo,
  checkSummaryLabel,
  evalQtyExpr,
  isQtyExpr,
  parseQtyInput,
  parseFactor,
} from "../lib/goods-check";
import type { HistoryOrder } from "../lib/reports";

type It = { productId?: number | string; name: string; quantity: number; selectedToppings?: unknown };
const bill = (id: string, items: It[], extra: Partial<HistoryOrder> = {}) =>
  ({ id, status: "PAID", finalAmount: 10000, timestamp: 1000, items: items.map((i) => ({ price: 10000, ...i })), ...extra }) as unknown as HistoryOrder;

describe("goods-check", () => {
  const bills = [
    bill("b1", [{ productId: 5, name: "Trà chanh", quantity: 3 }, { productId: 7, name: "Trà tắc", quantity: 1 }], { shiftId: "S1" }),
    bill("b2", [{ productId: 5, name: "Trà chanh", quantity: 2 }], { shiftId: "S2" }),
    bill("b3", [{ productId: 5, name: "Trà chanh", quantity: 10 }], { status: "CANCELLED", shiftId: "S1" }),
    bill("b4", [{ name: "Bánh tráng", quantity: 4 }], { shiftId: "S1" }),
  ];

  it("cả ngày: đã dùng = ra − về, chênh lệch = đã dùng − bán, bỏ đơn hủy", () => {
    const r = evaluateGoodsCheck(
      [
        { productId: "5", productName: "Trà chanh", outQty: 20, returnQty: 13 },
        { productId: "", productName: "bánh  tráng", outQty: 4, returnQty: 0 },
        { productId: "7", productName: "Trà tắc", outQty: 0, returnQty: 0 },
      ],
      soldQtyLookup(bills),
    );
    expect(r.rows[0]).toMatchObject({ usedQty: 7, soldQty: 5, diff: 2 });
    expect(r.rows[1]).toMatchObject({ usedQty: 4, soldQty: 4, diff: 0 });
    expect(r.rows[2]).toMatchObject({ usedQty: 0, soldQty: 1, diff: -1 });
    expect(r.mismatchCount).toBe(2);
  });

  it("theo ca: chỉ đếm hóa đơn của ca đó", () => {
    const shifts = [{ id: "S1", staffUsername: "a" }, { id: "S2", staffUsername: "b" }];
    const r = evaluateGoodsCheck(
      [{ productId: "5", productName: "Trà chanh", outQty: 10, returnQty: 7 }],
      soldQtyLookup(bills, { shiftId: "S1", shifts }),
    );
    expect(r.rows[0]).toMatchObject({ soldQty: 3, diff: 0 });
  });

  it("bộ quy đổi: Chanh 1L3 = 2 phần Túi chanh tươi (món gộp vẫn tính số bán của chính nó)", () => {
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
        { productId: "20", productName: "Chanh 1L3", outQty: 4, returnQty: 0 },
      ],
      sold,
    );
    expect(r.rows[0]).toMatchObject({ soldQty: 10.5, usedQty: 11, diff: 0.5 });
    expect(r.rows[1]).toMatchObject({ soldQty: 4, diff: 0 });
    expect(diffLabel(r.rows[0].diff)).toBe("Thiếu 0,5");
    expect(soldSourcesFor({ productId: "21", productName: "Túi chanh tươi" }, sold).map((x) => x.label)).toEqual([
      "4 Chanh 1L3 × 2 phần",
      "1 Túi chanh tươi",
      "3 Trà chanh ly × 0,5 phần",
    ]);
    expect(soldSourcesFor({ productId: "20", productName: "Chanh 1L3" }, sold)).toEqual([]);
  });

  it("định lượng topping: ra / về theo kg, 1 phần = 35 g; topping chọn thêm + topping có sẵn trong trà", () => {
    const items = goodsItemsFromRaw({
      a: { name: "Trân châu", unit: "kg", portionQty: 35, portionUnit: "g" },
      b: { name: "Túi chanh tươi", unit: "túi" },
    });
    const conversions = conversionsFromRaw([
      // Trà sữa có sẵn 20 g trân châu; Trà đặc biệt có sẵn 1 phần (= 35 g)
      { productId: "30", productName: "Trà sữa", components: [{ name: "Trân châu", qty: 20, unit: "g" }] },
      { productId: "31", productName: "Trà đặc biệt", components: [{ name: "Trân châu", qty: 1 }] },
    ]);
    const b = [
      bill("t1", [
        { productId: 30, name: "Trà sữa", quantity: 10, selectedToppings: ["Trân châu"] },
        { productId: 31, name: "Trà đặc biệt", quantity: 2, selectedToppings: [{ name: "Trân châu" }, { name: "Trân châu" }] },
        { productId: 32, name: "Trà chanh", quantity: 3 },
      ]),
      bill("t2", [{ productId: 30, name: "Trà sữa", quantity: 5 }], { status: "CANCELLED" }),
    ];
    const sold = soldQtyLookup(b, { conversions, items });
    // Topping chọn thêm: 10 × 1 + 2 × 2 = 14 phần × 35 g = 490 g; có sẵn: 10 × 20 g + 2 × 35 g = 270 g → 0,76 kg
    const r = evaluateGoodsCheck([{ productId: "", productName: "Trân châu", outQty: 1, returnQty: 0.2 }], sold);
    expect(r.rows[0]).toMatchObject({ unit: "kg", usedQty: 0.8, soldQty: 0.76, diff: 0.04 });
    expect(diffLabel(r.rows[0].diff, r.rows[0].unit)).toBe("Thiếu 0,04 kg");
    expect(soldSourcesFor({ productId: "", productName: "Trân châu" }, sold).map((x) => x.label)).toEqual([
      "10 Trà sữa × 20 g",
      "2 Trà đặc biệt × 1 phần × 35 g",
      "14 phần topping × 35 g",
    ]);
    // Nhập theo g thì đổi sang g
    const g = evaluateGoodsCheck([{ productId: "", productName: "Trân châu", unit: "g", outQty: 800, returnQty: 0 }], {
      ...sold,
      items: new Map(),
    });
    expect(g.rows[0].soldQty).toBe(760);
  });

  it("định lượng mặc định topping có sẵn trong trà: quy đổi theo phần dùng 20 g thay vì 35 g", () => {
    const items = goodsItemsFromRaw({ a: { name: "Trân châu", unit: "kg", portionQty: 35, portionUnit: "g", inDrinkQty: 20 } });
    expect(goodsItemLabel(items[0])).toBe("1 phần = 35 g · có sẵn trong trà = 20 g · ra / về theo kg");
    const conversions = conversionsFromRaw([{ productId: "31", productName: "Trà đặc biệt", components: [{ name: "Trân châu", qty: 1 }] }]);
    const b = [bill("t1", [{ productId: 31, name: "Trà đặc biệt", quantity: 4, selectedToppings: ["Trân châu"] }])];
    const sold = soldQtyLookup(b, { conversions, items });
    // có sẵn: 4 × 20 g = 80 g; chọn thêm: 4 × 35 g = 140 g → 0,22 kg
    const r = evaluateGoodsCheck([{ productId: "", productName: "Trân châu", outQty: 0.3, returnQty: 0 }], sold);
    expect(r.rows[0]).toMatchObject({ unit: "kg", soldQty: 0.22 });
    expect(soldSourcesFor({ productId: "", productName: "Trân châu" }, sold).map((x) => x.label)).toEqual([
      "4 Trà đặc biệt × 1 phần × 20 g",
      "4 phần topping × 35 g",
    ]);
  });

  it("topping có sẵn chọn theo món: gram riêng từng món, trống = mặc định; món đã có ở bộ quy đổi không tính trùng", () => {
    const items = goodsItemsFromRaw({
      a: {
        name: "Thạch chanh",
        unit: "g",
        portionQty: 40,
        portionUnit: "g",
        inDrinkQty: 32,
        inDrinkProducts: [
          { productId: "50", name: "Trà chanh" },
          { productId: "51", name: "Trà chanh dây", qty: 25 },
          { productId: "52", name: "Trà tắc" },
        ],
      },
    });
    expect(goodsItemLabel(items[0])).toBe("1 phần = 40 g · có sẵn trong trà = 32 g · có sẵn trong 3 món · ra / về theo g");
    const conversions = conversionsFromRaw([
      { productId: "52", productName: "Trà tắc", components: [{ name: "Thạch chanh", qty: 10, unit: "g" }] },
    ]);
    const b = [
      bill("d1", [
        { productId: 50, name: "Trà chanh", quantity: 3 },
        { productId: 51, name: "Trà chanh dây", quantity: 2, selectedToppings: ["Thạch chanh"] },
        { productId: 52, name: "Trà tắc", quantity: 1 },
      ]),
    ];
    const sold = soldQtyLookup(b, { conversions, items });
    // 3 × 32 + 2 × 25 + 1 × 10 (bộ quy đổi) + 2 phần thêm × 40 = 236 g
    const r = evaluateGoodsCheck([{ productId: "", productName: "Thạch chanh", outQty: 300, returnQty: 0 }], sold);
    expect(r.rows[0].soldQty).toBe(236);
    expect(soldSourcesFor({ productId: "", productName: "Thạch chanh" }, sold).map((x) => x.label)).toEqual([
      "3 Trà chanh × 32 g có sẵn",
      "2 Trà chanh dây × 25 g có sẵn",
      "1 Trà tắc × 10 g",
      "2 phần topping × 40 g",
    ]);
  });

  it("bộ quy đổi ghi mã khóa thực đơn, hóa đơn ghi mã số: bán lẻ + quy đổi dồn về cùng món", () => {
    const conversions = conversionsFromRaw([
      {
        productId: "-P3oRJ",
        productName: "Trà olong - Chanh 1,3L",
        components: [{ name: "Trà Olong - Chanh tươi", productId: "Trà Olong - Chanh tươi", qty: 2 }],
      },
    ]);
    const b = [
      bill("k1", [
        { productId: 1, name: "Trà Olong - Chanh tươi", quantity: 7 },
        { productId: 25, name: "Trà olong - Chanh 1,3L", quantity: 5 },
      ]),
    ];
    const sold = soldQtyLookup(b, { conversions });
    // Dòng phiếu trên web mang mã khóa thực đơn
    expect(soldQtyFor({ productId: "Trà Olong - Chanh tươi", productName: "Trà Olong - Chanh tươi" }, sold)).toBe(17);
    // Dòng phiếu trên app mang mã số
    expect(soldQtyFor({ productId: "1", productName: "Trà Olong - Chanh tươi" }, sold)).toBe(17);
  });

  it("topping trùng món bán có mã: dòng có mã vẫn cộng phần topping", () => {
    const items = goodsItemsFromRaw([{ name: "Trân châu", unit: "phần" }]);
    const b = [
      bill("x1", [
        { productId: 40, name: "Trân châu", quantity: 2 },
        { productId: 30, name: "Trà sữa", quantity: 3, selectedToppings: ["Trân châu"] },
      ]),
    ];
    const sold = soldQtyLookup(b, { items });
    const r = evaluateGoodsCheck([{ productId: "40", productName: "Trân châu", outQty: 5, returnQty: 0 }], sold);
    expect(r.rows[0]).toMatchObject({ soldQty: 5, diff: 0 });
    expect(r.mismatchCount).toBe(0);
  });

  it("ô nhập có phép tính", () => {
    expect(evalQtyExpr("2,5+1,2")).toBe(3.7);
    expect(evalQtyExpr("3x0,5")).toBe(1.5);
    expect(evalQtyExpr("3 × 2")).toBe(6);
    expect(evalQtyExpr("10-2*3")).toBe(4);
    expect(evalQtyExpr("(1+2):3")).toBe(1);
    expect(evalQtyExpr("1.200+300")).toBe(1500);
    expect(evalQtyExpr("1/3")).toBe(0.333);
    expect(evalQtyExpr("-2+5")).toBe(3);
    expect(evalQtyExpr("12")).toBe(12);
    expect(evalQtyExpr("")).toBe(0);
    expect(evalQtyExpr("2+")).toBeNull();
    expect(evalQtyExpr("5/0")).toBeNull();
    expect(evalQtyExpr("(1+2")).toBeNull();
    expect(evalQtyExpr("2a")).toBeNull();
    expect(evalQtyExpr("1 200 + 3")).toBe(1203); // dấu cách bị bỏ qua như khi nhập số
    expect(isQtyExpr("2+1")).toBe(true);
    expect(isQtyExpr("2,5")).toBe(false);
    expect(parseQtyInput("1-3")).toBe(0);
    expect(parseQtyInput("2+")).toBe(0);
    expect(parseQtyInput("4x2,5")).toBe(10);
    expect(parseFactor("35/2")).toBe(17.5);
  });

  it("tiện ích", () => {
    expect(goodsCheckId("2026-12-08", null)).toBe("2026-12-08_DAY");
    expect(goodsCheckId("2026-12-08", "-Oab.c")).toBe("2026-12-08_-Oab_c");
    expect(parseQty("1.200")).toBe(1200);
    expect(parseQty("2,5")).toBe(2.5);
    expect(parseQty("0.035")).toBe(0.035);
    expect(parseQty("1.5")).toBe(1.5);
    expect(parseQty("")).toBe(0);
    expect(parseQty("abc")).toBe(0);
    expect(diffLabel(0)).toBe("Khớp");
    expect(diffLabel(3)).toBe("Thiếu 3");
    expect(diffLabel(-2, "túi")).toBe("Dư 2 túi");
    expect(checkSummaryLabel(0)).toBe("Khớp");
    expect(checkSummaryLabel(2)).toBe("2 món lệch");
    expect(checkSummaryLabel(undefined, -1)).toBe("Dư 1");
    expect(fmtQty(10.5)).toBe("10,5");
    expect(fmtQty(1 / 3)).toBe("0,333");
    expect(unitInfo("kg")).toEqual({ cat: "mass", factor: 1000 });
    expect(unitInfo("Túi")).toEqual({ cat: "count", factor: 1 });
    expect(conversionKey("20", "Chanh 1L3")).toBe("p_20");
    expect(conversionKey("", "Chanh 1L3")).toBe("n_chanh 1l3");
    expect(goodsItemKey("Trân Châu")).toBe("n_trân châu");
    expect(goodsItemLabel({ name: "Trân châu", unit: "kg", portionQty: 35, portionUnit: "g" })).toBe(
      "1 phần = 35 g · ra / về theo kg",
    );
    expect(linesFromDoc({ a: { productId: 5, productName: "X", outQty: "3", returnQty: 1 }, b: { productName: "" } })).toEqual([
      { productId: "5", productName: "X", unit: undefined, outQty: 3, returnQty: 1 },
    ]);
  });
});
