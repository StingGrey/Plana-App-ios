/// family 对应 pubspec.yaml 的字体族,同时用作存档键和许可文件名。
enum AppFont {
  system(null),
  maiyuan('KNMaiyuan', '荆南麦圆体'),
  childFun('ChildFunSans', '游趣体'),
  kuaiLe('ZCOOLKuaiLe', '站酷快乐体'),
  plumCandy('BlackSugarPlumCandy', '黑糖话梅'),
  openDyslexic('OpenDyslexic'),
  grandstander('Grandstander'),
  itim('Itim'),
  dynaPuff('DynaPuff');

  const AppFont(this.family, [this._label]);

  final String? family;
  final String? _label;
  String? get label => _label ?? family;

  static const chinese = [system, maiyuan, childFun, kuaiLe, plumCandy];
  static const english = [system, openDyslexic, grandstander, itim, dynaPuff];

  static AppFont fromFamily(Object? family, List<AppFont> choices) =>
      choices.firstWhere((f) => f.family == family, orElse: () => system);
}

typedef AppFonts = ({AppFont chinese, AppFont english});
const systemFonts = (chinese: AppFont.system, english: AppFont.system);
