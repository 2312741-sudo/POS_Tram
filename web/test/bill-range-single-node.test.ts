import { beforeEach, describe, expect, it, vi } from "vitest";

// RTDB giả trong bộ nhớ: ref / query / orderByChild / startAt / endAt / get đủ cho bill-range
const DB: Record<string, Record<string, Record<string, unknown>>> = {};
const reads: string[] = [];
vi.mock("firebase/database", () => {
  type Q = { path: string; field?: string; start?: number; end?: number };
  return {
    ref: (_db: unknown, path: string): Q => ({ path }),
    orderByChild: (field: string) => ({ field }),
    startAt: (v: number) => ({ start: v }),
    endAt: (v: number) => ({ end: v }),
    query: (r: Q, ...cs: Partial<Q>[]) => Object.assign({}, r, ...cs),
    get: async (q: Q) => {
      const node = DB[q.path] || {};
      const out: Record<string, unknown> = {};
      for (const [k, v] of Object.entries(node)) {
        if (q.field) {
          const x = v[q.field];
          if (typeof q.start === "number" && typeof x !== "number") continue; // RTDB: số so với số
          if (typeof q.start === "number" && (x as number) < q.start) continue;
          if (typeof q.end === "number" && (typeof x !== "number" || (x as number) > q.end)) continue;
          if (typeof q.start !== "number" && typeof q.end === "number" && typeof x === "string") continue;
        }
        out[k] = v;
      }
      reads.push(`${q.path.split("/").pop()}.${q.field ?? "*"}`);
      const has = Object.keys(out).length > 0;
      return { exists: () => has, val: () => (has ? out : null) };
    },
  };
});

const { fetchStoreBillsInRange, splitRangeAtSingleNode, SINGLE_NODE_FROM_MS, clearRangeBillsCacheForTests, extractBoundedFromFullNode, buildBusinessRangeBounds, mergeRawSnapshots } =
  await import("../lib/bill-range");
const { sanitizeHistoryOrder } = await import("../lib/bill-sanitize");
const { mergeHistoryAndBills, deduplicateBills } = await import("../lib/reports");

const H = 3_600_000;
const C = SINGLE_NODE_FROM_MS;
function bill(id: string, ts: number | undefined, extra: Record<string, unknown> = {}) {
  return { id, billCode: id, status: "PAID", finalAmount: 10000, createdAt: (ts ?? extra.createdAt ?? 0) as number - 600_000, ...(ts !== undefined ? { timestamp: ts } : {}), items: [{ name: "Trà", price: 10000, quantity: 1 }], ...extra };
}

/** Cách đọc cũ (đủ 6 truy vấn trên cả 2 node) mô phỏng trên dữ liệu đầy đủ */
function oldWay(fromMs: number, toMs: number) {
  const b = DB["stores/S/bills"];
  const h = DB["stores/S/history"];
  const picked = extractBoundedFromFullNode(b, h, fromMs, toMs);
  // bỏ nhánh "legacy" (thiếu timestamp) ngoài khoảng: so đúng phần 6 truy vấn có biên
  const keep = (src: Record<string, Record<string, unknown>>) =>
    Object.fromEntries(
      Object.entries(src).filter(([, r]) =>
        [r.timestamp, r.createdAt, r.cancelledAt].some((x) => typeof x === "number" && x >= fromMs && x <= toMs),
      ),
    );
  const merged = mergeHistoryAndBills(mergeRawSnapshots([keep(picked.history)]), mergeRawSnapshots([keep(picked.bills)]));
  return deduplicateBills(merged.map(([id, r]) => sanitizeHistoryOrder(r, id)))
    .map((x) => `${x.id}:${x.status}`)
    .sort();
}

describe("bill-range: đoạn từ 03/12 chỉ đọc history", () => {
  beforeEach(() => {
    clearRangeBillsCacheForTests();
    reads.length = 0;
    const recs = [
      bill("old1", C - 30 * H), // trước mốc
      bill("old2", undefined, { createdAt: C - 50 * H }), // trước mốc, thiếu timestamp (app cũ)
      bill("cross", C - 2 * H, { status: "CANCELLED", cancelledAt: C + 5 * H }), // trả trước mốc, hủy sau mốc
      bill("new1", C + 3 * H),
      bill("new2", C + 40 * H, { status: "CANCELLED", cancelledAt: C + 41 * H }),
      bill("late", C + 30 * 24 * H),
    ];
    const node = Object.fromEntries(recs.map((r) => [r.id, r]));
    DB["stores/S/bills"] = JSON.parse(JSON.stringify(node));
    DB["stores/S/history"] = JSON.parse(JSON.stringify(node));
  });

  it("chia khoảng đúng tại mốc", () => {
    expect(splitRangeAtSingleNode(C - 10, C - 1)).toEqual({ full: [C - 10, C - 1], single: null });
    expect(splitRangeAtSingleNode(C, C + 10)).toEqual({ full: null, single: [C, C + 10] });
    expect(splitRangeAtSingleNode(C - 10, C + 10)).toEqual({ full: [C - 10, C - 1], single: [C, C + 10] });
  });

  const ymd = (ms: number) => new Date(ms + 7 * H).toISOString().slice(0, 10);
  const cases: Array<[string, number, number]> = [
    ["trước mốc", C - 3 * 24 * H, C - 24 * H],
    ["vắt qua mốc", C - 3 * 24 * H, C + 3 * 24 * H],
    ["sau mốc", C + 24 * H, C + 40 * 24 * H],
  ];
  for (const [label, a, b] of cases) {
    it(`kết quả giống cách đọc cũ — ${label}`, async () => {
      const fromYmd = ymd(a);
      const toYmd = ymd(b);
      const { fromMs, toMs } = buildBusinessRangeBounds(fromYmd, toYmd, 0);
      const got = (await fetchStoreBillsInRange({} as never, "S", "S", fromYmd, toYmd, 0)).map((x) => `${x.id}:${x.status}`).sort();
      expect(got.length).toBeGreaterThan(0);
      expect(got).toEqual(oldWay(fromMs, toMs));
      if (fromMs >= C) {
        expect(reads.sort()).toEqual(["history.cancelledAt", "history.timestamp"]); // chỉ 2 truy vấn, không đụng bills
      }
    });
  }
});
