import 'package:flutter_test/flutter_test.dart';
import 'package:plana_app/features/import/image_metadata.dart';
import 'package:plana_app/features/import/import_category.dart';

ImageMetadata _meta(String source, ImageSourceType type) => ImageMetadata(
  source: source,
  sourceType: type,
  prompt: 'x',
  negativePrompt: '',
  width: 1024,
  height: 1536,
  seed: '1',
);

final _naiImg = _meta('NovelAI V4.5', ImageSourceType.novelai);
final _animaImg = _meta('anima-turbo-v1.0', ImageSourceType.comfyui);
final _kreaImg = _meta('krea2_raw_fp8_scaled', ImageSourceType.comfyui);
final _thirdPartyImg = _meta('someRandomModel_v3', ImageSourceType.comfyui);
final _sdImg = _meta('SD XL', ImageSourceType.stableDiffusion);

void main() {
  test('ComfyUI 图靠 UNET 文件名分 anima / krea', () {
    expect(kreaModelFromSource('krea2_turbo_fp8_scaled'), 'Krea 2 Turbo');
    expect(kreaModelFromSource('krea2_raw_fp8_scaled'), 'Krea 2 Raw');
    // 不带 krea2 前缀的一律不是 k2(别被 sd_xl_base 这类名字骗了)
    expect(kreaModelFromSource('anima-turbo-v1.0'), isNull);
    expect(importedModelName(_kreaImg), 'Krea 2 Raw');
    expect(importedModelName(_animaImg), 'Anima Turbo');
    expect(importedModelName(_thirdPartyImg), isNull);
    expect(importedModelName(_naiImg), isNull);
    expect(importedModelName(_sdImg), isNull);
  });

  test('anima 四档都能从 UNET 文件名认回来', () {
    expect(animaModelFromSource('anima-turbo-v1.0'), 'Anima Turbo');
    expect(animaModelFromSource('anima-aesthetic-v1.1'), 'Anima Aesthetic');
    expect(animaModelFromSource('anima-aesthetic-v1.0b'), 'Anima Aesthetic');
    expect(animaModelFromSource('anima-base-v1.0'), 'Anima Base');
    // 社区版文件名不带用途词、带版本号,命名规律和官方三档不同
    expect(animaModelFromSource('Anima-2.9B-preview-v1'), 'Anima 2.9B Beta');
    expect(animaModelFromSource('sd_xl_base_1.0'), isNull);
  });
}
