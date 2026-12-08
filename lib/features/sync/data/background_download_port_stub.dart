import 'background_download_contracts.dart';

BackgroundDownloadPort? createBackgroundDownloadPort() => null;

Future<void> initializeBackgroundDownloads() async {}

Future<void> cancelBackgroundDownloads(String ownerUid) async {}

String backgroundDownloadOwnerGroup(String ownerUid) => 'elp-cloud-unavailable';

Future<void> resetBackgroundDownloads(String ownerUid) async {}
