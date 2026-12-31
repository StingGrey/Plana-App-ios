/// 各项占总和的整数百分比,合计恰为 100(最大余数法,与 web `sharePercents` 一致)。
/// 总和不大于 0 时全为 0。
List<int> sharePercents(List<int> amounts) {
  final total = amounts.fold(0, (s, a) => s + a);
  if (total <= 0) return [for (final _ in amounts) 0];
  final raw = [for (final a in amounts) a * 100 / total];
  final out = [for (final r in raw) r.floor()];
  // 余数一样时靠前的先补
  final order = List.generate(amounts.length, (i) => i)
    ..sort((a, b) {
      final c = (raw[b] - out[b]).compareTo(raw[a] - out[a]);
      return c != 0 ? c : a - b;
    });
  final missing = 100 - out.fold(0, (s, p) => s + p);
  for (var k = 0; k < missing; k++) {
    out[order[k]]++;
  }
  return out;
}

/// 千分位(App 无 intl 依赖,手搓)。
String fmtInt(num v) {
  final s = v.round().abs().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return v < 0 ? '-$b' : b.toString();
}
