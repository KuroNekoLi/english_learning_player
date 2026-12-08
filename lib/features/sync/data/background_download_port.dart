import 'background_download_port_stub.dart'
    if (dart.library.io) 'background_download_port_native.dart'
    as platform;
import 'background_download_contracts.dart';

export 'background_download_contracts.dart';

BackgroundDownloadPort? createBackgroundDownloadPort() =>
    platform.createBackgroundDownloadPort();

Future<void> initializeBackgroundDownloads() =>
    platform.initializeBackgroundDownloads();

Future<void> cancelBackgroundDownloads(String ownerUid) =>
    platform.cancelBackgroundDownloads(ownerUid);

String backgroundDownloadOwnerGroup(String ownerUid) =>
    platform.backgroundDownloadOwnerGroup(ownerUid);

Future<void> resetBackgroundDownloads(String ownerUid) =>
    platform.resetBackgroundDownloads(ownerUid);
