import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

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
    int targetWidth = 0;
    int targetHeight = 0;

    try {
      final ui.Codec codec = await ui.instantiateImageCodec(original);
      final ui.FrameInfo frame = await codec.getNextFrame();
      final ui.Image image = frame.image;
      width = image.width;
      height = image.height;
      image.dispose();
      codec.dispose();

      final longest = math.max(width, height);
      final scale = longest > AppConstants.maxImageDimension
          ? AppConstants.maxImageDimension / longest
          : 1.0;
      targetWidth = math.max(1, (width * scale).round());
      targetHeight = math.max(1, (height * scale).round());

      final Uint8List compressed = await FlutterImageCompress.compressWithList(
        original,
        minWidth: targetWidth,
        minHeight: targetHeight,
        quality: AppConstants.jpegQuality,
        format: CompressFormat.jpeg,
        keepExif: false,
      );

      if (compressed.isNotEmpty &&
          compressed.length <= AppConstants.maxImageBytes) {
        // 若原图本身更小（例如已经是低质量小图），保留体积更小的那个。
        final useOriginal = compressed.length > originalBytes;
        if (useOriginal) {
          return ProcessedImage(
            bytes: original,
            mimeType: _guessMimeType(original),
            width: width,
            height: height,
            originalBytes: originalBytes,
            sourcePath: sourcePath,
          );
        }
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
      // 解码或压缩失败时走下方回退逻辑。
    }

    if (originalBytes <= AppConstants.maxImageBytes) {
      return ProcessedImage(
        bytes: original,
        mimeType: _guessMimeType(original),
        width: width,
        height: height,
        originalBytes: originalBytes,
        sourcePath: sourcePath,
      );
    }
    throw const ImagePreprocessException('图片压缩失败，请换一张照片重试。');
  }

  String _guessMimeType(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      return 'image/heic';
    }
    return 'image/jpeg';
  }
}
