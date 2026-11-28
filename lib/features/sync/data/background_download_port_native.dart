import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';

import 'background_download_contracts.dart';

BackgroundDownloadPort? createBackgroundDownloadPort() {
  if (!Platform.isAndroid && !Platform.isIOS) return null;
  return _NativeBackgroundDownloadPort();
}

Future<void> initializeBackgroundDownloads() async {
  if (!Platform.isAndroid && !Platform.isIOS) return;
  // Do not reschedule orphaned tasks here. The sync service must re-check the
  // active UID and device consent before it calls getOrStart().
  await FileDownloader().start(
    autoCleanDatabase: false,
    doRescheduleKilledTasks: false,
  );
}

Future<void> cancelBackgroundDownloads(String ownerUid) async {
  if (!Platform.isAndroid && !Platform.isIOS) return;
  await FileDownloader().cancelAll(
    group: backgroundDownloadOwnerGroup(ownerUid),
  );
}

String backgroundDownloadOwnerGroup(String ownerUid) =>
    'elp-cloud-${sha256.convert(ownerUid.codeUnits)}';

final class _NativeBackgroundDownloadPort implements BackgroundDownloadPort {
  @override
  Future<BackgroundDownloadedFile> download(
    BackgroundDownloadRequest request, {
    void Function(double progress)? onProgress,
  }) async {
    final downloader = FileDownloader();
    final task = DownloadTask(
      taskId: request.taskId,
      group: request.group,
      url: request.url.toString(),
      headers: request.headers,
      filename: request.filename,
      directory: request.directory,
      baseDirectory: BaseDirectory.applicationSupport,
      updates: Updates.statusAndProgress,
      retries: 3,
      allowPause: true,
      transferHints: const {TransferHint.largeFile},
      displayName: '教材下載',
    );
    var transfer = await downloader.transfers.getOrStart(task);
    if (transfer.status == TaskStatus.paused) {
      final resumed = await transfer.resume();
      if (!resumed) {
        await downloader.database.deleteRecordWithId(request.taskId);
        transfer = await downloader.transfers.start(task);
      }
    } else if (transfer.status.isNotFinalState) {
      final nativeTaskIds = (await downloader.allTasks(allGroups: true))
          .map((nativeTask) => nativeTask.taskId)
          .toSet();
      if (!nativeTaskIds.contains(request.taskId)) {
        await downloader.database.deleteRecordWithId(request.taskId);
        transfer = await downloader.transfers.start(task);
      }
    }
    void publishProgress() {
      final value = transfer.progressNotifier.value;
      if (value case final progress? when progress >= 0 && progress <= 1) {
        onProgress?.call(progress);
      }
    }

    transfer.progressNotifier.addListener(publishProgress);
    publishProgress();
    try {
      final file = await transfer.file;
      publishProgress();
      return _NativeDownloadedFile(
        file: file,
        taskId: request.taskId,
        downloader: downloader,
      );
    } finally {
      transfer.progressNotifier.removeListener(publishProgress);
    }
  }

  @override
  Future<void> cancelOwner(String ownerUid) =>
      cancelBackgroundDownloads(ownerUid);
}

final class _NativeDownloadedFile implements BackgroundDownloadedFile {
  const _NativeDownloadedFile({
    required this.file,
    required this.taskId,
    required this.downloader,
  });

  final File file;
  final String taskId;
  final FileDownloader downloader;

  @override
  Stream<List<int>> openRead() => file.openRead();

  @override
  Future<void> dispose() async {
    if (await file.exists()) await file.delete();
    await downloader.database.deleteRecordWithId(taskId);
  }
}
