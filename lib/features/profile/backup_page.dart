import 'dart:async' show unawaited;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/net/google_drive.dart';
import '../../core/platform/platform_support.dart';
import '../../core/store/storage_stats.dart' show fmtBytes;
import '../../core/theme/app_theme.dart';
import '../../core/ui/import_picker.dart';
import '../../core/util/document_save.dart';
import '../../core/util/file_read.dart';
import '../../core/util/friendly_error.dart';
import '../generate/widgets/common.dart' show confirmDialog, hintSnack;
import '../inspiration/tag_cloud_backup.dart';
import '../inspiration/tag_library.dart';
import '../inspiration/tag_models.dart';
import '../migrate/web_backup.dart';
import '../migrate/web_backup_import.dart';
import '../vibe_library/vibe_library.dart';
import 'cloud_backup_job.dart';
import 'drive_backup.dart';
import 'drive_crypto.dart';
import 'drive_vault.dart';
import 'drive_vault_sheet.dart';
import 'local_backup.dart';
import 'widgets/settings_ui.dart';
import '../../l10n/l10n.dart';

/// 备份:灵感库 / Vibe 云端备份与恢复、从文件导入(web 全量备份或灵感库
/// 分类 JSON)、灵感库按分类导出 JSON(格式与 web tag-manager 一致)。
class BackupPage extends ConsumerStatefulWidget {
  const BackupPage({super.key});

  @override
  ConsumerState<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends ConsumerState<BackupPage> {
  /// 本地文件的导入 / 导出在跑:import | export。云端备份 / 恢复见 [cloudJobProvider]。
  String? _busy;

  /// 云端硬盘最新那份备份的两块;[_driveRead] = 读过且成功。
  ({DriveSection? tags, DriveSection? vibes})? _drive;
  bool _driveLoading = false;
  bool _driveRead = false;
  int _driveReadId = 0;
  DriveVaultUiState _driveVaultState = DriveVaultUiState.compatible;

  /// 进行中的进度(「Vibe 42/300」「推送 Vibe 3/48」),空 = 还没开始报数。
  String _progress = '';

  /// 本次进页最近一次导入的结果。
  WebBackupImportOutcome? _result;

  @override
  void initState() {
    super.initState();
    _loadDrive();
    // 离开页面时跑完的那次:回来时补一句结果
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showJobResult(ref.read(cloudJobProvider));
    });
  }

  void _showJobResult(CloudJobState job) {
    final r = job.result;
    if (r == null) return;
    ref.read(cloudJobProvider.notifier).takeResult();
    hintSnack(
      context,
      r.text,
      icon: r.ok ? Icons.cloud_done_outlined : Icons.warning_amber_outlined,
    );
  }

  bool get _idle => _busy == null && !ref.read(cloudJobProvider).busy;

  void _tick(String label, int done, int total) {
    if (mounted) setState(() => _progress = '$label $done/$total');
  }

  /// 灵感库的进度:total 为 0 的是没有计数的阶段(「上传灵感库…」)。
  void _tickTag(String label, int done, int total) {
    if (total > 0) return _tick(label, done, total);
    if (mounted) setState(() => _progress = '$label…');
  }

  // ---- Google 云端硬盘 ----

  Future<void> _loadDrive() async {
    final readId = ++_driveReadId;
    if (ref.read(googleDriveAuthProvider) == null) return;
    setState(() => _driveLoading = true);
    final backup = ref.read(driveBackupProvider);
    var vaultState = DriveVaultUiState.compatible;
    try {
      vaultState = await backup.localVaultState();
    } catch (_) {}
    if (mounted &&
        readId == _driveReadId &&
        ref.read(googleDriveAuthProvider) != null) {
      setState(() => _driveVaultState = vaultState);
    }
    ({DriveSection? tags, DriveSection? vibes})? st;
    var ok = false;
    try {
      st = await backup.status();
      ok = true;
    } catch (_) {}
    if (mounted &&
        readId == _driveReadId &&
        ref.read(googleDriveAuthProvider) != null) {
      setState(() {
        _drive = st;
        _driveRead = ok;
        _driveLoading = false;
      });
    }
  }

  Future<void> _driveVault() async {
    if (!_idle || !await _ensureDrive() || !mounted) return;
    final backup = ref.read(driveBackupProvider);
    final scope = backup.accountScope;
    setState(() => _busy = 'drive-vault');
    try {
      final changed = await DriveVaultSheet.show(
        context,
        repository: backup.vaultRepository(),
        settings: backup.vaults!,
        scope: scope,
      );
      if (changed && mounted) await _loadDrive();
    } catch (e) {
      if (mounted) {
        hintSnack(context, vaultErrorText(e), icon: Icons.error_outline);
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// 没连就先连;连上(或本来就连着)返回 true。
  Future<bool> _ensureDrive() async {
    if (ref.read(googleDriveAuthProvider) != null) return true;
    setState(() => _busy = 'drive-connect');
    var ok = false;
    try {
      ok = await ref.read(googleDriveAuthProvider.notifier).connect();
      if (!ok && mounted) {
        hintSnack(context, context.l10n.cancelled, icon: Icons.info_outline);
      }
    } on DriveException catch (e) {
      if (mounted) hintSnack(context, e.message, icon: Icons.error_outline);
    } catch (e) {
      if (mounted) {
        hintSnack(
          context,
          context.l10n.googleSignInFailed(friendlyError(e)),
          icon: Icons.error_outline,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
    if (ok && mounted) unawaited(_loadDrive());
    return ok && mounted;
  }

  Future<void> _driveAccount() async {
    if (!_idle) return;
    if (ref.read(googleDriveAuthProvider) == null) {
      await _ensureDrive();
      return;
    }
    final ok = await confirmDialog(
      context,
      title: context.l10n.disconnectGoogleTitle,
      message: context.l10n.disconnectGoogleBody,
      confirmLabel: context.l10n.disconnect,
    );
    if (!ok || !mounted) return;
    await ref.read(googleDriveAuthProvider.notifier).disconnect();
    if (mounted) {
      setState(() {
        _driveReadId++;
        _drive = null;
        _driveRead = false;
        _driveLoading = false;
        _driveVaultState = DriveVaultUiState.compatible;
      });
    }
  }

  /// 比对阶段的进度:整体百分比。
  void _tickDrive(String label, int done, int total) {
    if (mounted) {
      setState(
        () => _progress = total > 0
            ? context.l10n.comparingPct((done * 100 / total).floor())
            : context.l10n.comparing,
      );
    }
  }

  Future<void> _driveBackup() async {
    if (!_idle) return;
    if (!await _ensureDrive()) return;
    setState(() {
      _busy = 'drive-backup-check';
      _progress = context.l10n.comparing;
    });
    DriveBackupPlan? plan;
    try {
      plan = await ref.read(driveBackupProvider).plan(onProgress: _tickDrive);
    } catch (e) {
      if (mounted) {
        hintSnack(
          context,
          e is VaultProblem || e is DriveException
              ? vaultErrorText(e)
              : context.l10n.driveReadFailed(friendlyError(e)),
          icon: Icons.cloud_off_outlined,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _progress = '';
        });
      }
    }
    if (plan == null) return;
    if (!mounted) return plan.drive.close();
    final l = context.l10n;
    if (!plan.hasTags && !plan.hasVibes) {
      hintSnack(context, l.nothingToBackup, icon: Icons.info_outline);
      return plan.drive.close();
    }
    final free = plan.free;
    final pic = plan.previewBytes, vb = plan.vibeBytes;
    bool fits(int n) => free == null || n <= free;
    final full = free == null ? null : l.driveFreeNotEnough(fmtBytes(free));
    final choice = await showDriveBackupPicker(
      context,
      options: [
        ImportOption(
          key: 'tag',
          label: l.inspirationLibrary,
          detail: l.driveCounts(plan.tagCount, plan.cloudTagCount),
          size: pic > 0 ? l.toUploadPreviews(fmtBytes(pic)) : null,
          enabled: plan.hasTags && fits(pic),
          warning: fits(pic) ? null : full,
        ),
        ImportOption(
          key: 'vibe',
          label: 'Vibe',
          detail: l.driveCounts(plan.vibeState.length, plan.cloudVibeCount),
          size: vb > 0 ? l.toUploadSize(fmtBytes(vb)) : l.noChanges,
          enabled: plan.hasVibes && fits(vb),
          warning: fits(vb) ? null : full,
        ),
      ],
    );
    if (choice == null || choice.picked.isEmpty || !mounted) {
      return plan.drive.close();
    }
    final picked = choice.picked;
    final need =
        (picked.contains('tag') ? pic : 0) + (picked.contains('vibe') ? vb : 0);
    if (!fits(need)) {
      hintSnack(
        context,
        l.driveFreeNeed(fmtBytes(free!), fmtBytes(need)),
        icon: Icons.cloud_off_outlined,
      );
      return plan.drive.close();
    }
    unawaited(
      ref
          .read(cloudJobProvider.notifier)
          .driveBackup(
            plan,
            inspiration: picked.contains('tag'),
            vibes: picked.contains('vibe'),
            overwrite: choice.overwrite,
          ),
    );
  }

  Future<void> _driveRestore({bool fromCompatible = false}) async {
    if (!_idle) return;
    if (!await _ensureDrive()) return;
    setState(() {
      _busy = 'drive-restore-check';
      _progress = context.l10n.readingProgress;
    });
    DriveSnapshot? snap;
    var failed = false;
    try {
      snap = await ref
          .read(driveBackupProvider)
          .snapshot(fromCompatible: fromCompatible);
    } catch (e) {
      failed = true;
      if (mounted) {
        hintSnack(context, switch (e) {
          VaultProblem() => vaultErrorText(e),
          DriveException(:final message) ||
          FormatException(:final message) => message,
          _ => context.l10n.driveReadFailed(friendlyError(e)),
        }, icon: Icons.cloud_off_outlined);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _progress = '';
        });
      }
    }
    if (snap == null) {
      if (!failed && mounted) {
        hintSnack(
          context,
          context.l10n.driveNoBackupYet,
          icon: Icons.info_outline,
        );
      }
      return;
    }
    if (!mounted) return snap.drive.close();
    final l = context.l10n;
    final tagN = DriveBackup.entryCount(snap);
    final insp = snap.inspiration;
    final tagOver = insp == null
        ? 0
        : ref
              .read(tagLibraryProvider.notifier)
              .previewMerge(
                insp['categories'] is Map<String, dynamic>
                    ? insp['categories'] as Map<String, dynamic>
                    : const {},
                custom: insp['custom'] is Map<String, dynamic>
                    ? insp['custom'] as Map<String, dynamic>
                    : null,
              )
              .overwrite;
    final localIds = {
      for (final e in ref.read(vibeLibraryProvider).value ?? const []) e.id,
    };
    final vibes = snap.vibes;
    final picked = await showImportPicker(
      context,
      title: fromCompatible ? l.vaultImportCompatible : l.chooseRestoreContent,
      notice: fromCompatible ? l.vaultImportHint : null,
      confirmLabel: l.restore,
      options: [
        ImportOption(
          key: 'tag',
          label: l.inspirationLibrary,
          detail: tagN > 0 ? l.itemsN(tagN) : l.noBackupYet,
          enabled: tagN > 0,
          conflict: tagOver,
        ),
        ImportOption(
          key: 'vibe',
          label: 'Vibe',
          detail: vibes.isNotEmpty ? l.itemsN(vibes.length) : l.noBackupYet,
          enabled: vibes.isNotEmpty,
          conflict: vibes.where((v) => localIds.contains(v['id'])).length,
        ),
      ],
    );
    if (picked == null || picked.isEmpty || !mounted) {
      return snap.drive.close();
    }
    unawaited(
      ref
          .read(cloudJobProvider.notifier)
          .driveRestore(
            snap,
            inspiration: picked.contains('tag'),
            vibes: picked.contains('vibe'),
          ),
    );
  }

  // ---- 文件导入 ----

  Future<void> _importFile() async {
    if (!_idle) return;
    // withData: false —— 全量备份可能上百 MB,拿路径流式解析,别整份读进内存
    final res = await FilePicker.platform.pickFiles(
      type: FileType.any, // 备份是 .json,但各家文件管理器的 mime 过滤不可靠
    );
    final file = res?.files.firstOrNull;
    if (file == null || !mounted) return;
    setState(() {
      _busy = 'import';
      _progress = '';
      _result = null;
    });
    try {
      final path = file.path;
      final WebBackupImportOutcome? out;
      if (path != null && await LocalBackupFile.isZip(path)) {
        if (!mounted) return;
        out = await _importLocalBackup(path);
      } else {
        final j = await readPickedJson(file);
        if (!mounted) return;
        if (j is Map<String, dynamic> &&
            j['meta'] is Map &&
            (j['meta'] as Map)['identifier'] == kWebBackupIdentifier) {
          out = await _importWebBackup(WebBackup.fromDecoded(j));
        } else if (j is Map<String, dynamic> &&
            j['identifier'] == kBackupFileIdentifier) {
          final f = parseBackupFile(j);
          out = await _importTagFile(f.cat, f.items);
        } else {
          throw FormatException(context.l10n.notBackupFile);
        }
      }
      if (out == null || !mounted) return; // 自选面板里取消
      setState(() => _result = out);
      hintSnack(
        context,
        out.errors.isEmpty
            ? context.l10n.importComplete
            : context.l10n.importCompleteFailed(out.errors.length),
        icon: out.errors.isEmpty ? Icons.check : Icons.warning_amber_outlined,
      );
    } on FormatException catch (e) {
      if (mounted) {
        hintSnack(
          context,
          e.message.isEmpty ? context.l10n.notValidJson : e.message,
          icon: Icons.error_outline,
        );
      }
    } catch (e) {
      if (mounted) {
        hintSnack(
          context,
          context.l10n.importFailed(friendlyError(e)),
          icon: Icons.error_outline,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _progress = '';
        });
      }
    }
  }

  /// 本 App 导出的备份包:灵感库 / Vibe 自选导入,按 id 合并。
  Future<WebBackupImportOutcome?> _importLocalBackup(String path) async {
    final file = await LocalBackupFile.openAsync(path);
    try {
      if (!mounted) return null;
      final l = context.l10n;
      final tagN = file.inspirationCount, vibeN = file.vibeCount;
      if (tagN == 0 && vibeN == 0) throw FormatException(l.fileNoEntries);
      var conflict = 0;
      Map<String, dynamic>? preloadedInsp;
      if (tagN > 0) {
        final j = await file.readInspiration();
        preloadedInsp = j;
        if (j != null) {
          conflict = ref
              .read(tagLibraryProvider.notifier)
              .previewMerge(
                j['categories'] is Map<String, dynamic>
                    ? j['categories'] as Map<String, dynamic>
                    : const {},
                custom: j['custom'] is Map<String, dynamic>
                    ? j['custom'] as Map<String, dynamic>
                    : null,
              )
              .overwrite;
        }
      }
      if (!mounted) return null;
      final picked = await showImportPicker(
        context,
        title: l.chooseImportContent,
        options: [
          ImportOption(
            key: 'tag',
            label: l.inspirationLibrary,
            detail: l.itemsN(tagN),
            enabled: tagN > 0,
            conflict: conflict,
          ),
          ImportOption(
            key: 'vibe',
            label: 'Vibe',
            detail: l.itemsN(vibeN),
            enabled: vibeN > 0,
          ),
        ],
      );
      if (picked == null || picked.isEmpty) return null;
      final backup = ref.read(localBackupProvider);
      final rows = <(String, String)>[];
      final errors = <String>[];
      if (picked.contains('tag')) {
        try {
          final r = await backup.importInspiration(
            file,
            preloaded: preloadedInsp,
            onProgress: _tickTag,
          );
          preloadedInsp = null;
          rows.add((
            l.inspirationLibrary,
            l.addedUpdated(
              r.stat.values.fold(0, (a, s) => a + s.added),
              r.stat.values.fold(0, (a, s) => a + s.updated),
            ),
          ));
          if (r.favoritesAdded > 0) {
            rows.add(('法典收藏', '新增 ${r.favoritesAdded}'));
          }
        } catch (e) {
          errors.add('灵感库导入失败:$e');
        }
      }
      preloadedInsp = null;
      if (picked.contains('vibe')) {
        try {
          final r = await backup.importVibes(file, onProgress: _tick);
          rows.add(('Vibe', l.itemsN(r.imported)));
          if (r.failed > 0) {
            errors.add('Vibe 有 ${r.failed} 条损坏或读取失败');
          }
        } catch (e) {
          errors.add('Vibe 导入失败:$e');
        }
      }
      return (rows: rows, errors: errors);
    } finally {
      await file.close();
    }
  }

  /// web「设置 → 数据备份」的全量备份:五类自选导入。
  Future<WebBackupImportOutcome?> _importWebBackup(WebBackup b) {
    if (b.isEmpty) throw FormatException(context.l10n.webBackupEmpty);
    return runWebBackupImport(
      context,
      ref,
      b,
      onProgress: (label, done, total) {
        if (mounted) setState(() => _progress = '$label $done/$total');
      },
    );
  }

  /// 灵感库单分类 JSON(本 app / web tag-manager 导出):落进文件写明的分类。
  Future<WebBackupImportOutcome?> _importTagFile(
    TagCategory cat,
    List<Map<String, dynamic>> items,
  ) async {
    final custom = ref.read(tagLibraryProvider).value?.customDefs ?? const [];
    if (cat.isCustom && !custom.any((d) => d.key == cat)) {
      throw FormatException(context.l10n.customCatMissing);
    }
    if (items.isEmpty) throw FormatException(context.l10n.fileNoEntries);
    final lib = ref.read(tagLibraryProvider.notifier);
    final d = tagCategoryDef(cat);
    final l = context.l10n;
    final label = l.inspirationOf(d.label);
    final payload = {d.webId: items};
    final picked = await showImportPicker(
      context,
      title: context.l10n.chooseImportContent,
      options: [
        ImportOption(
          key: d.webId,
          label: label,
          detail: context.l10n.itemsN(items.length),
          conflict: lib.previewMerge(payload).overwrite,
        ),
      ],
    );
    if (picked == null || picked.isEmpty) return null;
    final s = (await ref
        .read(tagCloudBackupProvider)
        .withResolver(
          (resolve) => lib.mergeBackup(payload, resolvePreview: resolve),
        ))[cat];
    return (
      rows: [(label, l.addedUpdated(s?.added ?? 0, s?.updated ?? 0))],
      errors: const <String>[],
    );
  }

  // ---- 文件导出 ----

  /// 灵感库(含预览原图、标签池、法典收藏)与 Vibe 库(含编码)打成一个 zip。
  Future<void> _exportBackup() async {
    if (!_idle) return;
    final tagN = ref.read(tagLibraryProvider).value?.entries.length ?? 0;
    final vibeN = ref.read(vibeLibraryProvider).value?.length ?? 0;
    final l = context.l10n;
    if (tagN == 0 && vibeN == 0) {
      hintSnack(context, l.nothingToExport, icon: Icons.info_outline);
      return;
    }
    final picked = await showImportPicker(
      context,
      title: l.chooseExportContent,
      confirmLabel: l.export,
      mergeHint: false,
      options: [
        ImportOption(
          key: 'tag',
          label: l.inspirationLibrary,
          detail: l.itemsN(tagN),
          enabled: tagN > 0,
        ),
        ImportOption(
          key: 'vibe',
          label: 'Vibe',
          detail: l.itemsN(vibeN),
          enabled: vibeN > 0,
        ),
      ],
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    setState(() {
      _busy = 'export';
      _progress = '';
    });
    File? zip;
    try {
      zip = await ref
          .read(localBackupProvider)
          .export(
            inspiration: picked.contains('tag'),
            vibes: picked.contains('vibe'),
            onProgress: _tick,
          );
      if (!mounted) return;
      setState(() => _progress = '');
      final now = DateTime.now();
      final date =
          '${now.year}${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}';
      final path = await saveFileAs(
        zip,
        fileName: 'plana_backup_$date.zip',
        mime: 'application/zip',
      );
      if (path != null && mounted) {
        hintSnack(context, l.exported, icon: Icons.check_circle_outline);
      }
    } on PlatformException catch (e) {
      if (mounted) {
        hintSnack(
          context,
          l.exportFailed(e.message ?? e.code),
          icon: Icons.error_outline,
        );
      }
    } catch (e) {
      if (mounted) {
        hintSnack(
          context,
          l.exportFailed(friendlyError(e)),
          icon: Icons.error_outline,
        );
      }
    } finally {
      try {
        await zip?.delete();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _busy = null;
          _progress = '';
        });
      }
    }
  }

  /// 云端硬盘里某一块的条数与时间。
  String _driveStatus(DriveSection? s) {
    final l = context.l10n;
    if (_driveLoading) return l.readingProgress;
    if (!_driveRead) return l.readFailed;
    return s == null ? l.noBackupYet : '${l.itemsN(s.count)} · ${_when(s.at, l)}';
  }

  static String _when(DateTime t, AppLocalizations l) {
    final d = DateTime.now().difference(t);
    return d.inMinutes < 1
        ? l.justNow
        : d.inHours < 1
        ? l.minutesAgoN(d.inMinutes)
        : d.inDays < 1
        ? l.hoursAgoN(d.inHours)
        : d.inDays < 30
        ? l.daysAgoN(d.inDays)
        : '${t.year}-${t.month.toString().padLeft(2, '0')}-'
              '${t.day.toString().padLeft(2, '0')}';
  }

  /// 动作行在跑时的右侧值:进度或「处理中…」。
  String? _busyValue(String tag) => _busy == tag
      ? (_progress.isEmpty ? context.l10n.processing : _progress)
      : null;

  /// 云端任务那两行的右侧值。
  String? _jobValue(CloudJobState job, String kind) {
    if (_busy == '$kind-check') return _progress;
    if (job.kind != kind) return null;
    return job.progress.isEmpty ? context.l10n.processing : job.progress;
  }

  @override
  Widget build(BuildContext context) {
    final job = ref.watch(cloudJobProvider);
    final driveEmail = ref.watch(googleDriveAuthProvider);
    ref.listen(cloudJobProvider, (prev, next) {
      if (prev?.busy != true || next.busy) return;
      _showJobResult(next);
      _loadDrive();
    });
    final idle = _busy == null && !job.busy;
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.backup)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
        children: [
          if (supportsGoogleDriveBackup) ...[
            SettingsLabel(context.l10n.googleDrive),
            SettingsCard(
              children: [
                SettingsRow(
                  icon: Icons.account_circle_outlined,
                  title: context.l10n.account,
                  value: _busy == 'drive-connect'
                      ? context.l10n.connecting
                      : (driveEmail ?? context.l10n.notConnected),
                  onTap: idle ? _driveAccount : null,
                ),
                if (driveEmail != null) ...[
                  SettingsRow(
                    icon: Icons.enhanced_encryption_outlined,
                    title: context.l10n.vaultTitle,
                    value: switch (_driveVaultState) {
                      DriveVaultUiState.compatible => context.l10n.vaultOff,
                      DriveVaultUiState.enabled => context.l10n.vaultOn,
                      DriveVaultUiState.locked => context.l10n.vaultNeedsUnlock,
                    },
                    valueColor: _driveVaultState == DriveVaultUiState.locked
                        ? context.scheme.error
                        : null,
                    onTap: idle ? _driveVault : null,
                  ),
                  SettingsRow(
                    icon: Icons.lightbulb_outline,
                    title: context.l10n.inspirationLibrary,
                    value: _driveStatus(_drive?.tags),
                  ),
                  SettingsRow(
                    icon: Icons.palette_outlined,
                    title: 'Vibe',
                    value: _driveStatus(_drive?.vibes),
                  ),
                ],
                SettingsRow(
                  icon: Icons.cloud_upload_outlined,
                  title: context.l10n.backupToDrive,
                  value: _jobValue(job, 'drive-backup'),
                  onTap: idle ? _driveBackup : null,
                ),
                SettingsRow(
                  icon: Icons.cloud_download_outlined,
                  title: context.l10n.restoreFromDrive,
                  value: _jobValue(job, 'drive-restore'),
                  onTap: idle ? _driveRestore : null,
                ),
                if (driveEmail != null &&
                    _driveVaultState != DriveVaultUiState.compatible)
                  SettingsRow(
                    icon: Icons.history_outlined,
                    title: context.l10n.vaultImportCompatible,
                    onTap: idle
                        ? () => _driveRestore(fromCompatible: true)
                        : null,
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          SettingsLabel(context.l10n.importLabel),
          SettingsCard(
            children: [
              SettingsRow(
                icon: Icons.folder_open_outlined,
                title: context.l10n.selectBackupFile,
                value: _busyValue('import'),
                onTap: idle ? _importFile : null,
              ),
            ],
          ),
          if (_result case final r?) ...[
            const SizedBox(height: 10),
            _ResultCard(r),
          ],
          const SizedBox(height: 16),
          SettingsLabel(context.l10n.export),
          SettingsCard(
            children: [
              SettingsRow(
                icon: Icons.save_alt_outlined,
                title: context.l10n.exportToFile,
                value: _busyValue('export'),
                onTap: idle ? _exportBackup : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 导入结果:逐类结果行 + 失败原因。
class _ResultCard extends StatelessWidget {
  const _ResultCard(this.result);

  final WebBackupImportOutcome result;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return SettingsCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                context.l10n.importResult,
                style: context.texts.bodyMedium!.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              for (final (k, v) in result.rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Expanded(child: Text(k, style: context.texts.bodyMedium)),
                      Text(
                        v,
                        style: mono(
                          context,
                          size: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              for (final e in result.errors)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    e,
                    style: context.texts.bodySmall!.copyWith(
                      color: scheme.error,
                      height: 1.5,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
