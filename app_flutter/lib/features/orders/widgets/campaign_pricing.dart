// lib/features/orders/widgets/campaign_pricing.dart
// Cầu nối giỏ hàng ↔ Pricing Engine cho Chương trình khuyến mãi (CampaignModel).
import '../../../core/domain/pricing_engine.dart';
import '../../../core/reports/promo_attribution.dart';
import '../../../data/models/campaign_models.dart';
import '../../../data/models/order_item_model.dart';
import '../../../data/models/product_model.dart';
import '../../../data/models/promotion_model.dart';

class CartCampaignPricing {
  CartCampaignPricing._();

  /// Tra món của dòng giỏ hàng. Món tạo từ Web / sao chép chưa có id số nên có `id` = 0 và DÙNG CHUNG productId 0:
  /// tra theo id 0 sẽ ra một món bất kỳ (sai nhóm / mã → combo không tính món đó). Chỉ tin id khi > 0 và khớp tên;
  /// còn lại tra theo TÊN món.
  static ProductModel? resolveProduct(OrderItemModel item, List<ProductModel> products) {
    final nameKey = item.name.trim().toLowerCase();
    ProductModel? byName;
    ProductModel? byId;
    for (final p in products) {
      if (byName == null && p.name.trim().toLowerCase() == nameKey) byName = p;
      if (byId == null && item.productId > 0 && p.id == item.productId) byId = p;
    }
    if (byId != null && (byName == null || byId.name.trim().toLowerCase() == nameKey)) return byId;
    return byName ?? byId;
  }

  /// Dựng dòng tính giá từ giỏ hàng (lineId = vị trí dòng, groupId = tên nhóm món)
  static List<PricingLineItem> lines(List<OrderItemModel> cart, List<ProductModel> products) {
    return [
      for (int i = 0; i < cart.length; i++)
        (() {
          final item = cart[i];
          final p = resolveProduct(item, products);
          return PricingLineItem.fromOrderItem(
            item,
            lineId: 'L$i',
            groupId: p?.category,
            itemCode: p?.code,
            dbKey: p?.dbKey,
          );
        })(),
    ];
  }

  /// Tính toán chi tiết số tiền giảm giá do khuyến mãi áp dụng trên từng dòng món trong giỏ hàng.
  /// Trả về map: lineIndex -> danh sách các ưu đãi khuyến mãi áp dụng trên dòng đó.
  static Map<int, List<({String campaignName, int discountAmount, int quantity, bool isGift})>>
      computeLinePromotionDiscounts({
    required List<OrderItemModel> cart,
    required List<BillDiscountModel> appliedDiscounts,
    required Map<String, CampaignModel> campaignsById,
    required List<ProductModel> products,
    required String branchId,
    String? customerBirthday,
    int? guestCount,
    int? orderTimestampMs,
    bool isExistingOrder = true,
  }) {
    final result = <int, List<({String campaignName, int discountAmount, int quantity, bool isGift})>>{};
    if (cart.isEmpty || appliedDiscounts.isEmpty) return result;

    // Cộng dồn: KM theo món trước, giảm hóa đơn sau (trên phần còn lại) — khớp số tiền trên hóa đơn
    final camps = <CampaignModel>[
      for (final d in appliedDiscounts)
        if (d.campaignId != null && campaignsById[d.campaignId] != null) campaignsById[d.campaignId]!,
    ];
    final stacked = quoteStacked(
      camps,
      cart: cart,
      products: products,
      branchId: branchId,
      guestCount: guestCount,
      customerBirthday: customerBirthday,
      nowMs: orderTimestampMs,
      ignoreScheduleFor: isExistingOrder ? {for (final c in camps) c.campaignId} : const {},
    );

    for (final d in appliedDiscounts) {
      final c = d.campaignId != null ? campaignsById[d.campaignId] : null;
      if (c == null) continue;

      final q = stacked[c.campaignId]!;
      // Tổng hiển thị trên các dòng KHÔNG được vượt số tiền KM thực tính trên hóa đơn (d.amount): tính lại có thể ra
      // nhiều hơn (VD thêm bánh sau khi áp combo) → dòng thừa bị gắn nhầm nhãn KM và giá sau giảm sai.
      var budget = d.amount;

      void add(String lineId, int money, int qty, bool isGift) {
        if (money <= 0 || budget <= 0) return;
        final lineIdx = int.tryParse(lineId.replaceAll(RegExp(r'[^0-9]'), ''));
        if (lineIdx == null || lineIdx < 0 || lineIdx >= cart.length) return;
        final take = money < budget ? money : budget;
        // Bớt số phần theo tỉ lệ khi bị cắt bớt tiền (giữ ít nhất 1 phần)
        final takeQty = take == money || qty <= 0 ? qty : ((take * qty) / money).ceil().clamp(1, qty);
        budget -= take;
        result.putIfAbsent(lineIdx, () => []).add((
          campaignName: c.name,
          discountAmount: take,
          quantity: takeQty,
          isGift: isGift,
        ));
      }

      final seenLines = <String>{};
      for (final rb in q.rewardBenefits) {
        if (rb.discountMoney <= 0) continue;
        seenLines.add(rb.lineId);
        final idx = int.tryParse(rb.lineId.replaceAll(RegExp(r'[^0-9]'), ''));
        final fallbackQty = idx != null && idx >= 0 && idx < cart.length ? cart[idx].quantity : 0;
        add(rb.lineId, rb.discountMoney, rb.quantity > 0 ? rb.quantity : fallbackQty, rb.isGift);
      }

      for (final lb in q.lineBenefits) {
        if (seenLines.contains(lb.lineId) || lb.discountMoney <= 0) continue;
        final idx = int.tryParse(lb.lineId.replaceAll(RegExp(r'[^0-9]'), ''));
        add(lb.lineId, lb.discountMoney, idx != null && idx >= 0 && idx < cart.length ? cart[idx].quantity : 0, lb.isGift);
      }
    }

    return result;
  }

  /// Tính riêng 1 chương trình trên giỏ hàng hiện tại
  static PriceQuoteModel quote(
    CampaignModel campaign, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
    required String branchId,
    int? guestCount,
    String? customerBirthday,
    int? nowMs,
    bool ignoreSchedule = false,
    bool dedicatedRewardOnly = false,
  }) {
    return calculatePrice(
      input: PricingInput(
        branchId: branchId,
        customerBirthday: customerBirthday,
        guestCount: guestCount,
        serverNowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
        lines: lines(cart, products),
        ignoreSchedule: ignoreSchedule,
        dedicatedRewardOnly: dedicatedRewardOnly,
      ),
      activeCampaigns: [campaign],
      counters: const {},
      customerCounters: const {},
    );
  }

  static bool _isOrderValueGift(CampaignModel c) => c.campaignType.toUpperCase().replaceAll('_', '') == 'ORDERVALUEITEMBENEFIT';

  static bool _isBillLevel(CampaignModel c) => c.campaignType.toUpperCase().replaceAll('_', '') == 'BILLDISCOUNT';

  /// Tính CỘNG DỒN nhiều chương trình trên cùng giỏ: KM theo món (tặng món, mua X tặng Y, đồng giá) trước,
  /// giảm giá hóa đơn sau; mỗi chương trình chỉ giảm trên PHẦN CÒN LẠI của từng dòng sau các chương trình trước.
  /// (Trước đây mỗi chương trình tính riêng trên giá gốc rồi cộng → ly chanh tặng 0đ vẫn bị giảm thêm 20%.)
  /// [ignoreScheduleFor]: chương trình đã áp dụng (bỏ qua giờ bấm); [dedicatedOnlyFor]: áp dụng mới (chỉ dòng tặng riêng).
  static Map<String, PriceQuoteModel> quoteStacked(
    List<CampaignModel> campaigns, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
    required String branchId,
    int? guestCount,
    String? customerBirthday,
    int? nowMs,
    Set<String> ignoreScheduleFor = const {},
    Set<String> dedicatedOnlyFor = const {},
  }) {
    return quoteStackedLines(
      campaigns,
      lines(cart, products),
      branchId: branchId,
      guestCount: guestCount,
      customerBirthday: customerBirthday,
      nowMs: nowMs,
      ignoreScheduleFor: ignoreScheduleFor,
      dedicatedOnlyFor: dedicatedOnlyFor,
    );
  }

  /// Lõi của [quoteStacked] trên dòng tính giá — khớp quoteStacked (web/lib/pricing-engine.ts);
  /// test đối chiếu app ↔ web: test/pricing_parity_test.dart + web/test/pricing-parity.test.ts.
  static Map<String, PriceQuoteModel> quoteStackedLines(
    List<CampaignModel> campaigns,
    List<PricingLineItem> lns, {
    required String branchId,
    int? guestCount,
    String? customerBirthday,
    int? nowMs,
    Set<String> ignoreScheduleFor = const {},
    Set<String> dedicatedOnlyFor = const {},
  }) {
    final ordered = [...campaigns.where((c) => !_isBillLevel(c)), ...campaigns.where(_isBillLevel)];
    final manual = {for (final l in lns) l.lineId: l.manualLineDiscount};
    final prior = <String, int>{};
    final out = <String, PriceQuoteModel>{};
    for (final c in ordered) {
      final q = calculatePrice(
        input: PricingInput(
          branchId: branchId,
          customerBirthday: customerBirthday,
          guestCount: guestCount,
          serverNowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
          lines: lns,
          ignoreSchedule: ignoreScheduleFor.contains(c.campaignId),
          // Tặng món theo giá trị đơn LUÔN chỉ giảm trên dòng tặng riêng — không bao giờ trừ món khách đã gọi
          dedicatedRewardOnly: dedicatedOnlyFor.contains(c.campaignId) || _isOrderValueGift(c),
          priorLineDiscounts: Map.of(prior),
        ),
        activeCampaigns: [c],
        counters: const {},
        customerCounters: const {},
      );
      out[c.campaignId] = q;
      for (final lb in q.lineBenefits) {
        if (lb.campaignId.isNotEmpty) continue;
        final promo = lb.discountMoney - (manual[lb.lineId] ?? 0);
        if (promo > 0) prior[lb.lineId] = (prior[lb.lineId] ?? 0) + promo;
      }
    }
    return out;
  }

  /// Báo giá khi nhân viên bấm áp dụng / xem chương trình trên giỏ.
  /// Lúc bấm ([nowMs], mặc định giờ hiện tại) phải trong khung giờ, và chỉ các món GỌI trong khung giờ được tính
  /// (nước gọi trước giờ combo thì bánh không được giảm — xem outsideScheduleMessage). Chương trình ĐÃ áp dụng
  /// ([isApplied]) bỏ qua giờ bấm để đơn treo qua hết giờ vẫn giữ giảm (khớp web: recalculateDiscounts).
  static PriceQuoteModel quoteForApply(
    CampaignModel campaign, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
    required String branchId,
    required bool isApplied,
    int? guestCount,
    String? customerBirthday,
    int? nowMs,
  }) =>
      quote(
        campaign,
        cart: cart,
        products: products,
        branchId: branchId,
        guestCount: guestCount,
        customerBirthday: customerBirthday,
        nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
        ignoreSchedule: isApplied,
        // Áp dụng mới: món tặng là dòng RIÊNG được thêm vào đơn, không trừ vào món khách đã gọi
        dedicatedRewardOnly: !isApplied,
      );

  /// Chương trình "tặng/giảm món theo giá trị đơn" hoặc "Mua X tặng/giảm Y" đủ điều kiện nhưng món thưởng chưa có trong đơn?
  /// Cho phép bấm để tự thêm món thưởng vào đơn.
  static bool needsRewardItems(PriceQuoteModel quote, CampaignModel campaign) {
    final type = campaign.campaignType.toUpperCase().replaceAll('_', '');
    return (type == 'ORDERVALUEITEMBENEFIT' || type == 'BUYXGETY') &&
        quote.reasons.any((r) => r.campaignId == campaign.campaignId && r.reasonCode == 'REWARD_ITEM_NOT_IN_BILL');
  }

  /// Kế hoạch tự thêm món thưởng: số phần cần thêm + các món có thể chọn (theo món và theo nhóm món).
  /// Trả null nếu chưa đủ điều kiện hoặc không có món thưởng nào trong thực đơn.
  static ({int units, List<ProductModel> candidates})? rewardPlan(
    CampaignModel c, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
  }) {
    final lns = lines(cart, products);
    bool matches(PricingLineItem l, Set<String> ids, Set<String> groups) {
      if (l.matchesAnyTarget(ids)) return true;
      if (l.groupId == null || groups.isEmpty) return false;
      final gNorm = PricingLineItem.normGroup(l.groupId!);
      return groups.any((g) => PricingLineItem.normGroup(g) == gNorm);
    }

    List<ProductModel> pick(Set<String> ids, Set<String> groups) => products
        .where((p) =>
            !p.isTopping &&
            p.isAvailable &&
            !c.excludedItemIds.any((ex) => p.matchesTarget(ex)) &&
            (ids.any((id) => p.matchesTarget(id)) || groups.any((g) => PricingLineItem.normGroup(g) == PricingLineItem.normGroup(p.category))))
        .toList();

    final type = c.campaignType.toUpperCase().replaceAll('_', '');
    if (type == 'BUYXGETY') {
      for (final cond in c.buyConditions) {
        final buyIds = cond.buyItemIds.toSet(), buyGroups = cond.buyGroupIds.toSet();
        final rewardIds = cond.rewardItemIds.toSet(), rewardGroups = cond.rewardGroupIds.toSet();
        if (cond.requiredBuyQty <= 0 || cond.rewardQty <= 0) continue;
        final x = lns.where((l) => !l.isGift && l.orderedWithin(c) && matches(l, buyIds, buyGroups)).fold<int>(0, (s, l) => s + l.quantity);
        final bundles = cond.multiplyByBundle ? x ~/ cond.requiredBuyQty : (x >= cond.requiredBuyQty ? 1 : 0);
        if (bundles <= 0) continue;
        final cands = pick(rewardIds, rewardGroups);
        if (cands.isNotEmpty) return (units: bundles * cond.rewardQty, candidates: cands);
      }
      return null;
    }
    if (type == 'ORDERVALUEITEMBENEFIT') {
      final inScopeAll = c.includedItemIds.isEmpty && c.includedGroupIds.isEmpty;
      int base = 0;
      for (final l in lns) {
        if (l.isGift || !l.orderedWithin(c) || l.matchesAnyTarget(c.excludedItemIds)) continue;
        if (l.rewardCampaignId == c.campaignId) continue; // món tặng không tính vào mốc giá trị đơn
        final inScope = inScopeAll || l.matchesAnyTarget(c.includedItemIds) || (l.groupId != null && c.includedGroupIds.contains(l.groupId));
        if (inScope) base += l.unitPrice * l.quantity - l.manualLineDiscount;
      }
      final tiers = List<CampaignTier>.from(c.tiers)..sort((a, b) => b.threshold.compareTo(a.threshold));
      final tier = tiers.where((t) => base >= t.threshold).firstOrNull;
      if (tier == null) return null;
      final cands = pick(tier.rewardItemIds.toSet(), tier.rewardGroupIds.toSet());
      if (cands.isEmpty) return null;
      return (units: tier.maxRewardQty > 0 ? tier.maxRewardQty : 1, candidates: cands);
    }
    return null;
  }

  /// Hai lần bấm món lúc [a] và [b] cùng nằm trong (hoặc cùng ngoài) thời gian của mọi chương trình có lịch?
  /// Chỉ khi đó mới được gộp vào cùng 1 dòng — nếu không, phần gọi trong khung giờ phải là dòng riêng
  /// (vd 2 nước bấm 15:50 + 1 nước bấm 16:10 cho combo 16:00–18:00 → 2 dòng, combo vẫn tính 1 ly).
  static bool sameOrderWindow(int? a, int? b, Iterable<CampaignModel> campaigns) {
    if (a == null || b == null || a <= 0 || b <= 0) return true;
    return campaigns.every((c) => c.isEligibleAt(a) == c.isEligibleAt(b));
  }

  /// Món liên quan tới chương trình nhưng GỌI NGOÀI khung giờ áp dụng → không được tính KM.
  /// Trả câu thông báo cho nhân viên (null = không có món nào như vậy).
  static String? outsideScheduleMessage(
    CampaignModel c, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
  }) {
    final lns = lines(cart, products);
    bool group(PricingLineItem l, Iterable<String> groups) =>
        l.groupId != null && groups.any((g) => PricingLineItem.normGroup(g) == PricingLineItem.normGroup(l.groupId!));
    bool related(PricingLineItem l) {
      if (l.isGift || l.matchesAnyTarget(c.excludedItemIds)) return false;
      final type = c.campaignType.toUpperCase().replaceAll('_', '');
      if (type == 'BUYXGETY') {
        return c.buyConditions.any((cond) =>
            l.matchesAnyTarget(cond.buyItemIds) || group(l, cond.buyGroupIds) ||
            l.matchesAnyTarget(cond.rewardItemIds) || group(l, cond.rewardGroupIds));
      }
      if (c.includedItemIds.isEmpty && c.includedGroupIds.isEmpty) return true;
      return l.matchesAnyTarget(c.includedItemIds) || group(l, c.includedGroupIds);
    }

    String hm(int ms) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).add(const Duration(hours: 7));
      return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    }

    final out = lns.where((l) => related(l) && !l.orderedWithin(c)).toList();
    if (out.isEmpty) return null;
    final names = out.map((l) => '${l.itemName ?? l.itemId} (gọi lúc ${hm(l.orderedAtMs!)})').join(', ');
    return '$names gọi ngoài thời gian khuyến mãi (${c.schedule.summary()}) nên không được áp dụng. '
        'Chỉ món gọi trong khung giờ mới được tính.';
  }

  /// Giỏ hàng LẼ RA được giảm (nhiều hơn) nhưng bị chặn vì có món gọi ngoài khung giờ?
  /// Trả câu thông báo (null = không bị ảnh hưởng). Dùng để tự báo nhân viên, không cần bấm vào chương trình.
  static String? lateOrderBlock(
    CampaignModel c, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
    required String branchId,
    int? guestCount,
    String? customerBirthday,
    int? nowMs,
  }) {
    final msg = outsideScheduleMessage(c, cart: cart, products: products);
    if (msg == null) return null;
    PriceQuoteModel run(List<PricingLineItem> lns) => calculatePrice(
          input: PricingInput(
            branchId: branchId,
            customerBirthday: customerBirthday,
            guestCount: guestCount,
            serverNowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
            lines: lns,
          ),
          activeCampaigns: [c],
          counters: const {},
          customerCounters: const {},
        );
    final lns = lines(cart, products);
    final real = run(lns).totalPromotionDiscount;
    final ignoringTime = run([for (final l in lns) l.withoutOrderTime()]).totalPromotionDiscount;
    if (ignoringTime <= real) return null;
    String vnd(int v) => '${v.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => '.')}đ';
    return real > 0 ? '$msg Đơn chỉ được giảm ${vnd(real)} thay vì ${vnd(ignoringTime)}.' : msg;
  }

  /// Lý do chưa áp dụng (nếu có) của chương trình trong [quote]
  static String? reason(PriceQuoteModel quote, CampaignModel campaign) =>
      quote.reasons.where((r) => r.campaignId == campaign.campaignId).map((r) => r.reasonMessage).firstOrNull;

  /// Lấy thông tin chi tiết về combo Mua X tặng/giảm Y:
  /// - [buyUnits]: Tổng số lượng món mua (nước) trong giỏ hàng
  /// - [rewardUnitsInCart]: Số lượng món giảm giá (bánh) hiện có trong giỏ hàng
  /// - [maxRewardAllowed]: Số lượng món giảm giá tối đa được phép theo số món nước
  /// - [remainingRewardUnits]: Số lượng món giảm giá còn được phép chọn thêm
  /// - [candidates]: Danh sách các món thuộc nhóm hoặc món được giảm giá
  /// - [benefitMode]: Cách tính giảm (FIXED, PERCENT, FREE, FIXED_PRICE)
  /// - [discountPerUnit]: Số tiền giảm ước tính mỗi phần
  static ({
    int buyUnits,
    int rewardUnitsInCart,
    int maxRewardAllowed,
    int remainingRewardUnits,
    int requiredBuyQty,
    int rewardQty,
    List<ProductModel> candidates,
    int discountPerUnit,
    String benefitMode,
  })? getComboInfo(
    CampaignModel c, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
  }) {
    final type = c.campaignType.toUpperCase().replaceAll('_', '');
    final lns = lines(cart, products);

    bool matches(PricingLineItem l, Set<String> ids, Set<String> groups) {
      if (l.matchesAnyTarget(ids)) return true;
      if (l.groupId == null || groups.isEmpty) return false;
      final gNorm = PricingLineItem.normGroup(l.groupId!);
      return groups.any((g) => PricingLineItem.normGroup(g) == gNorm);
    }

    List<ProductModel> pick(Set<String> ids, Set<String> groups) => products
        .where((p) =>
            !p.isTopping &&
            p.isAvailable &&
            !c.excludedItemIds.any((ex) => p.matchesTarget(ex)) &&
            (ids.any((id) => p.matchesTarget(id)) || groups.any((g) => PricingLineItem.normGroup(g) == PricingLineItem.normGroup(p.category))))
        .toList();

    if (type == 'BUYXGETY') {
      for (final cond in c.buyConditions) {
        final buyIds = cond.buyItemIds.toSet(), buyGroups = cond.buyGroupIds.toSet();
        final rewardIds = cond.rewardItemIds.toSet(), rewardGroups = cond.rewardGroupIds.toSet();
        if (cond.requiredBuyQty <= 0 || cond.rewardQty <= 0) continue;

        // Số lượng nước trong giỏ hàng (chỉ nước gọi trong khung giờ chương trình)
        final buyUnits = lns
            .where((l) => !l.isGift && l.orderedWithin(c) && matches(l, buyIds, buyGroups))
            .fold<int>(0, (s, l) => s + l.quantity);

        // Số lượng bánh hiện có trong giỏ hàng
        final rewardUnitsInCart = lns
            .where((l) => !l.isGift && l.orderedWithin(c) && matches(l, rewardIds, rewardGroups))
            .fold<int>(0, (s, l) => s + l.quantity);

        final bundles = cond.multiplyByBundle ? buyUnits ~/ cond.requiredBuyQty : (buyUnits >= cond.requiredBuyQty ? 1 : 0);
        final maxRewardAllowed = bundles * cond.rewardQty;
        final remainingRewardUnits = (maxRewardAllowed - rewardUnitsInCart).clamp(0, 9999);

        final candidates = pick(rewardIds, rewardGroups);
        int discountPerUnit = 0;
        final mode = cond.benefitMode.toUpperCase().replaceAll('_', '');
        if (mode == 'FIXED' || mode == 'DISCOUNTAMOUNT') {
          discountPerUnit = cond.value;
        } else if (mode == 'FREE' || mode == 'FREEITEM') {
          discountPerUnit = candidates.isNotEmpty ? candidates.first.price : 0;
        }

        return (
          buyUnits: buyUnits,
          rewardUnitsInCart: rewardUnitsInCart,
          maxRewardAllowed: maxRewardAllowed,
          remainingRewardUnits: remainingRewardUnits,
          requiredBuyQty: cond.requiredBuyQty,
          rewardQty: cond.rewardQty,
          candidates: candidates,
          discountPerUnit: discountPerUnit,
          benefitMode: cond.benefitMode,
        );
      }
    }
    return null;
  }

  /// Gợi ý chẩn đoán khi combo báo "chưa có nước": nhóm/món chương trình cần mua và nhóm của các món đang trong đơn
  static String comboMissHint(
    CampaignModel c, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
  }) {
    if (c.buyConditions.isEmpty) return '';
    final cond = c.buyConditions.first;
    final need = <String>[
      if (cond.buyGroupIds.isNotEmpty) 'nhóm ${cond.buyGroupIds.join(" / ")}',
      if (cond.buyItemIds.isNotEmpty) '${cond.buyItemIds.length} món chỉ định',
    ];
    if (need.isEmpty) return '';
    final have = lines(cart, products).map((l) => '${l.itemName ?? l.itemId} [${l.groupId ?? "?"}]').toList();
    return '\n   Cần: ${need.join(" + ")}${have.isEmpty ? "" : "\n   Đơn có: ${have.join(", ")}"}';
  }

  /// Bản ghi giảm giá lưu vào bill.discounts (giữ promoId/promoCode cho tương thích + trường mới cho báo cáo)
  static BillDiscountModel discount(
    CampaignModel campaign,
    int amount, {
    String? voucherCode,
    String? staffNote,
    int? comboCount,
    String? appliedBy,
    String? appliedByName,
  }) {
    final code = (voucherCode != null && voucherCode.trim().isNotEmpty) ? voucherCode.trim().toUpperCase() : null;
    final by = (appliedBy ?? '').trim();
    final byName = (appliedByName ?? '').trim();
    return BillDiscountModel(
      promoId: campaign.campaignId,
      promoCode: code,
      description: code != null ? '${campaign.name} (mã $code)' : campaign.name,
      amount: amount,
      staffNote: staffNote,
      campaignId: campaign.campaignId,
      campaignName: campaign.name,
      programCode: campaign.programCode,
      campaignType: campaign.campaignType,
      voucherCode: code,
      comboCount: comboCount,
      appliedBy: by.isEmpty ? null : by,
      appliedByName: byName.isNotEmpty ? byName : (by.isEmpty ? null : by),
    );
  }

  /// Tính lại các giảm giá theo chương trình khi giỏ hàng thay đổi.
  /// Trả về danh sách mới + tên các chương trình bị gỡ (không còn đủ điều kiện).
  /// Lúc chốt hóa đơn: gắn staffShares (khuyến mãi chia theo NGƯỜI BẤM MÓN được ưu đãi) cho từng chương trình đang áp —
  /// báo cáo khuyến mãi / combo theo nhân viên tính cho người bấm món, không phải thu ngân. Lỗi → giữ nguyên (không chặn thanh toán).
  static List<BillDiscountModel> withStaffShares(
    List<BillDiscountModel> applied,
    Map<String, CampaignModel> campaignsById, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
    required String branchId,
    required LineStaff cashier,
    int? guestCount,
    String? customerBirthday,
    int? orderTimestampMs,
  }) {
    try {
      final camps = <CampaignModel>[
        for (final d in applied)
          if (d.campaignId != null && campaignsById[d.campaignId] != null) campaignsById[d.campaignId]!,
      ];
      if (camps.isEmpty) return applied;
      final lns = lines(cart, products);
      final stacked = quoteStackedLines(
        camps,
        lns,
        branchId: branchId,
        guestCount: guestCount,
        customerBirthday: customerBirthday,
        nowMs: orderTimestampMs,
        ignoreScheduleFor: {for (final c in camps) c.campaignId},
      );
      LineStaff? staffOf(String lineId) {
        final i = int.tryParse(lineId.startsWith('L') ? lineId.substring(1) : lineId);
        if (i == null || i < 0 || i >= cart.length) return null;
        final it = cart[i];
        return LineStaff(it.orderedBy.trim(), it.orderedByName.trim().isEmpty ? it.orderedBy.trim() : it.orderedByName.trim());
      }

      return [
        for (final d in applied)
          if (d.campaignId != null && stacked[d.campaignId] != null)
            _withShares(d, PromoAttribution.shares(stacked[d.campaignId]!, lns, d.campaignId!, staffOf, cashier, storedAmount: d.amount))
          else
            d,
      ];
    } catch (_) {
      return applied;
    }
  }

  /// Gắn phần chia nhân viên + số combo cùng nguồn (báo cáo theo chương trình và theo nhân viên luôn khớp)
  static BillDiscountModel _withShares(BillDiscountModel d, List<PromoStaffShare> shares) {
    final combo = shares.fold<int>(0, (a, s) => a + s.combo);
    final copy = combo > 0 || d.comboCount == null
        ? d.copyWith(staffShares: shares, comboCount: combo > 0 ? combo : null)
        : BillDiscountModel.fromMap({...d.toMap(), 'comboCount': null}).copyWith(staffShares: shares);
    return copy;
  }

  static ({List<BillDiscountModel> discounts, List<String> dropped}) recalculate(
    List<BillDiscountModel> applied,
    Map<String, CampaignModel> campaignsById, {
    required List<OrderItemModel> cart,
    required List<ProductModel> products,
    required String branchId,
    int? guestCount,
    String? customerBirthday,
    int? orderTimestampMs,
    bool isExistingOrder = true,
  }) {
    final out = <BillDiscountModel>[];
    final dropped = <String>[];
    // Tính CỘNG DỒN mọi chương trình đang áp dụng (KM theo món trước, giảm hóa đơn sau, trên phần còn lại).
    // Đơn đã áp dụng (treo qua giờ combo) bỏ qua khung giờ, chỉ tính theo món thực tế trong giỏ.
    final camps = <CampaignModel>[
      for (final d in applied)
        if (d.campaignId != null && campaignsById[d.campaignId] != null) campaignsById[d.campaignId]!,
    ];
    final stacked = quoteStacked(
      camps,
      cart: cart,
      products: products,
      branchId: branchId,
      guestCount: guestCount,
      customerBirthday: customerBirthday,
      nowMs: orderTimestampMs,
      ignoreScheduleFor: isExistingOrder ? {for (final c in camps) c.campaignId} : const {},
    );
    for (final d in applied) {
      final c = d.campaignId == null ? null : campaignsById[d.campaignId];
      if (c == null) {
        out.add(d);
        continue;
      }
      final q = stacked[c.campaignId]!;
      final amt = q.totalPromotionDiscount;
      if (amt > 0) {
        final comboCnt = q.rewardBenefits
            .where((b) => b.campaignId == c.campaignId)
            .fold<int>(0, (s, b) => s + b.quantity);
        out.add(d.copyWith(amount: amt, comboCount: comboCnt > 0 ? comboCnt : d.comboCount));
      } else {
        dropped.add(d.description);
      }
    }
    return (discounts: out, dropped: dropped);
  }

  /// Kiểm tra xem CTKM [incoming] có thể áp dụng vào đơn hiện tại (đang có [currentDiscounts]) hay không
  static ({
    bool canStack,
    bool requiresClearingExisting,
    CampaignModel? conflictingExclusiveCampaign,
    int? maxAllowedCampaigns,
    String? reason,
  }) checkStacking({
    required List<BillDiscountModel> currentDiscounts,
    required CampaignModel incoming,
    required Map<String, CampaignModel> campaignsById,
    bool allowStackPromotions = true,
  }) {
    final otherDiscounts = currentDiscounts.where((d) => d.campaignId != incoming.campaignId).toList();
    if (otherDiscounts.isEmpty) {
      return (
        canStack: true,
        requiresClearingExisting: false,
        conflictingExclusiveCampaign: null,
        maxAllowedCampaigns: incoming.effectiveMaxCampaignsPerOrder,
        reason: null,
      );
    }

    if (!allowStackPromotions) {
      return (
        canStack: false,
        requiresClearingExisting: true,
        conflictingExclusiveCampaign: null,
        maxAllowedCampaigns: 1,
        reason: 'Cửa hàng đang cài đặt không cho phép cộng dồn khuyến mãi.',
      );
    }

    if (!incoming.isStackable || incoming.effectiveMaxCampaignsPerOrder == 1) {
      return (
        canStack: false,
        requiresClearingExisting: true,
        conflictingExclusiveCampaign: null,
        maxAllowedCampaigns: 1,
        reason: 'Chương trình "${incoming.name}" áp dụng độc quyền (không cho phép cộng dồn với CTKM khác).',
      );
    }

    // Kiểm tra xem trong các ưu đãi đã có, có CTKM độc quyền nào không
    for (final d in otherDiscounts) {
      if (d.campaignId != null) {
        final existingC = campaignsById[d.campaignId];
        if (existingC != null && (!existingC.isStackable || existingC.effectiveMaxCampaignsPerOrder == 1)) {
          return (
            canStack: false,
            requiresClearingExisting: false,
            conflictingExclusiveCampaign: existingC,
            maxAllowedCampaigns: 1,
            reason: 'Đơn đang áp dụng "${existingC.name}" (chương trình độc quyền, không cho phép cộng dồn).',
          );
        }
      }
    }

    // Kiểm tra giới hạn số lượng tối đa trên đơn
    final limits = <int>[
      incoming.effectiveMaxCampaignsPerOrder,
      for (final d in otherDiscounts)
        if (d.campaignId != null && campaignsById.containsKey(d.campaignId))
          campaignsById[d.campaignId]!.effectiveMaxCampaignsPerOrder,
    ].where((n) => n > 0 && n < 999).toList();

    if (limits.isNotEmpty) {
      final maxAllowed = limits.reduce((a, b) => a < b ? a : b);
      if (otherDiscounts.length >= maxAllowed) {
        return (
          canStack: false,
          requiresClearingExisting: false,
          conflictingExclusiveCampaign: null,
          maxAllowedCampaigns: maxAllowed,
          reason: 'Đơn đã đạt giới hạn tối đa $maxAllowed chương trình khuyến mãi theo cài đặt.',
        );
      }
      return (
        canStack: true,
        requiresClearingExisting: false,
        conflictingExclusiveCampaign: null,
        maxAllowedCampaigns: maxAllowed,
        reason: null,
      );
    }

    return (
      canStack: true,
      requiresClearingExisting: false,
      conflictingExclusiveCampaign: null,
      maxAllowedCampaigns: null,
      reason: null,
    );
  }

  /// Thực hiện cộng dồn hoặc thay thế khi thêm một khuyến mãi mới vào giỏ
  static ({List<BillDiscountModel> discounts, List<String> removed}) addWithStacking({
    required List<BillDiscountModel> currentDiscounts,
    required BillDiscountModel incomingDiscount,
    CampaignModel? incomingCampaign,
    required Map<String, CampaignModel> campaignsById,
    bool allowStackPromotions = true,
  }) {
    final without = currentDiscounts.where((d) =>
        (incomingDiscount.campaignId != null && d.campaignId != incomingDiscount.campaignId) ||
        (incomingDiscount.promoId != null && d.promoId != incomingDiscount.promoId) ||
        (incomingDiscount.voucherCode != null && d.voucherCode != incomingDiscount.voucherCode)).toList();

    bool isStackable(CampaignModel? c) => c == null || (c.isStackable && c.effectiveMaxCampaignsPerOrder > 1);

    List<BillDiscountModel> keep;
    if (!allowStackPromotions || (incomingCampaign != null && !isStackable(incomingCampaign))) {
      keep = [];
    } else {
      keep = without.where((d) {
        final c = d.campaignId == null ? null : campaignsById[d.campaignId];
        return isStackable(c);
      }).toList();

      final limits = <int>[
        if (incomingCampaign != null && incomingCampaign.effectiveMaxCampaignsPerOrder < 999)
          incomingCampaign.effectiveMaxCampaignsPerOrder,
        for (final d in keep)
          if (d.campaignId != null && campaignsById.containsKey(d.campaignId))
            if (campaignsById[d.campaignId]!.effectiveMaxCampaignsPerOrder < 999)
              campaignsById[d.campaignId]!.effectiveMaxCampaignsPerOrder,
      ];

      if (limits.isNotEmpty) {
        final maxAllowed = limits.reduce((a, b) => a < b ? a : b);
        final maxKeep = (maxAllowed - 1).clamp(0, 999);
        if (keep.length > maxKeep) {
          keep = keep.sublist(keep.length - maxKeep);
        }
      }
    }

    final removed = without.where((d) => !keep.contains(d)).map((d) => d.description).toList();
    return (discounts: [...keep, incomingDiscount], removed: removed);
  }
}
