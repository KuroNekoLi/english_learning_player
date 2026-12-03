import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;

import '../diagnostics/playback_diagnostics.dart';

import 'remote_playback_descriptor.dart';

enum RangeFailure {
  cancelled,
  unauthorized,
  unsupported,
  invalidResponse,
  network,
}

final class RangeFetchException implements Exception {
  const RangeFetchException(this.failure);
  final RangeFailure failure;
  @override
  String toString() => 'RangeFetchException($failure)';
}

final class RangeCancellation {
  final _done = Completer<void>();
  bool get cancelled => _done.isCompleted;
  Future<void> get whenCancelled => _done.future;
  void cancel() {
    if (!cancelled) _done.complete();
  }

  void check() {
    if (cancelled) throw const RangeFetchException(RangeFailure.cancelled);
  }
}

abstract interface class RangeFetcher {
  Future<Uint8List> fetch(
    RemotePlaybackDescriptor descriptor,
    int start,
    int endExclusive,
    RangeCancellation cancellation,
  );
}

/// A fresh client per bounded request makes cancellation independent.
final class NativeRangeFetcher implements RangeFetcher {
  NativeRangeFetcher({
    required String bucket,
    this.timeout = const Duration(seconds: 20),
  }) : _endpoint = ((d) {
         final uri = d.uri;
         if (uri.scheme != 'https' ||
             uri.host != 'storage.googleapis.com' ||
             uri.port != 443 ||
             uri.userInfo.isNotEmpty ||
             uri.pathSegments.join('/') != '$bucket/${d.storagePath}' ||
             uri.queryParameters['X-Goog-Algorithm'] != 'GOOG4-RSA-SHA256' ||
             uri.queryParameters['X-Goog-Signature']?.isNotEmpty != true) {
           throw const RangeFetchException(RangeFailure.unauthorized);
         }
         return uri;
       });

  /// Explicit local fixture; not used by the production factory.
  NativeRangeFetcher.loopbackFixture(
    Uri endpoint, {
    this.timeout = const Duration(seconds: 5),
  }) : _endpoint = ((_) {
         if (endpoint.scheme != 'http' ||
             endpoint.host != '127.0.0.1' ||
             endpoint.userInfo.isNotEmpty) {
           throw ArgumentError('Fixture must use IPv4 loopback');
         }
         return endpoint;
       });

  final Uri Function(RemotePlaybackDescriptor) _endpoint;
  final Duration timeout;

  @override
  Future<Uint8List> fetch(
    RemotePlaybackDescriptor descriptor,
    int start,
    int endExclusive,
    RangeCancellation cancellation,
  ) async {
    if (start < 0 ||
        endExclusive <= start ||
        endExclusive > descriptor.byteLength) {
      throw RangeError('Invalid media byte range');
    }
    cancellation.check();
    if (kDebugMode) {
      PlaybackDiagnostics.eventFor(descriptor.materialId, 'origin_request', {
        'start': start,
        'end': endExclusive,
      });
    }
    final client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = timeout;
    var finished = false;
    unawaited(
      cancellation.whenCancelled.then((_) {
        if (!finished) client.close(force: true);
      }),
    );
    try {
      final req = await client.getUrl(_endpoint(descriptor)).timeout(timeout);
      cancellation.check();
      req.followRedirects = false;
      req.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=$start-${endExclusive - 1}',
      );
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await req.close().timeout(timeout);
      if (kDebugMode) {
        PlaybackDiagnostics.eventFor(descriptor.materialId, 'origin_response', {
          'start': start,
          'end': endExclusive,
          'status': response.statusCode,
        });
      }
      cancellation.check();
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw const RangeFetchException(RangeFailure.unauthorized);
      }
      if (response.statusCode == 200) {
        // Never drain a full response to an unsupported Range request.
        throw const RangeFetchException(RangeFailure.unsupported);
      }
      if (response.statusCode != 206) {
        throw RangeFetchException(
          response.statusCode >= 500
              ? RangeFailure.network
              : RangeFailure.invalidResponse,
        );
      }
      final expected = endExclusive - start;
      final range = response.headers.value(HttpHeaders.contentRangeHeader);
      final encoding = response.headers.value(
        HttpHeaders.contentEncodingHeader,
      );
      if (range !=
              'bytes $start-${endExclusive - 1}/${descriptor.byteLength}' ||
          (encoding != null && encoding.toLowerCase() != 'identity') ||
          (response.contentLength >= 0 && response.contentLength != expected)) {
        throw const RangeFetchException(RangeFailure.invalidResponse);
      }
      final mime = response.headers.contentType?.mimeType;
      if (mime != null &&
          mime != descriptor.mediaType &&
          mime != 'application/octet-stream') {
        throw const RangeFetchException(RangeFailure.invalidResponse);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final part in response.timeout(timeout)) {
        cancellation.check();
        if (bytes.length + part.length > expected) {
          throw const RangeFetchException(RangeFailure.invalidResponse);
        }
        bytes.add(part);
      }
      cancellation.check();
      if (bytes.length != expected) {
        throw const RangeFetchException(RangeFailure.invalidResponse);
      }
      if (kDebugMode) {
        PlaybackDiagnostics.eventFor(descriptor.materialId, 'origin_complete', {
          'start': start,
          'end': endExclusive,
          'bytes': bytes.length,
        });
      }
      return bytes.takeBytes();
    } on RangeFetchException catch (error) {
      if (kDebugMode) {
        PlaybackDiagnostics.eventFor(descriptor.materialId, 'origin_failure', {
          'start': start,
          'end': endExclusive,
          'failure': error.failure.name,
        });
      }
      rethrow;
    } on Exception catch (error) {
      if (kDebugMode) {
        PlaybackDiagnostics.eventFor(descriptor.materialId, 'origin_failure', {
          'start': start,
          'end': endExclusive,
          'failure': cancellation.cancelled
              ? 'cancelled'
              : error is TimeoutException
              ? 'timeout'
              : 'network',
        });
      }
      cancellation.check();
      throw const RangeFetchException(RangeFailure.network);
    } finally {
      finished = true;
      client.close(force: true);
    }
  }
}
