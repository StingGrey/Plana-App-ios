import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/live_progress/live_progress.dart';
import '../inspiration/tag_library.dart';
import '../../core/net/google_drive.dart';
import '../../core/store/storage_stats.dart' show fmtBytes;
import '../../core/util/friendly_error.dart';
import '../../l10n/l10n.dart';
import 'drive_backup.dart';
import 'drive_crypto.dart';
import 'drive_vault.dart';

/// 云端备份 / 恢复的进行状态。
class CloudJobState {
  const CloudJobState({this.kind, this.progress = '', this.result});

  /// drive-backup | drive-restore;null = 空闲。
  final String? kind;

  /// 整体百分比(「42%」);空 = 还算不出来。
  final String progress;

  /// 最近一次结束的结果,备份页取走后清掉。
  final ({String text, bool ok})? result;

  bool get busy => kind != null;
}

final cloudJobProvider = NotifierProvider<CloudJob, CloudJobState>(
  CloudJob.new,
);

/// 云端备份 / 恢复跑在页面之外:离开备份页、切到后台都照常进行。跑的时候拉起前台
/// 服务保活,通知栏显示进度;在后台跑完留一条结果通知。
class CloudJob extends Notifier<CloudJobState> {
  @override
  CloudJobState build() => const CloudJobState();

  DateTime _notifiedAt = DateTime(0);

  /// 各阶段在整体进度里的分量(字节或件数,按阶段名),每个任务开始时登记;
  /// 没登记的阶段不计入整体进度。
  final _weights = <String, int>{};
  final _fracs = <String, double>{};

  /// 备份页把结果提示过了。
  void takeResult() {
    if (state.result != null) state = CloudJobState(kind: state.kind);
  }

  /// 备份到 Google 云端硬盘([plan] 是选内容前比对好的)。
  Future<void> driveBackup(
    DriveBackupPlan plan, {
    required bool inspiration,
    required bool vibes,
    bool overwrite = false,
  }) => _run('drive-backup', l10nNow.backingUpToDrive, l10nNow.backup, (
    done,
    failed,
  ) async {
    final l = l10nNow;
    if (inspiration) {
      _weights[l.driveStageUploadPreviews] = plan.previewBytes;
    }
    if (vibes) _weights[l.driveStageUploadVibes] = plan.vibeBytes;
    final r = await ref
        .read(driveBackupProvider)
        .backup(
          plan,
          inspiration: inspiration,
          vibes: vibes,
          overwrite: overwrite,
          onProgress: (label, d, t, bd, bt) =>
              _report(label, d, t, bytesDone: bd, bytesTotal: bt),
        );
    if (inspiration) {
      final pics = [
        if (r.previews > 0) l.previewsUploadedN(r.previews),
        if (r.receivedEntries > 0) l.importedWith(l.itemsN(r.receivedEntries)),
        if (r.previewsFailed > 0) l.previewsFailedN(r.previewsFailed),
      ].join(' · ');
      (r.previewsFailed > 0 ? failed : done).add(
        '${l.inspirationLibrary} ${l.itemsN(r.entries)}'
        '${pics.isEmpty ? '' : ' · $pics'}',
      );
    }
    if (vibes) {
      final skipped = (plan.vibes.length - r.vibes - r.vibesFailed).clamp(
        0,
        plan.vibes.length,
      );
      final text = _vibeText(r.vibes, 0, skipped, r.vibesFailed, l.backup);
      final summary = [
        if (r.receivedVibes == 0 || skipped + r.vibes > 0) text,
        if (r.receivedVibes > 0) l.importedWith(l.itemsN(r.receivedVibes)),
      ].join(' · ');
      (r.vibesFailed > 0 ? failed : done).add('Vibe $summary');
    }
  });

  /// 从 Google 云端硬盘恢复最新那份备份。
  Future<void> driveRestore(
    DriveSnapshot snap, {
    required bool inspiration,
    required bool vibes,
  }) => _run('drive-restore', l10nNow.restoringFromDrive, l10nNow.restore, (
    done,
    failed,
  ) async {
    final l = l10nNow;
    if (snap.inspiration case final j? when inspiration) {
      _weights[l.driveStageRestorePreviews] = TagLibrary.previewRefCount(
        j['categories'] is Map<String, dynamic>
            ? j['categories'] as Map<String, dynamic>
            : const {},
        custom: j['custom'] is Map<String, dynamic>
            ? j['custom'] as Map<String, dynamic>
            : null,
      );
    }
    if (vibes) _weights[l.driveStageRestoreVibes] = snap.vibes.length;
    _report(l.driveRestoring, 0, 0);
    final r = await ref
        .read(driveBackupProvider)
        .restore(
          snap,
          inspiration: inspiration,
          vibes: vibes,
          onProgress: _report,
        );
    if (r.stat case final stat?) {
      final added = stat.values.fold(0, (a, s) => a + s.added);
      final updated = stat.values.fold(0, (a, s) => a + s.updated);
      done.add('${l.inspirationLibrary} ${l.addedUpdated(added, updated)}');
    }
    if (vibes) {
      if (r.vibesFailed > 0) {
        failed.add(
          r.vibes > 0
              ? l.vibeRestoredPartial(r.vibes, r.vibesFailed)
              : l.vibeFailedN(r.vibesFailed),
        );
      } else {
        done.add('Vibe ${l.itemsN(r.vibes)}');
      }
    }
  });

  Future<void> _run(
    String kind,
    String title,
    String verb,
    Future<void> Function(List<String> done, List<String> failed) body,
  ) async {
    if (state.busy) return;
    state = CloudJobState(kind: kind);
    _weights.clear();
    _fracs.clear();
    LiveProgress.instance.beginBackup(title);
    final done = <String>[], failed = <String>[];
    try {
      await body(done, failed);
    } catch (e) {
      failed.add(_errText(e));
    }
    final ok = failed.isEmpty;
    final l = l10nNow;
    final text = ok
        ? l.jobDoneSummary(verb, done.join(' · '))
        : [...done, ...failed].join(' · ');
    final foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    LiveProgress.instance.endBackup(
      title: ok ? l.jobDoneTitle(verb) : l.jobPartialTitle(verb),
      text: text,
      success: ok,
      keep: !foreground,
    );
    state = CloudJobState(result: (text: text, ok: ok));
  }

  /// 报某阶段的进度(有字节数按字节,否则按件数),折成整体百分比:页面那行随时刷,
  /// 通知栏最多一秒一次,正文带上阶段明细。
  void _report(
    String label,
    int done,
    int total, {
    int bytesDone = 0,
    int bytesTotal = 0,
  }) {
    if (bytesTotal > 0) {
      _fracs[label] = (bytesDone / bytesTotal).clamp(0.0, 1.0);
    } else if (total > 0) {
      _fracs[label] = (done / total).clamp(0.0, 1.0);
    }
    final sum = _weights.values.fold(0, (a, b) => a + b);
    final pct = sum == 0
        ? null
        : (_weights.entries.fold(
                    0.0,
                    (a, e) => a + (_fracs[e.key] ?? 0) * e.value,
                  ) *
                  100 /
                  sum)
              .floor();
    state = CloudJobState(
      kind: state.kind,
      progress: pct == null ? '' : '$pct%',
    );
    final now = DateTime.now();
    if (now.difference(_notifiedAt) < const Duration(seconds: 1) &&
        done < total) {
      return;
    }
    _notifiedAt = now;
    LiveProgress.instance.updateBackup(
      cur: pct ?? 0,
      total: pct == null ? 0 : 100,
      text: [
        label,
        if (total > 0) '$done/$total',
        if (bytesTotal > 0) '${fmtBytes(bytesDone)} / ${fmtBytes(bytesTotal)}',
      ].join(' '),
      short: pct == null ? '' : '$pct%',
    );
  }

  static String _errText(Object e) => switch (e) {
    VaultProblem() => vaultErrorText(e),
    DriveException(:final message) ||
    FormatException(:final message) => message,
    _ => friendlyError(e),
  };

  static String _vibeText(
    int pushed,
    int added,
    int skipped,
    int failed,
    String pushedLabel, {
    int updated = 0,
  }) {
    final l = l10nNow;
    final s = [
      if (pushed > 0) '$pushedLabel $pushed',
      if (added > 0) l.countAdded(added),
      if (updated > 0) l.countUpdated(updated),
      if (skipped > 0) l.countSkipped(skipped),
      if (failed > 0) l.countFailed(failed),
    ].join(', ');
    return s.isEmpty ? l.upToDate : s;
  }
}
