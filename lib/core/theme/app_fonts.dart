/// 完整字库按 family 存档和动态注册。随包样字用另一族名，不能参与正文回退。
enum AppFont {
  system(null),
  maiyuan(
    'KNMaiyuan',
    previewFamily: 'PlanaSample01',
    displayName: '荆南麦圆体',
    bytes: 7996068,
    digest: '94ea78c51086b1ea58c1744784b2335dea2c5ef1c5193b80e02c7d46b8e0283f',
  ),
  childFun(
    'ChildFunSans',
    previewFamily: 'PlanaSample02',
    displayName: '游趣体',
    bytes: 3705204,
    digest: '319db9f9195c1b0b45e0bcd2fe320ecd5f91ed0a489be3bdbea7474e2d3a8b4a',
  ),
  kuaiLe(
    'ZCOOLKuaiLe',
    previewFamily: 'PlanaSample03',
    displayName: '站酷快乐体',
    bytes: 1514968,
    digest: '812a6fc1fe54b6d73a419245c32dfeba8aa33104d5be90d1cf6af082007cb71d',
  ),
  plumCandy(
    'BlackSugarPlumCandy',
    previewFamily: 'PlanaSample04',
    displayName: '黑糖话梅',
    bytes: 21034042,
    digest: '1bb8b16ed335c5dce857c2353adaa9bdece4e522a2c8952001a2524ec17df676',
  ),
  openDyslexic(
    'OpenDyslexic',
    previewFamily: 'PlanaSample05',
    bytes: 41088,
    digest: 'e2da53e6ae0d57455acaecf9151769780f875f17ce0aed72d90a7be3edf98b57',
  ),
  grandstander(
    'Grandstander',
    previewFamily: 'PlanaSample06',
    bytes: 183056,
    digest: 'fbc7d1d934e6aa7842f7e8420cd833eca9eb123d61880075eec68751369e2f13',
  ),
  itim(
    'Itim',
    previewFamily: 'PlanaSample07',
    bytes: 371384,
    digest: '9164d7eb92ca717b53b07193e3445c96782222d24215151b8d2851b576b17645',
  ),
  dynaPuff(
    'DynaPuff',
    previewFamily: 'PlanaSample08',
    bytes: 212600,
    digest: 'c3752fc6dd8aaa46a88637f061a9a4e6ab44c02c5f0afd65528b91ae8ff6f948',
  );

  const AppFont(
    this.family, {
    this.previewFamily,
    String? displayName,
    this.bytes = 0,
    this.digest = '',
  }) : label = displayName ?? family;

  final String? family;
  final String? previewFamily;
  final String? label;
  final int bytes;
  final String digest;

  /// 固定到包含原始字体的提交，避免上游版本变化导致预览或校验不一致。
  Uri get url {
    // Regular 2.001 与 Claude 网页版的字宽一致。旧的 0.990 字距更宽。
    if (this == openDyslexic) {
      return Uri.https(
        'raw.githubusercontent.com',
        '/antijingoist/open-dyslexic/03aa68333abaef14718091a46bff52794b34cf39'
            '/otf/OpenDyslexic-Regular.otf',
      );
    }
    const rev = 'f8df8b9dd9826e293f97237831f35cda919f0c56';
    return Uri.https(
      'raw.githubusercontent.com',
      '/StingGrey/Plana-App-ios/$rev/assets/fonts/$family.ttf',
    );
  }

  static const chinese = [system, maiyuan, childFun, kuaiLe, plumCandy];
  static const english = [system, openDyslexic, grandstander, itim, dynaPuff];

  static AppFont fromFamily(Object? family, List<AppFont> choices) =>
      choices.firstWhere((f) => f.family == family, orElse: () => system);
}

typedef AppFonts = ({AppFont chinese, AppFont english});
const systemFonts = (chinese: AppFont.system, english: AppFont.system);
