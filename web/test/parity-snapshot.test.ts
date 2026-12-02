import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { buildBusinessRangeBounds, extractBoundedFromFullNode } from "../lib/bill-range";
import { sanitizeHistoryOrder } from "../lib/bill-sanitize";
import { setBusinessDayConfig } from "../lib/business-day";
import { calculateCampaignReport } from "../lib/promotion-report";
import {
  calculateCashShiftReport,
  calculateOverviewReport,
  calculatePaymentMethodsReport,
  calculateProductReport,
  deduplicateBills,
  mergeHistoryAndBills,
  type CashShiftItem,
  type HistoryOrder,
  type ProductLookup,
} from "../lib/reports";
import { inReportRange } from "../lib/staff-sales-report";

const SNAPSHOT_DIR = process.env.PARITY_SNAPSHOT_DIR;
const HAS_SNAPSHOT = !!SNAPSHOT_DIR && fs.existsSync(path.join(SNAPSHOT_DIR, "TRAM01_bills.json"));

const RANGES = [
  { label: "Hôm nay (2026-12-02)", from: "2026-12-02", to: "2026-12-02" },
  { label: "Hôm qua (2026-12-01)", from: "2026-12-01", to: "2026-12-01" },
  { label: "7 ngày (2026-11-26..12-02)", from: "2026-11-26", to: "2026-12-02" },
  { label: "Tháng này (2026-12)", from: "2026-12-01", to: "2026-12-02" },
  { label: "Tháng trước (2026-11)", from: "2026-11-01", to: "2026-11-30" },
  { label: "Tháng cũ hơn (2026-10)", from: "2026-10-01", to: "2026-10-31" },
] as const;

function readJson(file: string): Record<string, unknown> {
  return JSON.parse(fs.readFileSync(path.join(SNAPSHOT_DIR!, file), "utf8")) as Record<string, unknown>;
}

function buildProductsMap(rawProducts: Record<string, unknown>): Record<string | number, ProductLookup> {
  const map: Record<string | number, ProductLookup> = {};
  for (const [id, v] of Object.entries(rawProducts)) {
    if (!v || typeof v !== "object") continue;
    const p = v as ProductLookup & { id?: string | number; productId?: string | number };
    const item = { ...p, id };
    map[id] = item;
    if (p.id != null) map[p.id as string | number] = item;
    if (p.productId != null) map[p.productId] = item;
    if (p.name) map[p.name] = item;
  }
  return map;
}

function toHistoryOrders(
  rawHistory: Record<string, unknown> | null,
  rawBills: Record<string, unknown> | null,
  storeCode: string,
): HistoryOrder[] {
  return deduplicateBills(
    mergeHistoryAndBills(rawHistory, rawBills).map(([id, rec]) => {
      const s = sanitizeHistoryOrder(rec, id);
      s.storeCode = s.storeCode || storeCode;
      return s;
    }),
  );
}

describe.skipIf(!HAS_SNAPSHOT)("Production snapshot parity (Web Before vs After)", () => {
  for (const storeCode of ["TRAM01", "TRAM02"] as const) {
    it(`${storeCode}: matches 100% across all 6 date ranges and 3 shifts`, () => {
      setBusinessDayConfig({ [storeCode]: 240 }, 240);

      const rawBillsStr = fs.readFileSync(path.join(SNAPSHOT_DIR!, `${storeCode}_bills.json`), "utf8");
      const rawHistoryStr = fs.readFileSync(path.join(SNAPSHOT_DIR!, `${storeCode}_history.json`), "utf8");
      const rawBills = JSON.parse(rawBillsStr) as Record<string, unknown>;
      const rawHistory = JSON.parse(rawHistoryStr) as Record<string, unknown>;
      const rawProducts = readJson(`${storeCode}_products.json`);
      const rawShifts = readJson(`${storeCode}_shifts.json`);

      const fullBytes = Buffer.byteLength(rawBillsStr) + Buffer.byteLength(rawHistoryStr);
      const productsMap = buildProductsMap(rawProducts);
      const allFullOrders = toHistoryOrders(rawHistory, rawBills, storeCode);

      console.log(`\n=== WEB PARITY REPORT: ${storeCode} (full bills+history=${(fullBytes / 1024 / 1024).toFixed(2)} MB) ===`);
      for (const r of RANGES) {
        const beforeBills = allFullOrders.filter((b) => inReportRange(b, { from: r.from, to: r.to }));
        const bounds = buildBusinessRangeBounds(r.from, r.to, 240);
        const extracted = extractBoundedFromFullNode(rawBills, rawHistory, bounds.fromMs, bounds.toMs);
        const boundedBytes = Buffer.byteLength(JSON.stringify(extracted.bills)) + Buffer.byteLength(JSON.stringify(extracted.history));
        const afterBills = toHistoryOrders(extracted.history, extracted.bills, storeCode).filter((b) =>
          inReportRange(b, { from: r.from, to: r.to }),
        );

        expect(afterBills.map((b) => b.id).sort()).toEqual(beforeBills.map((b) => b.id).sort());

        const ovB = calculateOverviewReport(beforeBills);
        const ovA = calculateOverviewReport(afterBills);
        expect(ovA).toEqual(ovB);

        const pmB = calculatePaymentMethodsReport(beforeBills);
        const pmA = calculatePaymentMethodsReport(afterBills);
        expect(pmA).toEqual(pmB);

        const cpB = calculateCampaignReport(beforeBills);
        const cpA = calculateCampaignReport(afterBills);
        expect(cpA.comboCount).toBe(cpB.comboCount);
        expect(cpA.totalDiscount).toBe(cpB.totalDiscount);

        const prB = calculateProductReport(beforeBills, productsMap).sort(
          (a, b) => b.quantity - a.quantity || a.productName.localeCompare(b.productName, "vi"),
        );
        const prA = calculateProductReport(afterBills, productsMap).sort(
          (a, b) => b.quantity - a.quantity || a.productName.localeCompare(b.productName, "vi"),
        );
        expect(prA.slice(0, 5)).toEqual(prB.slice(0, 5));

        const top5 = prA.slice(0, 5).map((p) => `${p.productName}(${p.quantity})`).join(", ");
        const pctRed = (((fullBytes - boundedBytes) / fullBytes) * 100).toFixed(1);
        console.log(
          `[WEB][${storeCode}][${r.label}] paid=${ovA.paidBillsCount} cancel=${ovA.cancelledBillsCount} ` +
            `gross=${ovA.grossRevenue} disc=${ovA.totalDiscount} net=${ovA.netRevenue} ` +
            `cash=${pmA.CASH?.finalAmount ?? 0} qr=${pmA.TRANSFER_QR?.finalAmount ?? 0} card=${pmA.CARD?.finalAmount ?? 0} ` +
            `combos=${cpA.comboCount} top5=[${top5}] payload=${(boundedBytes / 1024).toFixed(0)}KB (-${pctRed}%) diff=0`,
        );
      }

      // Verify expectedCash of 3 latest closed shifts (no PII logged)
      const shifts: CashShiftItem[] = Object.entries(rawShifts)
        .filter(([, v]) => v && typeof v === "object")
        .map(([id, v]) => ({ ...(v as unknown as CashShiftItem), id, storeCode }))
        .sort((a, b) => Number(b.openedAt || 0) - Number(a.openedAt || 0));
      const sample3 = shifts.slice(0, 3);
      expect(sample3.length).toBeGreaterThanOrEqual(3);

      const minOpen = Math.min(...sample3.map((s) => Number(s.openedAt || 0))) - 3600_000;
      const maxClose = Math.max(...sample3.map((s) => Number(s.closedAt || s.openedAt || 0))) + 12 * 3600_000;
      const extractedShiftBills = extractBoundedFromFullNode(rawBills, rawHistory, minOpen, maxClose);
      const boundedShiftOrders = toHistoryOrders(extractedShiftBills.history, extractedShiftBills.bills, storeCode);

      const auditBefore = calculateCashShiftReport(sample3, allFullOrders);
      const auditAfter = calculateCashShiftReport(sample3, boundedShiftOrders);
      expect(auditAfter.map((s) => ({ shiftCode: s.shiftCode, expectedCash: s.expectedCash }))).toEqual(
        auditBefore.map((s) => ({ shiftCode: s.shiftCode, expectedCash: s.expectedCash })),
      );
      for (const s of auditAfter) {
        console.log(
          `[WEB][${storeCode}][SHIFT] code=${s.shiftCode} cashSales=${s.cashSales} initial=${s.initialCash} ` +
            `in=${s.cashIn} out=${s.cashOut} expectedCash=${s.expectedCash} diff=0`,
        );
      }
    });
  }
});
