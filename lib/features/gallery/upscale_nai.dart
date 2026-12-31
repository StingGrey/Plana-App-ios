import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/net/gen_abort.dart';
import '../../core/net/nai_client.dart';
import '../../core/net/nai_gate.dart';
import '../../core/store/app_stores.dart';
import 'upscale_model.dart';
import '../../l10n/l10n.dart';

/// NAI 官方超分。
///
/// 只有 V5 扩散超分这一条线(image 子域,固定 ×2、输入尺寸无白名单、按源图
/// 1–4 点)。传统 4× 超分(api 子域、只收三种固定尺寸)官方已下线,2026-08-31
/// 从本 app 摘掉。
///
/// 输入原图 PNG + 尺寸;返回 (超分 PNG, 结果宽高)。
/// 远程一次性调用无逐步进度 —— 只经 [onStage] 报阶段。
Future<({Uint8List png, int width, int height})> upscaleNai(
  Ref ref,
  Uint8List srcPng, {
  required int width,
  required int height,
  void Function(String stage)? onStage,
  GenAbort? abort,
}) async {
  onStage?.call(l10nNow.encodingImage);
  final b64 = base64Encode(srcPng);
  onStage?.call(l10nNow.uploadingNai);
  // 占一个直连槽再打:超分和生成花的是同一个账号、撞的是同一个限流桶。
  // 不占的话「生成中顺手点一次超分」必 429(NAI 同 Key 不许并发)。
  //
  // paid:超分一定扣点(按源图像素 1–4 点),所以没勾「参与点数生成」的 Key
  // 不参与 —— 白嫖号的点数不该被超分悄悄花掉。用哪把由闸门定。
  // 打哪台机器跟着闸门给的那把 Key 走(第三方的 key 只在它自己那台上有效)。
  final out = await ref.read(naiGateProvider).run(paid: true, abort: abort, (
    token,
    base,
  ) {
    if (token == null || token.isEmpty) {
      throw Exception(l10nNow.noPaidToken);
    }
    return ref
        .read(naiClientProvider(base))
        .upscaleV5(token: token, imageBase64: b64, abort: abort);
  });
  onStage?.call(l10nNow.receivingResult);
  // 本机记账，按源图像素查表。
  try {
    final pts = naiV5UpscalePrice(width, height) ?? 4;
    ref.read(appStoresProvider).ledger.recordOp('upscale', pts);
  } catch (_) {}

  final size = naiV5UpscaleTargetSize(width, height);
  return (png: out, width: size.w, height: size.h);
}
