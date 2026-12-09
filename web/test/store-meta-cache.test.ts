import { describe, it, expect, beforeEach } from "vitest";
import { readStoreMetaCache, writeStoreMetaCache } from "../lib/store-meta-cache";

describe("store-meta-cache", () => {
  beforeEach(() => {
    const mem = new Map<string, string>();
    (globalThis as unknown as { localStorage: Storage }).localStorage = {
      getItem: (k: string) => mem.get(k) ?? null,
      setItem: (k: string, v: string) => void mem.set(k, v),
      removeItem: (k: string) => void mem.delete(k),
      clear: () => mem.clear(),
      key: () => null,
      length: 0,
    };
  });

  it("lưu / đọc lại danh sách chi nhánh theo tài khoản, bỏ chuỗi dài (logo base64)", () => {
    writeStoreMetaCache("u1", ["TRAM01", "TRAM02"], {
      TRAM01: { storeName: "Trạm 1", businessDayStartMinute: 240, logo: "x".repeat(5000) },
      TRAM02: { storeName: "Trạm 2" },
      TRAM09: { storeName: "không thuộc tài khoản" },
    });
    const c = readStoreMetaCache("u1");
    expect(c?.codes).toEqual(["TRAM01", "TRAM02"]);
    expect(c?.infos.TRAM01).toEqual({ storeName: "Trạm 1", businessDayStartMinute: 240 });
    expect(c?.infos.TRAM09).toBeUndefined();
    expect(readStoreMetaCache("u2")).toBeNull();
  });

  it("không có / hỏng / bị chặn lưu trữ → null, không lỗi", () => {
    localStorage.setItem("tram_store_meta_v1:u1", "{hỏng");
    expect(readStoreMetaCache("u1")).toBeNull();
    (globalThis as unknown as { localStorage: unknown }).localStorage = {
      getItem: () => {
        throw new Error("blocked");
      },
      setItem: () => {
        throw new Error("blocked");
      },
    };
    expect(readStoreMetaCache("u1")).toBeNull();
    expect(() => writeStoreMetaCache("u1", ["A"], { A: { storeName: "A" } })).not.toThrow();
  });
});
