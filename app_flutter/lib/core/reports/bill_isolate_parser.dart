// lib/core/reports/bill_isolate_parser.dart
//
// Giải mã danh sách hóa đơn lớn trên Isolate phụ (compute) để không chặn UI thread,
// với ngưỡng tối thiểu để lô nhỏ (hôm nay / ca hiện tại) không tốn chi phí tạo Isolate.

import 'package:flutter/foundation.dart';
import '../../data/models/bill_model.dart';
import '../domain/business_day.dart';
import 'report_calculator.dart';

class _ParseBillsPayload {
  final Object? rawBills;
  final Object? rawHistory;
  final int businessDayStartMinutes;

  const _ParseBillsPayload(
    this.rawBills,
    this.rawHistory,
    this.businessDayStartMinutes,
  );
}

int _countRawEntries(Object? raw) {
  if (raw is Map) return raw.length;
  if (raw is List) return raw.length;
  return 0;
}

List<BillModel> _parseBillsInIsolate(_ParseBillsPayload payload) {
  BusinessDay.startMinutes = payload.businessDayStartMinutes;
  return ReportCalculator.mergeAndParseBills(payload.rawBills, payload.rawHistory);
}

/// Ngưỡng số bản ghi thô từ đó chuyển sang Isolate phụ (~120 mục).
const int kBillIsolateParseThreshold = 120;

/// Gộp và parse `bills` + `history`. Dùng background Isolate khi dữ liệu lớn.
Future<List<BillModel>> parseBillsOffMainThread(
  Object? rawBills, [
  Object? rawHistory,
  int? businessDayStartMinutes,
]) async {
  final total = _countRawEntries(rawBills) + _countRawEntries(rawHistory);
  if (total == 0) return <BillModel>[];
  final offsetMin = businessDayStartMinutes ?? BusinessDay.startMinutes;

  if (total <= kBillIsolateParseThreshold) {
    final prev = BusinessDay.startMinutes;
    try {
      if (offsetMin != prev) BusinessDay.startMinutes = offsetMin;
      return ReportCalculator.mergeAndParseBills(rawBills, rawHistory);
    } finally {
      if (BusinessDay.startMinutes != prev) BusinessDay.startMinutes = prev;
    }
  }

  try {
    return await compute(
      _parseBillsInIsolate,
      _ParseBillsPayload(rawBills, rawHistory, offsetMin),
    );
  } catch (_) {
    final prev = BusinessDay.startMinutes;
    try {
      if (offsetMin != prev) BusinessDay.startMinutes = offsetMin;
      return ReportCalculator.mergeAndParseBills(rawBills, rawHistory);
    } finally {
      if (BusinessDay.startMinutes != prev) BusinessDay.startMinutes = prev;
    }
  }
}
