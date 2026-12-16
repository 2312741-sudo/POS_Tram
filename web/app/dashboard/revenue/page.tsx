"use client";
import React, { useState, useMemo, useEffect } from "react";
import {
  BarChart, Bar, XAxis, YAxis, CartesianGrid, Tooltip, ResponsiveContainer,
} from "recharts";
import { Download, Printer, DollarSign, CreditCard, Banknote, Utensils, Store, Target } from "lucide-react";
import {
  calculateRevenueByPeriod,
  calculatePaymentMethodsReport,
  formatVND,
  formatNumber,
  PeriodType,
  PeriodRevenueItem,
} from "@/lib/reports";
import {
  exportRevenueByPeriodReport,
  exportPaymentMethodsReport,
  ReportStoreInfo,
} from "@/lib/export";
import { useDashboardData, TableItem } from "@/lib/data-context";
import { tablePayableTotal } from "@/lib/order-math";
import { businessDayStartFor } from "@/lib/business-day";
import { inReportRange } from "@/lib/staff-sales-report";
import { presetToYmdRange, useRangeBills } from "@/lib/use-bills-range";
import { onRangeBillsInvalidated, type StoreRangeDescriptor } from "@/lib/bill-range";
import { db } from "@/lib/firebase";
import {
  aggregateDailySummaries,
  comparePercent,
  fetchDailySalesRange,
  type DailySalesSummary,
} from "@/lib/daily-sales-cache";

/** Tiền bàn đang phục vụ SAU khuyến mãi (giảm giá món + khuyến mãi / giảm đơn đang áp) */
function getTableServingTotal(t: TableItem): number {
  return tablePayableTotal(t);
}

// Tooltip biểu đồ — khai báo ngoài component để không bị tạo lại mỗi lần render
interface ChartTooltipProps {
  active?: boolean;
  payload?: ReadonlyArray<{ value?: unknown }>;
  label?: string | number;
}

const CustomTooltip = ({ active, payload, label }: ChartTooltipProps) => {
  if (active && payload && payload.length) {
    return (
      <div style={{ background: "var(--surface)", border: "1px solid var(--border)", borderRadius: "10px", padding: "10px 16px", boxShadow: "0 6px 20px rgba(0,0,0,0.08)" }}>
        <p style={{ color: "var(--subtext)", fontSize: "12px", marginBottom: "4px" }}>{label}</p>
        <p style={{ color: "var(--primary)", fontWeight: "700", fontSize: "14px" }}>{formatVND(Number(payload[0].value || 0))}</p>
      </div>
    );
  }
  return null;
};

export default function RevenuePage() {
  const { stores, currentStoreCode, setCurrentStoreCode, historyData, historyLoaded, tables } = useDashboardData();

  const [period, setPeriod] = useState<PeriodType>("DAY");
  const [dateRange, setDateRange] = useState<"TODAY" | "7DAYS" | "THIS_MONTH" | "LAST_MONTH" | "ALL" | "CUSTOM">("THIS_MONTH");
  const [customStart, setCustomStart] = useState("");
  const [customEnd, setCustomEnd] = useState("");

  const queryRange = useMemo(
    () =>
      presetToYmdRange(dateRange, Date.now(), businessDayStartFor(currentStoreCode), {
        customStart,
        customEnd,
        sevenDaysLookback: 6,
      }),
    [dateRange, customStart, customEnd, currentStoreCode]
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

  const targetStores = useMemo<StoreRangeDescriptor[]>(() => {
    if (currentStoreCode === "ALL") {
      return stores.map((s) => ({
        storeCode: s.storeCode,
        storeName: s.storeName,
        businessDayStartMinute: s.businessDayStartMinute,
      }));
    }
    const found = stores.find((s) => s.storeCode === currentStoreCode);
    return found
      ? [{ storeCode: found.storeCode, storeName: found.storeName, businessDayStartMinute: found.businessDayStartMinute }]
      : currentStoreCode
        ? [{ storeCode: currentStoreCode, storeName: currentStoreCode, businessDayStartMinute: businessDayStartFor(currentStoreCode) }]
        : [];
  }, [currentStoreCode, stores]);

  const monthComparisonMeta = useMemo(() => {
    if (dateRange !== "THIS_MONTH" && dateRange !== "LAST_MONTH") return null;
    if (!queryRange.fromYmd) return null;
    const [yStr, mStr] = queryRange.fromYmd.split("-");
    const year = Number(yStr);
    const month = Number(mStr);
    if (!year || !month) return null;

    const daysInMonth = new Date(Date.UTC(year, month, 0)).getUTCDate();
    const prevFirst = new Date(Date.UTC(year, month - 2, 1));
    const prevLast = new Date(Date.UTC(year, month - 1, 0));
    const pad = (n: number) => String(n).padStart(2, "0");
    const prevYear = prevFirst.getUTCFullYear();
    const prevMonth = prevFirst.getUTCMonth() + 1;
    const prevFromYmd = `${prevYear}-${pad(prevMonth)}-01`;
    const prevToYmd = `${prevLast.getUTCFullYear()}-${pad(prevLast.getUTCMonth() + 1)}-${pad(prevLast.getUTCDate())}`;
    const toDayNum = dateRange === "THIS_MONTH" && queryRange.toYmd ? Number(queryRange.toYmd.split("-")[2]) || daysInMonth : daysInMonth;

    return {
      year,
      month,
      daysInMonth,
      elapsedDays: Math.max(1, Math.min(daysInMonth, toDayNum)),
      prevYear,
      prevMonth,
      prevFromYmd,
      prevToYmd,
    };
  }, [dateRange, queryRange.fromYmd, queryRange.toYmd]);

  const [invRev, setInvRev] = useState(0);
  useEffect(() => onRangeBillsInvalidated(() => setInvRev((v) => v + 1)), []);

  const [prevMonthState, setPrevMonthState] = useState<{
    key: string;
    items: DailySalesSummary[];
  }>({ key: "", items: [] });

  const comparisonKey = useMemo(() => {
    if (!monthComparisonMeta || targetStores.length === 0) return "";
    const storesKey = targetStores.map((s) => s.storeCode).join(",");
    return `${storesKey}|${monthComparisonMeta.prevFromYmd}..${monthComparisonMeta.prevToYmd}|${invRev}`;
  }, [monthComparisonMeta, targetStores, invRev]);

  useEffect(() => {
    if (!comparisonKey || !monthComparisonMeta || targetStores.length === 0) return;
    let alive = true;
    fetchDailySalesRange(db, targetStores, monthComparisonMeta.prevFromYmd, monthComparisonMeta.prevToYmd)
      .then((items) => {
        if (alive) setPrevMonthState({ key: comparisonKey, items });
      })
      .catch(() => {
        if (alive) setPrevMonthState({ key: comparisonKey, items: [] });
      });
    return () => {
      alive = false;
    };
  }, [comparisonKey, monthComparisonMeta, targetStores]);

  const prevMonthLoading = Boolean(comparisonKey) && prevMonthState.key !== comparisonKey;
  const prevMonthTotals = useMemo(
    () => aggregateDailySummaries(prevMonthState.key === comparisonKey ? prevMonthState.items : []),
    [prevMonthState, comparisonKey],
  );

  const handleSelectPeriod = (nextPeriod: PeriodType) => {
    setPeriod(nextPeriod);
    if (
      (nextPeriod === "MONTH" || nextPeriod === "YEAR") &&
      (dateRange === "TODAY" || dateRange === "7DAYS" || dateRange === "THIS_MONTH")
    ) {
      setDateRange("ALL");
    }
  };

  // Current store metadata
  const currentStore = useMemo(() => {
    if (currentStoreCode === "ALL") return stores[0];
    return stores.find((s) => s.storeCode === currentStoreCode) || stores[0];
  }, [stores, currentStoreCode]);

  // Filter bills by store + khoảng ngày đang chọn
  const storeBills = useMemo(() => {
    const byStore =
      currentStoreCode === "ALL"
        ? rangeBills
        : rangeBills.filter((b) => !b.storeCode || b.storeCode === currentStoreCode);
    if (dateRange === "ALL" || !queryRange.fromYmd || !queryRange.toYmd) return byStore;
    const reportRange = { from: queryRange.fromYmd, to: queryRange.toYmd };
    return byStore.filter((b) => inReportRange(b, reportRange));
  }, [rangeBills, currentStoreCode, dateRange, queryRange.fromYmd, queryRange.toYmd]);

  // Calculate Revenue by Period using pure function
  const periodItems = useMemo<PeriodRevenueItem[]>(() => {
    return calculateRevenueByPeriod(storeBills, period);
  }, [storeBills, period]);

  // Calculate Payment Methods summary using pure function
  const paymentMethods = useMemo(() => {
    return calculatePaymentMethodsReport(storeBills);
  }, [storeBills]);

  // Active serving tables
  const servingTables = useMemo(() => {
    return tables.filter((t) => {
      if (currentStoreCode !== "ALL" && t.storeCode && t.storeCode !== currentStoreCode) return false;
      return t.inUse && !t.mergedIntoTable;
    });
  }, [tables, currentStoreCode]);

  const servingCount = servingTables.length;
  const servingTotal = useMemo(() => {
    return servingTables.reduce((sum, t) => sum + getTableServingTotal(t), 0);
  }, [servingTables]);

  // Aggregate totals across period items
  const summaryTotals = useMemo(() => {
    const totalBills = periodItems.reduce((s, i) => s + i.billCount, 0);
    const totalGross = periodItems.reduce((s, i) => s + i.grossRevenue, 0);
    const totalDiscount = periodItems.reduce((s, i) => s + i.discountAmount, 0);
    const totalVat = periodItems.reduce((s, i) => s + i.vatAmount, 0);
    const totalNet = periodItems.reduce((s, i) => s + i.netRevenue, 0);
    const totalCash = periodItems.reduce((s, i) => s + i.cashRevenue, 0);
    const totalQr = periodItems.reduce((s, i) => s + i.qrRevenue, 0);
    const totalCard = periodItems.reduce((s, i) => s + i.cardRevenue, 0);
    const avgPerOrder = totalBills > 0 ? Math.round(totalNet / totalBills) : 0;

    return {
      totalBills,
      totalGross,
      totalDiscount,
      totalVat,
      totalNet,
      totalCash,
      totalQr,
      totalCard,
      avgPerOrder,
    };
  }, [periodItems]);

  // Chart data
  const chartData = useMemo(() => {
    return periodItems.map((item) => ({
      label: item.periodLabel,
      netRevenue: item.netRevenue,
      grossRevenue: item.grossRevenue,
      cashRevenue: item.cashRevenue,
      qrRevenue: item.qrRevenue,
    }));
  }, [periodItems]);

  // Export handlers
  const handleExportExcel = () => {
    const storeInfo: ReportStoreInfo = {
      storeName: currentStore?.storeName || "POS Trạm",
      address: currentStore?.address || "Đà Lạt, Lâm Đồng",
      phone: currentStore?.phone || "0987.654.321",
      storeCode: currentStoreCode === "ALL" ? "ALL" : currentStore?.storeCode,
    };
    exportRevenueByPeriodReport(periodItems, storeInfo, `Kỳ: ${period}`).toExcel();
  };

  const handlePrintPDF = () => {
    const storeInfo: ReportStoreInfo = {
      storeName: currentStore?.storeName || "POS Trạm",
      address: currentStore?.address || "Đà Lạt, Lâm Đồng",
      phone: currentStore?.phone || "0987.654.321",
      storeCode: currentStoreCode === "ALL" ? "ALL" : currentStore?.storeCode,
    };
    exportRevenueByPeriodReport(periodItems, storeInfo, `Kỳ: ${period}`).toPDF();
  };

  const handleExportPaymentMethods = () => {
    const storeInfo: ReportStoreInfo = {
      storeName: currentStore?.storeName || "POS Trạm",
      address: currentStore?.address || "Đà Lạt, Lâm Đồng",
      phone: currentStore?.phone || "0987.654.321",
      storeCode: currentStoreCode === "ALL" ? "ALL" : currentStore?.storeCode,
    };
    exportPaymentMethodsReport(paymentMethods, storeInfo).toExcel();
  };


  const periodOptions: { key: PeriodType; label: string }[] = [
    { key: "DAY", label: "Theo Ngày" },
    { key: "WEEK", label: "Theo Tuần" },
    { key: "MONTH", label: "Theo Tháng" },
    { key: "YEAR", label: "Theo Năm" },
  ];

  if (loading) {
    return (
      <div style={{ display: "flex", alignItems: "center", justifyContent: "center", height: "60vh" }}>
        <div className="spinner" />
      </div>
    );
  }

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: "24px" }}>
      {/* Top Header */}
      <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", flexWrap: "wrap", gap: "16px" }}>
        <div>
          <h1 className="section-title">Báo cáo Doanh thu</h1>
          <p className="section-subtitle">
            Phân tích doanh thu & đối soát tài chính theo kỳ (Chuẩn hóa UTC+7 & Báo cáo số 2/7)
          </p>
        </div>

        <div style={{ display: "flex", alignItems: "center", gap: "10px", flexWrap: "wrap" }}>
          {/* Store Switcher */}
          <div
            style={{
              display: "flex",
              alignItems: "center",
              gap: "8px",
              background: "var(--bg)",
              border: "1px solid var(--border)",
              borderRadius: "10px",
              padding: "6px 12px",
            }}
          >
            <Store size={16} color="#7E2930" />
            <select
              value={currentStoreCode}
              onChange={(e) => setCurrentStoreCode(e.target.value)}
              style={{
                background: "transparent",
                border: "none",
                outline: "none",
                fontSize: "13px",
                fontWeight: "600",
                color: "var(--text)",
                cursor: "pointer",
              }}
            >
              <option value="ALL">Tất cả chi nhánh</option>
              {stores.map((s) => (
                <option key={s.storeCode} value={s.storeCode}>
                  {s.storeName}
                </option>
              ))}
            </select>
          </div>

          <button className="btn-secondary" onClick={handleExportPaymentMethods}>
            <Download size={15} /> Xuất PTTT
          </button>

          <button className="btn-secondary" onClick={handlePrintPDF}>
            <Printer size={15} /> In / PDF
          </button>

          <button className="btn-primary" onClick={handleExportExcel}>
            <Download size={16} /> Xuất Excel
          </button>
        </div>
      </div>

      {/* Period Selector Card */}
      <div className="card" style={{ padding: "16px 20px" }}>
        <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", flexWrap: "wrap", gap: "12px" }}>
          <div style={{ display: "flex", gap: "8px", flexWrap: "wrap", alignItems: "center" }}>
            {periodOptions.map((opt) => (
              <button
                key={opt.key}
                className={`tab-btn ${period === opt.key ? "active" : ""}`}
                onClick={() => handleSelectPeriod(opt.key)}
              >
                {opt.label}
              </button>
            ))}

            <select
              aria-label="Khoảng thời gian"
              value={dateRange}
              onChange={(e) => setDateRange(e.target.value as typeof dateRange)}
              style={{
                padding: "7px 12px",
                borderRadius: "8px",
                border: "1px solid var(--border)",
                background: "var(--bg)",
                color: "var(--text)",
                fontSize: "13px",
                fontWeight: "600",
                cursor: "pointer",
              }}
            >
              <option value="TODAY">Hôm nay</option>
              <option value="7DAYS">7 ngày qua</option>
              <option value="THIS_MONTH">Tháng này</option>
              <option value="LAST_MONTH">Tháng trước</option>
              <option value="ALL">Tất cả thời gian</option>
              <option value="CUSTOM">Tùy chọn ngày</option>
            </select>

            {dateRange === "CUSTOM" && (
              <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
                <input
                  type="date"
                  aria-label="Từ ngày"
                  value={customStart}
                  onChange={(e) => setCustomStart(e.target.value)}
                  style={{ padding: "6px 10px", borderRadius: "8px", border: "1px solid var(--border)", fontSize: "12px" }}
                />
                <span style={{ fontSize: "12px", color: "var(--subtext)" }}>→</span>
                <input
                  type="date"
                  aria-label="Đến ngày"
                  value={customEnd}
                  onChange={(e) => setCustomEnd(e.target.value)}
                  style={{ padding: "6px 10px", borderRadius: "8px", border: "1px solid var(--border)", fontSize: "12px" }}
                />
              </div>
            )}
          </div>

          <div style={{ fontSize: "13px", color: "var(--subtext)", fontWeight: "600" }}>
            Ghi nhận: <strong>{summaryTotals.totalBills} hóa đơn hoàn tất</strong> • Đóng góp: <strong>{formatVND(summaryTotals.totalNet)}</strong>
          </div>
        </div>
      </div>

      {/* Summary KPI cards */}
      <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(min(220px, 100%), 1fr))", gap: "16px" }}>
        <div className="stat-card">
          <div style={{ display: "flex", gap: "12px", alignItems: "center" }}>
            <div style={{ width: "42px", height: "42px", borderRadius: "10px", background: "#7E293018", display: "flex", alignItems: "center", justifyContent: "center", color: "var(--primary)", flexShrink: 0 }}>
              <DollarSign size={20} />
            </div>
            <div>
              <div style={{ fontSize: "17px", fontWeight: "800", color: "var(--text)" }}>{formatVND(summaryTotals.totalNet)}</div>
              <div style={{ fontSize: "12px", fontWeight: "600", color: "var(--subtext)" }}>Thực thu</div>
              <div style={{ fontSize: "11px", color: "var(--muted)" }}>{summaryTotals.totalBills} đơn đã thu • Doanh thu thuần {formatVND(summaryTotals.totalGross - summaryTotals.totalDiscount)}</div>
            </div>
          </div>
        </div>

        <div className="stat-card">
          <div style={{ display: "flex", gap: "12px", alignItems: "center" }}>
            <div style={{ width: "42px", height: "42px", borderRadius: "10px", background: "#146A6518", display: "flex", alignItems: "center", justifyContent: "center", color: "var(--success)", flexShrink: 0 }}>
              <Banknote size={20} />
            </div>
            <div>
              <div style={{ fontSize: "17px", fontWeight: "800", color: "var(--text)" }}>{formatVND(summaryTotals.totalCash)}</div>
              <div style={{ fontSize: "12px", fontWeight: "600", color: "var(--subtext)" }}>Tiền mặt (CASH)</div>
              <div style={{ fontSize: "11px", color: "var(--muted)" }}>
                {paymentMethods.CASH?.billCount || 0} đơn ({paymentMethods.CASH?.proportion || 0}%)
              </div>
            </div>
          </div>
        </div>

        <div className="stat-card">
          <div style={{ display: "flex", gap: "12px", alignItems: "center" }}>
            <div style={{ width: "42px", height: "42px", borderRadius: "10px", background: "#1877F218", display: "flex", alignItems: "center", justifyContent: "center", color: "#1877F2", flexShrink: 0 }}>
              <CreditCard size={20} />
            </div>
            <div>
              <div style={{ fontSize: "17px", fontWeight: "800", color: "var(--text)" }}>{formatVND(summaryTotals.totalQr)}</div>
              <div style={{ fontSize: "12px", fontWeight: "600", color: "var(--subtext)" }}>Chuyển khoản (VietQR)</div>
              <div style={{ fontSize: "11px", color: "var(--muted)" }}>
                {paymentMethods.TRANSFER_QR?.billCount || 0} đơn ({paymentMethods.TRANSFER_QR?.proportion || 0}%)
              </div>
            </div>
          </div>
        </div>

        <div className="stat-card">
          <div style={{ display: "flex", gap: "12px", alignItems: "center" }}>
            <div style={{ width: "42px", height: "42px", borderRadius: "10px", background: "#D9770618", display: "flex", alignItems: "center", justifyContent: "center", color: "var(--warning)", flexShrink: 0 }}>
              <CreditCard size={20} />
            </div>
            <div>
              <div style={{ fontSize: "17px", fontWeight: "800", color: "var(--text)" }}>{formatVND(summaryTotals.totalCard)}</div>
              <div style={{ fontSize: "12px", fontWeight: "600", color: "var(--subtext)" }}>Thẻ POS / Ví điện tử</div>
              <div style={{ fontSize: "11px", color: "var(--muted)" }}>
                {paymentMethods.CARD?.billCount || 0} đơn ({paymentMethods.CARD?.proportion || 0}%)
              </div>
            </div>
          </div>
        </div>
      </div>

      {/* Month Comparison & Target Progress */}
      {monthComparisonMeta && (
        <div className="card" style={{ padding: "16px 20px" }}>
          <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", marginBottom: "12px", gap: "8px", flexWrap: "wrap" }}>
            <div style={{ display: "flex", alignItems: "center", gap: "8px" }}>
              <Target size={17} color="#7E2930" />
              <span style={{ fontSize: "14px", fontWeight: "700", color: "var(--text)" }}>
                So sánh tháng trước &amp; tiến độ target
              </span>
            </div>
            {prevMonthLoading && (
              <span style={{ fontSize: "12px", color: "var(--muted)" }}>Đang tải tháng trước...</span>
            )}
          </div>
          {(() => {
            const diffPct = comparePercent(summaryTotals.totalNet, prevMonthTotals.netRevenue);
            const avgPerDay = Math.round(summaryTotals.totalNet / monthComparisonMeta.elapsedDays);
            const projectedEnd =
              dateRange === "THIS_MONTH"
                ? avgPerDay * monthComparisonMeta.daysInMonth
                : summaryTotals.totalNet;
            return (
              <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(min(220px, 100%), 1fr))", gap: "12px" }}>
                <div style={{ padding: "12px", borderRadius: "10px", background: "var(--bg)", border: "1px solid var(--border)" }}>
                  <div style={{ fontSize: "11px", color: "var(--subtext)", fontWeight: "600" }}>
                    Tháng {monthComparisonMeta.prevMonth}/{monthComparisonMeta.prevYear} (liền kề)
                  </div>
                  <div style={{ fontSize: "16px", fontWeight: "800", color: "var(--text)", marginTop: "4px" }}>
                    {formatVND(prevMonthTotals.netRevenue)}
                  </div>
                  <div style={{ fontSize: "11px", marginTop: "2px", fontWeight: "600", color: diffPct === null ? "var(--muted)" : diffPct >= 0 ? "var(--success)" : "#C93B2B" }}>
                    {diffPct === null
                      ? `${prevMonthTotals.paidBillsCount} đơn (chưa có dữ liệu đối chiếu)`
                      : `${diffPct >= 0 ? "+" : ""}${diffPct}% so với tháng trước (${prevMonthTotals.paidBillsCount} đơn)`}
                  </div>
                </div>
                <div style={{ padding: "12px", borderRadius: "10px", background: "var(--bg)", border: "1px solid var(--border)" }}>
                  <div style={{ fontSize: "11px", color: "var(--subtext)", fontWeight: "600" }}>
                    {dateRange === "THIS_MONTH" ? "Ước tính cuối tháng" : "Trung bình / ngày"}
                  </div>
                  <div style={{ fontSize: "16px", fontWeight: "800", color: "var(--text)", marginTop: "4px" }}>
                    {formatVND(dateRange === "THIS_MONTH" ? projectedEnd : avgPerDay)}
                  </div>
                  <div style={{ fontSize: "11px", color: "var(--subtext)", marginTop: "2px" }}>
                    {dateRange === "THIS_MONTH"
                      ? `TB ${formatVND(avgPerDay)}/ngày (${monthComparisonMeta.elapsedDays}/${monthComparisonMeta.daysInMonth} ngày)`
                      : prevMonthTotals.paidBillsCount > 0
                        ? `Tháng trước TB ${formatVND(prevMonthTotals.avgPerDay)}/ngày`
                        : `${monthComparisonMeta.daysInMonth} ngày`}
                  </div>
                </div>
              </div>
            );
          })()}
        </div>
      )}

      {/* Serving tables notification */}
      {servingCount > 0 && (
        <div style={{ background: "var(--info-bg)", border: "1px solid #BFDBFE", borderRadius: "12px", padding: "14px 18px", display: "flex", justifyContent: "space-between", alignItems: "center", flexWrap: "wrap", gap: "12px" }}>
          <div style={{ display: "flex", alignItems: "center", gap: "10px" }}>
            <div style={{ width: "34px", height: "34px", borderRadius: "8px", background: "var(--info-bg)", color: "#2563EB", display: "flex", alignItems: "center", justifyContent: "center" }}>
              <Utensils size={18} />
            </div>
            <div>
              <div style={{ fontWeight: "700", color: "#1E3A8A", fontSize: "14px" }}>
                Đang phục vụ: {servingCount} bàn chưa thanh toán
              </div>
              <div style={{ color: "#3B82F6", fontSize: "12px" }}>
                Ước tính cả ngày: <strong>{formatVND(summaryTotals.totalNet + servingTotal)}</strong> (Đã thu: {formatVND(summaryTotals.totalNet)} + Đang dùng: {formatVND(servingTotal)})
              </div>
            </div>
          </div>
          <div style={{ display: "flex", gap: "8px", flexWrap: "wrap", alignItems: "center" }}>
            {servingTables.slice(0, 4).map((st) => (
              <span key={st.id || st.name} style={{ background: "var(--surface)", border: "1px solid #93C5FD", borderRadius: "8px", padding: "4px 10px", fontSize: "12px", color: "#1E40AF" }}>
                {st.name} ({st.zone}): <strong>{formatVND(getTableServingTotal(st))}</strong>
              </span>
            ))}
          </div>
        </div>
      )}

      {/* Bar Chart */}
      <div className="card" style={{ padding: "20px" }}>
        <h2 style={{ fontSize: "16px", fontWeight: "700", color: "var(--text)", marginBottom: "20px" }}>
          Biểu đồ Doanh thu theo {period === "DAY" ? "Ngày" : period === "WEEK" ? "Tuần" : period === "MONTH" ? "Tháng" : "Năm"}
        </h2>
        {chartData.length === 0 ? (
          <div style={{ textAlign: "center", padding: "40px", color: "var(--muted)" }}>
            Chưa có dữ liệu doanh thu cho kỳ này
          </div>
        ) : (
          <ResponsiveContainer width="100%" height={280}>
            <BarChart data={chartData}>
              <CartesianGrid strokeDasharray="3 3" stroke="#ECE5D8" />
              <XAxis dataKey="label" tick={{ fill: "#5D5B63", fontSize: 12 }} axisLine={false} tickLine={false} />
              <YAxis tick={{ fill: "#5D5B63", fontSize: 11 }} axisLine={false} tickLine={false} tickFormatter={(v) => `${(v / 1000).toFixed(0)}k`} />
              <Tooltip content={<CustomTooltip />} />
              <Bar dataKey="netRevenue" fill="#7E2930" radius={[6, 6, 0, 0]} maxBarSize={40} />
            </BarChart>
          </ResponsiveContainer>
        )}
      </div>

      {/* Detail Table */}
      <div className="card" style={{ padding: "20px" }}>
        <div style={{ display: "flex", flexWrap: "wrap", rowGap: "8px", justifyContent: "space-between", alignItems: "center", marginBottom: "16px" }}>
          <h2 style={{ fontSize: "16px", fontWeight: "700", color: "var(--text)", margin: 0 }}>
            Chi tiết Doanh thu theo Kỳ ({periodItems.length} mốc)
          </h2>
          <span style={{ fontSize: "12px", color: "var(--muted)" }}>Múi giờ chuẩn: UTC+7</span>
        </div>

        <div style={{ overflowX: "auto" }}>
          <table style={{ width: "100%", borderCollapse: "collapse", textAlign: "left", fontSize: "13px" }}>
            <thead>
              <tr style={{ borderBottom: "2px solid var(--border)", color: "var(--subtext)", background: "var(--surface-muted)" }}>
                <th style={{ padding: "10px 12px" }}>Thời gian</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Số đơn</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Tổng doanh thu</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Giảm giá</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Doanh thu thuần</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Tiền thuế VAT</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Thực thu</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Tiền mặt</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Chuyển khoản</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Thẻ POS</th>
                <th style={{ padding: "10px 12px", textAlign: "right" }}>Tỷ trọng</th>
              </tr>
            </thead>
            <tbody>
              {periodItems.length === 0 ? (
                <tr>
                  <td colSpan={11} style={{ textAlign: "center", padding: "32px", color: "var(--muted)" }}>
                    Không có bản ghi doanh thu nào trong kỳ này
                  </td>
                </tr>
              ) : (
                periodItems.map((item) => (
                  <tr key={item.periodKey} style={{ borderBottom: "1px solid #F0ECE1" }}>
                    <td style={{ padding: "10px 12px", fontWeight: "700", color: "var(--text)" }}>
                      {item.periodLabel}
                    </td>
                    <td style={{ padding: "10px 12px", textAlign: "right" }}>{formatNumber(item.billCount)}</td>
                    <td style={{ padding: "10px 12px", textAlign: "right" }}>{formatVND(item.grossRevenue)}</td>
                    <td style={{ padding: "10px 12px", textAlign: "right", color: item.discountAmount > 0 ? "#C93B2B" : "var(--muted)" }}>
                      {formatVND(item.discountAmount)}
                    </td>
                    <td style={{ padding: "10px 12px", textAlign: "right", fontWeight: "700" }}>{formatVND(item.grossRevenue - item.discountAmount)}</td>
                    <td style={{ padding: "10px 12px", textAlign: "right" }}>{formatVND(item.vatAmount)}</td>
                    <td style={{ padding: "10px 12px", textAlign: "right", fontWeight: "800", color: "var(--primary)", background: "var(--primary-light)" }}>
                      {formatVND(item.netRevenue)}
                    </td>
                    <td style={{ padding: "10px 12px", textAlign: "right", color: "var(--success)", fontWeight: "600" }}>
                      {formatVND(item.cashRevenue)}
                    </td>
                    <td style={{ padding: "10px 12px", textAlign: "right", color: "#1877F2", fontWeight: "600" }}>
                      {formatVND(item.qrRevenue)}
                    </td>
                    <td style={{ padding: "10px 12px", textAlign: "right", color: "var(--warning)", fontWeight: "600" }}>
                      {formatVND(item.cardRevenue)}
                    </td>
                    <td style={{ padding: "10px 12px", textAlign: "right", color: "var(--subtext)", fontWeight: "600" }}>
                      {item.proportion}%
                    </td>
                  </tr>
                ))
              )}
            </tbody>
            {periodItems.length > 0 && (
              <tfoot>
                <tr style={{ background: "var(--bg)", fontWeight: "800", borderTop: "2px solid var(--primary)" }}>
                  <td style={{ padding: "12px", color: "var(--primary)" }}>TỔNG CỘNG</td>
                  <td style={{ padding: "12px", textAlign: "right" }}>{formatNumber(summaryTotals.totalBills)}</td>
                  <td style={{ padding: "12px", textAlign: "right" }}>{formatVND(summaryTotals.totalGross)}</td>
                  <td style={{ padding: "12px", textAlign: "right", color: "#C93B2B" }}>{formatVND(summaryTotals.totalDiscount)}</td>
                  <td style={{ padding: "12px", textAlign: "right" }}>{formatVND(summaryTotals.totalGross - summaryTotals.totalDiscount)}</td>
                  <td style={{ padding: "12px", textAlign: "right" }}>{formatVND(summaryTotals.totalVat)}</td>
                  <td style={{ padding: "12px", textAlign: "right", color: "var(--primary)" }}>{formatVND(summaryTotals.totalNet)}</td>
                  <td style={{ padding: "12px", textAlign: "right", color: "var(--success)" }}>{formatVND(summaryTotals.totalCash)}</td>
                  <td style={{ padding: "12px", textAlign: "right", color: "#1877F2" }}>{formatVND(summaryTotals.totalQr)}</td>
                  <td style={{ padding: "12px", textAlign: "right", color: "var(--warning)" }}>{formatVND(summaryTotals.totalCard)}</td>
                  <td style={{ padding: "12px", textAlign: "right" }}>100%</td>
                </tr>
              </tfoot>
            )}
          </table>
        </div>
      </div>
    </div>
  );
}
