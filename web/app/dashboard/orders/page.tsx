"use client";
import { useState, useMemo } from "react";
import { format } from "date-fns";
import { vi } from "date-fns/locale";
import {
  Download,
  Search,
  ChevronLeft,
  ChevronRight,
  Eye,
  User,
  UserCheck,
  CreditCard,
  History,
  X,
  CheckCircle,
  Printer,
  Utensils,
  ShoppingBag,
  DollarSign,
  Banknote,
  Trash2,
  XCircle,
  Check,
  ChefHat,
  FileText,
} from "lucide-react";
import { businessDayStartFor } from "@/lib/business-day";
import { nowMs } from "@/lib/kitchen";
import { buildProductCodeMap, resolveProductCode, type CodeLine } from "@/lib/product-code";
import { buildToppingLookup } from "@/lib/topping-split";
import { exportHistory, exportSingleBillExcel, exportCancellationReport } from "@/lib/export";
import { useDashboardData, HistoryOrder } from "@/lib/data-context";
import { presetToYmdRange, useRangeBills } from "@/lib/use-bills-range";
import { billItemDiscount, billLevelDiscount, billPaymentPortions, billPointsDiscount, billPointsUsed, billStatusLabel, calculateCancellationReport, getBillTimestamp, formatNumber, formatVND, isMixedPayment, isQrManuallyConfirmed, isRevenueBill } from "@/lib/reports";
import { billDeletedItems } from "@/lib/item-deletion";
import { baseTableName } from "@/lib/table-status";
import { lineDiscountLabel, lineDiscountTotal, lineQuantity, lineUnitPrice, type RawOrderLine } from "@/lib/order-math";
import { buildOrderReceiptHtml } from "@/lib/print-html";
import { useAuth, hasPermission } from "@/lib/auth";
import { canAdjustPoints as isOwnerOrManager } from "@/lib/customers";
import SampleDataDialog from "@/components/SampleDataDialog";

const PAGE_SIZE = 20;

export default function OrdersPage() {
  const { historyData, historyLoaded, tables, stores, currentStoreCode, cancelOrder, deleteOrder, products } = useDashboardData();
  const codeMap = useMemo(() => buildProductCodeMap(products), [products]);
  const toppingLookup = useMemo(() => buildToppingLookup(products), [products]);
  const { user } = useAuth();
  // Hủy / xóa hóa đơn: chỉ Chủ quán hoặc tài khoản được cấp CANCEL_BILL (Quản lý mặc định KHÔNG có)
  const canCancelBill = hasPermission(user, "CANCEL_BILL");
  const [showSamples, setShowSamples] = useState(false);
  const canManageSamples =
    isOwnerOrManager(user?.roleId || user?.role, user?.isRootOwner) && hasPermission(user, "CREATE_SAMPLE_DATA") && currentStoreCode !== "ALL";
  const [search, setSearch] = useState("");
  const [datePreset, setDatePreset] = useState<"ALL" | "TODAY" | "YESTERDAY" | "7DAYS" | "THIS_MONTH" | "LAST_MONTH" | "CUSTOM">("TODAY");
  const [filterDate, setFilterDate] = useState("");
  const [filterMethod, setFilterMethod] = useState("");
  const [filterStatus, setFilterStatus] = useState("");
  const [filterZone, setFilterZone] = useState("");
  const [filterTable, setFilterTable] = useState("");
  const [filterCashier, setFilterCashier] = useState("");
  const [page, setPage] = useState(1);
  const [selectedOrder, setSelectedOrder] = useState<HistoryOrder | null>(null);

  const queryRange = useMemo(
    () =>
      presetToYmdRange(datePreset, nowMs(), businessDayStartFor(currentStoreCode), {
        customStart: filterDate,
        customEnd: filterDate,
        sevenDaysLookback: 7,
      }),
    [datePreset, filterDate, currentStoreCode]
  );
  const { bills: rangeBills, loading: billsLoading } = useRangeBills({
    currentStoreCode,
    stores,
    fromYmd: queryRange.fromYmd,
    toYmd: queryRange.toYmd,
    allTime: queryRange.allTime,
    liveBills: historyData,
    liveLoaded: historyLoaded,
  });
  const loading = billsLoading;

  const isTakeaway = (order: HistoryOrder) => {
    const t = (order.tableName || "").toLowerCase();
    const z = (order.zone || "").toLowerCase();
    const type = (order.orderType || "").toLowerCase();
    return t.includes("mang về") || t.includes("mang ve") || z.includes("mang về") || z.includes("mang ve") || type === "takeaway";
  };

  const availableZones = useMemo(() => {
    const set = new Set<string>();
    tables.forEach((t) => { if (t.zone) set.add(t.zone); });
    rangeBills.forEach((h) => { if (h.zone) set.add(h.zone); });
    const list = Array.from(set).filter((z) => !z.toLowerCase().includes("mang về") && !z.toLowerCase().includes("mang ve")).sort();
    return ["Mang về", ...list];
  }, [tables, rangeBills]);

  const availableTables = useMemo(() => {
    const set = new Set<string>();
    tables.forEach((t) => {
      if (!filterZone || t.zone === filterZone || (filterZone === "Mang về" && (t.zone.toLowerCase().includes("mang về") || t.name.toLowerCase().includes("mang về")))) {
        // Bàn tự tách ('Mang về 01 (2)') gộp về bàn gốc — hóa đơn của chúng đã ghi theo bàn gốc
        if (t.name) set.add(baseTableName(t.name));
      }
    });
    rangeBills.forEach((h) => {
      if (!filterZone || h.zone === filterZone || (filterZone === "Mang về" && isTakeaway(h))) {
        if (h.tableName) set.add(baseTableName(h.tableName));
      }
    });
    return Array.from(set).sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));
  }, [tables, rangeBills, filterZone]);

  // Nhân viên thu ngân = người cash / đóng hóa đơn
  const availableCashiers = useMemo(() => {
    const set = new Set<string>();
    rangeBills.forEach((h) => { const n = (h.cashierName || "").trim(); if (n) set.add(n); });
    if (filterCashier) set.add(filterCashier);
    return Array.from(set).sort((a, b) => a.localeCompare(b, "vi"));
  }, [rangeBills, filterCashier]);

  const filtered = useMemo(() => {
    // Ngày kinh doanh: lùi "bây giờ" và mốc hóa đơn theo giờ bắt đầu ngày của cửa hàng
    const cutoffMs = businessDayStartFor(currentStoreCode) * 60_000;
    const now = new Date(nowMs() - cutoffMs);
    const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());

    return rangeBills.filter((h) => {
      const matchSearch =
        !search ||
        (h.billCode || "").toLowerCase().includes(search.toLowerCase()) ||
        (h.orderCode || "").toLowerCase().includes(search.toLowerCase()) ||
        (h.tableName || "").toLowerCase().includes(search.toLowerCase()) ||
        (h.orderStaff || "").toLowerCase().includes(search.toLowerCase()) ||
        (h.cashierName || "").toLowerCase().includes(search.toLowerCase());

      const dt = new Date((getBillTimestamp(h as never) || (typeof h.timestamp === "number" ? h.timestamp : new Date(h.timestamp || 0).getTime())) - businessDayStartFor((h as { storeCode?: string }).storeCode) * 60_000);
      let matchDate = true;
      if (datePreset === "TODAY") {
        matchDate = dt.getFullYear() === now.getFullYear() && dt.getMonth() === now.getMonth() && dt.getDate() === now.getDate();
      } else if (datePreset === "YESTERDAY") {
        const yest = new Date(today);
        yest.setDate(yest.getDate() - 1);
        matchDate = dt.getFullYear() === yest.getFullYear() && dt.getMonth() === yest.getMonth() && dt.getDate() === yest.getDate();
      } else if (datePreset === "7DAYS") {
        const d7 = new Date(today);
        d7.setDate(d7.getDate() - 7);
        matchDate = dt >= d7 && dt <= now;
      } else if (datePreset === "THIS_MONTH") {
        matchDate = dt.getFullYear() === now.getFullYear() && dt.getMonth() === now.getMonth();
      } else if (datePreset === "LAST_MONTH") {
        const lm = new Date(now.getFullYear(), now.getMonth() - 1, 1);
        matchDate = dt.getFullYear() === lm.getFullYear() && dt.getMonth() === lm.getMonth();
      } else if (datePreset === "CUSTOM") {
        matchDate = !filterDate || format(dt, "yyyy-MM-dd") === filterDate;
      }

      const matchMethod =
        !filterMethod ||
        (filterMethod === "mixed"
          ? isMixedPayment(h)
          : filterMethod === "qr_manual"
          ? isQrManuallyConfirmed(h)
          : !isMixedPayment(h) && (h.paymentMethod || "").toLowerCase().includes(filterMethod.toLowerCase()));
      const matchZone =
        !filterZone ||
        (filterZone === "Mang về" ? isTakeaway(h) : (h.zone || "").toLowerCase() === filterZone.toLowerCase());
      const matchTable =
        !filterTable || baseTableName(h.tableName).toLowerCase() === baseTableName(filterTable).toLowerCase();
      const matchStatus =
        !filterStatus || (h.status || "PAID").toUpperCase() === filterStatus;

      const matchCashier = !filterCashier || (h.cashierName || "").trim() === filterCashier;

      return matchSearch && matchDate && matchMethod && matchZone && matchTable && matchStatus && matchCashier;
    });
  }, [rangeBills, search, datePreset, filterDate, filterMethod, filterStatus, filterZone, filterTable, filterCashier, currentStoreCode]);

  // Aggregate stats: chỉ cộng tiền đơn đã thanh toán (đơn hủy vẫn hiển thị trong danh sách nhưng không tính doanh thu)
  const revenueBills = useMemo(() => filtered.filter((h) => isRevenueBill(h)), [filtered]);
  const cancelledCount = filtered.length - revenueBills.length;
  const totalAmount = useMemo(() => {
    return revenueBills.reduce((s, h) => s + (Number(h.totalAmount) || 0), 0);
  }, [revenueBills]);

  const takeawayOrders = useMemo(() => {
    return revenueBills.filter(isTakeaway);
  }, [revenueBills]);
  const takeawayCount = takeawayOrders.length;
  const takeawayRevenue = useMemo(() => {
    return takeawayOrders.reduce((s, h) => s + (Number(h.totalAmount) || 0), 0);
  }, [takeawayOrders]);

  // Hóa đơn hỗn hợp (TM + CK) chia đúng phần tiền mặt / chuyển khoản
  const cashOrders = useMemo(() => revenueBills.filter((h) => billPaymentPortions(h).CASH > 0), [revenueBills]);
  const cashAmount = revenueBills.reduce((s, h) => s + billPaymentPortions(h).CASH, 0);

  const transferOrders = useMemo(() => revenueBills.filter((h) => billPaymentPortions(h).TRANSFER_QR > 0), [revenueBills]);
  const transferAmount = revenueBills.reduce((s, h) => s + billPaymentPortions(h).TRANSFER_QR, 0);

  const totalPages = Math.max(1, Math.ceil(filtered.length / PAGE_SIZE));
  const paginated = filtered.slice((page - 1) * PAGE_SIZE, page * PAGE_SIZE);

  const cancellationReport = useMemo(() => {
    return calculateCancellationReport(filtered);
  }, [filtered]);

  const targetStoreInfo = useMemo(() => {
    if (currentStoreCode === "ALL") return { storeName: "Tất cả chi nhánh", storeCode: "ALL" };
    return (
      stores.find((s) => s.storeCode === currentStoreCode) || {
        storeName: "POS Trạm",
        storeCode: currentStoreCode,
      }
    );
  }, [stores, currentStoreCode]);

  const handleExportCancellationExcel = () => {
    exportCancellationReport(cancellationReport, targetStoreInfo).toExcel();
  };

  const handleExportCancellationPDF = () => {
    exportCancellationReport(cancellationReport, targetStoreInfo).toPDF();
  };

  const handleExportAll = () => {
    exportHistory(filtered, codeMap, toppingLookup);
  };

  const handleExportSingle = (order: HistoryOrder) => {
    exportSingleBillExcel(order, codeMap, toppingLookup);
  };

  const handlePrint = (order: HistoryOrder) => {
    const printWindow = window.open("", "_blank");
    if (!printWindow) return;

    const ts = typeof order.timestamp === "number" ? order.timestamp : new Date(order.timestamp || 0).getTime();
    const timeStr = format(new Date(ts), "dd/MM/yyyy HH:mm", { locale: vi });

    printWindow.document.write(buildOrderReceiptHtml(order, timeStr));
    printWindow.document.close();
  };

  const getPaymentBadge = (method?: string, bill?: HistoryOrder) => {
    const manualTag =
      bill && isQrManuallyConfirmed(bill) ? (
        <span className="badge badge-danger" style={{ marginLeft: 4 }} title="Nhân viên tự xác nhận đã nhận chuyển khoản — đối soát với sao kê">
          CK tự xác nhận
        </span>
      ) : null;
    if (bill && isMixedPayment(bill)) {
      const p = billPaymentPortions(bill);
      return (
        <>
          <span className="badge badge-warning" title={`Tiền mặt ${formatVND(p.CASH)} • Chuyển khoản ${formatVND(p.TRANSFER_QR)}`}>
            Hỗn hợp: TM {formatVND(p.CASH)} + CK {formatVND(p.TRANSFER_QR)}
          </span>
          {manualTag}
        </>
      );
    }
    if (manualTag) {
      return (
        <>
          <span className="badge badge-info">Chuyển khoản</span>
          {manualTag}
        </>
      );
    }
    const m = (method || "").toLowerCase();
    if (m.includes("cash") || m.includes("tiền mặt")) {
      return <span className="badge badge-success">Tiền mặt</span>;
    }
    if (m.includes("transfer") || m.includes("chuyển")) {
      return <span className="badge badge-info">Chuyển khoản</span>;
    }
    return <span className="badge badge-warning">{method || "N/A"}</span>;
  };

  if (loading) {
    return (
      <div style={{ display: "flex", alignItems: "center", justifyContent: "center", height: "60vh" }}>
        <div className="spinner" />
      </div>
    );
  }

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: "24px" }}>
      {/* Header */}
      <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", flexWrap: "wrap", gap: "12px" }}>
        <div>
          <h1 className="section-title">Lịch sử Giao dịch & Hóa đơn</h1>
          <p className="section-subtitle">
            Quản lý {filtered.length} hóa đơn, chi tiết món theo người nhận order & lịch sử thao tác
          </p>
        </div>
        <div style={{ display: "flex", gap: "8px", flexWrap: "wrap", alignItems: "center" }}>
          {filterStatus === "CANCELLED" ? (
            <>
              <button
                className="btn-primary"
                style={{ background: "#107C41" }}
                onClick={handleExportCancellationExcel}
              >
                <Download size={16} /> Xuất Báo cáo Hủy món (Excel)
              </button>
              <button
                className="btn-primary"
                style={{ background: "var(--primary)" }}
                onClick={handleExportCancellationPDF}
              >
                <Printer size={16} /> In / PDF Kiểm toán Thất thoát
              </button>
            </>
          ) : (
            <>
            {canManageSamples && (
              <button className="btn-secondary" onClick={() => setShowSamples(true)}>
                Dữ liệu mẫu
              </button>
            )}
            <button className="btn-primary" onClick={handleExportAll}>
              <Download size={16} />
              Xuất Toàn bộ Excel (3 Sheets)
            </button>
            </>
          )}
        </div>
      </div>

      {/* Cancellation Loss Audit Banner */}
      {filterStatus === "CANCELLED" && (
        <div
          style={{
            padding: "16px 20px",
            background: "var(--danger-bg)",
            border: "1px solid #FECDD3",
            borderRadius: "12px",
            display: "flex",
            alignItems: "center",
            gap: "12px",
          }}
        >
          <XCircle size={22} color="#DC2626" />
          <div>
            <div style={{ fontWeight: "700", color: "#991B1B", fontSize: "14px" }}>
              Báo cáo Kiểm toán Thất thoát: {cancellationReport.cancelledBillsCount} hóa đơn bị hủy
            </div>
            <div style={{ fontSize: "12px", color: "var(--danger)", marginTop: "2px" }}>
              Tổng giá trị thất thoát tài chính ghi nhận: <strong>{formatVND(cancellationReport.totalLossValue)}</strong>
            </div>
          </div>
        </div>
      )}

      {/* Summary KPI Cards */}
      <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(min(220px, 100%), 1fr))", gap: "16px" }}>
        <div className="stat-card">
          <div style={{ display: "flex", gap: "12px", alignItems: "center" }}>
            <div style={{ width: "42px", height: "42px", borderRadius: "10px", background: "#7E293018", display: "flex", alignItems: "center", justifyContent: "center", color: "var(--primary)", flexShrink: 0 }}>
              <DollarSign size={20} />
            </div>
            <div>
              <div style={{ fontSize: "17px", fontWeight: "800", color: "var(--text)" }}>{formatVND(totalAmount)}</div>
              <div style={{ fontSize: "12px", fontWeight: "600", color: "var(--subtext)" }}>Tổng doanh thu lọc</div>
              <div style={{ fontSize: "11px", color: "var(--muted)" }}>
                {revenueBills.length} hóa đơn hoàn thành{cancelledCount > 0 ? ` • ${cancelledCount} đã hủy (không tính)` : ""}
              </div>
            </div>
          </div>
        </div>

        <div
          className="stat-card"
          onClick={() => { setFilterZone(prev => prev === "Mang về" ? "" : "Mang về"); setFilterTable(""); setPage(1); }}
          style={{ cursor: "pointer", border: filterZone === "Mang về" ? "2px solid #8B5CF6" : undefined, background: filterZone === "Mang về" ? "var(--info-bg)" : undefined }}
          title="Bấm để lọc nhanh đơn mang về"
        >
          <div style={{ display: "flex", gap: "12px", alignItems: "center" }}>
            <div style={{ width: "42px", height: "42px", borderRadius: "10px", background: "#8B5CF618", display: "flex", alignItems: "center", justifyContent: "center", color: "#8B5CF6", flexShrink: 0 }}>
              <ShoppingBag size={20} />
            </div>
            <div>
              <div style={{ fontSize: "17px", fontWeight: "800", color: "var(--text)" }}>{formatVND(takeawayRevenue)}</div>
              <div style={{ fontSize: "12px", fontWeight: "600", color: "var(--subtext)" }}>
                Mang về {filterZone === "Mang về" ? "(Đang lọc)" : ""}
              </div>
              <div style={{ fontSize: "11px", color: "var(--muted)" }}>{takeawayCount} hóa đơn mang về</div>
            </div>
          </div>
        </div>

        <div className="stat-card">
          <div style={{ display: "flex", gap: "12px", alignItems: "center" }}>
            <div style={{ width: "42px", height: "42px", borderRadius: "10px", background: "#146A6518", display: "flex", alignItems: "center", justifyContent: "center", color: "var(--success)", flexShrink: 0 }}>
              <Banknote size={20} />
            </div>
            <div>
              <div style={{ fontSize: "17px", fontWeight: "800", color: "var(--text)" }}>{formatVND(cashAmount)}</div>
              <div style={{ fontSize: "12px", fontWeight: "600", color: "var(--subtext)" }}>Tiền mặt</div>
              <div style={{ fontSize: "11px", color: "var(--muted)" }}>{cashOrders.length} hóa đơn</div>
            </div>
          </div>
        </div>

        <div className="stat-card">
          <div style={{ display: "flex", gap: "12px", alignItems: "center" }}>
            <div style={{ width: "42px", height: "42px", borderRadius: "10px", background: "#1C4E6B18", display: "flex", alignItems: "center", justifyContent: "center", color: "#1C4E6B", flexShrink: 0 }}>
              <CreditCard size={20} />
            </div>
            <div>
              <div style={{ fontSize: "17px", fontWeight: "800", color: "var(--text)" }}>{formatVND(transferAmount)}</div>
              <div style={{ fontSize: "12px", fontWeight: "600", color: "var(--subtext)" }}>Chuyển khoản (QR)</div>
              <div style={{ fontSize: "11px", color: "var(--muted)" }}>{transferOrders.length} hóa đơn</div>
            </div>
          </div>
        </div>
      </div>

      {/* Filters */}
      <div className="card" style={{ padding: "16px 20px" }}>
        <div style={{ display: "flex", gap: "12px", flexWrap: "wrap", alignItems: "center" }}>
          <div style={{ position: "relative", flex: "1", minWidth: "220px" }}>
            <Search size={16} style={{ position: "absolute", left: "12px", top: "50%", transform: "translateY(-50%)", color: "var(--muted)" }} />
            <input
              className="input-field"
              placeholder="Tìm mã đơn, tên bàn, người order, thu ngân..."
              value={search}
              onChange={(e) => { setSearch(e.target.value); setPage(1); }}
              style={{ paddingLeft: "38px" }}
            />
          </div>
          <select
            className="input-field"
            value={datePreset}
            onChange={(e) => { setDatePreset(e.target.value as typeof datePreset); setPage(1); }}
            style={{ width: "auto", minWidth: "160px" }}
          >
            <option value="TODAY">Hôm nay</option>
            <option value="YESTERDAY">Hôm qua</option>
            <option value="7DAYS">7 ngày qua</option>
            <option value="THIS_MONTH">Tháng này</option>
            <option value="LAST_MONTH">Tháng trước</option>
            <option value="ALL">Tất cả thời gian</option>
            <option value="CUSTOM">Tùy chọn ngày...</option>
          </select>

          {datePreset === "CUSTOM" && (
            <input
              type="date"
              className="input-field"
              value={filterDate}
              onChange={(e) => { setFilterDate(e.target.value); setPage(1); }}
              style={{ width: "160px", colorScheme: "dark" }}
            />
          )}

          <select
            className="input-field"
            value={filterZone}
            onChange={(e) => { setFilterZone(e.target.value); setFilterTable(""); setPage(1); }}
            style={{ width: "auto", minWidth: "185px" }}
          >
            <option value="">Tất cả phòng / khu vực</option>
            {availableZones.map((z) => (
              <option key={z} value={z}>{z === "Mang về" ? "Mang về" : `${z}`}</option>
            ))}
          </select>

          <select
            className="input-field"
            value={filterTable}
            onChange={(e) => { setFilterTable(e.target.value); setPage(1); }}
            style={{ width: "auto", minWidth: "140px" }}
          >
            <option value="">Tất cả bàn</option>
            {availableTables.map((t) => (
              <option key={t} value={t}>{t}</option>
            ))}
          </select>

          <select
            className="input-field"
            value={filterMethod}
            onChange={(e) => { setFilterMethod(e.target.value); setPage(1); }}
            style={{ width: "auto", minWidth: "175px" }}
          >
            <option value="">Tất cả phương thức</option>
            <option value="cash">Tiền mặt</option>
            <option value="transfer">Chuyển khoản</option>
            <option value="mixed">Hỗn hợp (TM + CK)</option>
            <option value="qr_manual">CK nhân viên tự xác nhận (cần đối soát)</option>
          </select>

          <select
            className="input-field"
            value={filterCashier}
            onChange={(e) => { setFilterCashier(e.target.value); setPage(1); }}
            style={{ width: "auto", minWidth: "165px" }}
            title="Lọc theo nhân viên thu ngân (người cash đơn)"
          >
            <option value="">Tất cả thu ngân</option>
            {availableCashiers.map((n) => (
              <option key={n} value={n}>{n}</option>
            ))}
          </select>

          <select
            className="input-field"
            value={filterStatus}
            onChange={(e) => { setFilterStatus(e.target.value); setPage(1); }}
            style={{ width: "auto", minWidth: "165px" }}
          >
            <option value="">Trạng thái: Tất cả</option>
            <option value="PAID">Hoàn thành</option>
            <option value="CANCELLED">Đã hủy</option>
          </select>
          {(search || filterDate || filterMethod || filterStatus || filterZone || filterTable || filterCashier) && (
            <button className="btn-secondary" onClick={() => { setSearch(""); setFilterDate(""); setFilterMethod(""); setFilterStatus(""); setFilterZone(""); setFilterTable(""); setFilterCashier(""); setPage(1); }}>
              Xóa lọc
            </button>
          )}
        </div>
      </div>

      {/* Orders Table */}
      <div className="table-wrapper">
        <table>
          <thead>
            <tr>
              <th>#</th>
              <th>Mã đơn</th>
              <th>Bàn</th>
              <th>Tổng tiền</th>
              <th>Thanh toán</th>
              <th>Người nhận order</th>
              <th>Người thanh toán</th>
              <th>Trạng thái</th>
              <th>Thời gian</th>
              <th style={{ textAlign: "center" }}>Thao tác</th>
            </tr>
          </thead>
          <tbody>
            {paginated.length === 0 ? (
              <tr>
                <td colSpan={10} style={{ textAlign: "center", padding: "48px", color: "var(--muted)" }}>
                  Không tìm thấy hóa đơn nào
                </td>
              </tr>
            ) : (
              paginated.map((h, i) => {
                const ts = typeof h.timestamp === "number" ? h.timestamp : new Date(h.timestamp || 0).getTime();
                const itemCount = Array.isArray(h.items) ? h.items.reduce((s, it) => s + (it.quantity || 1), 0) : 0;
                return (
                  <tr key={h.id + '-' + i} style={{ cursor: "pointer" }} onClick={() => setSelectedOrder(h)}>
                    <td style={{ color: "var(--muted)" }}>{(page - 1) * PAGE_SIZE + i + 1}</td>
                    <td>
                      <span style={{ fontFamily: "monospace", fontWeight: "700", color: "var(--primary)", fontSize: "13px" }}>
                        {h.billCode || h.orderCode || h.id?.slice(0, 8) || "N/A"}
                      </span>
                      {h.orderCode && h.billCode && h.orderCode !== h.billCode && (
                        <div style={{ fontSize: "11px", color: "var(--muted)", fontFamily: "monospace" }}>
                          Đơn: {h.orderCode}
                        </div>
                      )}
                    </td>
                    <td style={{ fontWeight: "700", color: "var(--text)" }}>
                      {h.tableName || "—"}
                      {h.zone ? <span style={{ fontSize: "11px", color: "var(--muted)", marginLeft: "4px" }}>({h.zone})</span> : null}
                    </td>
                    <td style={{ fontWeight: "800", color: isRevenueBill(h) ? "var(--success)" : "var(--muted)", textDecoration: isRevenueBill(h) ? undefined : "line-through" }}>
                      {formatVND(Number(h.totalAmount) || 0)}
                      {itemCount > 0 && (
                        <div style={{ fontSize: "11px", color: "var(--muted)", fontWeight: "normal" }}>
                          {itemCount} món
                        </div>
                      )}
                    </td>
                    <td>{getPaymentBadge(h.paymentMethod, h)}</td>
                    <td>
                      <span
                        style={{
                          display: "inline-flex",
                          alignItems: "center",
                          gap: "4px",
                          background: "var(--bg)",
                          padding: "3px 8px",
                          borderRadius: "6px",
                          fontSize: "12px",
                          fontWeight: "600",
                          color: "var(--primary)",
                          border: "1px solid var(--border)"
                        }}
                      >
                        <User size={12} />
                        {h.orderStaff || "—"}
                      </span>
                    </td>
                    <td>
                      <span
                        style={{
                          display: "inline-flex",
                          alignItems: "center",
                          gap: "4px",
                          background: "var(--success-bg)",
                          padding: "3px 8px",
                          borderRadius: "6px",
                          fontSize: "12px",
                          fontWeight: "600",
                          color: "var(--success)",
                          border: "1px solid #B8E2DC"
                        }}
                      >
                        <CreditCard size={12} />
                        {h.cashierName || "Thu ngân"}
                      </span>
                    </td>
                    <td>
                      {(() => {
                        const label = billStatusLabel(h.status);
                        const cls = label === "Đã hủy" ? "badge-danger" : label === "Hoàn thành" ? "badge-success" : "badge-warning";
                        return <span className={`badge ${cls}`}>{label}</span>;
                      })()}
                    </td>
                    <td style={{ color: "var(--muted)", fontSize: "13px" }}>
                      {h.timestamp ? format(new Date(ts), "dd/MM/yyyy HH:mm", { locale: vi }) : "—"}
                    </td>
                    <td style={{ textAlign: "center" }} onClick={(e) => e.stopPropagation()}>
                      <div style={{ display: "flex", gap: "6px", justifyContent: "center" }}>
                        <button
                          className="btn-secondary"
                          style={{ padding: "6px 10px", fontSize: "12px" }}
                          title="Xem chi tiết đơn"
                          onClick={() => setSelectedOrder(h)}
                        >
                          <Eye size={14} />
                          Chi tiết
                        </button>
                        <button
                          className="btn-secondary"
                          style={{ padding: "6px 10px", fontSize: "12px" }}
                          title="Xuất Excel đơn này"
                          onClick={() => handleExportSingle(h)}
                        >
                          <Download size={14} />
                        </button>
                        <button
                          className="btn-secondary"
                          style={{ padding: "6px 10px", fontSize: "12px" }}
                          title="In hóa đơn"
                          onClick={() => handlePrint(h)}
                        >
                          <Printer size={14} />
                        </button>
                      </div>
                    </td>
                  </tr>
                );
              })
            )}
          </tbody>
        </table>
      </div>

      {/* Pagination */}
      {totalPages > 1 && (
        <div style={{ display: "flex", alignItems: "center", justifyContent: "center", gap: "8px" }}>
          <button className="btn-secondary" onClick={() => setPage(p => Math.max(1, p - 1))} disabled={page === 1} style={{ padding: "6px 10px" }}>
            <ChevronLeft size={16} />
          </button>
          {Array.from({ length: Math.min(7, totalPages) }, (_, i) => {
            const p = i + 1;
            return (
              <button
                key={p}
                onClick={() => setPage(p)}
                style={{
                  width: "36px",
                  height: "36px",
                  borderRadius: "8px",
                  border: "1px solid",
                  borderColor: page === p ? "var(--primary)" : "var(--border)",
                  background: page === p ? "var(--primary-light)" : "transparent",
                  color: page === p ? "var(--primary)" : "var(--subtext)",
                  cursor: "pointer",
                  fontWeight: "600",
                  fontSize: "14px",
                  transition: "all 0.2s",
                }}
              >
                {p}
              </button>
            );
          })}
          <button className="btn-secondary" onClick={() => setPage(p => Math.min(totalPages, p + 1))} disabled={page === totalPages} style={{ padding: "6px 10px" }}>
            <ChevronRight size={16} />
          </button>
        </div>
      )}

      {/* Order Detail Modal */}
      {selectedOrder && (
        <div
          style={{
            position: "fixed",
            inset: 0,
            background: "rgba(0, 0, 0, 0.6)",
            zIndex: 1000,
            display: "flex",
            alignItems: "center",
            justifyContent: "center",
            padding: "20px",
            backdropFilter: "blur(4px)",
          }}
          onClick={() => setSelectedOrder(null)}
        >
          <div
            className="card"
            style={{
              width: "100%",
              maxWidth: "850px",
              maxHeight: "90vh",
              overflowY: "auto",
              padding: "28px",
              position: "relative",
              boxShadow: "0 20px 40px rgba(0, 0, 0, 0.2)",
              display: "flex",
              flexDirection: "column",
              gap: "20px",
            }}
            onClick={(e) => e.stopPropagation()}
          >
            {/* Modal Header */}
            <div style={{ display: "flex", flexWrap: "wrap", rowGap: "8px", justifyContent: "space-between", alignItems: "flex-start", borderBottom: "1px solid var(--border-light)", paddingBottom: "16px" }}>
              <div>
                <div style={{ display: "flex", alignItems: "center", gap: "10px" }}>
                  <h2 style={{ fontSize: "20px", fontWeight: "800", color: "var(--text)", margin: 0 }}>
                    Chi tiết Hóa đơn #{selectedOrder.billCode || selectedOrder.orderCode || selectedOrder.id?.slice(0, 8)}
                  </h2>
                  <span className={`badge ${selectedOrder.status === "CANCELLED" ? "badge-danger" : "badge-success"}`}>
                    {selectedOrder.status === "CANCELLED" ? "Đã hủy" : (selectedOrder.status || "Đã thanh toán")}
                  </span>
                </div>
                <p style={{ fontSize: "13px", color: "var(--subtext)", marginTop: "4px" }}>
                  Bàn: <strong style={{ color: "var(--primary)" }}>{selectedOrder.tableName || "—"}</strong>
                  {selectedOrder.zone ? ` (${selectedOrder.zone})` : ""}
                  {selectedOrder.orderCode && selectedOrder.billCode && selectedOrder.orderCode !== selectedOrder.billCode && (
                    <span> • Mã đặt món: <strong style={{ fontFamily: "monospace", color: "var(--success)" }}>{selectedOrder.orderCode}</strong></span>
                  )} •
                  Thời gian: {selectedOrder.timestamp ? format(new Date(typeof selectedOrder.timestamp === "number" ? selectedOrder.timestamp : new Date(selectedOrder.timestamp || 0).getTime()), "dd/MM/yyyy HH:mm:ss", { locale: vi }) : "—"}
                </p>
              </div>
              <button
                onClick={() => setSelectedOrder(null)}
                style={{
                  border: "none",
                  background: "var(--surface-muted)",
                  cursor: "pointer",
                  borderRadius: "8px",
                  padding: "8px",
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "center",
                  color: "var(--subtext)"
                }}
              >
                <X size={20} />
              </button>
            </div>

            {/* Top Info Cards */}
            <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(min(180px, 100%), 1fr))", gap: "12px" }}>
              <div style={{ background: "var(--bg)", padding: "14px", borderRadius: "10px", border: "1px solid var(--border)" }}>
                <div style={{ fontSize: "11px", color: "var(--primary)", fontWeight: "700", textTransform: "uppercase", marginBottom: "4px", display: "flex", alignItems: "center", gap: "4px" }}>
                  <User size={13} /> Người nhận order
                </div>
                <div style={{ fontSize: "15px", fontWeight: "800", color: "var(--text)" }}>
                  {selectedOrder.orderStaff || "—"}
                </div>
                <div style={{ fontSize: "11px", color: "var(--subtext)", marginTop: "2px" }}>
                  Nhân viên nhận đơn
                </div>
              </div>

              <div style={{ background: "var(--success-bg)", padding: "14px", borderRadius: "10px", border: "1px solid #B8E2DC" }}>
                <div style={{ fontSize: "11px", color: "var(--success)", fontWeight: "700", textTransform: "uppercase", marginBottom: "4px", display: "flex", alignItems: "center", gap: "4px" }}>
                  <CreditCard size={13} /> Người thanh toán
                </div>
                <div style={{ fontSize: "15px", fontWeight: "800", color: "var(--text)" }}>
                  {selectedOrder.cashierName || "Thu ngân"}
                </div>
                <div style={{ fontSize: "11px", color: "var(--subtext)", marginTop: "2px" }}>
                  {isMixedPayment(selectedOrder)
                    ? `Hỗn hợp: Tiền mặt ${formatVND(billPaymentPortions(selectedOrder).CASH)} + Chuyển khoản ${formatVND(billPaymentPortions(selectedOrder).TRANSFER_QR)}`
                    : selectedOrder.paymentMethod || "Tiền mặt"}
                </div>
              </div>

              {(selectedOrder.customerName || selectedOrder.customerPhone || selectedOrder.customerId) ? (
                <div style={{ background: "var(--surface-muted)", padding: "14px", borderRadius: "10px", border: "1px solid var(--border)" }}>
                  <div style={{ fontSize: "11px", color: "var(--primary)", fontWeight: "700", textTransform: "uppercase", marginBottom: "4px", display: "flex", alignItems: "center", gap: "4px" }}>
                    <UserCheck size={13} /> Khách hàng
                  </div>
                  <div style={{ fontSize: "15px", fontWeight: "800", color: "var(--text)" }}>
                    {String(selectedOrder.customerName || "Khách hàng")}
                  </div>
                  {selectedOrder.customerPhone ? (
                    <div style={{ fontSize: "12px", color: "var(--subtext)", marginTop: "2px" }}>
                      SĐT: {String(selectedOrder.customerPhone)}
                    </div>
                  ) : null}
                  {billPointsUsed(selectedOrder) > 0 ? (
                    <div style={{ fontSize: "11px", color: "var(--primary)", marginTop: "2px", fontWeight: 600 }}>
                      Đã đổi: {formatNumber(billPointsUsed(selectedOrder))} điểm
                    </div>
                  ) : null}
                  {Number((selectedOrder as { pointsEarned?: number }).pointsEarned) > 0 ? (
                    <div style={{ fontSize: "11px", color: "var(--success)", marginTop: "2px", fontWeight: 600 }}>
                      Đã tích: +{formatNumber(Number((selectedOrder as { pointsEarned?: number }).pointsEarned))} điểm
                    </div>
                  ) : null}
                </div>
              ) : null}

              <div style={{ background: "var(--primary-light)", padding: "14px", borderRadius: "10px", border: "1px solid #F3C9CE" }}>
                <div style={{ fontSize: "11px", color: "var(--primary)", fontWeight: "700", textTransform: "uppercase", marginBottom: "4px", display: "flex", alignItems: "center", gap: "4px" }}>
                  <CheckCircle size={13} /> Tổng tiền hóa đơn
                </div>
                <div style={{ fontSize: "18px", fontWeight: "800", color: "var(--primary)" }}>
                  {formatVND(Number(selectedOrder.totalAmount) || 0)}
                </div>
                {selectedOrder.discountAmount ? (
                  <div style={{ fontSize: "11px", color: "var(--success)", marginTop: "2px" }}>
                    Giảm giá món: {formatVND(billItemDiscount(selectedOrder))} • Giảm giá đơn: {formatVND(billLevelDiscount(selectedOrder))}
                  </div>
                ) : (
                  <div style={{ fontSize: "11px", color: "var(--subtext)", marginTop: "2px" }}>
                    Giá gốc: {formatVND(selectedOrder.subTotal || selectedOrder.totalAmount || 0)}
                  </div>
                )}
                {(Array.isArray(selectedOrder.discounts) ? selectedOrder.discounts : [])
                  .filter((d) => Number(d?.amount) > 0)
                  .map((d, i) => {
                    const name = String(d.campaignName || d.promoName || d.description || "Khuyến mãi");
                    const code = String(d.voucherCode || d.promoCode || "");
                    return (
                      <div key={`${name}-${i}`} style={{ fontSize: "11px", color: "var(--success)", marginTop: "2px", fontWeight: 600 }}>
                        KM: {name}{code ? ` (mã ${code})` : ""} = −{formatVND(Number(d.amount))}
                      </div>
                    );
                  })}
                {billPointsUsed(selectedOrder) > 0 ? (
                  <div style={{ fontSize: "11px", color: "var(--primary)", marginTop: "2px", fontWeight: 600 }}>
                    Đổi điểm: {formatNumber(billPointsUsed(selectedOrder))} điểm = −{formatVND(billPointsDiscount(selectedOrder))}
                    {selectedOrder.customerName ? ` (${selectedOrder.customerName})` : ""}
                  </div>
                ) : null}
              </div>
            </div>

            {/* Section 1: Item Breakdown */}
            <div>
              <div style={{ display: "flex", alignItems: "center", gap: "8px", marginBottom: "12px" }}>
                <Utensils size={18} style={{ color: "var(--primary)" }} />
                <h3 style={{ fontSize: "15px", fontWeight: "700", color: "var(--text)", margin: 0 }}>
                  Chi tiết Món trong Đơn ({selectedOrder.items?.length || 0} món)
                </h3>
              </div>
              <div style={{ overflowX: "auto", border: "1px solid var(--border-light)", borderRadius: "10px" }}>
                <table style={{ margin: 0 }}>
                  <thead>
                    <tr style={{ background: "var(--surface-muted)" }}>
                      <th>#</th>
                      <th>Tên món</th>
                      <th>Tùy chọn & Ghi chú</th>
                      <th style={{ textAlign: "center" }}>SL</th>
                      <th style={{ textAlign: "right" }}>Đơn giá</th>
                      <th style={{ textAlign: "right" }}>Thành tiền</th>
                      <th>Người nhận món</th>
                    </tr>
                  </thead>
                  <tbody>
                    {!selectedOrder.items || selectedOrder.items.length === 0 ? (
                      <tr>
                        <td colSpan={7} style={{ textAlign: "center", padding: "20px", color: "var(--muted)" }}>
                          Không có thông tin chi tiết món
                        </td>
                      </tr>
                    ) : (
                      selectedOrder.items.map((it, idx) => {
                        const line = it as unknown as RawOrderLine;
                        const unitPrice = lineUnitPrice(line);
                        const qty = lineQuantity(line);
                        // Thành tiền sau giảm giá dòng (chỉ các phần được chọn giảm)
                        const lineDisc = lineDiscountTotal(line);
                        const lineTotal = Math.max(0, unitPrice * qty - lineDisc);
                        const discountLabel = lineDiscountLabel(line, formatVND);
                        return (
                          <tr key={idx}>
                            <td style={{ color: "var(--muted)" }}>{idx + 1}</td>
                            <td style={{ fontWeight: "700", color: "var(--text)" }}>
                              {it.name}
                              {resolveProductCode(it as unknown as CodeLine, codeMap) ? (
                                <div style={{ fontSize: "11px", fontWeight: 400, color: "var(--muted)", fontFamily: "monospace" }}>{resolveProductCode(it as unknown as CodeLine, codeMap)}</div>
                              ) : null}
                            </td>
                            <td>
                              {it.optionsSummary ? (
                                <span style={{ fontSize: "12px", color: "var(--subtext)" }}>{it.optionsSummary}</span>
                              ) : it.selectedSize ? (
                                <span style={{ fontSize: "12px", color: "var(--subtext)" }}>Size {it.selectedSize}</span>
                              ) : (
                                <span style={{ fontSize: "12px", color: "var(--muted)" }}>Chuẩn</span>
                              )}
                              {it.note ? (
                                <div style={{ fontSize: "11px", color: "var(--warning)", fontStyle: "italic", marginTop: "2px" }}>
                                  Ghi chú: {it.note}
                                </div>
                              ) : null}
                              {discountLabel ? (
                                <div style={{ fontSize: "11px", color: "var(--danger)", marginTop: "2px" }}>
                                  {discountLabel} (-{formatVND(lineDisc)})
                                </div>
                              ) : null}
                            </td>
                            <td style={{ textAlign: "center", fontWeight: "700" }}>{qty}</td>
                            <td style={{ textAlign: "right", color: "var(--subtext)" }}>{formatVND(unitPrice)}</td>
                            <td style={{ textAlign: "right", fontWeight: "700", color: "var(--success)" }}>
                              {formatVND(lineTotal)}
                            </td>
                            <td>
                              <span
                                style={{
                                  display: "inline-flex",
                                  alignItems: "center",
                                  gap: "4px",
                                  background: "var(--bg)",
                                  padding: "2px 6px",
                                  borderRadius: "4px",
                                  fontSize: "11px",
                                  fontWeight: "600",
                                  color: "var(--primary)",
                                  border: "1px solid var(--border)"
                                }}
                              >
                                <User size={10} />
                                {it.orderedByName || selectedOrder.orderStaff || "—"}
                              </span>
                              {it.orderedAt ? (
                                <div style={{ fontSize: "10px", color: "var(--muted)", marginTop: "2px" }}>
                                  {format(new Date(typeof it.orderedAt === "number" ? it.orderedAt : new Date(it.orderedAt).getTime()), "HH:mm dd/MM")}
                                </div>
                              ) : null}
                            </td>
                          </tr>
                        );
                      })
                    )}
                  </tbody>
                </table>
              </div>
            </div>

            {/* Section 1b: Món đã xóa khỏi đơn */}
            {billDeletedItems(selectedOrder).length > 0 && (
              <div>
                <div style={{ display: "flex", alignItems: "center", gap: "8px", marginBottom: "12px" }}>
                  <Trash2 size={18} style={{ color: "var(--danger)" }} />
                  <h3 style={{ fontSize: "15px", fontWeight: "700", color: "var(--text)", margin: 0 }}>
                    Món đã xóa khỏi đơn ({billDeletedItems(selectedOrder).length})
                  </h3>
                </div>
                <div style={{ overflowX: "auto", border: "1px solid var(--border-light)", borderRadius: "10px" }}>
                  <table style={{ margin: 0 }}>
                    <thead>
                      <tr style={{ background: "var(--surface-muted)" }}>
                        <th>Thời gian</th>
                        <th>Tên món</th>
                        <th style={{ textAlign: "center" }}>SL</th>
                        <th style={{ textAlign: "right" }}>Giá trị</th>
                        <th>Lý do</th>
                        <th>Nhân viên</th>
                      </tr>
                    </thead>
                    <tbody>
                      {billDeletedItems(selectedOrder).map((d, idx) => (
                        <tr key={idx}>
                          <td style={{ fontSize: "12px", color: "var(--muted)" }}>{d.timestamp ? format(new Date(d.timestamp), "HH:mm dd/MM") : "—"}</td>
                          <td style={{ fontWeight: "700", color: "var(--text)" }}>
                            {d.name}
                            {d.sentToKitchen ? <div style={{ fontSize: "11px", color: "var(--warning)" }}>Đã gửi bếp</div> : null}
                          </td>
                          <td style={{ textAlign: "center", fontWeight: "700" }}>{d.quantity}</td>
                          <td style={{ textAlign: "right", fontWeight: "700", color: "var(--danger)" }}>{formatVND(d.amount)}</td>
                          <td style={{ fontSize: "12px" }}>{d.reason || "—"}</td>
                          <td style={{ fontSize: "12px" }}>{d.staffFullName || d.staffUsername || "—"}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>
            )}

            {/* Section 2: Order Action Timeline */}
            <div>
              <div style={{ display: "flex", alignItems: "center", gap: "8px", marginBottom: "12px" }}>
                <History size={18} style={{ color: "var(--primary)" }} />
                <h3 style={{ fontSize: "15px", fontWeight: "700", color: "var(--text)", margin: 0 }}>
                  Lịch sử Thao tác Đơn Hàng (Action Audit Trail)
                </h3>
              </div>
              <div
                style={{
                  background: "var(--surface-muted)",
                  border: "1px solid var(--border-light)",
                  borderRadius: "10px",
                  padding: "16px 20px",
                  display: "flex",
                  flexDirection: "column",
                  gap: "12px",
                }}
              >
                {!selectedOrder.actionLogs || selectedOrder.actionLogs.length === 0 ? (
                  <div style={{ color: "var(--muted)", fontSize: "13px", textAlign: "center", padding: "12px" }}>
                    Chưa có nhật ký thao tác
                  </div>
                ) : (
                  selectedOrder.actionLogs.map((log, idx) => {
                    const logTs = typeof log.timestamp === "number" ? log.timestamp : new Date(log.timestamp || 0).getTime();
                    const isPay = log.action === "PAY_BILL";
                    const isSendKitchen = log.action === "SEND_KITCHEN";

                    return (
                      <div
                        key={idx}
                        style={{
                          display: "flex",
                          alignItems: "flex-start",
                          gap: "12px",
                          position: "relative",
                        }}
                      >
                        {/* Timeline dot */}
                        <div
                          style={{
                            width: "28px",
                            height: "28px",
                            borderRadius: "50%",
                            background: isPay ? "var(--success)" : isSendKitchen ? "var(--warning)" : "var(--primary)",
                            color: "white",
                            display: "flex",
                            alignItems: "center",
                            justifyContent: "center",
                            fontSize: "12px",
                            flexShrink: 0,
                            marginTop: "2px",
                          }}
                        >
                          {isPay ? <Check size={14} /> : isSendKitchen ? <ChefHat size={14} /> : <FileText size={14} />}
                        </div>

                        {/* Content */}
                        <div style={{ flex: 1 }}>
                          <div style={{ display: "flex", alignItems: "center", gap: "8px", flexWrap: "wrap" }}>
                            <span style={{ fontWeight: "700", fontSize: "13px", color: "var(--text)" }}>
                              {log.staffFullName || log.staffUsername || "Nhân viên"}
                            </span>
                            <span
                              style={{
                                fontSize: "10px",
                                fontWeight: "700",
                                padding: "1px 6px",
                                borderRadius: "4px",
                                background: isPay ? "var(--success-bg)" : isSendKitchen ? "var(--warning-bg)" : "var(--primary-light)",
                                color: isPay ? "var(--success)" : isSendKitchen ? "var(--warning)" : "var(--primary)",
                              }}
                            >
                              {log.action}
                            </span>
                            <span style={{ fontSize: "12px", color: "var(--muted)", marginLeft: "auto" }}>
                              {log.timestamp ? format(new Date(logTs), "dd/MM/yyyy HH:mm:ss", { locale: vi }) : "—"}
                            </span>
                          </div>
                          <div style={{ fontSize: "13px", color: "var(--subtext)", marginTop: "2px" }}>
                            {log.details}
                          </div>
                        </div>
                      </div>
                    );
                  })
                )}
              </div>
            </div>

            {/* Modal Footer Actions */}
            <div
              style={{
                display: "flex",
                justifyContent: "flex-end",
                alignItems: "center",
                gap: "12px",
                borderTop: "1px solid var(--border-light)",
                paddingTop: "16px",
                flexWrap: "wrap",
              }}
            >
              {canCancelBill && selectedOrder.status !== "CANCELLED" && (
                <button
                  className="btn-secondary"
                  onClick={async () => {
                    const reason = window.prompt("Nhập lý do hủy hóa đơn này:", "Khách đổi ý hủy đơn");
                    if (!reason) return;
                    const res = await cancelOrder(selectedOrder.id, reason);
                    if (res.success) {
                      alert("Đã hủy hóa đơn thành công!");
                      setSelectedOrder(null);
                    } else {
                      alert(res.error || "Lỗi khi hủy hóa đơn");
                    }
                  }}
                  style={{
                    display: "flex",
                    alignItems: "center",
                    gap: "6px",
                    color: "#D9383A",
                    borderColor: "rgba(217, 56, 58, 0.4)",
                    background: "var(--primary-light)"
                  }}
                >
                  <XCircle size={16} />
                  Hủy Hóa Đơn
                </button>
              )}
              {canCancelBill && (
              <button
                className="btn-secondary"
                onClick={async () => {
                  const ok = window.confirm(`Bạn có chắc chắn muốn XÓA VĨNH VIỄN hóa đơn #${selectedOrder.billCode || selectedOrder.orderCode || selectedOrder.id?.slice(0, 8)} khỏi hệ thống không?\nHành động này không thể hoàn tác!`);
                  if (!ok) return;
                  const res = await deleteOrder(selectedOrder.id);
                  if (res.success) {
                    alert("Đã xóa vĩnh viễn hóa đơn khỏi hệ thống!");
                    setSelectedOrder(null);
                  } else {
                    alert(res.error || "Lỗi khi xóa hóa đơn");
                  }
                }}
                style={{
                  display: "flex",
                  alignItems: "center",
                  gap: "6px",
                  color: "#B22222",
                  borderColor: "rgba(178, 34, 34, 0.3)",
                }}
              >
                <Trash2 size={16} />
                Xóa Vĩnh Viễn
              </button>
              )}
              <button
                className="btn-secondary"
                onClick={() => handlePrint(selectedOrder)}
                style={{ display: "flex", alignItems: "center", gap: "6px" }}
              >
                <Printer size={16} />
                In Hóa Đơn
              </button>
              <button
                className="btn-secondary"
                onClick={() => handleExportSingle(selectedOrder)}
                style={{ display: "flex", alignItems: "center", gap: "6px" }}
              >
                <Download size={16} />
                Xuất Excel Đơn Này
              </button>
              <button
                className="btn-primary"
                onClick={() => setSelectedOrder(null)}
              >
                Đóng
              </button>
            </div>
          </div>
        </div>
      )}

      {showSamples && currentStoreCode !== "ALL" && (
        <SampleDataDialog
          storeCode={currentStoreCode}
          storeName={stores.find((x) => x.storeCode === currentStoreCode)?.storeName || currentStoreCode}
          actor={{ username: user?.username || "admin_web", fullName: user?.fullName }}
          onClose={() => setShowSamples(false)}
        />
      )}
    </div>
  );
}
