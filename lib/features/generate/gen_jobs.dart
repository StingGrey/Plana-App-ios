/// 生成任务池的数据模型 —— 「一次一张」放开成「同时 N 条」之后,原先那份全局
/// `GenStatus` 就不够用了:进度、预览、排队位次都得一任务一份,否则后提交的会
/// 把前一条的进度整个盖掉(web 侧 2026-08-12 踩的正是这个坑)。
///
/// 画布跟随哪条由 [GenPool.selectedId] 决定;它为 null 表示画布看的是成图/历史图。
library;

import 'dart:typed_data';
import '../gallery/albums/album_models.dart';

/// 任务类型。重绘与普通出图并行不冲突,但**重绘之间仍是一次一条** ——
/// 回贴信息(裁切框/原图)是随会话共享的,两条同时跑会串。
/// [upscale] 是图库超分:NAI 那条预览是源图、只有阶段文案;本地那条按块报进度,
/// 预览随块变清晰。
enum GenJobKind { normal, inpaint, upscale }

enum GenJobStage {
  /// 本地等位:池子满了,还没轮到它提交。
  waiting,

  /// 拼载荷中(vibe 编码、参考图缩放),纯本地耗时。
  preparing,

  /// 正在出图,[GenJob.step] / [GenJob.total] 此时才有意义。
  running,

  /// 已收到终图，正在保存及归类；保留画布预览直到历史可以接管。
  saving,
}

/// 一条在跑(或等着跑)的生成任务。
class GenJob {
  const GenJob({
    required this.id,
    required this.kind,
    required this.stage,
    required this.width,
    required this.height,
    required this.seq,
    this.step = 0,
    this.total = 0,
    this.prepPct = -1,
    this.preview,
    this.note,
    this.pasteUnder,
    this.pasteAt,
    this.pasteSize,
    this.galleryTarget = const GallerySaveTarget.all(),
  });

  final String id;
  final GallerySaveTarget galleryTarget;
  final GenJobKind kind;
  final GenJobStage stage;

  /// 目标尺寸。占位卡按它摆比例,免得出图前后跳一下。
  final int width;
  final int height;

  /// 提交序号,越大越新。列表按它倒序展示(新的在最前,与图库一致)。
  final int seq;

  /// 局部重绘的**预览底**:整张原图,以及流帧该盖回去的位置(原图坐标)。
  ///
  /// 局部重绘发出去的只是那块裁切区,所以流帧本身是一小张。不贴回原位的话,
  /// 画布上会先显示一张小图、出图入库那一刻再啪地换成整图 —— 而入库结果本来
  /// 就是贴回去的。两个都为空 = 整图生成,流帧直接就是全貌。
  final Uint8List? pasteUnder;
  final ({int x, int y, int w, int h})? pasteAt;

  /// [pasteUnder] 那张原图的尺寸,与它同时有或同时没有。
  final ({int w, int h})? pasteSize;

  final int step;
  final int total;

  /// 模型下载进度 0..100，-1 表示未知。
  final int prepPct;

  /// 最新一帧逐步预览。
  final Uint8List? preview;

  /// 非进度类状态文案，如限流重试倒计时。
  final String? note;

  /// 真的在逐步出图。读数只有这时候才有意义 —— 准备阶段和收尾阶段都不是。
  bool get sampling => total > 0 && step > 0;

  /// 0..1;null → 走不确定进度。
  double? get progress => sampling
      ? (step / total).clamp(0.0, 1.0)
      : (prepPct >= 0 ? (prepPct / 100).clamp(0.0, 1.0) : null);

  bool get isRunning => stage == GenJobStage.running;

  /// [clearPaste]:预览已经是贴回后的整图,不再垫原图。
  GenJob copyWith({
    GenJobStage? stage,
    int? width,
    int? height,
    int? step,
    int? total,
    int? prepPct,
    Uint8List? preview,
    String? note,
    bool clearNote = false,
    bool clearPaste = false,
  }) => GenJob(
    id: id,
    galleryTarget: galleryTarget,
    kind: kind,
    stage: stage ?? this.stage,
    width: width ?? this.width,
    height: height ?? this.height,
    seq: seq,
    step: step ?? this.step,
    total: total ?? this.total,
    prepPct: prepPct ?? this.prepPct,
    preview: preview ?? this.preview,
    pasteUnder: clearPaste ? null : pasteUnder,
    pasteAt: clearPaste ? null : pasteAt,
    pasteSize: clearPaste ? null : pasteSize,
    note: clearNote ? null : (note ?? this.note),
  );
}

/// 任务池。
///
/// [error] 是池级而非任务级的:任务一失败就从 [jobs] 里摘掉,错误交给创作页那条
/// 统一的错误提示显示(与并行前的行为一致,只是"最近一次失败"可能来自任何一条)。
/// 哨兵 `no-token` 仍表示未设置令牌,引导去「我的」页。
class GenPool {
  const GenPool({this.jobs = const [], this.selectedId, this.error});

  final List<GenJob> jobs;

  /// 画布正在跟随的任务;null = 看成图/历史图。
  final String? selectedId;

  final String? error;

  bool get noToken => error == 'no-token';

  /// 有任务在池子里(等位的也算 —— 用户点了按钮就该看见东西在转)。
  bool get busy => jobs.isNotEmpty;

  /// 画布跟随的那条;选中项已经跑完(或压根没选)时为 null。
  GenJob? get selected {
    if (selectedId == null) return null;
    for (final j in jobs) {
      if (j.id == selectedId) return j;
    }
    return null;
  }

  /// 展示顺序:新提交的在最前,与图库缩略图一致。
  List<GenJob> get newestFirst =>
      [...jobs]..sort((a, b) => b.seq.compareTo(a.seq));

  GenPool copyWith({
    List<GenJob>? jobs,
    String? selectedId,
    bool clearSelected = false,
    String? error,
    bool clearError = false,
  }) => GenPool(
    jobs: jobs ?? this.jobs,
    selectedId: clearSelected ? null : (selectedId ?? this.selectedId),
    error: clearError ? null : (error ?? this.error),
  );
}
