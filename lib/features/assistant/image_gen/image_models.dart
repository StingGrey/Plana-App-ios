/// 已配置的自定义接口中可用的图像模型。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent_model.dart';
import '../custom_endpoint.dart';
import '../domain/image_gen.dart';

class ImageModelChoice {
  const ImageModelChoice({
    required this.key,
    required this.name,
    required this.model,
    required this.endpoint,
    this.sizes = const [],
    this.aspects = const [],
  });

  final String key;
  final String name;
  final String model;
  final CustomEndpoint endpoint;

  /// 能选的分辨率档 / 比例;不在里面的按「自动」发。
  final List<String> sizes;
  final List<String> aspects;
}

List<ImageModelChoice> imageModelChoices(List<CustomEndpoint> endpoints) => [
  for (final e in endpoints)
    if (e.canDraw)
      for (final m in e.imageModels)
        ImageModelChoice(
          key: customModelKey(e.id, m),
          name: m,
          model: m,
          endpoint: e,
          // OpenAI 的 Images 接口只有方 / 竖 / 横三档尺寸;Gemini(含 Vertex)分辨率、
          // 比例都能给
          sizes: e.speaksGemini ? kImageSizes : const [],
          aspects: e.speaksGemini ? kImageAspects : const ['1:1', '2:3', '3:2'],
        ),
];

/// [key] 对应的那个,不在了或用不了为 null。
ImageModelChoice? imageModelOf(List<ImageModelChoice> all, String? key) {
  for (final c in all) {
    if (c.key == key) return c;
  }
  return null;
}

final imageModelChoicesProvider = Provider<List<ImageModelChoice>>(
  (ref) =>
      imageModelChoices(ref.watch(customEndpointsProvider).value ?? const []),
);

/// 选着的图像模型;选的不是图像模型、或者它现在用不了为 null。
final assistantImageModelProvider = Provider<ImageModelChoice?>((ref) {
  final key = imageChoiceKeyOf(
    ref.watch(assistantModelPrefProvider).value ?? '',
  );
  return key == null
      ? null
      : imageModelOf(ref.watch(imageModelChoicesProvider), key);
});
