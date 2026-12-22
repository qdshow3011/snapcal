import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';

import '../core/constants/app_constants.dart';

/// 图片处理失败时抛出。
class ImagePreprocessException implements Exception {
  const ImagePreprocessException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 压缩后的图片数据。
class ProcessedImage {
  const ProcessedImage({
    required this.bytes,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.originalBytes,
    this.sourcePath,
  });

  final Uint8List bytes;
  final String mimeType;
  final int width;
  final int height;
  final int originalBytes;
  final String? sourcePath;

  int get sizeKb => (bytes.length / 1024).round();

  int get originalSizeKb => (originalBytes / 1024).round();

  /// 压缩后 / 压缩前 的体积比。
  double get compressionRatio {
    if (originalBytes <= 0) return 0;
    return bytes.length / originalBytes;
  }

  String get sizeLabel {
    if (bytes.length >= 1024 * 1024) {
      return '${(bytes.length / (1024 * 1024)).toStringAsFixed(2)} MB';
    }
    return '$sizeKb KB';
  }
}

/// 选图 / 拍照 + 压缩到最长边 ≤1024px、JPEG 质量 70。
class ImagePreprocessService {
  ImagePreprocessService({ImagePicker? picker})
      : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  Future<ProcessedImage?> pickFromCamera() {
    // Windows 没有相机选图实现，回退为文件选择。
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      return _pickAndProcess(ImageSource.gallery);
    }
    return _pickAndProcess(ImageSource.camera);
  }

  Future<ProcessedImage?> pickFromGallery() {
    return _pickAndProcess(ImageSource.gallery);
  }

  Future<ProcessedImage?> _pickAndProcess(ImageSource source) async {
    final XFile? file = await _picker.pickImage(
      source: source,
      maxWidth: 2400,
      maxHeight: 2400,
      imageQuality: 90,
      requestFullMetadata: false,
    );
    if (file == null) return null;
    final original = await file.readAsBytes();
    return compressBytes(original, sourcePath: file.path);
  }

  /// 压缩内存中的图片字节，返回可直接上传给模型的 JPEG 数据。
  ///
  /// 绝不回退原图：原图可能带 GPS 等 EXIF，且 HEIC 等格式模型不认。
  /// 首次压缩失败或结果过大时二次压缩（质量 50、最长边 768），仍失败抛错。
  Future<ProcessedImage> compressBytes(
    Uint8List original, {
    String? sourcePath,
  }) async {
    if (original.isEmpty) {
      throw const ImagePreprocessException('图片内容为空，请重新选择。');
    }
    final originalBytes = original.length;

    int width = 0;
    int height = 0;
    try {
      final ui.Codec codec = await ui.instantiateImageCodec(original);
      final ui.FrameInfo frame = await codec.getNextFrame();
      final ui.Image image = frame.image;
      width = image.width;
      height = image.height;
      image.dispose();
      codec.dispose();
    } catch (_) {
      // 解码失败也尝试压缩插件处理，尺寸未知时按上限约束。
    }

    // (最长边, 质量)：首压 1024/70，失败或过大时二压 768/50。
    const attempts = <(double, int)>[
      (AppConstants.maxImageDimension, AppConstants.jpegQuality),
      (768, 50),
    ];
    for (final (maxDimension, quality) in attempts) {
      try {
        final longest = math.max(width, height);
        final scale = longest > maxDimension ? maxDimension / longest : 1.0;
        final targetWidth = width > 0
            ? math.max(1, (width * scale).round())
            : maxDimension.toInt();
        final targetHeight = height > 0
            ? math.max(1, (height * scale).round())
            : maxDimension.toInt();
        final Uint8List compressed =
            await FlutterImageCompress.compressWithList(
          original,
          minWidth: targetWidth,
          minHeight: targetHeight,
          quality: quality,
          format: CompressFormat.jpeg,
          keepExif: false,
        );
        if (compressed.isNotEmpty &&
            compressed.length <= AppConstants.maxImageBytes) {
          return ProcessedImage(
            bytes: compressed,
            mimeType: 'image/jpeg',
            width: targetWidth,
            height: targetHeight,
            originalBytes: originalBytes,
            sourcePath: sourcePath,
          );
        }
      } catch (_) {
        // 继续下一次更激进的压缩尝试。
      }
    }
    // 桌面端（Windows/Linux）无 flutter_image_compress 实现：
    // 用 dart:ui 解码缩放后重新编码 PNG，同样剥离 EXIF，绝不回退原图。
    for (final maxDimension in <double>[AppConstants.maxImageDimension, 768]) {
      try {
        final longest = math.max(width, height);
        if (longest <= 0) break;
        final scale = longest > maxDimension ? maxDimension / longest : 1.0;
        final targetWidth = math.max(1, (width * scale).round());
        final targetHeight = math.max(1, (height * scale).round());
        final ui.Codec codec = await ui.instantiateImageCodec(
          original,
          targetWidth: targetWidth,
          targetHeight: targetHeight,
        );
        final ui.FrameInfo frame = await codec.getNextFrame();
        final ByteData? data = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        codec.dispose();
        if (data != null && data.lengthInBytes <= AppConstants.maxImageBytes) {
          return ProcessedImage(
            bytes: data.buffer.asUint8List(),
            mimeType: 'image/png',
            width: targetWidth,
            height: targetHeight,
            originalBytes: originalBytes,
            sourcePath: sourcePath,
          );
        }
      } catch (_) {
        // 继续更小尺寸尝试。
      }
    }
    throw const ImagePreprocessException('图片压缩失败，请换一张照片重试。');
  }
}
