import 'dart:async';

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ui/app_modals.dart';

import '../../core/theme/app_skin.dart';
import '../../core/theme/app_theme.dart';
import '../../core/ui/fast_scroll_handle.dart';
import '../../core/ui/scroll_memory.dart';
import '../../core/ui/selection_bar.dart';
import '../../core/util/document_save.dart';

import '../../core/util/image_pick.dart';
import '../generate/generate_state.dart';
import '../generate/models.dart' show CharRefItem, VibeItem;
import '../generate/nai_request.dart' show naiModelId;
import '../generate/vibe_cache.dart' show vibeCacheProvider;

import '../generate/widgets/common.dart' show confirmDialog, hintSnack;
import 'naiv4vibe_codec.dart' show kModelToEncodingKey;
import 'vibe_detail_sheet.dart';
import 'vibe_import.dart' show ingestVibeFiles;
import 'vibe_library.dart';
import '../../core/util/haptics.dart';
import '../../l10n/l10n.dart';
import '../generate/display_names.dart';
import '../../core/ui/expressive/loading_indicator.dart';
import '../../core/ui/expressive/empty_art.dart';

// 状态圆点:压在缩略图上,不能跟种子色走 —— 单一来源见 [FixedSemantic]
const _dotOk = FixedSemantic.ok; // 当前模型可用
const _dotWarn = FixedSemantic.warn; // 缺当前模型编码,不可用

// 保留标签「收藏」:固定显示在「全部」右侧、不可在管理里删除,按含此标签的条目筛选。
const _kFavTag = '收藏';

/// 顶部各行统一的左右边距;行尾若是 IconButton,用 [_kIconEdge]
/// (减去按钮 8px 内衬)让图标视觉边与其他行对齐。
const _kEdge = 14.0;
const _kIconEdge = 6.0;

/// 管理本机 Vibe，支持标签筛选、导入导出与多选添加。
class VibeLibraryPage extends ConsumerStatefulWidget {
  const VibeLibraryPage({super.key});

  @override
  ConsumerState<VibeLibraryPage> createState() => _VibeLibraryPageState();
}

class _VibeLibraryPageState extends ConsumerState<VibeLibraryPage> {
  String _search = '';
  String? _tagFilter; // null = 全部
  bool _busy = false;

  // 本页是 push 出来的路由,弹回即销毁(路由自带的 PageStorage 桶也随之作废),
  // 所以滚动位置记到进程级的 ScrollMemory 里,重进本页才落得回原处。
  final _localScroll = MemoScrollController('vibe.local');

  /// 进入页面时的 vibe 快照(返回 = 放弃本次全部增删,还原它)。
  /// 点卡即时加入生成面板,没有「攒到最后才生效」的缓冲,反悔只能靠这份底片。
  late final List<VibeItem> _snapshot;

  /// 加入 Vibe 会因互斥停用角色参考,快照一并存,还原时连同恢复 ——
  /// 只还 vibe 的话角色参考还停着,等于还了半截。
  late final List<CharRefItem> _charRefsSnapshot;

  @override
  void initState() {
    super.initState();
    _snapshot = List.of(ref.read(generateProvider).vibes);
    _charRefsSnapshot = List.of(ref.read(generateProvider).charRefs);
  }

  @override
  void dispose() {
    _localScroll.dispose();
    super.dispose();
  }

  VibeLibrary get _lib => ref.read(vibeLibraryProvider.notifier);

  String get _modelKey =>
      kModelToEncodingKey[naiModelId(
        ref.read(generateProvider).params.model,
      )] ??
      '';

  // ---- 勾选语义:已加入生成面板 ----

  String? _activeItemId(VibeEntry e) {
    for (final v in ref.read(generateProvider).vibes) {
      if (v.sourceId == e.id ||
          (v.imageHash != null && v.imageHash == e.imageHash)) {
        return v.id;
      }
    }
    return null;
  }

  bool _compatible(VibeEntry e) =>
      e.hasImage || e.supportedModels.contains(_modelKey);

  /// 图字节哈希 → 缓存里已有的模型键。每次 build 建一次(见 [build])。
  Map<String, Set<String>> _cachedEnc = const {};

  /// 条目实际有的编码 = 索引里文件自带的 ∪ 缓存里后来编出来的。
  ///
  /// `supportedModels` 是**导入那一刻**文件 encodings 的快照,之后生成时新编出
  /// 来的编码只进内容寻址缓存、不回填索引(编码的唯一真相在缓存,见
  /// vibe_cache.dart)。只看索引就会把「用过之后才编出来的」显示成未编码 ——
  /// 而详情页是合并了缓存的,于是外面写未编码、点进去写已编码。
  List<String> _encModelsOf(VibeEntry e) {
    final hash = e.imageHash;
    final cached = hash == null ? null : _cachedEnc[hash];
    if (cached == null || cached.isEmpty) return e.supportedModels;
    return {...e.supportedModels, ...cached}.toList()..sort();
  }

  final Set<String> _addingVibes = <String>{};

  Future<void> _toggle(VibeEntry e) async {
    if (_addingVibes.contains(e.id)) return;
    final activeId = _activeItemId(e);
    if (activeId != null) {
      ref.read(generateProvider.notifier).removeVibe(activeId);
      setState(() {});
      return;
    }
    if (!_compatible(e)) {
      hintSnack(
        context,
        context.l10n.vibeNoEncodingForModel,
        icon: Icons.info_outline,
      );
      return;
    }
    await _addEntryToGenerate(e);
  }

  /// 把库条目添加到生成面板。
  Future<void> _addEntryToGenerate(VibeEntry e) async {
    if (!_addingVibes.add(e.id)) return;
    try {
      final data = await _lib.loadForGenerate(e);
      if (!mounted) return;
      if (_activeItemId(e) != null) return;
      if (data == null) {
        hintSnack(
          context,
          context.l10n.cantReadVibe,
          icon: Icons.error_outline,
        );
        return;
      }
      Haptics.selection();
      final hadCharRefs = ref.read(generateProvider).enabledCharRefs > 0;
      ref
          .read(generateProvider.notifier)
          .addVibe(
            image: data.image,
            name: e.name,
            imageHash: data.imageHash,
            strength: e.defaultStrength ?? 0.6,
            infoExtracted: data.image != null
                ? (e.defaultInfoExtracted ?? 1.0)
                : data.fixedInfoExtracted,
            encodedByModel: data.encodedByModel,
            sourceId: e.id,
          );
      if (hadCharRefs) {
        hintSnack(
          context,
          context.l10n.refMutexCharRefPaused,
          icon: Icons.swap_horiz,
        );
      }
      setState(() {});
    } finally {
      _addingVibes.remove(e.id);
    }
  }

  // ---- 导入(右上角) ----

  Future<void> _importImages() async {
    final picked = await pickImagesOrFiles(context, max: 30);
    if (picked.isEmpty || !mounted) return;
    // 从系统 Files 选的,一律按文件分流(vibe 文件也放行);照片选择器返回的
    // 则直接按参考图入库。
    if (picked.files.isNotEmpty) return _ingest(picked.files);
    setState(() => _busy = true);
    var n = 0;
    for (final f in picked.images) {
      try {
        await _lib.importImageBytes(f.bytes, f.baseName);
        n++;
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _busy = false);
    hintSnack(
      context,
      context.l10n.refsAdded(n),
      icon: Icons.check_circle_outline,
    );
  }

  Future<void> _importFiles() async {
    // withData: false —— 整包 vibe 可能上百 MB(图是 base64),拿路径流式解析;
    // 图片则按需逐张读字节,不把整批一次性堆在内存里。
    final res = await FilePicker.platform.pickFiles(
      type: FileType.any,
      allowMultiple: true,
    );
    final files = res?.files ?? const <PlatformFile>[];
    if (files.isEmpty || !mounted) return;
    await _ingest(files);
  }

  /// 选中的文件按内容分流入库(vibe 文件 / 图片),完事报一次数。
  Future<void> _ingest(List<PlatformFile> files) async {
    setState(() => _busy = true);
    final got = await ingestVibeFiles(_lib, files);
    if (!mounted) return;
    setState(() => _busy = false);
    final parts = [
      if (got.vibes > 0) context.l10n.ingestVibes(got.vibes),
      if (got.images > 0) context.l10n.ingestImages(got.images),
      if (got.failed > 0) context.l10n.ingestFailed(got.failed),
    ];
    hintSnack(
      context,
      parts.isEmpty
          ? context.l10n.nothingToImport
          : context.l10n.importDone(parts.join(' · ')),
      icon: got.failed > 0 ? Icons.error_outline : Icons.check_circle_outline,
    );
  }

  // ---- 底部批量操作(作用于已勾选 = 已加入生成的库条目,对齐 web) ----

  List<VibeEntry> _checkedEntries(List<VibeEntry> all) => [
    for (final e in all)
      if (_activeItemId(e) != null) e,
  ];

  Future<void> _deleteChecked(List<VibeEntry> checked) async {
    final ok = await confirmDialog(
      context,
      title: context.l10n.deleteVibe,
      message: context.l10n.deleteVibesBody(checked.length),
      confirmLabel: context.l10n.delete,
    );
    if (!ok || !mounted) return;
    for (final e in checked) {
      final activeId = _activeItemId(e);
      if (activeId != null) {
        ref.read(generateProvider.notifier).removeVibe(activeId);
      }
      await _lib.delete(e.id);
    }
    if (mounted) setState(() {});
  }

  Future<void> _exportChecked(List<VibeEntry> checked) async {
    setState(() => _busy = true);
    File? tmp;
    try {
      final name = checked.length == 1
          ? '${checked.first.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}.naiv4vibe'
          : 'vibes_${checked.length}.naiv4vibebundle';
      tmp = await _lib.exportToTempFile(checked);
      final path = await saveFileAs(
        tmp,
        fileName: name,
        mime: 'application/octet-stream',
      );
      if (path != null && mounted) {
        hintSnack(
          context,
          context.l10n.vibesExported(checked.length),
          icon: Icons.check_circle_outline,
        );
      }
    } catch (e) {
      if (mounted) {
        hintSnack(
          context,
          context.l10n.exportFailed('$e'),
          icon: Icons.error_outline,
        );
      }
    } finally {
      try {
        await tmp?.delete();
      } catch (_) {}
      if (mounted) setState(() => _busy = false);
    }
  }

  void _clearActive() {
    final notifier = ref.read(generateProvider.notifier);
    for (final v in [...ref.read(generateProvider).vibes]) {
      notifier.removeVibe(v.id);
    }
    setState(() {});
  }

  /// 返回键的动作:还原进入页面时的快照(放弃本次全部增删,含被互斥停用的
  /// 角色参考),回生成页。「确认选择」走直接 pop,不经这里。
  ///
  /// 只管生成面板的选择 —— 库里删掉/改名/导入的条目是真落盘的,还原不回来。
  void _cancel() {
    ref.read(generateProvider.notifier)
      ..restoreVibes(_snapshot)
      ..restoreCharRefs(_charRefsSnapshot);
    Navigator.of(context).pop();
  }

  /// 相对进入页面时是否有增删(顺序也算)。
  bool _changedFromSnapshot(List<VibeItem> now) {
    if (now.length != _snapshot.length) return true;
    for (var i = 0; i < now.length; i++) {
      if (now[i].id != _snapshot[i].id) return true;
    }
    return false;
  }

  /// 批量给选中(已勾选)条目追加一个标签。
  Future<void> _batchTag(List<VibeEntry> checked) async {
    final ctl = TextEditingController();
    final tag = await showAppDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.batchAddTag),
        content: TextField(
          controller: ctl,
          autofocus: true,
          decoration: InputDecoration(
            isDense: true,
            hintText: context.l10n.tagNameHint,
          ),
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, ctl.text.trim()),
            child: Text(context.l10n.add),
          ),
        ],
      ),
    );
    if (tag == null || tag.isEmpty || !mounted) return;
    await _lib.addTagToAll([for (final e in checked) e.id], tag);
    if (mounted) {
      setState(() {});
      hintSnack(
        context,
        context.l10n.tagAddedToN(
          checked.length,
          vibeTagDisplayName(context.l10n, tag),
        ),
        icon: Icons.check_circle_outline,
      );
    }
  }

  /// 编辑单条 vibe 的标签(现有标签勾选 + 新建),对齐 web 单条「编辑标签」。
  Future<void> _editTags(VibeEntry e) async {
    // 标签池 = 「收藏」保留标签 + 库中全部已知标签(在用 + 新建的空标签)
    final pool = [
      _kFavTag,
      for (final t in _lib.knownTags)
        if (t != _kFavTag) t,
    ];
    final result = await showAppSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) =>
          _TagEditorSheet(name: e.name, pool: pool, current: e.tags),
    );
    if (result == null || !mounted) return;
    await _lib.setTags(e.id, result);
    if (mounted) setState(() {});
  }

  void _openDetail(VibeEntry e) async {
    final added = await showAppSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => VibeDetailSheet(entryId: e.id),
    );
    if (!mounted) return;
    setState(() {}); // 详情里可能改了参数/删除/加入
    if (added == true) {
      hintSnack(
        context,
        context.l10n.addedToGenerate,
        icon: Icons.check_circle_outline,
      );
    }
  }

  // 本地行:单条导出 / 删除
  Future<void> _exportOne(VibeEntry e) async {
    File? tmp;
    try {
      final safe = e.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      tmp = await _lib.exportToTempFile([e]);
      final path = await saveFileAs(
        tmp,
        fileName: '$safe.naiv4vibe',
        mime: 'application/octet-stream',
      );
      if (path != null && mounted) {
        hintSnack(
          context,
          context.l10n.exportedName('$safe.naiv4vibe'),
          icon: Icons.check_circle_outline,
        );
      }
    } catch (err) {
      if (mounted) {
        hintSnack(
          context,
          context.l10n.exportFailed('$err'),
          icon: Icons.error_outline,
        );
      }
    } finally {
      try {
        await tmp?.delete();
      } catch (_) {}
    }
  }

  Future<void> _deleteOne(VibeEntry e) async {
    final ok = await confirmDialog(
      context,
      title: context.l10n.deleteVibe,
      message: context.l10n.deleteVibeBody(
        vibeDisplayName(context.l10n, e.name),
      ),
      confirmLabel: context.l10n.delete,
    );
    if (!ok || !mounted) return;
    final activeId = _activeItemId(e);
    if (activeId != null) {
      ref.read(generateProvider.notifier).removeVibe(activeId);
    }
    await _lib.delete(e.id);
    if (mounted) setState(() {});
  }

  // ---- 列表数据 ----

  List<VibeEntry> _visible(List<VibeEntry> all) {
    final q = _search.trim().toLowerCase();
    // _tagFilter == _kFavTag(「收藏」)也走同一条 tags.contains 分支。
    final list = [
      for (final e in all)
        if ((_tagFilter == null || e.tags.contains(_tagFilter)) &&
            (q.isEmpty ||
                e.name.toLowerCase().contains(q) ||
                e.tags.any((t) => t.toLowerCase().contains(q))))
          e,
    ];
    list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  // ---- build ----

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final all = ref.watch(vibeLibraryProvider).value;
    final vibes = ref.watch(generateProvider).vibes;
    final checked = all == null ? const <VibeEntry>[] : _checkedEntries(all);
    // 缓存没加载好就先按索引显示,加载完这里会重建一次
    _cachedEnc =
        ref.watch(vibeCacheProvider).value?.modelKeysByImage() ?? const {};

    return PopScope(
      // 返回 = 放弃本次全部增删(还原进入时的快照)。「确认选择」走的是
      // Navigator.pop,不经 maybePop,不会被这里拦下。
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _cancel();
      },
      child: _scaffold(scheme, all, vibes, checked),
    );
  }

  Widget _scaffold(
    ColorScheme scheme,
    List<VibeEntry>? all,
    List<VibeItem> vibes,
    List<VibeEntry> checked,
  ) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.vibeManager),
        actions: [
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(right: 14),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            PopupMenuButton<String>(
              tooltip: context.l10n.importLabel,
              icon: const Icon(Icons.add),
              onSelected: (v) => v == 'img' ? _importImages() : _importFiles(),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'img',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.image_outlined),
                    title: Text(context.l10n.importImage),
                  ),
                ),
                PopupMenuItem(
                  value: 'file',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.file_open_outlined),
                    title: Text(context.l10n.importVibeFile),
                  ),
                ),
              ],
            ),
        ],
      ),
      body: Column(
        children: [
          // 搜索
          Padding(
            padding: const EdgeInsets.fromLTRB(_kEdge, 6, _kEdge, 0),
            child: TextField(
              onChanged: (v) => setState(() => _search = v),
              decoration: InputDecoration(
                isDense: true,
                hintText: context.l10n.searchNameOrTag,
                prefixIcon: const Icon(Icons.search, size: 20),
                filled: true,
                fillColor: context.pageControlFill,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(99),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
              ),
            ),
          ),
          Expanded(
            child: all == null ? const CenteredLoading() : _localTab(all),
          ),
        ],
      ),
      bottomNavigationBar: _bottomBar(scheme, checked, vibes),
    );
  }

  Widget _localTab(List<VibeEntry> all) {
    final tags = _lib.knownTags; // 含新建但尚未挂条目的空标签
    final list = _visible(all);
    return Column(
      children: [
        _tagChips(tags),
        Divider(
          height: 1,
          color: context.scheme.outlineVariant.withValues(alpha: .4),
        ),
        Expanded(child: _grid(list)),
      ],
    );
  }

  Widget _tagChips(List<String> tags) {
    final scheme = context.scheme;
    Widget chip(String label, bool sel, VoidCallback onTap, {IconData? icon}) =>
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ChoiceChip(
            // 图标放进 label(自控间距),不用 avatar(默认间距太大)
            label: icon == null
                ? Text(label)
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        icon,
                        size: 15,
                        color: sel ? scheme.onPrimary : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 3),
                      Text(label),
                    ],
                  ),
            selected: sel,
            onSelected: (_) => onTap(),
            visualDensity: VisualDensity.compact,
            // 圆形(药丸)外形
            shape: const StadiumBorder(),
            labelStyle: context.texts.labelMedium!.copyWith(
              fontWeight: FontWeight.w600,
              color: sel ? scheme.onPrimary : scheme.onSurfaceVariant,
            ),
            selectedColor: scheme.primary,
            backgroundColor: context.pageControlFill,
            side: BorderSide.none,
            showCheckmark: false,
          ),
        );
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            // 横向滚动:标签再多也不会溢出
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(_kEdge, 4, 4, 4),
              children: [
                chip(
                  context.l10n.all,
                  _tagFilter == null,
                  () => setState(() => _tagFilter = null),
                ),
                // 固定「收藏」保留标签(全部右侧,不可删除)
                chip(
                  context.l10n.favorites,
                  _tagFilter == _kFavTag,
                  () => setState(() => _tagFilter = _kFavTag),
                  icon: Icons.star_rounded,
                ),
                for (final t in tags)
                  if (t != _kFavTag)
                    chip(
                      t,
                      _tagFilter == t,
                      () => setState(() => _tagFilter = t),
                    ),
              ],
            ),
          ),
          // 管理标签(重命名 / 删除)
          IconButton(
            tooltip: context.l10n.manageTags,
            icon: Icon(
              Icons.settings_outlined,
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
            onPressed: () => _manageTags(tags),
          ),
          const SizedBox(width: _kIconEdge),
        ],
      ),
    );
  }

  Future<void> _manageTags(List<String> tags) async {
    await showAppSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const _TagManagerSheet(),
    );
    if (mounted) {
      // 被删/改的标签可能正被筛选,回落到全部(新建的空标签、收藏保留标签仍算存在)
      final live = _lib.knownTags.toSet();
      if (_tagFilter != null &&
          _tagFilter != _kFavTag &&
          !live.contains(_tagFilter)) {
        setState(() => _tagFilter = null);
      } else {
        setState(() {});
      }
    }
  }

  Widget _grid(List<VibeEntry> list) {
    final scheme = context.scheme;
    if (list.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            EmptyArt(Icons.palette_outlined, size: 88),
            const SizedBox(height: 16),
            Text(
              _search.isEmpty && _tagFilter == null
                  ? context.l10n.noLocalVibes
                  : context.l10n.noMatchingVibes,
              style: context.texts.bodySmall!.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (_search.isEmpty && _tagFilter == null) ...[
              const SizedBox(height: 4),
              Text(
                context.l10n.tapPlusToImport,
                style: context.texts.labelSmall!.copyWith(
                  color: scheme.outline,
                ),
              ),
            ],
          ],
        ),
      );
    }
    return FastScrollHandle(
      child: GridView.builder(
        controller: _localScroll,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 0.82,
        ),
        itemCount: list.length,
        itemBuilder: (context, i) {
          final e = list[i];
          return _VibeCard(
            entry: e,
            checked: _activeItemId(e) != null,
            compatible: _compatible(e),
            encodedModels: _encModelsOf(e),
            thumb: _lib.thumbOf(e),
            onTap: () => _toggle(e), // 点卡 = 加入/移出生成
            onDelete: () => _deleteOne(e),
            onDetail: () => _openDetail(e),
            onExport: () => _exportOne(e),
            onEditTags: () => _editTags(e),
          );
        },
      ),
    );
  }

  Widget _bottomBar(
    ColorScheme scheme,
    List<VibeEntry> checked,
    List<VibeItem> vibes,
  ) {
    final activeCount = vibes.length;
    // 没有任何选择/待下载时收起,把整屏留给列表。
    // 「相对进入时有改动」也要露着:全部移出后底栏若消失,唯一出口就只剩返回,
    // 而返回=还原快照,刚做的移出会被撤销 —— 没有「确认」就没法把移出落地。
    final show =
        activeCount > 0 || checked.isNotEmpty || _changedFromSnapshot(vibes);
    final local = checked.isNotEmpty;
    return SelectionBar(
      visible: show,
      onClear: activeCount == 0 ? null : _clearActive,
      actions: [
        if (local) ...[
          SelectionPill(
            icon: Icons.archive_outlined,
            label: context.l10n.bundle,
            onTap: _busy ? null : () => _exportChecked(checked),
          ),
          SelectionPill(
            icon: Icons.sell_outlined,
            label: context.l10n.kindTag,
            onTap: () => _batchTag(checked),
          ),
        ],
      ],
      destructive: local
          ? SelectionPill(
              icon: Icons.delete_outline,
              label: context.l10n.delete,
              color: scheme.error,
              onTap: () => _deleteChecked(checked),
            )
          : null,
      primary: FilledButton.icon(
        onPressed: () => Navigator.of(context).pop(),
        style: selectionPrimaryStyle(),
        icon: const Icon(Icons.check, size: 18),
        label: Text(
          activeCount > 0
              ? context.l10n.confirmSelectionN(activeCount)
              : context.l10n.confirmSelection,
        ),
      ),
    );
  }
}

/// 缩略图占位。
Widget _thumbPh(ColorScheme scheme, {IconData icon = Icons.image_outlined}) =>
    Container(
      color: scheme.surfaceContainerHigh,
      child: Icon(icon, size: 24, color: scheme.outline),
    );

/// 编码键集合的紧凑显示:同版本 Full+Curated 都有 → 版本号(4.5);
/// 只有一个 → 版本 + F/C(4.5F / 4.5C)。两个版本组用 · 分隔。
String _encModelsShort(List<String> keys) {
  final parts = <String>[];
  void group(String ver, String fullKey, String curatedKey) {
    final f = keys.contains(fullKey);
    final c = keys.contains(curatedKey);
    if (f && c) {
      parts.add(ver);
    } else if (f) {
      parts.add('${ver}F');
    } else if (c) {
      parts.add('${ver}C');
    }
  }

  group('4.5', 'v4-5full', 'v4-5curated');
  group('4.0', 'v4full', 'v4curated');
  return parts.join(' · ');
}

/// 双列网格卡片外壳:缩略图区(左上选中框 · 忙碌遮罩)+ 卡片体
/// (名称行:名称 + 右侧操作 nameTrailing;副行:标签 + 编码状态)。
/// 点卡主体 = onTap(加入/移出生成)。
class _VibeCardShell extends StatelessWidget {
  const _VibeCardShell({
    required this.checked,
    required this.compatible,
    required this.name,
    required this.supportedModels,
    required this.thumbnail,
    required this.busy,
    required this.onTap,
    this.nameTrailing,
    this.tagLabel,
  });

  final bool checked;
  final bool compatible;
  final String name;
  final List<String>
  supportedModels; // 编码键(v4-5full / v4-5curated / v4full / v4curated)
  final Widget thumbnail;
  final bool busy; // 下载中
  final VoidCallback onTap;
  final Widget? nameTrailing; // 名称行右侧菜单
  final String? tagLabel; // 副行标签

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Lifted(
      radius: BorderRadius.circular(16),
      child: Container(
        decoration: BoxDecoration(
          color: checked
              ? scheme.primaryContainer.withValues(alpha: .28)
              : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
        ),
        // 边框放前景层:选中态加粗高亮只是绘制,不占布局。
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: checked
                ? scheme.primary.withValues(alpha: .7)
                : scheme.outlineVariant.withValues(alpha: .3),
            width: checked ? 1.8 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 缩略图区(占卡片上部剩余空间)
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    thumbnail,
                    if (checked)
                      Container(color: scheme.primary.withValues(alpha: .18)),
                    Positioned(top: 8, left: 8, child: _checkbox(scheme)),
                    if (busy)
                      Container(
                        color: Colors.black.withValues(alpha: .42),
                        child: const Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              // 卡片体:文本列(名称 + 副行)+ 右侧更多菜单(相对整块垂直居中)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 6, 9),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.texts.bodyMedium!.copyWith(
                              fontWeight: FontWeight.w700,
                              color: compatible
                                  ? (checked ? scheme.primary : null)
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 3),
                          // 副行:标签(有则显示)+ 编码状态(模型名 / 未编码)
                          _metaRow(context),
                        ],
                      ),
                    ),
                    if (nameTrailing != null) ...[
                      const SizedBox(width: 2),
                      nameTrailing!,
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _checkbox(ColorScheme scheme) {
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: checked ? scheme.primary : Colors.black.withValues(alpha: .3),
        border: Border.all(
          color: checked ? scheme.primary : Colors.white.withValues(alpha: .85),
          width: 2,
        ),
      ),
      child: checked
          ? Icon(Icons.check, size: 16, color: scheme.onPrimary)
          : null,
    );
  }

  /// 副行:标签(有则显示)+ 编码状态(编码则显示模型名,未编码显示「未编码」)。
  Widget _metaRow(BuildContext context) {
    return Row(
      children: [
        if (tagLabel != null) ...[
          Flexible(child: _tagChip(context)),
          const SizedBox(width: 6),
        ],
        Flexible(child: _encStatus(context)),
      ],
    );
  }

  /// 编码状态:未编码=灰「未编码」;已编码=绿+模型名(4.5 / 4.5F…);当前不兼容=橙「需 X」。
  Widget _encStatus(BuildContext context) {
    final scheme = context.scheme;
    final Color color;
    final IconData icon;
    final String text;
    if (supportedModels.isEmpty) {
      color = scheme.outline;
      icon = Icons.remove_circle_outline;
      text = context.l10n.notEncoded;
    } else if (!compatible) {
      color = _dotWarn;
      icon = Icons.error_outline;
      text = context.l10n.needsModels(_encModelsShort(supportedModels));
    } else {
      color = _dotOk;
      icon = Icons.check_circle;
      text = _encModelsShort(supportedModels);
    }
    return Row(
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 3),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.texts.labelSmall!.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  /// 副行标签 chip(仅本地、有标签时)。
  Widget _tagChip(BuildContext context) {
    final scheme = context.scheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        tagLabel!,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.texts.labelSmall!.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 名称行右侧的紧凑「更多」菜单按钮(卡片体内,非缩略图浮层)。
class _CardMenuButton extends StatelessWidget {
  const _CardMenuButton({required this.onSelected, required this.items});

  final ValueChanged<String> onSelected;
  final List<PopupMenuEntry<String>> items;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 30,
      height: 22,
      child: PopupMenuButton<String>(
        tooltip: context.l10n.more,
        icon: Icon(
          Icons.more_vert,
          size: 20,
          color: context.scheme.onSurfaceVariant,
        ),
        padding: EdgeInsets.zero,
        iconSize: 20,
        onSelected: onSelected,
        itemBuilder: (_) => items,
      ),
    );
  }
}

/// Vibe 卡片提供详情、标签、导出和删除操作。
class _VibeCard extends StatelessWidget {
  const _VibeCard({
    required this.entry,
    required this.checked,
    required this.compatible,
    required this.encodedModels,
    required this.thumb,
    required this.onTap,
    required this.onDelete,
    required this.onDetail,
    required this.onExport,
    required this.onEditTags,
  });

  final VibeEntry entry;
  final bool checked;
  final bool compatible;

  /// 实际有的编码模型键(索引 ∪ 缓存),**不是** `entry.supportedModels`
  /// —— 后者只是导入那一刻的快照,见 `_encModelsOf`。
  final List<String> encodedModels;
  final File thumb;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onDetail;
  final VoidCallback onExport;
  final VoidCallback onEditTags;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return _VibeCardShell(
      checked: checked,
      compatible: compatible,
      name: vibeDisplayName(context.l10n, entry.name),
      supportedModels: encodedModels,
      busy: false,
      onTap: onTap,
      tagLabel: entry.tags.isEmpty ? null : entry.tags.first,
      thumbnail: entry.hasImage
          ? Image.file(
              thumb,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _thumbPh(scheme),
            )
          : _thumbPh(scheme, icon: Icons.data_object),
      nameTrailing: _CardMenuButton(
        onSelected: (v) {
          switch (v) {
            case 'detail':
              onDetail();
            case 'tags':
              onEditTags();
            case 'export':
              onExport();
            case 'delete':
              onDelete();
          }
        },
        items: [
          PopupMenuItem(
            value: 'detail',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.tune, size: 19),
              title: Text(context.l10n.detailsAndParams),
            ),
          ),
          PopupMenuItem(
            value: 'tags',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.sell_outlined, size: 19),
              title: Text(context.l10n.editTags),
            ),
          ),
          PopupMenuItem(
            value: 'export',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.ios_share, size: 19),
              title: Text(context.l10n.export),
            ),
          ),
          PopupMenuItem(
            value: 'delete',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.delete_outline,
                size: 19,
                color: scheme.error,
              ),
              title: Text(
                context.l10n.delete,
                style: TextStyle(color: scheme.error),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TagEditorSheet extends StatefulWidget {
  const _TagEditorSheet({
    required this.name,
    required this.pool,
    required this.current,
  });

  final String name;
  final List<String> pool; // 库内已有标签(并集)
  final List<String> current; // 本条当前标签

  @override
  State<_TagEditorSheet> createState() => _TagEditorSheetState();
}

class _TagEditorSheetState extends State<_TagEditorSheet> {
  late final Set<String> _sel = {...widget.current};
  late final List<String> _pool = {...widget.pool, ...widget.current}.toList()
    ..sort();
  final _ctl = TextEditingController();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _addNew() {
    final t = _ctl.text.trim();
    if (t.isEmpty) return;
    setState(() {
      if (!_pool.contains(t)) _pool.add(t);
      _sel.add(t);
      _pool.sort();
      _ctl.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.editTags,
            style: context.texts.titleMedium!.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            widget.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.texts.labelSmall!.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          if (_pool.isEmpty)
            Text(
              context.l10n.noTagsYetBelow,
              style: context.texts.bodySmall!.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final t in _pool)
                  FilterChip(
                    label: Text(t),
                    selected: _sel.contains(t),
                    onSelected: (v) =>
                        setState(() => v ? _sel.add(t) : _sel.remove(t)),
                    showCheckmark: false,
                    selectedColor: scheme.primary,
                    backgroundColor: scheme.surfaceContainerHigh,
                    side: BorderSide.none,
                    labelStyle: context.texts.labelMedium!.copyWith(
                      color: _sel.contains(t)
                          ? scheme.onPrimary
                          : scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ctl,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: context.l10n.newTagHint,
                    border: const OutlineInputBorder(),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  onSubmitted: (_) => _addNew(),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                onPressed: _addNew,
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(context.l10n.cancel),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => Navigator.pop(context, _sel.toList()..sort()),
                child: Text(context.l10n.save),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 标签管理 sheet:新建标签 + 列出库内所有标签(带使用数),可重命名 / 删除(全局生效)。
class _TagManagerSheet extends ConsumerStatefulWidget {
  const _TagManagerSheet();

  @override
  ConsumerState<_TagManagerSheet> createState() => _TagManagerSheetState();
}

class _TagManagerSheetState extends ConsumerState<_TagManagerSheet> {
  final _newCtl = TextEditingController();

  @override
  void dispose() {
    _newCtl.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _newCtl.text.trim();
    if (name.isEmpty) return;
    final ok = await ref.read(vibeLibraryProvider.notifier).createTag(name);
    if (!mounted) return;
    if (ok) {
      _newCtl.clear();
      setState(() {});
    } else {
      hintSnack(
        context,
        context.l10n.tagExists(name),
        icon: Icons.info_outline,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final lib = ref.read(vibeLibraryProvider.notifier);
    final all = ref.watch(vibeLibraryProvider).value ?? const <VibeEntry>[];
    final counts = <String, int>{};
    for (final e in all) {
      for (final t in e.tags) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    // 含新建但尚未挂条目的空标签;排除「收藏」保留标签(不可删除/重命名)。
    final tags = [
      for (final t in lib.knownTags)
        if (t != _kFavTag) t,
    ];

    Future<void> rename(String old) async {
      final ctl = TextEditingController(text: old);
      final neu = await showAppDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.renameTag),
          content: TextField(
            controller: ctl,
            autofocus: true,
            decoration: const InputDecoration(isDense: true),
            onSubmitted: (v) => Navigator.pop(context, v.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, ctl.text.trim()),
              child: Text(context.l10n.save),
            ),
          ],
        ),
      );
      if (neu != null && neu.isNotEmpty && neu != old) {
        await lib.renameTag(old, neu);
      }
    }

    Future<void> remove(String tag) async {
      final ok = await confirmDialog(
        context,
        title: context.l10n.deleteTag,
        message: context.l10n.deleteTagBody(tag),
        confirmLabel: context.l10n.delete,
      );
      if (ok) await lib.removeTag(tag);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              children: [
                Text(
                  context.l10n.manageTags,
                  style: context.texts.titleMedium!.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          // 新建标签
          Padding(
            padding: const EdgeInsets.only(right: 8, bottom: 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _newCtl,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: context.l10n.newTagHint,
                      prefixIcon: const Icon(Icons.sell_outlined, size: 18),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    onSubmitted: (_) => _create(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: context.l10n.newLabel,
                  onPressed: _create,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
          if (tags.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Text(
                  context.l10n.noTagsYetHint,
                  textAlign: TextAlign.center,
                  style: context.texts.bodySmall!.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.6,
                  ),
                ),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: tags.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: .3),
                ),
                itemBuilder: (_, i) {
                  final t = tags[i];
                  return ListTile(
                    contentPadding: const EdgeInsets.only(right: 4),
                    title: Text(
                      t,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(context.l10n.itemsCount(counts[t] ?? 0)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: context.l10n.rename,
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.edit_outlined,
                            size: 19,
                            color: scheme.onSurfaceVariant,
                          ),
                          onPressed: () => rename(t),
                        ),
                        IconButton(
                          tooltip: context.l10n.delete,
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.delete_outline,
                            size: 19,
                            color: scheme.error,
                          ),
                          onPressed: () => remove(t),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
