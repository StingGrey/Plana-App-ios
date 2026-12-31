import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/token_store.dart';
import 'nai_client.dart';

/// 主账号的订阅、Anlas 余额与 NAI 5 额度。账号或接口变化时重新查询。
final anlasProvider = AsyncNotifierProvider<AnlasNotifier, NaiSubscription?>(
  AnlasNotifier.new,
);

class AnlasNotifier extends AsyncNotifier<NaiSubscription?> {
  var _gen = 0;

  @override
  Future<NaiSubscription?> build() async {
    ++_gen;
    // await 依赖(而非取 .value):懒加载 storage 首读期间 .value 是 null,
    // 会先空跑一轮返回 null、再等重建,首帧点数/Opus 状态平白慢一拍。
    final key = await ref.watch(primaryNaiKeyProvider.future);
    if (key == null || key.token.isEmpty) return null;
    try {
      // watch:换了主账号、或它打的机器变了,客户端跟着换,这里重查一次
      // (读到的是另一台机器上的账户读数,留着旧数就是错数)。
      return await ref
          .watch(naiClientProvider(key.endpoint))
          .subscription(key.token);
    } catch (_) {
      return null;
    }
  }

  /// 主动刷新(顶栏点按 / 生成后):**静默**拉新,成功才替换。
  /// 不置 loading——那会让所有消费端瞬间丢值:点数闪没、isOpus 丢失导致
  /// 免费图的费用胶囊闪现 20 Anlas 再变回免费。
  /// 例外是手里本来就没数:没有值可丢,置 loading 顶栏那格才转得起来。
  Future<void> refresh() async {
    final gen = ++_gen;
    final blank = state.asData?.value == null && !state.isLoading;
    try {
      final key = await ref.read(primaryNaiKeyProvider.future);
      if (key == null || key.token.isEmpty || gen != _gen) return;
      if (blank) state = const AsyncLoading();
      final next = await ref
          .read(naiClientProvider(key.endpoint))
          .subscription(key.token);
      if (gen != _gen) return;
      final curKey = ref.read(primaryNaiKeyProvider).asData?.value;
      if (curKey?.id != key.id || curKey?.endpoint != key.endpoint) return;
      state = AsyncData(next);
    } catch (_) {
      // 拉失败保留旧值(旧行为会把显示清掉,更糟);本来就没数的退回「没数」,
      // 不然顶栏那格会一直转下去。
      if (gen == _gen && blank) state = const AsyncData(null);
    }
  }
}

/// V5 的免费尺寸**现在还免不免**:true = 额度已见底,免费尺寸转按 Anlas 计价。
///
/// V5 的免费尺寸图吃的是 Opus 充电式额度([NaiUsage]),额度见底后 NAI **不报错**,
/// 而是安静地改用 Anlas 计费 —— 界面上那个「免费」得跟着变回真实点数,不然用户
/// 是在不知情的状态下花钱,而且下一眼看到的是余额莫名其妙少了一截。
final v5ChargedProvider = Provider<bool>((ref) {
  final usage = ref.watch(anlasProvider).asData?.value?.usage;
  return usage != null && usage.isNegative;
});
