import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../data/models/product_model.dart';
import '../utils/base64_image_cache.dart';

/// Hiển thị ảnh món ăn theo thứ tự ưu tiên:
/// 1. `imageUrl` (Firebase Storage, đệm đĩa qua `CachedNetworkImage`)
/// 2. `imageBase64` (dữ liệu cũ, giải mã & đệm RAM qua `Base64ImageCache`)
/// 3. `assetPath` (ảnh đóng gói sẵn trong bundle)
/// 4. [placeholder]
class ProductImageView extends StatelessWidget {
  final ProductModel product;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Widget placeholder;

  const ProductImageView({
    super.key,
    required this.product,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    required this.placeholder,
  });

  String get _cacheKey => '${product.id}_${product.code}_${product.name}';

  /// Số điểm ảnh cần giải mã theo bề rộng hiển thị (ảnh gốc có thể rất lớn — giải mã nguyên kích thước làm máy yếu
  /// thiếu RAM và bị hệ điều hành tắt app). null nếu không biết bề rộng.
  static int? decodeWidthFor(double? width, double devicePixelRatio) {
    if (width == null || !width.isFinite || width <= 0) return null;
    final dpr = devicePixelRatio.isFinite && devicePixelRatio > 0 ? devicePixelRatio.clamp(1.0, 3.0) : 2.0;
    return (width * dpr).ceil();
  }

  Widget _buildFallback(int? decodeWidth) {
    final b64 = product.imageBase64?.trim() ?? '';
    if (b64.isNotEmpty) {
      final bytes = Base64ImageCache.decode(_cacheKey, b64);
      if (bytes != null) {
        return Image.memory(
          bytes,
          width: width,
          height: height,
          fit: fit,
          cacheWidth: decodeWidth,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _buildAssetOrPlaceholder(),
        );
      }
    }
    return _buildAssetOrPlaceholder();
  }

  Widget _buildAssetOrPlaceholder() {
    final asset = product.assetPath;
    if (asset != null) {
      return Image.asset(
        asset,
        width: width,
        height: height,
        fit: fit,
        errorBuilder: (_, __, ___) => placeholder,
      );
    }
    return placeholder;
  }

  @override
  Widget build(BuildContext context) {
    final rawUrl = product.imageUrl?.trim() ?? '';
    final decodeWidth = decodeWidthFor(width, MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0);
    if (rawUrl.startsWith('http://') || rawUrl.startsWith('https://')) {
      return CachedNetworkImage(
        imageUrl: rawUrl,
        width: width,
        height: height,
        fit: fit,
        memCacheWidth: decodeWidth,
        // Đang tải ảnh: chỉ hiện khung chờ — KHÔNG giải mã base64 (trước đây mỗi món đều giải mã thêm 1 bản base64
        // trong lúc chờ → gấp đôi RAM). Chỉ khi tải ảnh lỗi (mất mạng, chưa có trong bộ nhớ đệm) mới dùng base64.
        placeholder: (_, __) => _buildAssetOrPlaceholder(),
        errorWidget: (_, __, ___) => _buildFallback(decodeWidth),
      );
    }
    return _buildFallback(decodeWidth);
  }
}
