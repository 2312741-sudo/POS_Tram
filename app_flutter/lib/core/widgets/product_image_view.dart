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

  Widget _buildFallback() {
    final b64 = product.imageBase64?.trim() ?? '';
    if (b64.isNotEmpty) {
      final bytes = Base64ImageCache.decode(_cacheKey, b64);
      if (bytes != null) {
        return Image.memory(
          bytes,
          width: width,
          height: height,
          fit: fit,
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
    if (rawUrl.startsWith('http://') || rawUrl.startsWith('https://')) {
      final memWidth = width != null && width!.isFinite ? (width! * 2).round() : null;
      return CachedNetworkImage(
        imageUrl: rawUrl,
        width: width,
        height: height,
        fit: fit,
        memCacheWidth: memWidth,
        placeholder: (_, __) => _buildFallback(),
        errorWidget: (_, __, ___) => _buildFallback(),
      );
    }
    return _buildFallback();
  }
}
