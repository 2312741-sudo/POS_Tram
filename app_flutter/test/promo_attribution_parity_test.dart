// Đối chiếu chia khuyến mãi theo người bấm món app ↔ web: docs/promo_attribution_parity.json, kết quả mong đợi do web sinh.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/core/domain/pricing_engine.dart';
import 'package:tram_flutter/core/reports/promo_attribution.dart';
import 'package:tram_flutter/core/reports/report_calculator.dart';
import 'package:tram_flutter/data/models/bill_model.dart';
import 'package:tram_flutter/data/models/campaign_models.dart';
import 'package:tram_flutter/data/models/promotion_model.dart';
import 'package:tram_flutter/features/orders/widgets/campaign_pricing.dart';

File _doc(String name) {
  final f = File('../docs/$name');
  return f.existsSync() ? f : File('docs/$name');
}

int? _int(Object? v) => v is num ? v.toInt() : null;

PricingLineItem _line(Map<String, dynamic> m) => PricingLineItem(
      lineId: m['lineId'] as String,
      itemId: m['itemId'] as String,
      itemName: m['itemName'] as String?,
      groupId: m['groupId'] as String?,
      quantity: _int(m['quantity'])!,
      unitPrice: _int(m['unitPrice'])!,
      discountedQuantity: _int(m['discountedQuantity']) ?? 0,
      discountPercent: _int(m['discountPercent']) ?? 0,
      discountUnitAmount: _int(m['discountUnitAmount']) ?? 0,
      rewardCampaignId: m['rewardCampaignId'] as String?,
      toppingUnitPrice: _int(m['toppingUnitPrice']) ?? 0,
      toppingCount: _int(m['toppingCount']) ?? 0,
    );

void main() {
  final data = jsonDecode(_doc('promo_attribution_parity.json').readAsStringSync()) as Map<String, dynamic>;
  final expected = jsonDecode(_doc('promo_attribution_parity_expected.json').readAsStringSync()) as Map<String, dynamic>;
  final cashierMap = data['cashier'] as Map;
  final cashier = LineStaff(cashierMap['u'] as String, cashierMap['n'] as String);

  group('Đối chiếu chia khuyến mãi theo người bấm món app ↔ web', () {
    for (final raw in data['cases'] as List) {
      final c = raw as Map<String, dynamic>;
      test(c['name'] as String, () {
        final camps = [for (final m in c['campaigns'] as List) CampaignModel.fromMap(Map<String, dynamic>.from(m as Map))];
        final entries = [for (final e in c['lines'] as List) Map<String, dynamic>.from(e as Map)];
        final lines = [for (final e in entries) _line(Map<String, dynamic>.from(e['line'] as Map))];
        final staff = <String, LineStaff?>{
          for (final e in entries)
            (e['line'] as Map)['lineId'] as String:
                e['staff'] == null ? null : LineStaff((e['staff'] as Map)['u'] as String, (e['staff'] as Map)['n'] as String),
        };
        final quotes = CartCampaignPricing.quoteStackedLines(
          camps,
          lines,
          branchId: 'TRAM01',
          nowMs: _int(data['nowMs']),
          ignoreScheduleFor: {for (final k in camps) k.campaignId},
          dedicatedOnlyFor: {...((c['dedicated'] as List?) ?? const []).cast<String>()},
        );
        final delta = Map<String, dynamic>.from((c['storedDelta'] as Map?) ?? const {});
        final actual = {
          for (final k in camps)
            k.campaignId: [
              for (final s in PromoAttribution.shares(
                quotes[k.campaignId]!,
                lines,
                k.campaignId,
                (id) => staff[id],
                cashier,
                storedAmount: quotes[k.campaignId]!.totalPromotionDiscount + ((delta[k.campaignId] as num?)?.toInt() ?? 0),
              ))
                s.toMap(),
            ],
        };
        expect(jsonDecode(jsonEncode(actual)), expected[c['name']]);
      });
    }
  });

  group('Báo cáo khuyến mãi theo người bấm món', () {
    BillModel bill({List<Map<String, dynamic>>? items, List<Map<String, dynamic>>? discounts}) => BillModel.fromMap({
          'billCode': 'HD-1',
          'status': 'PAID',
          'finalAmount': 90000,
          'subTotal': 110000,
          'staffUsername': 'thu',
          'staffFullName': 'Thu ngân',
          'items': items ??
              [
                {'productId': 1, 'name': 'Trà đào', 'price': 30000, 'quantity': 2, 'orderedBy': 'an', 'orderedByName': 'An'},
                {'productId': 2, 'name': 'Bánh', 'price': 25000, 'quantity': 1, 'orderedBy': 'binh', 'orderedByName': 'Bình'},
              ],
          'discounts': discounts ?? const [],
        }, 'B1');

    test('COMBO: lọc nhân viên lấy phần của người bấm món được giảm; hóa đơn cũ nhiều người bấm → thu ngân', () {
      final withShares = bill(discounts: [
        {
          'campaignId': 'combo', 'campaignType': 'BUY_X_GET_Y', 'description': 'Combo', 'amount': 20000, 'comboCount': 2,
          'appliedBy': 'an', 'appliedByName': 'An',
          'staffShares': [
            {'u': 'binh', 'n': 'Bình', 'amount': 10000, 'combo': 1},
            {'u': 'chi', 'n': 'Chi', 'amount': 10000, 'combo': 1},
          ],
        }
      ]);
      final forBinh = PromoAttribution.attributeBillsToStaff([withShares], PromoAttribution.matcher('binh'));
      expect(forBinh.single.discounts.single.amount, 10000);
      expect(forBinh.single.discounts.single.comboCount, 1);
      expect(ReportCalculator.calculateCampaignReport(forBinh).single.billCount, 1);
      // Người bấm khuyến mãi / thu ngân không bấm bánh được giảm → không có phần combo
      expect(PromoAttribution.attributeBillsToStaff([withShares], PromoAttribution.matcher('an')).expand((b) => b.discounts), isEmpty);
      expect(PromoAttribution.attributeBillsToStaff([withShares], PromoAttribution.matcher('Thu ngân')).expand((b) => b.discounts), isEmpty);

      final old = bill(discounts: [{'campaignId': 'combo', 'campaignType': 'BUYXGETY', 'description': 'Combo', 'amount': 20000, 'comboCount': 2}]);
      expect(PromoAttribution.discountShares(old, old.discounts.single),
          [const PromoStaffShare(u: 'thu', n: 'Thu ngân', amount: 20000, combo: 2)]);
      final oneOrderer = bill(
        items: [{'productId': 1, 'name': 'Trà đào', 'price': 30000, 'quantity': 2, 'orderedBy': 'an', 'orderedByName': 'An'}],
        discounts: [{'campaignId': 'combo', 'campaignType': 'BUYXGETY', 'description': 'Combo', 'amount': 10000, 'comboCount': 1}],
      );
      expect(PromoAttribution.discountShares(oneOrderer, oneOrderer.discounts.single).single.u, 'an');
    });

    test('MÃ KHUYẾN MÃI (không phải combo): cả khoản + Số HĐ tính cho NGƯỜI BẤM KHUYẾN MÃI; cũ / tự áp → thu ngân', () {
      final b = bill(discounts: [
        {
          'campaignId': 'nv100', 'campaignType': 'BILL_DISCOUNT', 'description': 'Khuyến mãi nhân viên 100% đơn', 'amount': 110000,
          'appliedBy': 'chi', 'appliedByName': 'Chi',
          // phần chia theo người bấm món lưu lúc thanh toán — không dùng cho khuyến mãi không phải combo
          'staffShares': [
            {'u': 'an', 'n': 'An', 'amount': 60000, 'combo': 0},
            {'u': 'binh', 'n': 'Bình', 'amount': 50000, 'combo': 0},
          ],
        }
      ]);
      expect(b.discounts.single.appliedBy, 'chi');
      expect(BillDiscountModel.fromMap(b.discounts.single.toMap()).appliedByName, 'Chi');
      expect(PromoAttribution.discountShares(b, b.discounts.single), [const PromoStaffShare(u: 'chi', n: 'Chi', amount: 110000, combo: 0)]);
      final forChi = PromoAttribution.attributeBillsToStaff([b], PromoAttribution.matcher('chi'));
      final chi = ReportCalculator.calculateCampaignReport(forChi).single;
      expect([chi.discountAmount, chi.billCount], [110000, 1]);
      // An / Bình chỉ bấm món, không bấm khuyến mãi → không có khuyến mãi này
      expect(PromoAttribution.attributeBillsToStaff([b], PromoAttribution.matcher('an')).expand((x) => x.discounts), isEmpty);
      // Hóa đơn cũ chưa lưu người bấm khuyến mãi → thu ngân
      final old = bill(discounts: [{'campaignId': 'nv100', 'campaignType': 'BILL_DISCOUNT', 'description': 'KM', 'amount': 110000}]);
      expect(PromoAttribution.discountShares(old, old.discounts.single).single.u, 'thu');
    });

    test('số combo theo chương trình = tổng theo nhân viên (comboCount thiếu / lệch)', () {
      final shares = [
        {'u': 'an', 'n': 'An', 'amount': 10000, 'combo': 1},
        {'u': 'binh', 'n': 'Bình', 'amount': 10000, 'combo': 2},
      ];
      final noCount = bill(discounts: [{'campaignId': 'combo', 'campaignType': 'BUY_X_GET_Y', 'description': 'Combo', 'amount': 20000, 'staffShares': shares}]);
      final stale = bill(discounts: [{'campaignId': 'combo', 'description': 'Combo', 'amount': 20000, 'comboCount': 1, 'staffShares': shares}]);
      final old = bill(discounts: [{'campaignId': 'combo', 'description': 'Combo', 'amount': 20000, 'comboCount': 2}]);
      expect(PromoAttribution.comboCountOf(noCount.discounts.single), 3);
      expect(PromoAttribution.comboCountOf(stale.discounts.single), 3);
      expect(PromoAttribution.comboCountOf(old.discounts.single), 2);
      expect(ReportCalculator.calculateCampaignReport([noCount]).single.comboCount, 3);
      expect(ReportCalculator.calculatePromotionsReport([stale]).campaigns.single.comboCount, 3);
    });

    test('staffShares lưu / đọc lại trên hóa đơn', () {
      final d = BillDiscountModel(description: 'Combo', amount: 10000, campaignId: 'combo', comboCount: 1,
          staffShares: const [PromoStaffShare(u: 'binh', n: 'Bình', amount: 10000, combo: 1)]);
      expect(BillDiscountModel.fromMap(d.toMap()).staffShares, d.staffShares);
    });
  });
}
