import 'dart:io';

import '../core/constants/app_constants.dart';

/// 餐食图片目录：App 专属命名空间（snapcal_meal_images），
/// 与另一 App 的同名旧目录 meal_images 完全隔离。

/// 把旧目录 meal_images 中的图片迁到专属目录：逐文件复制成功后删旧文件，
/// 新目录已有同名文件时保留新文件、删旧副本；旧目录清空后删除。
/// 返回迁移（或已存在）的文件数。任何单文件失败不阻断其余文件，
/// 失败文件保留在旧目录（不丢图），下次启动重试。
Future<int> migrateLegacyMealImages(Directory documents) async {
  final Directory legacyDir =
      Directory('${documents.path}/${AppConstants.legacyMealImagesDirName}');
  final Directory newDir =
      Directory('${documents.path}/${AppConstants.mealImagesDirName}');
  if (!await legacyDir.exists()) return 0;
  await newDir.create(recursive: true);
  var migrated = 0;
  await for (final FileSystemEntity entity in legacyDir.list()) {
    if (entity is! File) continue;
    final String name = entity.uri.pathSegments.last;
    final File target = File('${newDir.path}/$name');
    try {
      if (!await target.exists()) {
        await entity.copy(target.path);
      }
      await entity.delete();
      migrated++;
    } catch (_) {
      // 单文件迁移失败保留旧文件，不丢图。
    }
  }
  try {
    if (await legacyDir.exists() && await legacyDir.list().isEmpty) {
      await legacyDir.delete();
    }
  } catch (_) {
    // 旧目录残留不影响使用。
  }
  return migrated;
}

/// 把记录 JSON 中旧图片目录路径改写为专属目录路径（迁移后不断链）。
String rewriteLegacyMealImagePaths(String raw) {
  return raw.replaceAll(
    '/${AppConstants.legacyMealImagesDirName}/',
    '/${AppConstants.mealImagesDirName}/',
  );
}

/// 解析餐食图片文件：原路径不存在且指向旧目录时回退专属目录同名文件
/// （兼容迁移前记录与跨设备同步来的绝对路径）。
File resolveMealImageFile(String path) {
  final File file = File(path);
  if (file.existsSync()) return file;
  final String rewritten = rewriteLegacyMealImagePaths(path);
  if (rewritten != path) return File(rewritten);
  return file;
}
