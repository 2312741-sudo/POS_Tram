"use client";
import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ref, onValue, set, remove, query, orderByChild, limitToLast } from "firebase/database";
import { db } from "@/lib/firebase";
import { useDashboardData } from "@/lib/data-context";
import { useAuth, canAccessRoute } from "@/lib/auth";
import { addDaysYmd } from "@/lib/bill-range";
import { useRangeBills, useRangeShifts } from "@/lib/use-bills-range";
import { businessDayStartFor } from "@/lib/business-day";
import { businessToday } from "@/lib/staff-sales-report";
import {
  GOODS_CHECK_NODE,
  diffLabel,
  evaluateGoodsCheck,
  goodsCheckId,
  linesFromDoc,
  normalizeName,
  parseQtyInput,
  evalQtyExpr,
  isQtyExpr,
  soldQtyLookup,
  soldSourcesFor,
  fmtQty,
  parseFactor,
  conversionKey,
  conversionsFromRaw,
  GOODS_CONVERSION_NODE,
  GOODS_ITEM_NODE,
  goodsItemsFromRaw,
  goodsItemKey,
  goodsItemLabel,
  checkSummaryLabel,
  unitInfo,
  type GoodsConversion,
  type GoodsCheckLine,
  type GoodsItem,
} from "@/lib/goods-check";
import { ArrowLeftRight, Plus, Save, Trash2, Search, History, Copy, Shuffle, Pencil, X, Scale } from "lucide-react";

interface SavedCheck {
  id: string;
  businessDate: string;
  shiftId: string | null;
  shiftLabel?: string | null;
  totalDiff?: number;
  mismatchCount?: number;
  lineCount: number;
  updatedAt?: number;
  updatedByName?: string;
  createdAt?: number;
  note?: string;
  lines: GoodsCheckLine[];
}

const hhmm = (ms?: number) =>
  ms
    ? new Date(ms).toLocaleTimeString("vi-VN", { hour: "2-digit", minute: "2-digit", timeZone: "Asia/Ho_Chi_Minh" })
    : "";

/** Bản nháp phiếu lưu tạm trên máy (localStorage) — tải lại trang / đóng tab không mất số đang gõ */
interface GoodsDraft {
  at: number;
  note: string;
  lines: GoodsCheckLine[];
}
const draftKey = (storeCode: string, checkId: string) => `goodsCheckDraft:${storeCode}:${checkId}`;
function readDraft(key: string): GoodsDraft | null {
  try {
    const v = JSON.parse(localStorage.getItem(key) || "null");
    return v && Array.isArray(v.lines) ? (v as GoodsDraft) : null;
  } catch {
    return null;
  }
}
function clearDraft(key: string) {
  try {
    localStorage.removeItem(key);
  } catch {}
}

const isEntered = (l: { outQty: number; returnQty: number }) => (Number(l.outQty) || 0) > 0 || (Number(l.returnQty) || 0) > 0;

const diffColor = (d: number) => (Math.abs(d) < 0.0005 ? "var(--success)" : d > 0 ? "#C93B2B" : "#B7791F");

/**
 * Ô nhập số — được số lẻ (2,5) và phép tính (2,5+1,2 · 3x0,5 · 10-2 · 12:4). Đang gõ phép tính thì hiện "= kết quả"
 * bên dưới; rời ô thì thay phép tính bằng số cuối.
 */
function QtyInput({ value, onValue, style }: { value: number; onValue: (n: number) => void; style?: React.CSSProperties }) {
  const [text, setText] = useState(value ? fmtQty(value) : "");
  const isExpr = isQtyExpr(text);
  const res = isExpr ? evalQtyExpr(text) : null;
  return (
    <div style={{ display: "inline-flex", flexDirection: "column", alignItems: "flex-end", gap: "2px" }}>
      <input
        className="input-field"
        style={{ ...style, ...(isExpr && res == null ? { borderColor: "#C93B2B" } : {}) }}
        value={text}
        placeholder="0"
        title="Gõ số hoặc phép tính, vd. 2,5+1,2 hoặc 3x0,5"
        onChange={(e) => {
          setText(e.target.value);
          onValue(parseQtyInput(e.target.value));
        }}
        onBlur={() => {
          if (!isExpr || res == null) return;
          const n = Math.max(0, res);
          setText(n ? fmtQty(n) : "");
          onValue(n);
        }}
        onKeyDown={(e) => {
          if (e.key === "Enter") (e.target as HTMLInputElement).blur();
        }}
      />
      {isExpr && (
        <span style={{ fontSize: "11px", color: res == null || res < 0 ? "#C93B2B" : "var(--muted)" }}>
          {res == null ? "Phép tính chưa đúng" : res < 0 ? `= ${fmtQty(res)} (âm → 0)` : `= ${fmtQty(res)}`}
        </span>
      )}
    </div>
  );
}

const UNIT_SUGGESTIONS = ["kg", "g", "l", "ml", "túi", "phần", "hộp", "chai", "ly", "cái"];

export default function GoodsCheckPage() {
  const { user } = useAuth();
  if (!canAccessRoute(user, "/dashboard/goods-check")) {
    return (
      <div className="card" style={{ padding: "24px" }}>
        Chỉ Chủ quán / Quản lý dùng được màn đối chiếu ra / về hàng.
      </div>
    );
  }
  return <GoodsCheckContent />;
}

function GoodsCheckContent() {
  const { stores, currentStoreCode, products, cashShifts, historyData, historyLoaded } = useDashboardData();
  const { user } = useAuth();
  const storeCode = currentStoreCode === "ALL" ? "" : currentStoreCode;
  const startMin = businessDayStartFor(storeCode || undefined);

  const [date, setDate] = useState(() => businessToday(Date.now(), startMin));
  const [shiftId, setShiftId] = useState<string>("");
  const [lines, setLines] = useState<GoodsCheckLine[]>([]);
  const [note, setNote] = useState("");
  const [dirty, setDirty] = useState(false);
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  const [savedDoc, setSavedDoc] = useState<SavedCheck | null>(null);
  const [recent, setRecent] = useState<SavedCheck[]>([]);
  const [search, setSearch] = useState("");
  const [conversions, setConversions] = useState<GoodsConversion[]>([]);
  const [goodsItems, setGoodsItems] = useState<GoodsItem[]>([]);
  const [linesGen, setLinesGen] = useState(0);
  const [draftAt, setDraftAt] = useState(0); // >0: đang dùng bản nháp lưu tạm trên máy
  // Lọc danh sách món
  const [rowFilter, setRowFilter] = useState("");
  const [catFilter, setCatFilter] = useState("");
  const [onlyEntered, setOnlyEntered] = useState(false); // đổi khi nạp lại phiếu → ô nhập số dựng lại

  const checkId = goodsCheckId(date, shiftId || null);

  // Ca két trong ngày đã chọn
  const { shifts: rangeShifts } = useRangeShifts({
    currentStoreCode: storeCode || "ALL",
    stores,
    fromYmd: date,
    toYmd: date,
    liveShifts: cashShifts,
    actingUser: user,
    enabled: !!storeCode,
  });
  const dayShifts = useMemo(() => {
    return [...rangeShifts]
      .filter((s) => !s.storeCode || s.storeCode === storeCode)
      .filter((s) => businessToday(Number(s.openedAt) || 0, startMin) === date)
      .sort((a, b) => (Number(a.openedAt) || 0) - (Number(b.openedAt) || 0));
  }, [rangeShifts, storeCode, startMin, date]);
  const selectedShift = dayShifts.find((s) => s.id === shiftId) || null;
  const shiftLabelOf = (s: (typeof dayShifts)[number]) =>
    `${s.shiftCode || "Ca"} · ${s.staffFullName || s.staffUsername || ""} · ${hhmm(Number(s.openedAt))}${
      s.closedAt ? `–${hhmm(Number(s.closedAt))}` : " (đang mở)"
    }`;

  // Hóa đơn: cả ngày → đúng ngày; theo ca → thêm 1 ngày (ca qua đêm)
  const { bills, loading: billsLoading } = useRangeBills({
    currentStoreCode: storeCode || "ALL",
    stores,
    fromYmd: date,
    toYmd: shiftId ? addDaysYmd(date, 1) : date,
    liveBills: historyData,
    liveLoaded: historyLoaded,
    enabled: !!storeCode,
  });
  const sold = useMemo(
    () => soldQtyLookup(bills, { shiftId: shiftId || null, shifts: dayShifts, conversions, items: goodsItems }),
    [bills, shiftId, dayShifts, conversions, goodsItems],
  );


  // Phiếu đã lưu của (ngày, ca) đang chọn
  useEffect(() => {
    if (!storeCode) return;
    const unsub = onValue(ref(db, `stores/${storeCode}/${GOODS_CHECK_NODE}/${checkId}`), (snap) => {
      const v = snap.val() as Record<string, unknown> | null;
      if (!v) {
        setSavedDoc(null);
        return;
      }
      const ls = linesFromDoc(v.lines);
      setSavedDoc({
        id: checkId,
        businessDate: String(v.businessDate || date),
        shiftId: (v.shiftId as string) || null,
        shiftLabel: (v.shiftLabel as string) || null,
        totalDiff: Number(v.totalDiff) || 0,
        mismatchCount: v.mismatchCount == null ? undefined : Number(v.mismatchCount) || 0,
        lineCount: ls.length,
        updatedAt: Number(v.updatedAt) || 0,
        updatedByName: String(v.updatedByName || ""),
        createdAt: Number(v.createdAt) || 0,
        note: String(v.note || ""),
        lines: ls,
      });
    });
    return () => unsub();
  }, [storeCode, checkId, date]);

  // Đổi ngày / ca → nạp phiếu đã lưu (nếu có). Máy khác lưu cùng phiếu khi mình đang gõ dở → giữ phần đang gõ.
  const loadedIdRef = useRef("");
  useEffect(() => {
    if (loadedIdRef.current === checkId && dirty) return;
    loadedIdRef.current = checkId;
    // Có bản nháp mới hơn phiếu đã lưu → khôi phục
    const draft = storeCode ? readDraft(draftKey(storeCode, checkId)) : null;
    if (draft && draft.at > (savedDoc?.updatedAt || 0)) {
      // Nạp phiếu khi đổi ngày / ca (cùng kiểu nạp phiếu đã lưu bên dưới)
      // eslint-disable-next-line react-hooks/set-state-in-effect
      setLines(draft.lines.map((l) => ({ ...l })));
      setNote(draft.note || "");
      setDirty(true);
      setDraftAt(draft.at);
    } else {
      setLines(savedDoc ? savedDoc.lines.map((l) => ({ ...l })) : []);
      setNote(savedDoc?.note || "");
      setDirty(false);
      setDraftAt(0);
    }
    setLinesGen((g) => g + 1);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [checkId, savedDoc?.updatedAt]);

  useEffect(() => {
    if (!storeCode) return;
    const q = query(ref(db, `stores/${storeCode}/${GOODS_CHECK_NODE}`), orderByChild("businessDate"), limitToLast(30));
    const unsub = onValue(q, (snap) => {
      const list: SavedCheck[] = [];
      snap.forEach((c) => {
        const v = c.val() as Record<string, unknown>;
        const ls = linesFromDoc(v?.lines);
        list.push({
          id: c.key || "",
          businessDate: String(v?.businessDate || ""),
          shiftId: (v?.shiftId as string) || null,
          shiftLabel: (v?.shiftLabel as string) || null,
          totalDiff: Number(v?.totalDiff) || 0,
          mismatchCount: v?.mismatchCount == null ? undefined : Number(v.mismatchCount) || 0,
          lineCount: ls.length,
          updatedAt: Number(v?.updatedAt) || 0,
          updatedByName: String(v?.updatedByName || ""),
          lines: ls,
        });
      });
      list.sort((a, b) => (b.businessDate.localeCompare(a.businessDate)) || ((b.updatedAt || 0) - (a.updatedAt || 0)));
      setRecent(list);
    });
    return () => unsub();
  }, [storeCode]);

  useEffect(() => {
    if (!storeCode) return;
    const unsub = onValue(
      ref(db, `stores/${storeCode}/${GOODS_CONVERSION_NODE}`),
      (snap) => setConversions(conversionsFromRaw(snap.val())),
      () => setConversions([]),
    );
    const unsubItems = onValue(
      ref(db, `stores/${storeCode}/${GOODS_ITEM_NODE}`),
      (snap) => setGoodsItems(goodsItemsFromRaw(snap.val())),
      () => setGoodsItems([]),
    );
    return () => {
      unsub();
      unsubItems();
    };
  }, [storeCode]);

  const storeProducts = useMemo(
    () => products.filter((p) => !p.storeCode || p.storeCode === storeCode),
    [products, storeCode],
  );
  // Phiếu luôn liệt kê TOÀN BỘ món trong thực đơn (theo danh mục) — chỉ cần nhập Ra / Về; món không nhập thì không lưu
  const withMenu = useCallback((base: GoodsCheckLine[]): GoodsCheckLine[] => {
    const ids = new Set(base.map((l) => l.productId).filter(Boolean));
    const names = new Set(base.map((l) => normalizeName(l.productName)));
    const extra = [...storeProducts]
      .filter((p) => !ids.has(String(p.id)) && !names.has(normalizeName(p.name)))
      .sort((a, b) => String(a.category || "").localeCompare(String(b.category || ""), "vi") || a.name.localeCompare(b.name, "vi"))
      .map((p) => ({ productId: String(p.id), productName: p.name, unit: p.unit, outQty: 0, returnQty: 0 }));
    return [...base, ...extra];
  }, [storeProducts]);
  // Dòng hiển thị = dòng đã có (phiếu đã lưu / đã gõ / hàng ngoài thực đơn) + các món còn lại của thực đơn
  const viewLines = useMemo(() => withMenu(lines), [withMenu, lines]);
  const menuIds = useMemo(() => new Set(storeProducts.map((p) => String(p.id))), [storeProducts]);
  const categoryById = useMemo(() => new Map(storeProducts.map((p) => [String(p.id), String(p.category || "")])), [storeProducts]);
  const categories = useMemo(
    () => Array.from(new Set(storeProducts.map((p) => String(p.category || "")).filter(Boolean))).sort((a, b) => a.localeCompare(b, "vi")),
    [storeProducts],
  );
  const rowVisible = (l: GoodsCheckLine) => {
    if (onlyEntered && !isEntered(l)) return false;
    const cat = categoryById.get(String(l.productId)) ?? "";
    if (catFilter === "__other" ? menuIds.has(String(l.productId)) : catFilter && cat !== catFilter) return false;
    const q = normalizeName(rowFilter);
    return !q || normalizeName(l.productName).includes(q);
  };

  // Lưu tạm trên máy mỗi khi đang gõ dở (chỉ dòng đã nhập + hàng ngoài thực đơn)
  useEffect(() => {
    if (!dirty || !storeCode) return;
    const t = setTimeout(() => {
      try {
        const keepLines = lines.filter((l) => isEntered(l) || !menuIds.has(String(l.productId)));
        localStorage.setItem(draftKey(storeCode, checkId), JSON.stringify({ at: Date.now(), note, lines: keepLines }));
      } catch {}
    }, 400);
    return () => clearTimeout(t);
  }, [dirty, lines, note, storeCode, checkId, menuIds]);
  const result = useMemo(() => evaluateGoodsCheck(viewLines, sold), [viewLines, sold]);
  const enteredCount = useMemo(() => viewLines.filter(isEntered).length, [viewLines]);
  const enteredMismatch = useMemo(() => result.rows.filter((r) => isEntered(r) && Math.abs(r.diff) >= 0.0005).length, [result]);
  // Gợi ý: món trong thực đơn + hàng theo dõi ngoài thực đơn đã khai trong bộ quy đổi (vd. Túi chanh tươi)
  const matches = useMemo(() => {
    const q = normalizeName(search);
    if (!q) return [];
    const takenIds = new Set(viewLines.map((l) => l.productId).filter(Boolean));
    const takenNames = new Set(viewLines.map((l) => normalizeName(l.productName)));
    const out: Array<{ id: string; name: string; unit?: string; category?: string }> = [];
    const seen = new Set<string>();
    for (const it of goodsItems) {
      const nm = normalizeName(it.name);
      if (!nm.includes(q) || seen.has(nm) || takenNames.has(nm)) continue;
      seen.add(nm);
      out.push({ id: "", name: it.name, unit: it.unit, category: "Định lượng" });
    }
    for (const c of conversions) {
      for (const comp of c.components) {
        const nm = normalizeName(comp.name);
        if (!nm.includes(q) || seen.has(nm) || takenNames.has(nm) || (comp.productId && takenIds.has(comp.productId))) continue;
        seen.add(nm);
        out.push({ id: comp.productId || "", name: comp.name, category: "Hàng quy đổi" });
      }
    }
    for (const p of storeProducts) {
      const nm = normalizeName(p.name);
      if (!nm.includes(q) || seen.has(nm) || takenIds.has(String(p.id)) || takenNames.has(nm)) continue;
      seen.add(nm);
      out.push({ id: String(p.id), name: p.name, unit: p.unit, category: p.category });
    }
    return out.slice(0, 10);
  }, [search, storeProducts, viewLines, conversions, goodsItems]);
  const canAddCustom = useMemo(() => {
    const q = normalizeName(search);
    return q.length > 0 && !matches.some((m) => normalizeName(m.name) === q) && !viewLines.some((l) => normalizeName(l.productName) === q);
  }, [search, matches, viewLines]);

  // [i] là vị trí trong viewLines (dòng đã có + món thực đơn) → ghi cả danh sách đầy đủ
  const updateLine = (i: number, patch: Partial<GoodsCheckLine>) => {
    setLines((prev) => withMenu(prev).map((l, idx) => (idx === i ? { ...l, ...patch } : l)));
    setDirty(true);
  };
  const addProduct = (p: { id: string; name: string; unit?: string }) => {
    setLines((prev) => [...prev, { productId: String(p.id), productName: p.name, unit: p.unit, outQty: 0, returnQty: 0 }]);
    setSearch("");
    setDirty(true);
  };
  const copyFromLatest = () => {
    const src = recent.find((r) => r.id !== checkId && r.lines.length > 0);
    if (!src) return;
    setLines(src.lines.map((l) => ({ ...l, outQty: 0, returnQty: 0 })));
    setDirty(true);
    setLinesGen((g) => g + 1);
  };

  const save = async () => {
    if (!storeCode || !user) return;
    const keep = viewLines.filter((l) => l.productName.trim() && isEntered(l));
    if (keep.length === 0) {
      setMessage("Nhập số Ra / Về cho ít nhất 1 món trước khi lưu.");
      return;
    }
    setSaving(true);
    setMessage("");
    try {
      const evald = evaluateGoodsCheck(keep, sold);
      const now = Date.now();
      await set(ref(db, `stores/${storeCode}/${GOODS_CHECK_NODE}/${checkId}`), {
        businessDate: date,
        shiftId: shiftId || null,
        shiftLabel: selectedShift ? shiftLabelOf(selectedShift) : "Cả ngày",
        lines: evald.rows.map((r) => ({
          productId: r.productId,
          productName: r.productName,
          ...(r.unit ? { unit: r.unit } : {}),
          outQty: r.outQty,
          returnQty: r.returnQty,
          soldQty: r.soldQty,
          diff: r.diff,
        })),
        note: note.trim() || null,
        mismatchCount: evald.mismatchCount,
        updatedAt: now,
        updatedByUid: user.uid,
        updatedByName: user.fullName || user.username,
        createdAt: savedDoc?.createdAt || now,
      });
      setDirty(false);
      clearDraft(draftKey(storeCode, checkId));
      setDraftAt(0);
      setMessage("Đã lưu phiếu.");
    } catch (e) {
      setMessage(`Không lưu được: ${(e as Error).message || e}`);
    } finally {
      setSaving(false);
    }
  };

  if (!storeCode) {
    return (
      <div className="card" style={{ padding: "24px" }}>
        Chọn một chi nhánh ở thanh trên cùng để đối chiếu ra / về hàng.
      </div>
    );
  }

  const cell: React.CSSProperties = { padding: "8px 10px", borderBottom: "1px solid var(--border)", fontSize: "14px" };
  const num: React.CSSProperties = { ...cell, textAlign: "right", whiteSpace: "nowrap" };
  const qtyInput: React.CSSProperties = { width: "84px", textAlign: "right", padding: "6px 8px" };

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: "16px" }}>
      <div>
        <h1 className="section-title" style={{ display: "flex", alignItems: "center", gap: "8px" }}>
          <ArrowLeftRight size={22} /> Đối chiếu ra / về hàng
        </h1>
        <p className="section-subtitle">
          Nhập số hàng ra đầu ca và số về lại cuối ca — chênh lệch so với số bán trên POS hiện ngay. Không ảnh hưởng tồn kho.
        </p>
      </div>

      <div className="card" style={{ padding: "16px", display: "flex", gap: "12px", flexWrap: "wrap", alignItems: "flex-end" }}>
        <label style={{ display: "flex", flexDirection: "column", gap: "4px" }}>
          <span className="field-label">Ngày kinh doanh</span>
          <input
            type="date"
            className="input-field"
            value={date}
            onChange={(e) => {
              if (dirty && !confirm("Phiếu đang sửa chưa lưu. Bỏ thay đổi?")) return;
              setDate(e.target.value || date);
              setShiftId("");
            }}
          />
        </label>
        <label style={{ display: "flex", flexDirection: "column", gap: "4px", minWidth: "min(320px, 100%)", flex: 1 }}>
          <span className="field-label">Ca</span>
          <select
            className="input-field"
            value={shiftId}
            onChange={(e) => {
              if (dirty && !confirm("Phiếu đang sửa chưa lưu. Bỏ thay đổi?")) return;
              setShiftId(e.target.value);
            }}
          >
            <option value="">Cả ngày</option>
            {dayShifts.map((s) => (
              <option key={s.id} value={s.id}>
                {shiftLabelOf(s)}
              </option>
            ))}
          </select>
        </label>
        {billsLoading && <span style={{ fontSize: "12px", color: "var(--muted)" }}>Đang tải số bán…</span>}
      </div>

      <div className="card" style={{ padding: "16px", display: "flex", flexDirection: "column", gap: "12px" }}>
        <div style={{ display: "flex", gap: "8px", flexWrap: "wrap", alignItems: "center" }}>
          <div style={{ position: "relative", flex: 1, minWidth: "min(260px, 100%)" }}>
            <Search size={16} style={{ position: "absolute", left: "10px", top: "50%", transform: "translateY(-50%)", color: "var(--muted)" }} />
            <input
              className="input-field"
              style={{ paddingLeft: "32px", width: "100%" }}
              placeholder="Thêm hàng ngoài thực đơn / hàng quy đổi: gõ tên"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
            />
            {(matches.length > 0 || canAddCustom) && (
              <div
                className="card"
                style={{ position: "absolute", zIndex: 20, top: "calc(100% + 4px)", left: 0, right: 0, padding: "4px", maxHeight: "280px", overflowY: "auto" }}
              >
                {matches.map((p) => (
                  <button
                    key={p.id}
                    type="button"
                    onClick={() => addProduct(p)}
                    style={{ display: "flex", width: "100%", gap: "8px", alignItems: "center", padding: "8px 10px", background: "transparent", border: "none", cursor: "pointer", textAlign: "left", color: "var(--text)", fontSize: "14px" }}
                  >
                    <Plus size={14} /> {p.name}
                    <span style={{ marginLeft: "auto", color: "var(--muted)", fontSize: "12px" }}>{p.category}</span>
                  </button>
                ))}
                {canAddCustom && (
                  <button
                    type="button"
                    onClick={() => addProduct({ id: "", name: search.trim().replace(/\s+/g, " ") })}
                    style={{ display: "flex", width: "100%", gap: "8px", alignItems: "center", padding: "8px 10px", background: "transparent", border: "none", cursor: "pointer", textAlign: "left", color: "var(--text)", fontSize: "14px" }}
                  >
                    <Plus size={14} /> Thêm &ldquo;{search.trim()}&rdquo;
                    <span style={{ marginLeft: "auto", color: "var(--muted)", fontSize: "12px" }}>hàng ngoài thực đơn</span>
                  </button>
                )}
              </div>
            )}
          </div>
          {lines.length === 0 && recent.some((r) => r.id !== checkId && r.lines.length > 0) && (
            <button type="button" className="btn-secondary btn-sm" onClick={copyFromLatest}>
              <Copy size={14} /> Lấy danh sách món từ phiếu gần nhất
            </button>
          )}
        </div>

        {viewLines.length > 0 && (
          <div style={{ display: "flex", gap: "8px", flexWrap: "wrap", alignItems: "center" }}>
            <input
              className="input-field"
              style={{ flex: 1, minWidth: "180px" }}
              placeholder="Lọc món trong phiếu…"
              value={rowFilter}
              onChange={(e) => setRowFilter(e.target.value)}
            />
            <select className="input-field" style={{ width: "auto" }} value={catFilter} onChange={(e) => setCatFilter(e.target.value)}>
              <option value="">Tất cả danh mục</option>
              {categories.map((c) => (
                <option key={c} value={c}>
                  {c}
                </option>
              ))}
              <option value="__other">Ngoài thực đơn / topping</option>
            </select>
            <label style={{ display: "flex", gap: "6px", alignItems: "center", fontSize: "13px", whiteSpace: "nowrap" }}>
              <input type="checkbox" checked={onlyEntered} onChange={(e) => setOnlyEntered(e.target.checked)} />
              Chỉ món đã nhập
            </label>
          </div>
        )}
        {draftAt > 0 && (
          <div style={{ fontSize: "13px", color: "#B7791F", display: "flex", gap: "8px", alignItems: "center", flexWrap: "wrap" }}>
            Đang dùng bản nháp lưu tạm trên máy lúc {hhmm(draftAt)} (chưa lưu phiếu).
            <button
              type="button"
              className="btn-secondary btn-sm"
              onClick={() => {
                clearDraft(draftKey(storeCode, checkId));
                setDraftAt(0);
                setLines(savedDoc ? savedDoc.lines.map((l) => ({ ...l })) : []);
                setNote(savedDoc?.note || "");
                setDirty(false);
                setLinesGen((g) => g + 1);
              }}
            >
              Bỏ nháp
            </button>
          </div>
        )}
        {viewLines.length === 0 ? (
          <div className="empty-state" style={{ padding: "24px" }}>
            Thực đơn chi nhánh chưa có món. Gõ tên hàng ở ô trên để thêm.
          </div>
        ) : (
          <div className="table-wrapper" style={{ overflowX: "auto" }}>
            <table style={{ width: "100%", borderCollapse: "collapse", minWidth: "640px" }}>
              <thead>
                <tr style={{ background: "var(--bg)" }}>
                  <th style={{ ...cell, textAlign: "left" }}>Món</th>
                  <th style={num}>Ra (đầu ca)</th>
                  <th style={num}>Về (trả lại)</th>
                  <th style={num}>Đã dùng</th>
                  <th style={num}>Bán trên POS</th>
                  <th style={num}>Chênh lệch</th>
                  <th style={cell} />
                </tr>
              </thead>
              <tbody>
                {result.rows.map((r, i) => !rowVisible(viewLines[i]) ? null : (
                  <tr key={`${r.productId}_${r.productName}_${i}`}>
                    <td style={cell}>
                      <div style={{ fontWeight: 600 }}>{r.productName}</div>
                      {r.unit && <div style={{ fontSize: "12px", color: "var(--muted)" }}>theo {r.unit}</div>}
                    </td>
                    <td style={num}>
                      <QtyInput
                        key={`out_${linesGen}_${i}_${r.productName}`}
                        style={qtyInput}
                        value={viewLines[i].outQty}
                        onValue={(n) => updateLine(i, { outQty: n })}
                      />
                    </td>
                    <td style={num}>
                      <QtyInput
                        key={`ret_${linesGen}_${i}_${r.productName}`}
                        style={qtyInput}
                        value={viewLines[i].returnQty}
                        onValue={(n) => updateLine(i, { returnQty: n })}
                      />
                    </td>
                    <td style={num}>{fmtQty(r.usedQty)}</td>
                    <td style={num}>
                      {fmtQty(r.soldQty)}
                      {(() => {
                        const src = soldSourcesFor(r, sold);
                        return src.length > 0 ? (
                          <div style={{ fontSize: "11px", color: "var(--muted)", whiteSpace: "normal", maxWidth: "200px", marginLeft: "auto" }}>
                            gồm {src.map((x) => x.label).join(" + ")}
                          </div>
                        ) : null;
                      })()}
                    </td>
                    {isEntered(r) ? (
                      <td style={{ ...num, fontWeight: 700, color: diffColor(r.diff) }}>{diffLabel(r.diff, r.unit)}</td>
                    ) : (
                      <td style={{ ...num, color: "var(--muted)" }}>—</td>
                    )}
                    <td style={{ ...cell, width: "40px" }}>
                      <button
                        type="button"
                        className="btn-icon"
                        aria-label={menuIds.has(String(r.productId)) ? `Xóa số của ${r.productName}` : `Bỏ ${r.productName}`}
                        onClick={() => {
                          // Món thực đơn: chỉ xóa số đã nhập; hàng ngoài thực đơn: bỏ dòng
                          setLines((prev) =>
                            withMenu(prev).flatMap((l, idx) =>
                              idx !== i ? [l] : menuIds.has(String(l.productId)) ? [{ ...l, outQty: 0, returnQty: 0 }] : [],
                            ),
                          );
                          setDirty(true);
                          setLinesGen((g) => g + 1);
                        }}
                      >
                        <Trash2 size={15} />
                      </button>
                    </td>
                  </tr>
                ))}
                <tr style={{ background: "var(--bg)", fontWeight: 700 }}>
                  <td style={cell} colSpan={5}>Kết quả ({enteredCount} món đã nhập)</td>
                  <td style={{ ...num, color: enteredCount === 0 ? "var(--muted)" : enteredMismatch === 0 ? "var(--success)" : "#C93B2B" }}>
                    {enteredCount === 0 ? "—" : checkSummaryLabel(enteredMismatch)}
                  </td>
                  <td style={cell} />
                </tr>
              </tbody>
            </table>
          </div>
        )}

        <input
          className="input-field"
          placeholder="Ghi chú (không bắt buộc)"
          value={note}
          onChange={(e) => {
            setNote(e.target.value);
            setDirty(true);
          }}
        />
        <div style={{ display: "flex", gap: "12px", alignItems: "center", flexWrap: "wrap" }}>
          <button type="button" className="btn-primary" disabled={saving || enteredCount === 0} onClick={save}>
            <Save size={16} /> {saving ? "Đang lưu…" : "Lưu phiếu"}
          </button>
          {dirty && <span style={{ fontSize: "13px", color: "#B7791F" }}>Có thay đổi chưa lưu (đã lưu tạm trên máy)</span>}
          {!dirty && savedDoc?.updatedAt ? (
            <span style={{ fontSize: "13px", color: "var(--subtext)" }}>
              Đã lưu lúc {hhmm(savedDoc.updatedAt)} bởi {savedDoc.updatedByName || "—"}
            </span>
          ) : null}
          {message && <span style={{ fontSize: "13px", color: "var(--subtext)" }}>{message}</span>}
        </div>
        <div style={{ fontSize: "12px", color: "var(--muted)" }}>
          Món không nhập Ra / Về thì bỏ qua (không lưu, không tính lệch). Đã dùng = Ra − Về. Chênh lệch = Đã dùng − Bán trên POS: <b style={{ color: "#C93B2B" }}>Thiếu</b> là hàng ra nhiều hơn
          số bán (mất, hỏng, bán không bấm bill); <b style={{ color: "#B7791F" }}>Dư</b> là bán nhiều hơn số đã ra.
        </div>
      </div>

      <GoodsItemsCard storeCode={storeCode} items={goodsItems} conversions={conversions} products={storeProducts} />

      <ConversionsCard storeCode={storeCode} conversions={conversions} products={storeProducts} goodsItems={goodsItems} />

      <div className="card" style={{ padding: "16px" }}>
        <div style={{ display: "flex", alignItems: "center", gap: "8px", marginBottom: "8px", fontWeight: 700 }}>
          <History size={16} /> Phiếu gần đây
        </div>
        {recent.length === 0 ? (
          <div style={{ fontSize: "13px", color: "var(--muted)" }}>Chưa có phiếu nào.</div>
        ) : (
          <div style={{ display: "flex", flexDirection: "column" }}>
            {recent.map((r) => (
              <button
                key={r.id}
                type="button"
                onClick={() => {
                  if (dirty && !confirm("Phiếu đang sửa chưa lưu. Bỏ thay đổi?")) return;
                  setDate(r.businessDate);
                  setShiftId(r.shiftId || "");
                }}
                style={{ display: "flex", gap: "12px", alignItems: "center", padding: "10px 4px", background: r.id === checkId ? "var(--bg)" : "transparent", border: "none", borderBottom: "1px solid var(--border)", cursor: "pointer", textAlign: "left", color: "var(--text)", flexWrap: "wrap" }}
              >
                <span style={{ fontWeight: 600 }}>{r.businessDate.split("-").reverse().join("/")}</span>
                <span style={{ fontSize: "13px", color: "var(--subtext)", flex: 1, minWidth: "160px" }}>
                  {r.shiftLabel || "Cả ngày"} · {r.lineCount} món
                </span>
                <span
                  style={{
                    fontWeight: 700,
                    color:
                      r.mismatchCount != null
                        ? r.mismatchCount === 0
                          ? "var(--success)"
                          : "#C93B2B"
                        : diffColor(r.totalDiff || 0),
                  }}
                >
                  {checkSummaryLabel(r.mismatchCount, r.totalDiff)}
                </span>
              </button>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

interface CompDraft {
  name: string;
  productId: string;
  qty: string;
  unit: string; // "" = phần (theo định lượng của hàng); g / kg / ml / l = lượng cụ thể
}
const EMPTY_COMP: CompDraft = { name: "", productId: "", qty: "", unit: "" };
const COMP_UNITS = [
  { v: "", label: "phần / cái" },
  { v: "g", label: "g" },
  { v: "kg", label: "kg" },
  { v: "ml", label: "ml" },
  { v: "l", label: "l" },
];
const compQtyLabel = (qty: number, unit?: string) => (unit ? `${fmtQty(qty)} ${unit}` : fmtQty(qty));

// ==================== ĐỊNH LƯỢNG HÀNG (topping…) ====================
function GoodsItemsCard({
  storeCode,
  items,
  conversions,
  products,
}: {
  storeCode: string;
  items: GoodsItem[];
  conversions: GoodsConversion[];
  products: Array<{ id: string; name: string }>;
}) {
  const [open, setOpen] = useState(false);
  const [editKey, setEditKey] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [unit, setUnit] = useState("kg");
  const [portionQty, setPortionQty] = useState("");
  const [portionUnit, setPortionUnit] = useState("g");
  const [inDrinkQty, setInDrinkQty] = useState("");
  // Món có sẵn topping này (gram riêng từng món, trống = mặc định)
  const [inDrinkProds, setInDrinkProds] = useState<Array<{ productId: string; name: string; qty: string }>>([]);
  const [prodPick, setProdPick] = useState("");
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState("");

  const nameSuggestions = useMemo(() => {
    const names = new Set<string>();
    for (const c of conversions) for (const comp of c.components) names.add(comp.name);
    for (const p of products) names.add(p.name);
    return Array.from(names).sort((a, b) => a.localeCompare(b, "vi"));
  }, [conversions, products]);

  const reset = () => {
    setEditKey(null);
    setName("");
    setUnit("kg");
    setPortionQty("");
    setPortionUnit("g");
    setInDrinkQty("");
    setInDrinkProds([]);
    setProdPick("");
    setMsg("");
  };
  const addInDrinkProd = () => {
    const q = normalizeName(prodPick);
    if (!q) return;
    const p = products.find((x) => normalizeName(x.name) === q);
    if (!p) {
      setMsg(`Không có món "${prodPick.trim()}" trong thực đơn.`);
      return;
    }
    if (!inDrinkProds.some((x) => x.productId === String(p.id))) {
      setInDrinkProds((prev) => [...prev, { productId: String(p.id), name: p.name, qty: "" }]);
    }
    setProdPick("");
    setMsg("");
  };
  const startEdit = (it: GoodsItem) => {
    setOpen(true);
    setEditKey(goodsItemKey(it.name));
    setName(it.name);
    setUnit(it.unit);
    setPortionQty(fmtQty(it.portionQty));
    setPortionUnit(it.portionUnit || it.unit);
    setInDrinkQty(it.inDrinkQty ? fmtQty(it.inDrinkQty) : "");
    setInDrinkProds((it.inDrinkProducts ?? []).map((p) => ({ productId: p.productId, name: p.name, qty: p.qty ? fmtQty(p.qty) : "" })));
    setProdPick("");
    setMsg("");
  };

  const save = async () => {
    const nm = name.trim().replace(/\s+/g, " ");
    const u = unit.trim();
    const pu = portionUnit.trim() || u;
    const pq = parseQtyInput(portionQty) || 1;
    if (!nm) {
      setMsg("Nhập tên hàng, vd. Trân châu.");
      return;
    }
    if (!u) {
      setMsg("Chọn đơn vị nhập ra / về, vd. kg.");
      return;
    }
    if (unitInfo(u).cat !== unitInfo(pu).cat && unitInfo(pu).cat !== "count") {
      setMsg(`Đơn vị 1 phần (${pu}) không đổi được sang ${u}. Dùng cùng loại: g / kg hoặc ml / l.`);
      return;
    }
    if (unitInfo(u).cat !== "count" && unitInfo(pu).cat === "count") {
      setMsg(`Ra / về theo ${u} thì 1 phần phải ghi theo g / kg hoặc ml / l.`);
      return;
    }
    setBusy(true);
    try {
      const key = goodsItemKey(nm);
      if (editKey && editKey !== key) await remove(ref(db, `stores/${storeCode}/${GOODS_ITEM_NODE}/${editKey}`));
      await set(ref(db, `stores/${storeCode}/${GOODS_ITEM_NODE}/${key}`), {
        name: nm,
        unit: u,
        portionQty: pq,
        portionUnit: pu,
        inDrinkQty: parseQtyInput(inDrinkQty) > 0 ? parseQtyInput(inDrinkQty) : null,
        inDrinkProducts: inDrinkProds.length
          ? inDrinkProds.map((p) => ({ productId: p.productId, name: p.name, ...(parseQtyInput(p.qty) > 0 ? { qty: parseQtyInput(p.qty) } : {}) }))
          : null,
        updatedAt: Date.now(),
      });
      reset();
      setMsg("Đã lưu định lượng.");
    } catch (e) {
      setMsg(`Không lưu được: ${(e as Error).message || e}`);
    } finally {
      setBusy(false);
    }
  };

  const del = async (it: GoodsItem) => {
    if (!confirm(`Xóa định lượng của "${it.name}"?`)) return;
    try {
      await remove(ref(db, `stores/${storeCode}/${GOODS_ITEM_NODE}/${goodsItemKey(it.name)}`));
    } catch (e) {
      setMsg(`Không xóa được: ${(e as Error).message || e}`);
    }
  };

  return (
    <div className="card" style={{ padding: "16px", display: "flex", flexDirection: "column", gap: "10px" }}>
      <div style={{ display: "flex", alignItems: "center", gap: "8px", fontWeight: 700, flexWrap: "wrap" }}>
        <Scale size={16} /> Định lượng hàng / topping ({items.length})
        <button
          type="button"
          className="btn-secondary btn-sm"
          style={{ marginLeft: "auto" }}
          onClick={() => {
            if (open) reset();
            setOpen(!open);
          }}
        >
          {open ? <X size={14} /> : <Plus size={14} />} {open ? "Đóng" : "Thêm định lượng"}
        </button>
      </div>
      <div style={{ fontSize: "12px", color: "var(--muted)" }}>
        Hàng ra / về theo cân, vd. <b>Trân châu</b> ra / về theo <b>kg</b>, 1 phần = <b>35 g</b>. Mỗi phần topping khách chọn thêm và
        mỗi phần có sẵn trong trà (khai ở Bộ quy đổi) được đổi ra kg để so với số cân ra − về. Topping có sẵn trong trà
        dùng ít / nhiều hơn 1 phần thêm thì ghi ở ô <b>Có sẵn trong trà</b> (vd. 20 g); để trống = bằng 1 phần.
      </div>
      <datalist id="goods-item-names">
        {nameSuggestions.map((n) => (
          <option key={n} value={n} />
        ))}
      </datalist>
      <datalist id="goods-item-units">
        {UNIT_SUGGESTIONS.map((u) => (
          <option key={u} value={u} />
        ))}
      </datalist>

      {open && (
        <div style={{ display: "flex", flexDirection: "column", gap: "8px", padding: "12px", borderRadius: "10px", background: "var(--bg)", border: "1px solid var(--border)" }}>
          <label style={{ display: "flex", flexDirection: "column", gap: "4px" }}>
            <span className="field-label">Tên hàng (đúng tên topping / món trên POS)</span>
            <input className="input-field" list="goods-item-names" placeholder="vd. Trân châu" value={name} onChange={(e) => setName(e.target.value)} />
          </label>
          <div style={{ display: "flex", gap: "8px", alignItems: "flex-end", flexWrap: "wrap" }}>
            <label style={{ display: "flex", flexDirection: "column", gap: "4px" }}>
              <span className="field-label">Ra / về theo</span>
              <input className="input-field" style={{ width: "110px" }} list="goods-item-units" placeholder="kg" value={unit} onChange={(e) => setUnit(e.target.value)} />
            </label>
            <label style={{ display: "flex", flexDirection: "column", gap: "4px" }}>
              <span className="field-label">1 phần =</span>
              <input
                className="input-field"
                style={{ width: "90px", textAlign: "right" }}
                inputMode="decimal"
                placeholder="35"
                value={portionQty}
                onChange={(e) => setPortionQty(e.target.value)}
              />
            </label>
            <label style={{ display: "flex", flexDirection: "column", gap: "4px" }}>
              <span className="field-label">Đơn vị phần</span>
              <input className="input-field" style={{ width: "90px" }} list="goods-item-units" placeholder="g" value={portionUnit} onChange={(e) => setPortionUnit(e.target.value)} />
            </label>
            <label style={{ display: "flex", flexDirection: "column", gap: "4px" }}>
              <span className="field-label">Có sẵn trong trà = ({portionUnit.trim() || "g"})</span>
              <input
                className="input-field"
                style={{ width: "130px", textAlign: "right" }}
                inputMode="decimal"
                placeholder={portionQty.trim() ? `= 1 phần (${portionQty.trim()})` : "= 1 phần"}
                value={inDrinkQty}
                onChange={(e) => setInDrinkQty(e.target.value)}
              />
            </label>
            <button type="button" className="btn-primary btn-sm" disabled={busy} onClick={save}>
              <Save size={14} /> {busy ? "Đang lưu…" : editKey ? "Lưu thay đổi" : "Lưu định lượng"}
            </button>
          </div>
          <div style={{ display: "flex", flexDirection: "column", gap: "6px" }}>
            <span className="field-label">
              Món có sẵn topping này ({inDrinkProds.length}) — gram riêng từng món, để trống = {inDrinkQty.trim() || portionQty.trim() || "1 phần"}{" "}
              {portionUnit.trim()}
            </span>
            <div style={{ display: "flex", gap: "8px", flexWrap: "wrap" }}>
              <input
                className="input-field"
                style={{ flex: 1, minWidth: "200px" }}
                list="goods-item-products"
                placeholder="Chọn món, vd. Trà chanh"
                value={prodPick}
                onChange={(e) => setProdPick(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter") {
                    e.preventDefault();
                    addInDrinkProd();
                  }
                }}
              />
              <button type="button" className="btn-secondary btn-sm" onClick={addInDrinkProd} disabled={!prodPick.trim()}>
                <Plus size={14} /> Thêm món
              </button>
            </div>
            <datalist id="goods-item-products">
              {products
                .filter((p) => !inDrinkProds.some((x) => x.productId === String(p.id)))
                .map((p) => (
                  <option key={String(p.id)} value={p.name} />
                ))}
            </datalist>
            {inDrinkProds.map((p, i) => (
              <div key={`${p.productId}_${p.name}`} style={{ display: "flex", gap: "8px", alignItems: "center" }}>
                <span style={{ flex: 1, fontSize: "14px" }}>{p.name}</span>
                <input
                  className="input-field"
                  style={{ width: "90px", textAlign: "right" }}
                  inputMode="decimal"
                  placeholder={inDrinkQty.trim() || portionQty.trim() || "mặc định"}
                  value={p.qty}
                  onChange={(e) => setInDrinkProds((prev) => prev.map((x, idx) => (idx === i ? { ...x, qty: e.target.value } : x)))}
                />
                <span style={{ fontSize: "13px", color: "var(--muted)", width: "24px" }}>{portionUnit.trim()}</span>
                <button
                  type="button"
                  className="btn-icon"
                  aria-label={`Bỏ ${p.name}`}
                  onClick={() => setInDrinkProds((prev) => prev.filter((_, idx) => idx !== i))}
                >
                  <X size={14} />
                </button>
              </div>
            ))}
          </div>
        </div>
      )}
      {msg && <div style={{ fontSize: "13px", color: "var(--subtext)" }}>{msg}</div>}

      {items.length > 0 && (
        <div style={{ display: "flex", flexDirection: "column" }}>
          {items
            .slice()
            .sort((a, b) => a.name.localeCompare(b.name, "vi"))
            .map((it) => (
              <div
                key={goodsItemKey(it.name)}
                style={{ display: "flex", gap: "8px", alignItems: "center", padding: "8px 0", borderBottom: "1px solid var(--border)", flexWrap: "wrap" }}
              >
                <span style={{ fontWeight: 600 }}>{it.name}</span>
                <span style={{ color: "var(--subtext)", flex: 1, minWidth: "160px" }}>{goodsItemLabel(it)}</span>
                <button type="button" className="btn-icon" aria-label={`Sửa ${it.name}`} onClick={() => startEdit(it)}>
                  <Pencil size={15} />
                </button>
                <button type="button" className="btn-icon" aria-label={`Xóa ${it.name}`} onClick={() => del(it)}>
                  <Trash2 size={15} />
                </button>
              </div>
            ))}
        </div>
      )}
    </div>
  );
}

/** Bộ quy đổi: món bán là gộp của hàng theo dõi (vd. Chanh 1L3 = 2 Túi chanh tươi). */
function ConversionsCard({
  storeCode,
  conversions,
  products,
  goodsItems,
}: {
  storeCode: string;
  conversions: GoodsConversion[];
  products: Array<{ id: string; name: string }>;
  goodsItems: GoodsItem[];
}) {
  const [open, setOpen] = useState(false);
  const [editKey, setEditKey] = useState<string | null>(null);
  const [productName, setProductName] = useState("");
  const [comps, setComps] = useState<CompDraft[]>([EMPTY_COMP]);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState("");

  const productByName = useMemo(() => {
    const m = new Map<string, { id: string; name: string }>();
    for (const p of products) m.set(normalizeName(p.name), p);
    return m;
  }, [products]);
  const componentSuggestions = useMemo(() => {
    const names = new Set<string>();
    for (const c of conversions) for (const comp of c.components) names.add(comp.name);
    for (const p of products) names.add(p.name);
    for (const it of goodsItems) names.add(it.name);
    return Array.from(names).sort((a, b) => a.localeCompare(b, "vi"));
  }, [conversions, products, goodsItems]);
  const itemByName = useMemo(() => new Map(goodsItems.map((it) => [normalizeName(it.name), it])), [goodsItems]);

  const reset = () => {
    setEditKey(null);
    setProductName("");
    setComps([EMPTY_COMP]);
    setMsg("");
  };
  const startEdit = (c: GoodsConversion) => {
    setOpen(true);
    setEditKey(conversionKey(c.productId, c.productName));
    setProductName(c.productName);
    setComps(c.components.map((x) => ({ name: x.name, productId: x.productId || "", qty: fmtQty(x.qty), unit: x.unit || "" })));
    setMsg("");
  };

  const save = async () => {
    const prod = productByName.get(normalizeName(productName));
    if (!prod) {
      setMsg("Chọn món bán có trong thực đơn (gõ đúng tên món).");
      return;
    }
    const components = comps
      .map((c) => {
        const name = c.name.trim().replace(/\s+/g, " ");
        const menu = productByName.get(normalizeName(name));
        return { name, productId: menu ? String(menu.id) : "", qty: parseFactor(c.qty), unit: c.unit };
      })
      .filter((c) => c.name && c.qty > 0);
    if (components.length === 0) {
      setMsg("Thêm ít nhất 1 thành phần có số lượng > 0.");
      return;
    }
    if (components.some((c) => normalizeName(c.name) === normalizeName(prod.name))) {
      setMsg("Thành phần không được trùng chính món bán.");
      return;
    }
    setBusy(true);
    try {
      const key = conversionKey(String(prod.id), prod.name);
      if (editKey && editKey !== key) await remove(ref(db, `stores/${storeCode}/${GOODS_CONVERSION_NODE}/${editKey}`));
      await set(ref(db, `stores/${storeCode}/${GOODS_CONVERSION_NODE}/${key}`), {
        productId: String(prod.id),
        productName: prod.name,
        components: components.map((c) => ({
          name: c.name,
          ...(c.productId ? { productId: c.productId } : {}),
          qty: c.qty,
          ...(c.unit ? { unit: c.unit } : {}),
        })),
        updatedAt: Date.now(),
      });
      reset();
      setMsg("Đã lưu bộ quy đổi.");
    } catch (e) {
      setMsg(`Không lưu được: ${(e as Error).message || e}`);
    } finally {
      setBusy(false);
    }
  };

  const del = async (c: GoodsConversion) => {
    if (!confirm(`Xóa bộ quy đổi của "${c.productName}"?`)) return;
    try {
      await remove(ref(db, `stores/${storeCode}/${GOODS_CONVERSION_NODE}/${conversionKey(c.productId, c.productName)}`));
    } catch (e) {
      setMsg(`Không xóa được: ${(e as Error).message || e}`);
    }
  };

  return (
    <div className="card" style={{ padding: "16px", display: "flex", flexDirection: "column", gap: "10px" }}>
      <div style={{ display: "flex", alignItems: "center", gap: "8px", fontWeight: 700, flexWrap: "wrap" }}>
        <Shuffle size={16} /> Bộ quy đổi món gộp ({conversions.length})
        <button
          type="button"
          className="btn-secondary btn-sm"
          style={{ marginLeft: "auto" }}
          onClick={() => {
            if (open) reset();
            setOpen(!open);
          }}
        >
          {open ? <X size={14} /> : <Plus size={14} />} {open ? "Đóng" : "Thêm quy đổi"}
        </button>
      </div>
      <div style={{ fontSize: "12px", color: "var(--muted)" }}>
        Món bán là gộp của hàng ra / về, vd. bán 1 <b>Chanh 1L3</b> = 2 <b>Túi chanh tươi</b>; hoặc trà có sẵn topping, vd. 1{" "}
        <b>Trà sữa trân châu</b> = 20 g <b>Trân châu</b> (hoặc 1 phần). Khi đối chiếu, số bán được nhân sang từng thành phần; món gộp
        vẫn được tính cho chính nó nếu có dòng đối chiếu riêng.
      </div>

      <datalist id="goods-conv-products">
        {products.map((p) => (
          <option key={p.id} value={p.name} />
        ))}
      </datalist>
      <datalist id="goods-conv-components">
        {componentSuggestions.map((n) => (
          <option key={n} value={n} />
        ))}
      </datalist>

      {open && (
        <div style={{ display: "flex", flexDirection: "column", gap: "8px", padding: "12px", borderRadius: "10px", background: "var(--bg)", border: "1px solid var(--border)" }}>
          <label style={{ display: "flex", flexDirection: "column", gap: "4px" }}>
            <span className="field-label">Món bán (trong thực đơn)</span>
            <input
              className="input-field"
              list="goods-conv-products"
              placeholder="vd. Chanh 1L3"
              value={productName}
              onChange={(e) => setProductName(e.target.value)}
            />
          </label>
          <span className="field-label">Bằng</span>
          {comps.map((c, i) => (
            <div key={i} style={{ display: "flex", gap: "8px", alignItems: "center", flexWrap: "wrap" }}>
              <input
                className="input-field"
                style={{ width: "90px", textAlign: "right" }}
                inputMode="decimal"
                placeholder="SL"
                value={c.qty}
                onChange={(e) => setComps((prev) => prev.map((x, idx) => (idx === i ? { ...x, qty: e.target.value } : x)))}
              />
              <select
                className="input-field"
                style={{ width: "110px" }}
                value={c.unit}
                onChange={(e) => setComps((prev) => prev.map((x, idx) => (idx === i ? { ...x, unit: e.target.value } : x)))}
              >
                {COMP_UNITS.map((u) => (
                  <option key={u.v} value={u.v}>
                    {u.label}
                  </option>
                ))}
              </select>
              <input
                className="input-field"
                style={{ flex: 1, minWidth: "180px" }}
                list="goods-conv-components"
                placeholder="Hàng theo dõi, vd. Túi chanh tươi / Trân châu"
                value={c.name}
                onChange={(e) => setComps((prev) => prev.map((x, idx) => (idx === i ? { ...x, name: e.target.value } : x)))}
              />
              {!c.unit && itemByName.get(normalizeName(c.name)) && (
                <span style={{ fontSize: "12px", color: "var(--muted)" }}>
                  1 phần = {fmtQty(itemByName.get(normalizeName(c.name))!.portionQty)}{" "}
                  {itemByName.get(normalizeName(c.name))!.portionUnit}
                </span>
              )}
              {comps.length > 1 && (
                <button
                  type="button"
                  className="btn-icon"
                  aria-label="Bỏ thành phần"
                  onClick={() => setComps((prev) => prev.filter((_, idx) => idx !== i))}
                >
                  <Trash2 size={15} />
                </button>
              )}
            </div>
          ))}
          <div style={{ display: "flex", gap: "8px", flexWrap: "wrap" }}>
            <button
              type="button"
              className="btn-secondary btn-sm"
              onClick={() => setComps((prev) => [...prev, EMPTY_COMP])}
            >
              <Plus size={14} /> Thêm thành phần
            </button>
            <button type="button" className="btn-primary btn-sm" disabled={busy} onClick={save}>
              <Save size={14} /> {busy ? "Đang lưu…" : editKey ? "Lưu thay đổi" : "Lưu quy đổi"}
            </button>
          </div>
        </div>
      )}
      {msg && <div style={{ fontSize: "13px", color: "var(--subtext)" }}>{msg}</div>}

      {conversions.length > 0 && (
        <div style={{ display: "flex", flexDirection: "column" }}>
          {conversions
            .slice()
            .sort((a, b) => a.productName.localeCompare(b.productName, "vi"))
            .map((c) => (
              <div
                key={conversionKey(c.productId, c.productName)}
                style={{ display: "flex", gap: "8px", alignItems: "center", padding: "8px 0", borderBottom: "1px solid var(--border)", flexWrap: "wrap" }}
              >
                <span style={{ fontWeight: 600 }}>1 {c.productName}</span>
                <span style={{ color: "var(--subtext)", flex: 1, minWidth: "160px" }}>
                  = {c.components.map((x) => `${compQtyLabel(x.qty, x.unit)} ${x.name}`).join(" + ")}
                </span>
                <button type="button" className="btn-icon" aria-label={`Sửa ${c.productName}`} onClick={() => startEdit(c)}>
                  <Pencil size={15} />
                </button>
                <button type="button" className="btn-icon" aria-label={`Xóa ${c.productName}`} onClick={() => del(c)}>
                  <Trash2 size={15} />
                </button>
              </div>
            ))}
        </div>
      )}
    </div>
  );
}
