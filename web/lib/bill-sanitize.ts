import type { HistoryOrder, OrderItem } from "./reports";
import { baseTableName } from "./table-status";

export interface SanitizedActionLog {
  timestamp: number | string;
  staffUsername?: string;
  staffFullName?: string;
  action: string;
  details: string;
}

/**
 * Chuẩn hóa bản ghi hóa đơn đọc từ RTDB (`bills` / `history`) về đúng kiểu `HistoryOrder`:
 * bỏ `imageBase64` khỏi dòng món, parse `itemsJson` / `actionLogsJson` nếu cần,
 * suy luận `orderStaff` / `cashierName`, chuẩn hóa `tableName` từ bàn tự tách.
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any -- ranh giới parse dữ liệu RTDB không schema
export function sanitizeHistoryOrder(raw: any, id: string): HistoryOrder {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const mapItem = (it: any): OrderItem => {
    // Bỏ ảnh base64 (nặng) khỏi dòng món lịch sử
    // eslint-disable-next-line @typescript-eslint/no-unused-vars
    const { imageBase64, ...rest } = it;
    return {
      ...rest,
      price: Number(rest.price || 0),
      quantity: Number(rest.quantity || rest.count || 1),
      costPrice: rest.costPrice != null ? Number(rest.costPrice) : (rest.unitCost != null ? Number(rest.unitCost) : 0),
      unitCost: rest.unitCost != null ? Number(rest.unitCost) : (rest.costPrice != null ? Number(rest.costPrice) : 0),
      lineCostPrice: rest.lineCostPrice != null ? Number(rest.lineCostPrice) : undefined,
      lineGrossAmount: rest.lineGrossAmount != null ? Number(rest.lineGrossAmount) : undefined,
      lineTotal: rest.lineTotal != null ? Number(rest.lineTotal) : undefined,
      discountAmount: Number(rest.discountAmount || 0),
    };
  };

  let items: OrderItem[] = [];
  if (Array.isArray(raw.items)) {
    items = raw.items.map(mapItem);
  } else if (raw.itemsJson) {
    try {
      const parsed = typeof raw.itemsJson === "string" ? JSON.parse(raw.itemsJson) : raw.itemsJson;
      if (Array.isArray(parsed)) {
        items = parsed.map(mapItem);
      }
    } catch {
      items = [];
    }
  }

  let actionLogs: SanitizedActionLog[] = [];
  if (Array.isArray(raw.actionLogs)) {
    actionLogs = raw.actionLogs;
  } else if (raw.actionLogsJson) {
    try {
      const parsed = typeof raw.actionLogsJson === "string" ? JSON.parse(raw.actionLogsJson) : raw.actionLogsJson;
      if (Array.isArray(parsed)) {
        actionLogs = parsed;
      }
    } catch {
      actionLogs = [];
    }
  }

  let orderStaff = raw.orderStaff || "";
  if (!orderStaff) {
    const staffSet = new Set<string>();
    items.forEach((it) => {
      if (it.orderedByName) staffSet.add(it.orderedByName);
    });
    if (staffSet.size > 0) {
      orderStaff = Array.from(staffSet).join(", ");
    } else {
      orderStaff = raw.staffFullName || raw.creatorName || raw.username || "Nhân viên Order";
    }
  }

  const cashierName = raw.cashierName || raw.staffFullName || raw.username || raw.createdBy || "Thu ngân";

  if (actionLogs.length === 0) {
    const timeCreated = raw.createdAt || raw.timestamp || Date.now();
    const timeClosed = raw.closedAt || raw.timestamp || Date.now();
    actionLogs = [
      {
        timestamp: timeCreated,
        staffFullName: orderStaff,
        action: "ADD_ITEMS",
        details: `${orderStaff} tạo order & nhận ${items.length || 1} món (${items.map((it) => it.name).join(", ") || "Order bàn"})`,
      },
      {
        timestamp: timeClosed,
        staffFullName: cashierName,
        action: "PAY_BILL",
        details: `${cashierName} thanh toán hóa đơn ${new Intl.NumberFormat("vi-VN", { style: "currency", currency: "VND" }).format(Number(raw.totalAmount || raw.finalAmount) || 0)} (${raw.paymentMethod || "Tiền mặt"})`,
      },
    ];
  }

  // Không đoán mã chi nhánh — nơi gọi sẽ gán theo nút stores/{storeCode} chứa hóa đơn
  const storeCode: string | undefined = raw.storeCode || undefined;
  const subTotal = Number(raw.subTotal != null ? raw.subTotal : (raw.totalAmount || 0));
  const finalAmount = Number(raw.finalAmount != null ? raw.finalAmount : (raw.totalAmount || 0));
  const totalAmount = finalAmount;
  const totalDiscount = Number(raw.totalDiscount != null ? raw.totalDiscount : (raw.discountAmount || 0));
  const discountAmount = totalDiscount;
  const vatAmount = Number(raw.vatAmount || 0);
  const vatRate = Number(raw.vatRate || 0);
  const pointsDiscount = Number(raw.pointsDiscount || 0);
  const pointsUsed = Number(raw.pointsUsed || 0);
  // refundAmount / cogs giữ undefined khi thiếu để báo cáo tự suy ra (từ finalAmount / giá vốn từng món)
  const refundAmount = raw.refundAmount != null ? Number(raw.refundAmount) : undefined;
  const guestCount = Number(raw.guestCount || 0);
  const cogs = raw.cogs != null ? Number(raw.cogs) : undefined;

  // Bàn tự tách (2 máy cùng thao tác: "Bàn 01 (2)") → báo cáo ghi nhận vào bàn gốc; giữ tên thật ở splitTableName
  const rawTableName = String(raw.tableName ?? "");
  const tableName = baseTableName(rawTableName);

  return {
    ...raw,
    tableName,
    ...(tableName !== rawTableName.trim() ? { splitTableName: rawTableName } : {}),
    id,
    storeCode,
    items,
    totalAmount,
    finalAmount,
    subTotal,
    totalDiscount,
    discountAmount,
    vatAmount,
    vatRate,
    pointsDiscount,
    pointsUsed,
    refundAmount,
    guestCount,
    cogs,
    orderStaff,
    cashierName,
    actionLogs,
    itemsJson: undefined,
  };
}
