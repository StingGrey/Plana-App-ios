import 'image_metadata.dart';

/// 识别导入图片的来源，仅用于提示用户哪些参数无法转换。
String? importedModelName(ImageMetadata meta) {
  if (meta.sourceType != ImageSourceType.comfyui) return null;
  return kreaModelFromSource(meta.source) ?? animaModelFromSource(meta.source);
}

/// ComfyUI 图的模型文件名 → Anima 档位展示名。
/// 前缀严格匹配,避免 `sd_xl_base_1.0` 被当成 base 档。
String? animaModelFromSource(String? source) {
  if (source == null) return null;
  final s = source.toLowerCase();
  if (s.startsWith('anima-turbo')) return 'Anima Turbo';
  if (s.startsWith('anima-aesthetic')) return 'Anima Aesthetic';
  if (s.startsWith('anima-base')) return 'Anima Base';
  // 社区层扩展版的权重文件叫 Anima-2.9B-preview-v1.safetensors,
  // 命名规律和官方三档不一样(带版本号不带用途词),单列一条
  if (s.startsWith('anima-2.9b')) return 'Anima 2.9B Beta';
  return null;
}

String? kreaModelFromSource(String? source) {
  if (source == null) return null;
  final s = source.toLowerCase();
  if (!s.startsWith('krea2')) return null;
  return s.contains('turbo') ? 'Krea 2 Turbo' : 'Krea 2 Raw';
}
