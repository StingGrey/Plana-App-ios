// 打码:遮罩格 → 马赛克/纯色/横条的纯像素逻辑。
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:plana_app/features/inpaint/censor_detect.dart';
import 'package:plana_app/features/inpaint/censor_ops.dart';
import 'package:plana_app/features/inpaint/inpaint_ops.dart';

/// 每个像素颜色互不相同的测试图(x/y 直接当通道值),便于断言"哪些动了"。
Uint8List makePng(int w, int h) {
  final im = img.Image(width: w, height: h, numChannels: 3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      im.setPixelRgb(x, y, x * 4 % 256, y * 4 % 256, (x + y) * 2 % 256);
    }
  }
  return Uint8List.fromList(img.encodePng(im));
}

/// 涂一格(格坐标)。
MaskGrid gridWith(int w, int h, List<(int, int)> cells) {
  final g = MaskGrid(w, h);
  for (final (gx, gy) in cells) {
    g.cells[gy * g.gw + gx] = 1;
  }
  return g;
}

img.Image decode(Uint8List b) => img.decodeImage(b)!;

(int, int, int) px(img.Image im, int x, int y) {
  final p = im.getPixel(x, y);
  return (p.r.toInt(), p.g.toInt(), p.b.toInt());
}

void main() {
  group('马赛克', () {
    test('涂抹格填所在块的均值,块内其余格不动', () {
      const w = 32, h = 32;
      final src = makePng(w, h);
      // block = 2 格 = 16px。涂 (0,0) 一格,它属于 16×16 的块。
      final out = decode(
        censorPngSync((
          png: src,
          mask: gridWith(w, h, [(0, 0)]).encode(),
          style: CensorStyle.mosaic,
          block: 2,
          color: kCensorColorDefault,
        )),
      );
      final ref = decode(src);

      // 期望值 = 16×16 块的均值
      var r = 0, g = 0, b = 0;
      for (var y = 0; y < 16; y++) {
        for (var x = 0; x < 16; x++) {
          final p = px(ref, x, y);
          r += p.$1;
          g += p.$2;
          b += p.$3;
        }
      }
      final want = (r ~/ 256, g ~/ 256, b ~/ 256);

      // 涂的那一格 8×8 全是均值
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          expect(px(out, x, y), want, reason: '($x,$y) 应被抹平');
        }
      }
      // 同一块里没涂的格(8..15)原样
      for (var y = 8; y < 16; y++) {
        for (var x = 8; x < 16; x++) {
          expect(px(out, x, y), px(ref, x, y), reason: '($x,$y) 未涂不该动');
        }
      }
    });

    test('遮罩外一个像素都不动', () {
      const w = 64, h = 64;
      final src = makePng(w, h);
      final out = decode(
        censorPngSync((
          png: src,
          mask: gridWith(w, h, [(2, 2)]).encode(),
          style: CensorStyle.mosaic,
          block: 3,
          color: kCensorColorDefault,
        )),
      );
      final ref = decode(src);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final inCell = x >= 16 && x < 24 && y >= 16 && y < 24;
          if (!inCell) {
            expect(px(out, x, y), px(ref, x, y), reason: '($x,$y) 在遮罩外');
          }
        }
      }
    });

    test('块大小越大抹得越平:相邻两格取到同一块均值', () {
      const w = 32, h = 32;
      final src = makePng(w, h);
      // block = 4 格 = 32px = 整图一块 → 所有涂抹格颜色相同
      final out = decode(
        censorPngSync((
          png: src,
          mask: gridWith(w, h, [(0, 0), (3, 3)]).encode(),
          style: CensorStyle.mosaic,
          block: 4,
          color: kCensorColorDefault,
        )),
      );
      expect(px(out, 0, 0), px(out, 24, 24));
    });
  });

  group('纯色', () {
    test('涂抹格盖成不透明黑', () {
      const w = 32, h = 32;
      final src = makePng(w, h);
      final out = decode(
        censorPngSync((
          png: src,
          mask: gridWith(w, h, [(1, 1)]).encode(),
          style: CensorStyle.solid,
          block: 4,
          color: kCensorColorDefault,
        )),
      );
      final p = out.getPixel(12, 12);
      expect(
        (p.r.toInt(), p.g.toInt(), p.b.toInt(), p.a.toInt()),
        (0, 0, 0, 255),
      );
      // 边界外不动
      expect(px(out, 7, 7), px(decode(src), 7, 7));
    });

    test('用指定颜色填,alpha 一律丢弃', () {
      const w = 32, h = 32;
      final src = makePng(w, h);
      final out = decode(
        censorPngSync((
          png: src,
          mask: gridWith(w, h, [(1, 1)]).encode(),
          style: CensorStyle.solid,
          block: 4,
          // 半透明白:alpha 该被忽略,填成不透明白
          color: 0x40FFFFFF,
        )),
      );
      final p = out.getPixel(12, 12);
      expect(
        (p.r.toInt(), p.g.toInt(), p.b.toInt(), p.a.toInt()),
        (255, 255, 255, 255),
      );
    });

    test('预设色都有中文名,非预设回落十六进制', () {
      for (final (c, name) in [
        (0xFF000000, '黑'),
        (0xFF444444, '深灰'),
        (0xFFBBBBBB, '浅灰'),
        (0xFFFFFFFF, '白'),
      ]) {
        expect(kCensorColors, contains(c));
        expect(censorColorLabel(c), name);
      }
      expect(censorColorLabel(0xFF123456), '#123456');
    });
  });

  group('横条', () {
    test('粗细独立于间隔,预览和 PNG 按相同的像素行覆盖', () async {
      const w = 640, h = 83;
      final grid = gridWith(w, h, [for (var y = 1; y <= 10; y++) (1, y)]);
      final src = makePng(w, h);
      final ref = decode(src);
      for (final (thickness, gap) in [(1, null), (4, 9), (12, 9), (32, 1)]) {
        final rects = censorStripeRects(grid, thickness: thickness, gap: gap);
        final out = decode(
          await censorPng(
            src,
            grid.encode(),
            style: CensorStyle.stripes,
            block: 2,
            stripeThickness: thickness,
            stripeGap: gap,
          ),
        );
        // 长边 640 px 的默认间隔是 3 px,手调粗细后仍然保留。
        for (var y = 0; y < h; y++) {
          final covered =
              y >= 8 && (y - 8) % (thickness + (gap ?? 3)) < thickness;
          expect(rects.any((r) => r.top <= y && y < r.bottom), covered);
          expect(
            px(out, 10, y),
            covered ? (0, 0, 0) : px(ref, 10, y),
            reason: '粗细 $thickness px, 间隔 $gap, 第 $y 行',
          );
        }
      }
    });

    test('间隔按原图像素调节,条宽不变,跨格和独立小框都从第一条开始画', () async {
      const w = 640, h = 96;
      final grid = gridWith(w, h, [
        for (var y = 1; y < 11; y++) (1, y),
        (2, 4), // 右侧补涂继承左侧的横条位置
        (5, 3), // 同行另一个小框
      ]);
      final src = makePng(w, h);
      final ref = decode(src);
      for (final gap in [1, 7, 32]) {
        final out = decode(
          await censorPng(
            src,
            grid.encode(),
            style: CensorStyle.stripes,
            block: 1,
            stripeGap: gap,
          ),
        );
        for (var y = 8; y < 88; y++) {
          final covered = (y - 8) % (5 + gap) < 5;
          for (final x in [8, if (y >= 32 && y < 40) 16]) {
            expect(
              px(out, x, y),
              covered ? (0, 0, 0) : px(ref, x, y),
              reason: '间隔 $gap px, ($x,$y)',
            );
          }
        }
        expect(px(out, 40, 24), (0, 0, 0));
        expect(px(out, 40, 29), px(ref, 40, 29));
      }
    });

    test('自动框和补涂按原图对齐,条间、擦除处和遮罩外保留原像素', () async {
      const w = 640, h = 37;
      final grid = MaskGrid(w, h);
      paintBoxes(
        grid,
        const [
          CensorBox(
            x0: 8,
            y0: 8,
            x1: 40,
            y1: 37,
            cls: CensorClass.nippleF,
            score: 1,
          ),
        ],
        expandRatio: const {CensorClass.nippleF: 0},
      );
      grid.paintDot(20, 20, 8, erase: true);
      grid.paintDot(638, 36, 8);
      final mask = grid.encode();
      final preview = censorStripeRects(grid);
      expect(grid.encode(), mask, reason: '切换样式不改变遮罩');
      final src = makePng(w, h);
      final out = decode(
        await censorPng(
          src,
          mask,
          style: CensorStyle.stripes,
          block: 3,
          color: 0x40FFFFFF,
        ),
      );
      final ref = decode(src);
      // 长边 640px,每 8px 里 5px 横条、3px 原图。底边只有 5px。
      for (var y = 0; y < h; y++) {
        for (final x in [7, 8, 15, 16, 23, 24, 39, 40, 631, 632, 639]) {
          final erased = x >= 16 && x < 24 && y >= 16 && y < 24;
          final inBox = x >= 8 && x < 40 && y >= 8 && !erased;
          final painted = x >= 632 && y >= 32;
          final covered = (inBox || painted) && y % 8 < 5;
          expect(
            px(out, x, y),
            covered ? (255, 255, 255) : px(ref, x, y),
            reason: '导出 ($x,$y)',
          );
          expect(
            preview.any(
              (r) => r.left <= x && x < r.right && r.top <= y && y < r.bottom,
            ),
            covered,
            reason: '预览 ($x,$y)',
          );
        }
      }
    });

    test('跨格的横条保持连续,压到透明像素上也不透底,间隙保留透明度', () {
      const w = 1280, h = 24;
      final im = img.Image(width: w, height: h, numChannels: 4);
      im.clear(img.ColorRgba8(12, 34, 56, 78));
      final out = decode(
        censorPngSync((
          png: img.encodePng(im),
          mask: gridWith(w, h, [(0, 0), (0, 1), (0, 2)]).encode(),
          style: CensorStyle.stripes,
          block: 4,
          color: 0x00444444,
        )),
      );
      for (var y = 0; y < h; y++) {
        final p = out.getPixel(0, y);
        expect((
          p.r,
          p.g,
          p.b,
          p.a,
        ), y >= 10 && y < 16 ? (12, 34, 56, 78) : (68, 68, 68, 255));
      }
    });

    test('小图单格也有多条,索引图保留间隙里的调色板颜色', () {
      final im = img.Image(width: 8, height: 8, withPalette: true);
      im.palette!.setRgb(0, 11, 22, 33);
      final out = decode(
        censorPngSync((
          png: img.encodePng(im),
          mask: gridWith(8, 8, [(0, 0)]).encode(),
          style: CensorStyle.stripes,
          block: 1,
          color: kCensorColorDefault,
        )),
      );
      expect(px(out, 0, 0), (0, 0, 0));
      expect(px(out, 0, 3), (11, 22, 33));
      expect(px(out, 0, 4), (0, 0, 0));
    });
  });

  group('兜底', () {
    test('遮罩尺寸与图不符 → 原样返回,不乱盖', () {
      final src = makePng(32, 32);
      final wrong = gridWith(64, 64, [(0, 0)]).encode();
      expect(
        censorPngSync((
          png: src,
          mask: wrong,
          style: CensorStyle.mosaic,
          block: 2,
          color: kCensorColorDefault,
        )),
        same(src),
        reason: '尺寸对不上应原字节返回',
      );
    });

    test('空遮罩 → 像素不变', () {
      const w = 32, h = 32;
      final src = makePng(w, h);
      final out = decode(
        censorPngSync((
          png: src,
          mask: MaskGrid(w, h).encode(),
          style: CensorStyle.mosaic,
          block: 2,
          color: kCensorColorDefault,
        )),
      );
      final ref = decode(src);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          expect(px(out, x, y), px(ref, x, y));
        }
      }
    });

    test('块大小越界被夹回合法档', () {
      const w = 32, h = 32;
      final src = makePng(w, h);
      final mask = gridWith(w, h, [(0, 0)]).encode();
      // 0 格会让 bpx=0 除零;负数同理。夹回 kCensorBlockMin 后应正常出图。
      expect(
        () => censorPngSync((
          png: src,
          mask: mask,
          style: CensorStyle.mosaic,
          block: 0,
          color: kCensorColorDefault,
        )),
        returnsNormally,
      );
      expect(
        () => censorPngSync((
          png: src,
          mask: mask,
          style: CensorStyle.mosaic,
          block: 9999,
          color: kCensorColorDefault,
        )),
        returnsNormally,
      );
    });
  });

  group('默认块大小', () {
    test('按长边缩放,不写死像素', () {
      // 长边 /40/8 四舍五入:1216 → 3.8 → 4 格(32px)
      expect(defaultCensorBlock(832, 1216), 4);
      // 小图不至于糊成一块
      expect(defaultCensorBlock(256, 256), 2);
      // 大图也不无限增长
      expect(
        defaultCensorBlock(4096, 4096),
        lessThanOrEqualTo(kCensorBlockMax),
      );
    });

    test('结果永远落在合法档内', () {
      for (final s in [64, 512, 1024, 2048, 8192]) {
        final b = defaultCensorBlock(s, s);
        expect(b, inInclusiveRange(kCensorBlockMin, kCensorBlockMax));
      }
    });
  });
}
