/// 按自定义接口分组显示对话和出图模型。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_skin.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/ui/app_modals.dart';
import '../../../core/ui/expressive/expressive.dart';
import '../../../core/ui/setting_row.dart';
import '../../../l10n/l10n.dart';
import '../../generate/widgets/common.dart' show dropFocusSoon;
import '../agent_model.dart';
import '../custom_endpoint.dart';
import '../endpoints_page.dart';
import '../image_gen/image_models.dart'
    show ImageModelChoice, imageModelChoicesProvider;

Future<void> showModelSheet(BuildContext context) async {
  await showAppSheet<void>(
    context: context,
    isScrollControlled: true,
    // 抓手、圆角、关闭都由 SettingSheet 自己画(与编辑器/助手设置同一套)
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: .18),
    builder: (_) => const _ModelSheet(),
  );
  // 只是来看一眼模型,别顺手把软键盘顶出来
  dropFocusSoon();
}

enum _Page { chat, image }

/// 一行能选的。
class _Item {
  const _Item({
    required this.key,
    required this.title,
    this.dim = false,
    this.onTap,
  });

  /// 选中比对用(存进偏好的那个值);空串 = 不是模型(「还没填全」那行)。
  final String key;
  final String title;

  /// 用不了 / 没填全:淡写。
  final bool dim;

  /// 点了做什么;null = 选它。[dim] 且没给的点不动。
  final VoidCallback? onTap;
}

/// 每组对应一个自定义接口。
class _Group {
  const _Group({
    required this.title,
    this.sub,
    this.onEdit,
    this.items = const [],
  });

  final String title;

  /// 组头名字后面淡写的一截(自己起了名的接口写服务名 / 主机名)。
  final String? sub;
  final VoidCallback? onEdit;
  final List<_Item> items;

  _Group withItems(List<_Item> items) =>
      _Group(title: title, sub: sub, onEdit: onEdit, items: items);
}

class _ModelSheet extends ConsumerStatefulWidget {
  const _ModelSheet();

  @override
  ConsumerState<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends ConsumerState<_ModelSheet> {
  /// 一页里能选的超过这么多才给搜索框。
  static const _searchOver = 8;

  /// 用户点过的那页;null = 跟着当前选的那种。
  _Page? _page;

  final _search = TextEditingController();
  var _q = '';

  /// 只挂在打开时选中的那行上,滚过去以后就摘掉(切页时新旧两页同时在树上,
  /// 一直挂着会撞键)。
  final _selectedRow = GlobalKey();
  var _revealed = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// 选中那行不在眼前就滚到中间偏上;本来就看得见的不动。
  /// 只试这一次:选中的不在单子里(接口或模型已移除)就不滚。
  void _reveal() {
    if (_revealed || !mounted) return;
    setState(() => _revealed = true);
    final ctx = _selectedRow.currentContext;
    if (ctx == null) return;
    final box = ctx.findRenderObject();
    final scroll = Scrollable.maybeOf(ctx);
    if (box is! RenderBox || scroll == null) return;
    final view = scroll.context.findRenderObject();
    if (view is! RenderBox) return;
    final top = box.localToGlobal(Offset.zero, ancestor: view).dy;
    if (top >= 0 && top + box.size.height <= view.size.height) return;
    Scrollable.ensureVisible(ctx, alignment: .35);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final currentKey = ref.watch(assistantModelProvider)?.key ?? '';
    final endpointsAsync = ref.watch(customEndpointsProvider);
    final endpoints = endpointsAsync.value ?? const [];
    // 选的是哪个、各组有哪些都到齐了才滚:没到齐时「当前」可能还是回落的那条
    final settled =
        endpointsAsync.hasValue &&
        ref.watch(assistantModelPrefProvider).hasValue;
    final images = ref.watch(imageModelChoicesProvider);
    final hasImages = images.isNotEmpty;
    final page = !hasImages
        ? _Page.chat
        : _page ??
              (currentKey.startsWith(kImageKeyPrefix)
                  ? _Page.image
                  : _Page.chat);

    VoidCallback edit(CustomEndpoint e) =>
        () => openEndpointsPage(context, editId: e.id);
    // 自己起了名的接口,名字后面淡写是哪家 / 哪个主机
    String? sub(CustomEndpoint e) =>
        e.displayName == e.providerLabel ? null : e.providerLabel;
    String imageKey(ImageModelChoice m) => '$kImageKeyPrefix${m.key}';

    final groups = switch (page) {
      _Page.chat => [
        for (final e in endpoints)
          if (e.usable)
            _Group(
              title: e.displayName,
              sub: sub(e),
              onEdit: edit(e),
              items: [
                for (final m in e.allModels)
                  _Item(key: customModelKey(e.id, m), title: m),
              ],
            )
          // 只填了出图模型的接口不是没填完,只是不拿来对话
          else if (!e.canDraw)
            _Group(
              title: e.displayName,
              sub: sub(e),
              onEdit: edit(e),
              items: [
                _Item(
                  key: '',
                  title: l.incompleteTapToFix,
                  dim: true,
                  onTap: edit(e),
                ),
              ],
            ),
      ],
      _Page.image => [
        for (final e in endpoints)
          if ([
                for (final m in images)
                  if (m.endpoint.id == e.id) m,
              ]
              case final ms when ms.isNotEmpty)
            _Group(
              title: e.displayName,
              sub: sub(e),
              onEdit: edit(e),
              items: [
                for (final m in ms) _Item(key: imageKey(m), title: m.name),
              ],
            ),
      ],
    };

    final choices = [
      for (final g in groups)
        for (final i in g.items)
          if (i.key.isNotEmpty) i,
    ].length;
    final searchable = choices > _searchOver;
    // 搜索框不在这页时,别拿另一页敲的字把这页滤空
    final q = searchable ? _q.trim().toLowerCase() : '';
    bool hit(String s) => s.toLowerCase().contains(q);
    final visible = q.isEmpty
        ? groups
        : [
            for (final g in groups)
              // 搜接口名 = 整组都要
              if (hit(g.title) || hit(g.sub ?? ''))
                g
              else if ([
                    for (final i in g.items)
                      if (i.key.isNotEmpty && hit(i.title)) i,
                  ]
                  case final items when items.isNotEmpty)
                g.withItems(items),
          ];

    final reveal = settled && !_revealed;
    if (reveal) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }

    final reduced = Motion.reduced(context);
    final size = MediaQuery.sizeOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      // 搜索时键盘顶上来,弹层跟着上移,别被盖住
      padding: EdgeInsets.only(bottom: keyboard),
      child: SettingSheet(
        title: l.selectModel,
        maxHeight: keyboard > 0
            ? size.height - keyboard - MediaQuery.paddingOf(context).top - 8
            : null,
        header: !hasImages && !searchable
            ? null
            : Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasImages)
                      ButtonGroup<_Page>(
                        segments: [
                          ButtonSegment(
                            value: _Page.chat,
                            icon: const Icon(Icons.forum_outlined, size: 18),
                            label: Text(l.modelTabChat),
                          ),
                          ButtonSegment(
                            value: _Page.image,
                            icon: const Icon(Icons.image_outlined, size: 18),
                            label: Text(l.modelTabImage),
                          ),
                        ],
                        selected: {page},
                        onSelectionChanged: (v) =>
                            setState(() => _page = v.first),
                        expandedInsets: EdgeInsets.zero,
                      ),
                    _sized(
                      animate: !reduced,
                      searchable
                          ? Padding(
                              padding: EdgeInsets.only(top: hasImages ? 10 : 0),
                              child: _searchField(context),
                            )
                          : const SizedBox(width: double.infinity),
                    ),
                  ],
                ),
              ),
        children: [
          // 切页、搜索时弹层高度跟着内容缓缓伸缩,不一下子跳。刚打开、列表刚到货那下
          // 不伸:还在长高的时候滚不到选中那行
          _sized(
            animate: !reduced && _revealed,
            AnimatedSwitcher(
              duration: reduced ? Duration.zero : Motion.fast,
              switchInCurve: Motion.standard,
              switchOutCurve: Motion.standard,
              layoutBuilder: (cur, prev) => Stack(
                alignment: Alignment.topCenter,
                children: [...prev, ?cur],
              ),
              child: KeyedSubtree(
                key: ValueKey(page),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (page == _Page.image) _hint(context, l.modelImageHint),
                    for (final g in visible) ...[
                      _GroupHeader(
                        title: g.title,
                        sub: g.sub,
                        onEdit: g.onEdit,
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: ListGroup(
                          color: _cardColor(context),
                          children: [
                            for (final i in g.items)
                              _ModelRow(
                                key:
                                    reveal &&
                                        i.key.isNotEmpty &&
                                        i.key == currentKey
                                    ? _selectedRow
                                    : null,
                                item: i,
                                selected:
                                    i.key.isNotEmpty && i.key == currentKey,
                                onTap:
                                    i.onTap ??
                                    (i.dim ? null : () => _pick(i.key)),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (visible.isEmpty && q.isEmpty)
                      _hint(context, l.endpointSetupHint, center: true),
                    if (visible.isEmpty && q.isNotEmpty)
                      _hint(context, l.noMatchingModels, center: true),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
                      child: Center(
                        child: FilledButton.tonalIcon(
                          onPressed: () => openEndpointsPage(context),
                          icon: const Icon(Icons.add_rounded, size: 20),
                          label: Text(l.addEndpoint),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 高度变化缓缓伸缩。不动画时干脆不套(零时长的 AnimatedSize 会在布局里自己弄脏自己)。
  static Widget _sized(Widget child, {required bool animate}) => animate
      ? AnimatedSize(
          duration: Motion.medium,
          curve: Motion.emphasized,
          alignment: Alignment.topCenter,
          child: child,
        )
      : child;

  /// 组里卡片的底色:比弹层亮一档。浮卡样式浅色弹层本身是白的,卡片反过来用凹槽灰;
  /// 深色的凹槽是纯黑,压在夜空色弹层上太重,卡片就跟弹层同色、只靠细边托出来。
  static Color _cardColor(BuildContext context) {
    final scheme = context.scheme;
    final dark = scheme.brightness == Brightness.dark;
    if (context.skin.float) {
      return dark ? scheme.surfaceContainerLow : scheme.surfaceContainer;
    }
    return dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLowest;
  }

  Widget _searchField(BuildContext context) => TextField(
    controller: _search,
    textInputAction: TextInputAction.search,
    onChanged: (v) => setState(() => _q = v),
    onTapOutside: (_) => FocusScope.of(context).unfocus(),
    decoration: InputDecoration(
      isDense: true,
      hintText: context.l10n.searchModels,
      prefixIcon: const Icon(Icons.search, size: 20),
      suffixIcon: _q.isEmpty
          ? null
          : IconButton(
              tooltip: context.l10n.clear,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () {
                _search.clear();
                setState(() => _q = '');
              },
            ),
      filled: true,
      fillColor: _cardColor(context),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Corners.full),
        borderSide: context.skin.edge == null
            ? BorderSide.none
            : BorderSide(color: context.skin.edge!),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Corners.full),
        borderSide: context.skin.edge == null
            ? BorderSide.none
            : BorderSide(color: context.skin.edge!),
      ),
      contentPadding: const EdgeInsets.symmetric(vertical: 10),
    ),
  );

  void _pick(String key) {
    ref.read(assistantModelPrefProvider.notifier).set(key);
    Navigator.pop(context);
  }

  Widget _hint(BuildContext context, String text, {bool center = false}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
        child: Text(
          text,
          textAlign: center ? TextAlign.center : null,
          style: context.texts.bodySmall!.copyWith(
            color: context.scheme.onSurfaceVariant,
            height: 1.6,
          ),
        ),
      );
}

/// 组头:名字(自己起了名的接口后面淡写服务名),右边「编辑」。
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.title, this.sub, this.onEdit});

  final String title;
  final String? sub;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, onEdit == null ? 20 : 10, 4),
      child: SizedBox(
        height: 34,
        child: Row(
          children: [
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: title),
                    if (sub != null)
                      TextSpan(
                        text: '  $sub',
                        style: TextStyle(
                          color: scheme.outline,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.texts.labelLarge!.emphasized.copyWith(
                  color: scheme.primary,
                ),
              ),
            ),
            if (onEdit != null)
              IconButton(
                tooltip: context.l10n.editEndpoint,
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.edit_outlined,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                onPressed: onEdit,
              ),
          ],
        ),
      ),
    );
  }
}

/// 一行:型号名(厂商前缀淡写),选中整行染色 + 行尾一个勾。
class _ModelRow extends StatelessWidget {
  const _ModelRow({
    super.key,
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _Item item;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final fg = selected
        ? context.onSelectedFill
        : item.dim
        ? scheme.outline
        : scheme.onSurface;
    final t = item.title;
    // `openai/gpt-5.6` 的 `openai/` 淡写;只有斜杠、斜杠在头尾的照原样
    final cut = t.lastIndexOf('/');
    final vendor = cut > 0 && cut < t.length - 1 ? t.substring(0, cut + 1) : '';
    return Ink(
      color: selected ? context.selectedFill : null,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 54),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            if (vendor.isNotEmpty)
                              TextSpan(
                                text: vendor,
                                style: TextStyle(
                                  color: fg.withValues(alpha: .55),
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                            TextSpan(text: t.substring(vendor.length)),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.bodyLarge!.copyWith(
                          color: fg,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 34,
                  child: selected
                      ? Icon(Icons.check_rounded, size: 22, color: fg)
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
