"use client";
import React, { useEffect, useMemo, useRef, useState } from "react";
import { ref, onValue, set, query, orderByChild, limitToLast } from "firebase/database";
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
  parseQty,
  soldQtyLookup,
  type GoodsCheckLine,
} from "@/lib/goods-check";
import { ArrowLeftRight, Plus, Save, Trash2, Search, History, Copy } from "lucide-react";

interface SavedCheck {
  id: string;
  businessDate: string;
  shiftId: string | null;
  shiftLabel?: string | null;
  totalDiff?: number;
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

const diffColor = (d: number) => (d === 0 ? "var(--success)" : d > 0 ? "#C93B2B" : "#B7791F");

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
    () => soldQtyLookup(bills, { shiftId: shiftId || null, shifts: dayShifts }),
    [bills, shiftId, dayShifts],
  );
  const result = useMemo(() => evaluateGoodsCheck(lines, sold), [lines, sold]);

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
    setLines(savedDoc ? savedDoc.lines.map((l) => ({ ...l })) : []);
    setNote(savedDoc?.note || "");
    setDirty(false);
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

  const storeProducts = useMemo(
    () => products.filter((p) => !p.storeCode || p.storeCode === storeCode),
    [products, storeCode],
  );
  const matches = useMemo(() => {
    const q = normalizeName(search);
    if (!q) return [];
    const taken = new Set(lines.map((l) => l.productId || normalizeName(l.productName)));
    return storeProducts
      .filter((p) => normalizeName(p.name).includes(q) && !taken.has(String(p.id)))
      .slice(0, 8);
  }, [search, storeProducts, lines]);

  const updateLine = (i: number, patch: Partial<GoodsCheckLine>) => {
    setLines((prev) => prev.map((l, idx) => (idx === i ? { ...l, ...patch } : l)));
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
  };

  const save = async () => {
    if (!storeCode || !user) return;
    const keep = lines.filter((l) => l.productName.trim());
    if (keep.length === 0) {
      setMessage("Thêm ít nhất 1 món trước khi lưu.");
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
        totalDiff: evald.totalDiff,
        updatedAt: now,
        updatedByUid: user.uid,
        updatedByName: user.fullName || user.username,
        createdAt: savedDoc?.createdAt || now,
      });
      setDirty(false);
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
  const qtyInput: React.CSSProperties = { width: "76px", textAlign: "right", padding: "6px 8px" };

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
              placeholder="Thêm món: gõ tên (vd. trà chanh)"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
            />
            {matches.length > 0 && (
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
              </div>
            )}
          </div>
          {lines.length === 0 && recent.some((r) => r.id !== checkId && r.lines.length > 0) && (
            <button type="button" className="btn-secondary btn-sm" onClick={copyFromLatest}>
              <Copy size={14} /> Lấy danh sách món từ phiếu gần nhất
            </button>
          )}
        </div>

        {lines.length === 0 ? (
          <div className="empty-state" style={{ padding: "24px" }}>
            Chưa có món nào. Gõ tên món ở ô trên để thêm.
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
                {result.rows.map((r, i) => (
                  <tr key={`${r.productId}_${r.productName}_${i}`}>
                    <td style={cell}>
                      <div style={{ fontWeight: 600 }}>{r.productName}</div>
                      {r.unit && <div style={{ fontSize: "12px", color: "var(--muted)" }}>{r.unit}</div>}
                    </td>
                    <td style={num}>
                      <input
                        className="input-field"
                        style={qtyInput}
                        inputMode="numeric"
                        value={lines[i].outQty ? String(lines[i].outQty) : ""}
                        placeholder="0"
                        onChange={(e) => updateLine(i, { outQty: parseQty(e.target.value) })}
                      />
                    </td>
                    <td style={num}>
                      <input
                        className="input-field"
                        style={qtyInput}
                        inputMode="numeric"
                        value={lines[i].returnQty ? String(lines[i].returnQty) : ""}
                        placeholder="0"
                        onChange={(e) => updateLine(i, { returnQty: parseQty(e.target.value) })}
                      />
                    </td>
                    <td style={num}>{r.usedQty}</td>
                    <td style={num}>{r.soldQty}</td>
                    <td style={{ ...num, fontWeight: 700, color: diffColor(r.diff) }}>{diffLabel(r.diff)}</td>
                    <td style={{ ...cell, width: "40px" }}>
                      <button
                        type="button"
                        className="btn-icon"
                        aria-label={`Bỏ ${r.productName}`}
                        onClick={() => {
                          setLines((prev) => prev.filter((_, idx) => idx !== i));
                          setDirty(true);
                        }}
                      >
                        <Trash2 size={15} />
                      </button>
                    </td>
                  </tr>
                ))}
                <tr style={{ background: "var(--bg)", fontWeight: 700 }}>
                  <td style={cell}>Tổng</td>
                  <td style={num}>{result.totalOut}</td>
                  <td style={num}>{result.totalReturn}</td>
                  <td style={num}>{result.totalUsed}</td>
                  <td style={num}>{result.totalSold}</td>
                  <td style={{ ...num, color: diffColor(result.totalDiff) }}>{diffLabel(result.totalDiff)}</td>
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
          <button type="button" className="btn-primary" disabled={saving || lines.length === 0} onClick={save}>
            <Save size={16} /> {saving ? "Đang lưu…" : "Lưu phiếu"}
          </button>
          {dirty && <span style={{ fontSize: "13px", color: "#B7791F" }}>Có thay đổi chưa lưu</span>}
          {!dirty && savedDoc?.updatedAt ? (
            <span style={{ fontSize: "13px", color: "var(--subtext)" }}>
              Đã lưu lúc {hhmm(savedDoc.updatedAt)} bởi {savedDoc.updatedByName || "—"}
            </span>
          ) : null}
          {message && <span style={{ fontSize: "13px", color: "var(--subtext)" }}>{message}</span>}
        </div>
        <div style={{ fontSize: "12px", color: "var(--muted)" }}>
          Đã dùng = Ra − Về. Chênh lệch = Đã dùng − Bán trên POS: <b style={{ color: "#C93B2B" }}>Thiếu</b> là hàng ra nhiều hơn
          số bán (mất, hỏng, bán không bấm bill); <b style={{ color: "#B7791F" }}>Dư</b> là bán nhiều hơn số đã ra.
        </div>
      </div>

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
                <span style={{ fontWeight: 700, color: diffColor(r.totalDiff || 0) }}>{diffLabel(r.totalDiff || 0)}</span>
              </button>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
