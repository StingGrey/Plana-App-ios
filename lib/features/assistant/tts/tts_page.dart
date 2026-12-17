/// 语音朗读设置:上面一张卡放总开关、自动朗读、语速;下面一张卡一个语音服务。
///
/// 服务卡和「我的接口」一个样子:点卡就地展开表单,同一时间只展开一张。卡头左边的
/// 圆点选「用哪个」,选着的描主色边。「系统语音」恒在最前,不用 Key、不联网,只能挑
/// 音色;别的服务点上面的平台填好格式、地址、默认模型和音色,填完照样能改。「自定义」
/// 是 OpenAI 兼容的 `/audio/speech`(中转、自建的 Kokoro / GPT-SoVITS 适配层……)。
///
/// 每格只在这个格式用得上时才出现(见 [ttsFieldsOf]);「试听」拿表单里还没保存的那份
/// 念一句,地址、Key、音色哪样不对在保存前就暴露。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../../core/platform/speech_audio.dart';
import '../../../core/theme/app_skin.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/ui/app_modals.dart';
import '../../../core/ui/expressive/button_group.dart';
import '../../../core/ui/expressive/loading_indicator.dart';
import '../../../core/ui/setting_row.dart';
import '../../../core/util/haptics.dart';
import '../../../l10n/l10n.dart';
import '../../generate/widgets/common.dart'
    show confirmDialog, hintSnack, sharedAxisRoute;
import '../../profile/widgets/settings_ui.dart'
    show SettingsCard, SettingsLabel;
import 'tts_config.dart';
import 'tts_engines.dart';
import 'tts_player.dart';

Future<void> openTtsPage(BuildContext context) =>
    Navigator.of(context).push(sharedAxisRoute(const TtsPage()));

/// 「添加服务」那张卡的记号。
const _kAdd = '';

/// 卡上给系统音色写的名字:`com.apple.voice.premium.zh-CN.Lilian` → `Lilian`。
String systemVoiceLabel(String id) =>
    id.isEmpty ? l10nNow.ttsSystemAuto : id.split('.').last;

class TtsPage extends ConsumerStatefulWidget {
  const TtsPage({super.key});

  @override
  ConsumerState<TtsPage> createState() => _TtsPageState();
}

class _TtsPageState extends ConsumerState<TtsPage> {
  /// 展开的那张:服务 id、[_kAdd],或 null(都收着)。
  String? _open;

  /// 展开的表单里有没保存的改动。
  bool _dirty = false;

  late final TtsPlayer _player;

  @override
  void initState() {
    super.initState();
    _player = ref.read(ttsPlayerProvider.notifier);
  }

  @override
  void dispose() {
    // 离开时把试听停掉;正在读的回复不动
    _player.stopKey(kTtsPreviewKey);
    super.dispose();
  }

  Future<bool> _discard() => confirmDialog(
    context,
    title: context.l10n.discardChangesQ,
    message: context.l10n.unsavedLost,
    confirmLabel: context.l10n.discardAction,
  );

  Future<void> _toggle(String id) async {
    if (_dirty && !await _discard()) return;
    if (!mounted) return;
    Haptics.selection();
    _player.stopKey(kTtsPreviewKey);
    setState(() {
      _open = _open == id ? null : id;
      _dirty = false;
    });
  }

  void _saved(TtsService s) {
    Haptics.selection();
    setState(() {
      _open = null;
      _dirty = false;
    });
    hintSnack(
      context,
      context.l10n.savedNamed(
        s.isSystem ? context.l10n.ttsSystem : s.displayName,
      ),
      icon: Icons.check_circle_outline,
    );
  }

  Future<void> _select(TtsService s) async {
    if (!s.usable) {
      // 没填全的选不了:展开它,让人看见缺什么
      if (_open != s.id) await _toggle(s.id);
      return;
    }
    Haptics.selection();
    await ref.read(ttsConfigProvider.notifier).select(s.id);
  }

  Future<void> _delete(TtsService s) async {
    final ok = await confirmDialog(
      context,
      title: context.l10n.ttsDeleteQ,
      message: context.l10n.ttsDeleteBody,
      confirmLabel: context.l10n.delete,
    );
    if (!ok || !mounted) return;
    await ref.read(ttsConfigProvider.notifier).remove(s.id);
    if (!mounted) return;
    Haptics.medium();
    if (_open == s.id) {
      setState(() {
        _open = null;
        _dirty = false;
      });
    }
  }

  Widget _form(TtsService? source) => _TtsForm(
    key: ValueKey(source?.id ?? _kAdd),
    source: source,
    onDirty: (d) => setState(() => _dirty = d),
    onSaved: _saved,
  );

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(ttsConfigProvider).value;
    final n = ref.read(ttsConfigProvider.notifier);
    final l = context.l10n;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !await _discard() || !context.mounted) return;
        setState(() => _dirty = false);
        Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(l.ttsTitle)),
        body: cfg == null
            ? const CenteredLoading()
            : ListView(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                children: [
                  SettingsCard(
                    children: [
                      SettingRow(
                        icon: Icons.record_voice_over_outlined,
                        title: l.ttsEnable,
                        desc: l.ttsEnableDesc,
                        value: cfg.enabled,
                        onChanged: (v) {
                          if (!v) _player.stop();
                          n.patch((c) => c.copyWith(enabled: v));
                        },
                      ),
                      SettingRow(
                        icon: Icons.play_circle_outline,
                        title: l.ttsAutoPlay,
                        desc: l.ttsAutoPlayDesc,
                        enabled: cfg.enabled,
                        value: cfg.autoPlay,
                        onChanged: (v) =>
                            n.patch((c) => c.copyWith(autoPlay: v)),
                      ),
                      SettingStepperRow(
                        icon: Icons.speed,
                        title: l.ttsRate,
                        desc: l.ttsRateDesc,
                        enabled: cfg.enabled,
                        value: cfg.rate,
                        min: TtsConfig.rateMin,
                        max: TtsConfig.rateMax,
                        step: TtsConfig.rateStep,
                        format: (v) => '${v.toStringAsFixed(1)}×',
                        onChanged: (v) => n.patch((c) => c.copyWith(rate: v)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  SettingsLabel(l.ttsServices),
                  for (final s in cfg.all)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _ServiceCard(
                        title: s.isSystem ? l.ttsSystem : s.displayName,
                        subtitle: _subtitle(s),
                        dim: !s.usable,
                        selected: cfg.active.id == s.id,
                        open: _open == s.id,
                        onSelect: () => _select(s),
                        onToggle: () => _toggle(s.id),
                        onDelete: s.isSystem ? null : () => _delete(s),
                        form: () => _form(s),
                      ),
                    ),
                  _ServiceCard(
                    title: l.ttsAddService,
                    adding: true,
                    open: _open == _kAdd,
                    onToggle: () => _toggle(_kAdd),
                    form: () => _form(null),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
                    child: Text(
                      l.ttsKeyNote,
                      style: context.texts.labelSmall!.copyWith(
                        color: context.scheme.outline,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// 卡上副行:平台(起过名的)、模型、音色。没填全的写「还没填全」。
String _subtitle(TtsService s) {
  if (s.isSystem) {
    return [l10nNow.ttsSystemNote, systemVoiceLabel(s.voice)].join(' · ');
  }
  if (!s.usable) return l10nNow.notComplete;
  return [
    if (s.name.trim().isNotEmpty) s.preset?.label ?? '',
    s.model.trim(),
    s.voice.trim(),
  ].where((x) => x.isNotEmpty).join(' · ');
}

/// 一张服务卡:卡头(选用圆点、标题、副行、删除、展开箭头)+ 展开后的表单。
class _ServiceCard extends StatefulWidget {
  const _ServiceCard({
    required this.title,
    required this.open,
    required this.onToggle,
    required this.form,
    this.subtitle,
    this.adding = false,
    this.dim = false,
    this.selected = false,
    this.onSelect,
    this.onDelete,
  });

  final String title;
  final String? subtitle;
  final bool open;
  final bool adding;
  final bool dim;
  final bool selected;
  final VoidCallback onToggle;
  final VoidCallback? onSelect;
  final VoidCallback? onDelete;
  final Widget Function() form;

  @override
  State<_ServiceCard> createState() => _ServiceCardState();
}

class _ServiceCardState extends State<_ServiceCard> {
  @override
  void didUpdateWidget(_ServiceCard old) {
    super.didUpdateWidget(old);
    // 等展开动画走完再滚,列表还没长高时滚不到位
    if (widget.open && !old.open) Future.delayed(Motion.medium, _reveal);
  }

  void _reveal() {
    if (!mounted || !widget.open) return;
    Scrollable.ensureVisible(
      context,
      duration: Motion.medium,
      curve: Motion.standard,
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final scheme = context.scheme;
    final reduced = Motion.reduced(context);
    return Lifted(
      radius: BorderRadius.circular(16),
      child: AnimatedContainer(
        duration: Motion.fast,
        curve: Motion.standard,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: w.selected ? scheme.primary : Colors.transparent,
            width: 1.4,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: w.onToggle,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(w.adding ? 16 : 4, 7, 6, 7),
                  child: Row(
                    children: [
                      if (w.adding) ...[
                        Icon(Icons.add, size: 20, color: scheme.primary),
                        const SizedBox(width: 10),
                      ] else
                        IconButton(
                          tooltip: context.l10n.ttsUseThis,
                          onPressed: w.onSelect,
                          icon: AnimatedSwitcher(
                            duration: reduced ? Duration.zero : Motion.fast,
                            switchInCurve: Motion.spatialFast,
                            transitionBuilder: (child, a) =>
                                ScaleTransition(scale: a, child: child),
                            child: Icon(
                              w.selected
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              key: ValueKey(w.selected),
                              size: 22,
                              color: w.selected
                                  ? scheme.primary
                                  : scheme.outline,
                            ),
                          ),
                        ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                w.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.texts.bodyLarge!.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: w.adding
                                      ? scheme.primary
                                      : w.dim
                                      ? scheme.outline
                                      : null,
                                ),
                              ),
                              if (w.subtitle case final s?) ...[
                                const SizedBox(height: 3),
                                Text(
                                  s,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.texts.labelSmall!.copyWith(
                                    color: scheme.outline,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      if (w.onDelete != null)
                        IconButton(
                          tooltip: context.l10n.delete,
                          visualDensity: VisualDensity.compact,
                          onPressed: w.onDelete,
                          icon: Icon(
                            Icons.delete_outline,
                            size: 19,
                            color: scheme.error.withValues(alpha: .85),
                          ),
                        ),
                      AnimatedRotation(
                        turns: w.open ? .5 : 0,
                        duration: Motion.fast,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Icon(
                            Icons.expand_more,
                            size: 20,
                            color: scheme.outline,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              AnimatedSize(
                duration: Motion.medium,
                curve: Motion.emphasized,
                alignment: Alignment.topCenter,
                child: w.open
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Divider(
                            height: 1,
                            indent: 16,
                            endIndent: 16,
                            color: scheme.outlineVariant.withValues(alpha: .35),
                          ),
                          w.form(),
                        ],
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一张卡展开后的表单。[source] 为空 = 新建,保存后直接选上它、打开总开关。
class _TtsForm extends ConsumerStatefulWidget {
  const _TtsForm({
    super.key,
    this.source,
    required this.onDirty,
    required this.onSaved,
  });

  final TtsService? source;
  final ValueChanged<bool> onDirty;
  final ValueChanged<TtsService> onSaved;

  @override
  ConsumerState<_TtsForm> createState() => _TtsFormState();
}

class _TtsFormState extends ConsumerState<_TtsForm> {
  TtsService? get _src => widget.source;

  bool get _system => _src?.isSystem ?? false;

  late final String _newId = ref.read(ttsConfigProvider.notifier).newId();

  late TtsFormat _format = _src?.format ?? TtsFormat.openai;
  late final _name = TextEditingController(text: _src?.name ?? '');
  // 存的时候地址空着(用默认)的,表单里写出默认地址,认得出是哪家
  late final _base = TextEditingController(
    text: switch (_src) {
      final s? when s.fields.base => s.effectiveBase,
      _ => '',
    },
  );
  late final _region = TextEditingController(text: _src?.region ?? '');
  late final _appId = TextEditingController(text: _src?.appId ?? '');
  late final _key = TextEditingController(text: _src?.apiKey ?? '');
  late final _secret = TextEditingController(text: _src?.secret ?? '');
  late final _model = TextEditingController(text: _src?.model ?? '');
  late final _voice = TextEditingController(text: _src?.voice ?? '');
  late final _style = TextEditingController(text: _src?.style ?? '');
  late String _audioFormat = _src?.audioFormat ?? 'mp3';
  final _baseFocus = FocusNode();

  /// 点过「自定义」、地址还空着时也亮着它。
  bool _customPicked = false;
  bool _advanced = false;
  bool _obscureKey = true;
  bool _obscureSecret = true;
  bool _saving = false;

  /// 从列表里挑的音色的名字(列表里才有),写在音色那格底下。
  String _voiceName = '';

  ({bool ok, String text})? _result;

  List<TextEditingController> get _fields => [
    _name,
    _base,
    _region,
    _appId,
    _key,
    _secret,
    _model,
    _voice,
    _style,
  ];

  String _initial = '';
  String _snap = '';
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _snap = _texts();
    _initial = _fingerprint();
    for (final c in _fields) {
      c.addListener(_onEdit);
    }
  }

  @override
  void dispose() {
    for (final c in _fields) {
      c
        ..removeListener(_onEdit)
        ..dispose();
    }
    _baseFocus.dispose();
    super.dispose();
  }

  String _texts() => [for (final c in _fields) c.text].join('\u0000');

  String _fingerprint() => jsonEncode(_draft().toJson());

  void _changed() {
    final d = _fingerprint() != _initial;
    if (d == _dirty) return;
    _dirty = d;
    widget.onDirty(d);
  }

  void _onEdit() {
    final now = _texts();
    if (now == _snap) return;
    _snap = now;
    setState(() => _result = null);
    _changed();
  }

  TtsFields get _f => ttsFieldsOf(_format);

  /// 地址认得出的那一家。Azure、腾讯云不看地址,恒为那一家。
  TtsPreset? get _preset {
    final f = _f;
    if (f.base && _base.text.trim().isEmpty) return null;
    return ttsPresetOf(_format, f.base ? _base.text : '');
  }

  /// 亮哪个平台:地址认得出的那家;认不出时非 OpenAI 格式亮这个格式的那家(MiniMax
  /// 换了老域名、Gemini 走中转),OpenAI 格式亮「自定义」;新建还没点时谁都不亮。
  String get _chip {
    if (_preset case final p?) return p.id;
    if (_format != TtsFormat.openai) {
      return kTtsPresets.firstWhere((p) => p.format == _format).id;
    }
    return _customPicked || _base.text.trim().isNotEmpty ? 'custom' : '';
  }

  TtsService _draft() {
    if (_system) return TtsService.system.copyWith(voice: _voice.text.trim());
    final f = _f;
    String t(TextEditingController c, bool on) => on ? c.text.trim() : '';
    return TtsService(
      id: _src?.id ?? _newId,
      format: _format,
      name: _name.text.trim(),
      baseUrl: f.base ? _base.text.trim().replaceAll(RegExp(r'/+$'), '') : '',
      region: t(_region, f.region),
      appId: t(_appId, f.appId),
      apiKey: t(_key, f.key),
      secret: t(_secret, f.secret),
      model: t(_model, f.model),
      voice: _voice.text.trim(),
      style: t(_style, f.style),
      audioFormat: _format == TtsFormat.openai ? _audioFormat : 'mp3',
    );
  }

  String get _appIdLabel => switch (_format) {
    TtsFormat.tencent => 'SecretId',
    TtsFormat.xunfei => 'APPID',
    _ => 'App ID',
  };

  String get _keyLabel => switch (_format) {
    TtsFormat.tencent => 'SecretKey',
    TtsFormat.xunfei => 'APIKey',
    _ => 'Key',
  };

  /// 缺了什么就返回那句话,填齐了返回 null。
  String? _missing() {
    final l = context.l10n;
    if (_system) return null;
    if (_chip.isEmpty) return l.pickServiceOrUrl;
    final d = _draft();
    final f = d.fields;
    if (f.base) {
      if (_chip == 'custom' && d.baseUrl.isEmpty) return l.pickServiceOrUrl;
      final u = Uri.tryParse(d.effectiveBase);
      final ok = _format == TtsFormat.xunfei
          ? const {'ws', 'wss'}
          : const {'http', 'https'};
      if (u == null || !ok.contains(u.scheme.toLowerCase()) || u.host.isEmpty) {
        return _format == TtsFormat.xunfei ? l.ttsUrlMustWs : l.urlMustHttp;
      }
    }
    if (_format == TtsFormat.azure && d.region.isEmpty) {
      return l.ttsMissing(l.ttsRegion);
    }
    if (f.appIdRequired && d.appId.isEmpty) return l.ttsMissing(_appIdLabel);
    if (f.key && d.apiKey.isEmpty) return l.ttsMissing(_keyLabel);
    if (f.secret && d.secret.isEmpty) return l.ttsMissing('APISecret');
    if (f.model && d.model.isEmpty) return l.ttsMissing(l.modelField);
    if (d.voice.isEmpty) return l.ttsMissing(l.ttsVoice);
    if (_format == TtsFormat.tencent && int.tryParse(d.voice) == null) {
      return l.ttsErrTencentVoice;
    }
    return null;
  }

  void _fail(String text) => setState(() => _result = (ok: false, text: text));

  void _pickPreset(TtsPreset p) {
    if (_chip == p.id) return;
    Haptics.selection();
    setState(() {
      _format = p.format;
      _customPicked = false;
      _audioFormat = p.audioFormat;
      _voiceName = '';
      _result = null;
    });
    // 换了平台,模型和音色是上一家的:换成这家的默认
    _base.text = p.base;
    _model.text = p.model;
    _voice.text = p.voice;
    _changed();
  }

  void _pickCustom() {
    Haptics.selection();
    final wasPreset = _preset != null || _format != TtsFormat.openai;
    setState(() {
      _format = TtsFormat.openai;
      _customPicked = true;
      _audioFormat = 'mp3';
      _voiceName = '';
      _result = null;
    });
    if (wasPreset) {
      _base.clear();
      _model.clear();
      _voice.clear();
    }
    _changed();
    _baseFocus.requestFocus();
  }

  Future<void> _save() async {
    final miss = _missing();
    if (miss != null) return _fail(miss);
    setState(() {
      _saving = true;
      _result = null;
    });
    final d = _draft();
    final n = ref.read(ttsConfigProvider.notifier);
    try {
      await n.put(d);
      // 新加的:直接用上它
      if (_src == null) {
        await n.patch((c) => c.copyWith(selected: d.id, enabled: true));
      }
      if (mounted) widget.onSaved(d);
    } catch (e) {
      if (mounted) _fail('$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 拿表单里这份念一句。正在试听就停。
  Future<void> _preview() async {
    final player = ref.read(ttsPlayerProvider.notifier);
    if (ref.read(ttsPlayerProvider).on(kTtsPreviewKey)) {
      player.stop();
      return;
    }
    final miss = _missing();
    if (miss != null) return _fail(miss);
    Haptics.selection();
    setState(() => _result = null);
    final seq = ref.read(ttsPlayerProvider).errorSeq;
    await player.play(
      kTtsPreviewKey,
      context.l10n.ttsSample,
      service: _draft(),
    );
    if (!mounted) return;
    final st = ref.read(ttsPlayerProvider);
    if (st.errorSeq != seq && st.errorKey == kTtsPreviewKey) _fail(st.error);
  }

  Future<void> _pickVoice() async {
    final picked = await showAppSheet<TtsVoice>(
      context: context,
      isScrollControlled: true,
      builder: (_) =>
          _VoicePicker(service: _draft(), current: _voice.text.trim()),
    );
    if (picked == null || !mounted) return;
    Haptics.selection();
    setState(() => _voiceName = picked.name == picked.id ? '' : picked.name);
    _voice.text = picked.id;
    _voice.selection = TextSelection.collapsed(offset: _voice.text.length);
    _changed();
  }

  Future<void> _paste(TextEditingController c) async {
    final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (t == null || t.isEmpty) return;
    c.text = t;
    c.selection = TextSelection.collapsed(offset: c.text.length);
  }

  Future<void> _openKeyPage(String url) async {
    var ok = false;
    try {
      ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
    if (ok) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      setState(() => _result = (ok: true, text: context.l10n.linkCopied(url)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (_system) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _row(l.ttsVoice, _systemVoiceButton()),
            _note(l.ttsSystemHint),
            ..._footer(),
          ],
        ),
      );
    }
    final f = _f;
    final preset = _preset;
    final officialOpenAi =
        _format == TtsFormat.openai && preset?.id == 'openai';
    final retiring =
        officialOpenAi &&
        const {
          'gpt-4o-mini-tts',
          'tts-1',
          'tts-1-hd',
        }.contains(_model.text.trim());
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in kTtsPresets)
                _chipOf(p.label, _chip == p.id, () => _pickPreset(p)),
              _chipOf(l.sizeCustom, _chip == 'custom', _pickCustom),
            ],
          ),
          if (_chip == 'custom') _note(l.ttsCustomNote),
          const SizedBox(height: 6),
          if (f.base)
            _row(
              l.urlField,
              _field(
                _base,
                focus: _baseFocus,
                hint: _format == TtsFormat.openai
                    ? 'https://example.com/v1'
                    : preset?.base ??
                          kTtsPresets
                              .firstWhere((p) => p.format == _format)
                              .base,
                keyboard: TextInputType.url,
                suffix: _pasteBtn(_base),
              ),
            ),
          if (f.region)
            _row(
              l.ttsRegion,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _field(
                    _region,
                    hint: _format == TtsFormat.azure
                        ? 'eastasia'
                        : 'ap-guangzhou',
                  ),
                  _note(
                    _format == TtsFormat.azure
                        ? l.ttsAzureRegionNote
                        : l.ttsTencentRegionNote,
                  ),
                ],
              ),
            ),
          if (f.appId)
            _row(
              _appIdLabel,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _field(_appId, hint: f.appIdRequired ? null : l.ttsOptional),
                  if (_format == TtsFormat.volcengine) _note(l.ttsVolcAuthNote),
                ],
              ),
            ),
          _keyRow(preset),
          if (f.secret)
            _row(
              'Secret',
              _field(
                _secret,
                obscure: _obscureSecret,
                keyboard: TextInputType.visiblePassword,
                suffix: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _pasteBtn(_secret),
                    _eyeBtn(
                      _obscureSecret,
                      () => setState(() => _obscureSecret = !_obscureSecret),
                    ),
                  ],
                ),
              ),
            ),
          if (f.model)
            _row(
              l.modelField,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _field(
                    _model,
                    hint: preset?.model,
                    suffix: _modelMenu(preset),
                  ),
                  AnimatedSize(
                    duration: Motion.medium,
                    curve: Motion.emphasized,
                    alignment: Alignment.topLeft,
                    child: retiring
                        ? _note(l.ttsOpenAiRetiring, warn: true)
                        : const SizedBox(width: double.infinity),
                  ),
                ],
              ),
            ),
          _row(
            l.ttsVoice,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _field(
                  _voice,
                  hint: preset?.voice.isNotEmpty == true
                      ? preset!.voice
                      : l.ttsVoiceHint,
                  suffix: IconButton(
                    onPressed: _pickVoice,
                    icon: const Icon(Icons.library_music_outlined, size: 20),
                    tooltip: l.ttsPickVoice,
                    color: context.scheme.primary,
                  ),
                ),
                if (_voiceName.isNotEmpty) _note(_voiceName),
              ],
            ),
          ),
          if (f.style)
            _row(
              l.ttsStyle,
              _field(
                _style,
                hint: l.ttsStyleHint,
                multiline: true,
                monoText: false,
              ),
            ),
          _advancedHeader(),
          AnimatedSize(
            duration: Motion.medium,
            curve: Motion.emphasized,
            alignment: Alignment.topCenter,
            child: _advanced
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _row(
                        l.name,
                        _field(
                          _name,
                          hint: _draft().displayName,
                          monoText: false,
                        ),
                      ),
                      if (_format == TtsFormat.openai)
                        _row(
                          l.ttsAudioFormat,
                          top: 12,
                          Align(
                            alignment: Alignment.centerLeft,
                            child: ButtonGroup<String>(
                              segments: [
                                for (final a in kTtsAudioFormats)
                                  ButtonSegment(value: a, label: Text(a)),
                              ],
                              selected: {_audioFormat},
                              showSelectedIcon: false,
                              style: const ButtonStyle(
                                visualDensity: VisualDensity.compact,
                              ),
                              onSelectionChanged: (v) {
                                Haptics.selection();
                                setState(() {
                                  _audioFormat = v.first;
                                  _result = null;
                                });
                                _changed();
                              },
                            ),
                          ),
                        ),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
          ..._footer(),
        ],
      ),
    );
  }

  /// 结果行 + 试听 / 保存。
  List<Widget> _footer() {
    final scheme = context.scheme;
    final l = context.l10n;
    final phase = ref.watch(
      ttsPlayerProvider.select(
        (p) => p.on(kTtsPreviewKey) ? p.phase : TtsPhase.idle,
      ),
    );
    return [
      AnimatedSize(
        duration: Motion.fast,
        curve: Motion.standard,
        alignment: Alignment.topLeft,
        child: switch (_result) {
          final r? => Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  r.ok ? Icons.check_circle_outline : Icons.error_outline,
                  size: 16,
                  color: r.ok ? scheme.primary : scheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    r.text,
                    style: context.texts.labelMedium!.copyWith(
                      color: r.ok ? scheme.primary : scheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
          null => const SizedBox(width: double.infinity),
        },
      ),
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          children: [
            const Spacer(),
            OutlinedButton.icon(
              onPressed: _preview,
              icon: AnimatedSwitcher(
                duration: Motion.fast,
                child: switch (phase) {
                  TtsPhase.idle => const Icon(
                    Icons.play_arrow_rounded,
                    key: ValueKey(0),
                    size: 18,
                  ),
                  TtsPhase.loading => const SizedBox.square(
                    key: ValueKey(1),
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  // 试听切到后台就停,不会停在暂停上;这里只为穷举
                  TtsPhase.playing || TtsPhase.paused => const Icon(
                    Icons.stop_rounded,
                    key: ValueKey(2),
                    size: 18,
                  ),
                },
              ),
              label: Text(phase == TtsPhase.idle ? l.ttsPreview : l.stop),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l.save),
            ),
          ],
        ),
      ),
    ];
  }

  Widget _systemVoiceButton() {
    final scheme = context.scheme;
    final id = _voice.text.trim();
    return Material(
      color: context.skin.float
          ? scheme.surfaceContainerHigh
          : scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _pickVoice,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _voiceName.isNotEmpty ? _voiceName : systemVoiceLabel(id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodyMedium,
                ),
              ),
              Icon(Icons.unfold_more, size: 20, color: scheme.outline),
            ],
          ),
        ),
      ),
    );
  }

  Widget _keyRow(TtsPreset? preset) {
    final keyEmpty = _key.text.trim().isEmpty;
    return _row(
      _keyLabel,
      _field(
        _key,
        obscure: _obscureKey,
        keyboard: TextInputType.visiblePassword,
        suffix: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _pasteBtn(_key),
            if (keyEmpty && preset != null && preset.keyUrl.isNotEmpty)
              IconButton(
                onPressed: () => _openKeyPage(preset.keyUrl),
                icon: const Icon(Icons.open_in_new, size: 20),
                tooltip: context.l10n.getKey,
                color: context.scheme.primary,
              )
            else
              _eyeBtn(
                _obscureKey,
                () => setState(() => _obscureKey = !_obscureKey),
              ),
          ],
        ),
      ),
    );
  }

  Widget _eyeBtn(bool obscure, VoidCallback onTap) => IconButton(
    onPressed: onTap,
    icon: Icon(obscure ? Icons.visibility : Icons.visibility_off, size: 20),
    tooltip: obscure ? context.l10n.show : context.l10n.hide,
    color: context.scheme.onSurfaceVariant,
  );

  Widget _pasteBtn(TextEditingController c) => IconButton(
    onPressed: () => _paste(c),
    icon: const Icon(Icons.content_paste, size: 20),
    tooltip: context.l10n.paste,
    color: context.scheme.onSurfaceVariant,
  );

  /// 模型格尾巴上的候选菜单;这家没有候选就不给。
  Widget? _modelMenu(TtsPreset? preset) {
    final models =
        preset?.models ??
        kTtsPresets.firstWhere((p) => p.format == _format).models;
    if (models.isEmpty) return null;
    return PopupMenuButton<String>(
      tooltip: context.l10n.modelField,
      icon: Icon(
        Icons.expand_more,
        size: 20,
        color: context.scheme.onSurfaceVariant,
      ),
      onSelected: (m) {
        Haptics.selection();
        _model.text = m;
        _model.selection = TextSelection.collapsed(offset: m.length);
      },
      itemBuilder: (_) => [
        for (final m in models)
          PopupMenuItem(
            value: m,
            child: Text(m, style: mono(context, size: 13)),
          ),
      ],
    );
  }

  Widget _chipOf(String label, bool on, VoidCallback onTap) => ChoiceChip(
    label: Text(label),
    selected: on,
    showCheckmark: false,
    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    onSelected: (_) => onTap(),
  );

  Widget _note(String text, {bool warn = false}) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 0, 0),
    child: Text(
      text,
      style: context.texts.labelSmall!.copyWith(
        color: warn ? context.scheme.tertiary : context.scheme.outline,
        height: 1.4,
      ),
    ),
  );

  Widget _advancedHeader() {
    final scheme = context.scheme;
    final l = context.l10n;
    final summary = [
      if (_name.text.trim().isNotEmpty) l.name,
      if (_format == TtsFormat.openai && _audioFormat != 'mp3') _audioFormat,
    ].join(' · ');
    return InkWell(
      onTap: () => setState(() => _advanced = !_advanced),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(Icons.tune, size: 18, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l.advancedSettings,
                style: context.texts.bodyMedium!.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (!_advanced && summary.isNotEmpty)
              Text(
                summary,
                style: context.texts.labelMedium!.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            const SizedBox(width: 2),
            AnimatedRotation(
              turns: _advanced ? .5 : 0,
              duration: Motion.fast,
              child: Icon(Icons.expand_more, size: 20, color: scheme.outline),
            ),
          ],
        ),
      ),
    );
  }

  /// 一行:左边短标签,右边控件。
  Widget _row(String label, Widget child, {double top = 15}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 44,
          child: Padding(
            padding: EdgeInsets.only(top: top),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                label,
                style: context.texts.labelMedium!.copyWith(
                  color: context.scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
        Expanded(child: child),
      ],
    ),
  );

  Widget _field(
    TextEditingController c, {
    FocusNode? focus,
    String? hint,
    bool obscure = false,
    bool multiline = false,
    bool monoText = true,
    TextInputType? keyboard,
    Widget? suffix,
  }) {
    final scheme = context.scheme;
    return TextField(
      controller: c,
      focusNode: focus,
      obscureText: obscure,
      keyboardType: multiline ? TextInputType.multiline : keyboard,
      minLines: 1,
      maxLines: multiline ? 4 : 1,
      autocorrect: false,
      enableSuggestions: false,
      style: monoText ? mono(context, size: 13) : null,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: context.skin.float
            ? scheme.surfaceContainerHigh
            : scheme.surfaceContainerHighest,
        hintText: hint,
        hintStyle: TextStyle(color: scheme.outline),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        suffixIcon: suffix,
      ),
    );
  }
}

/// 挑音色:现拉或内置的列表,顶上一个搜索框。Fish Audio 的声音库太大,搜索词回车时
/// 去服务端搜。点一项返回它;关掉返回 null。
class _VoicePicker extends StatefulWidget {
  const _VoicePicker({required this.service, required this.current});

  final TtsService service;
  final String current;

  @override
  State<_VoicePicker> createState() => _VoicePickerState();
}

class _VoicePickerState extends State<_VoicePicker> {
  final _client = http.Client();
  late Future<List<TtsVoice>> _future = _load('');
  String _q = '';

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  Future<List<TtsVoice>> _load(String query) async {
    final s = widget.service;
    if (!s.isSystem) return listVoices(s, client: _client, query: query);
    final l = l10nNow;
    final vs = await SpeechAudio.voices();
    return [
      TtsVoice('', l.ttsSystemAuto),
      for (final v in vs)
        TtsVoice(
          v.id,
          v.name,
          note: [
            v.lang,
            if (v.quality >= 3)
              l.ttsVoicePremium
            else if (v.quality == 2)
              l.ttsVoiceEnhanced,
          ].join(' · '),
        ),
    ];
  }

  String _err(Object? e) => switch (e) {
    TtsException(:final message) => message,
    UnsupportedError(:final message) => message ?? '$e',
    _ => '$e',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final l = context.l10n;
    final fish = widget.service.format == TtsFormat.fish;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
                child: TextField(
                  onChanged: (v) => setState(() => _q = v),
                  textInputAction: fish
                      ? TextInputAction.search
                      : TextInputAction.done,
                  onSubmitted: fish
                      ? (v) => setState(() => _future = _load(v))
                      : null,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: fish ? l.ttsSearchFish : l.ttsSearchVoice,
                    prefixIcon: const Icon(Icons.search, size: 20),
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              Flexible(
                child: FutureBuilder<List<TtsVoice>>(
                  future: _future,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 40),
                        child: CenteredLoading(),
                      );
                    }
                    if (snap.hasError) {
                      return _message(
                        Icons.error_outline,
                        '${_err(snap.error)}\n${l.ttsTypeVoiceId}',
                        scheme.error,
                      );
                    }
                    final q = _q.trim().toLowerCase();
                    final list = [
                      for (final v in snap.data ?? const <TtsVoice>[])
                        if (q.isEmpty ||
                            fish ||
                            v.id.toLowerCase().contains(q) ||
                            v.name.toLowerCase().contains(q) ||
                            v.note.toLowerCase().contains(q))
                          v,
                    ];
                    if (list.isEmpty) {
                      return _message(
                        Icons.search_off,
                        l.ttsNoVoices,
                        scheme.outline,
                      );
                    }
                    return ListView.builder(
                      shrinkWrap: true,
                      itemCount: list.length,
                      itemBuilder: (context, i) {
                        final v = list[i];
                        final on = v.id == widget.current;
                        final sub = [
                          if (v.id.isNotEmpty && v.id != v.name) v.id,
                          if (v.note.isNotEmpty) v.note,
                        ].join(' · ');
                        return ListTile(
                          dense: true,
                          title: Text(
                            v.name,
                            style: TextStyle(
                              fontWeight: on ? FontWeight.w700 : null,
                              color: on ? scheme.primary : null,
                            ),
                          ),
                          subtitle: sub.isEmpty
                              ? null
                              : Text(
                                  sub,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                          trailing: on
                              ? Icon(Icons.check, color: scheme.primary)
                              : null,
                          onTap: () => Navigator.pop(context, v),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _message(IconData icon, String text, Color color) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 28, 24, 36),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: color),
        const SizedBox(height: 10),
        Text(
          text,
          textAlign: TextAlign.center,
          style: context.texts.bodySmall!.copyWith(color: color, height: 1.45),
        ),
      ],
    ),
  );
}
