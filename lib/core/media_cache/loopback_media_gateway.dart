import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../audio/audio_engine.dart';
import 'adaptive_prefetch_budget.dart';
import 'range_fetcher.dart';
import 'native_cached_playback.dart';

/// One ephemeral IPv4 loopback listener per playback lease. No remote URL
/// or identity is present in the capability URI. Closing revokes all clients.
final class LoopbackMediaGateway implements LoopbackByteSource {
  LoopbackMediaGateway._(
    this.source,
    this._server,
    this._path,
    this.budget,
    this.chunkBytes,
    this._diagnostic,
  );
  final MediaByteSource source;
  final HttpServer _server;
  String _path;
  final void Function(Map<String, Object?>)? _diagnostic;
  int _generation = 0;
  int _sequence = 0;
  final AdaptivePrefetchBudget budget;
  final int chunkBytes;
  final _requests = <RangeCancellation, int>{};
  final _sockets = <RangeCancellation, Socket>{};
  bool _closed = false;
  int deliveredBytes = 0;

  static Future<LoopbackMediaGateway> start(
    MediaByteSource source, {
    int chunkBytes = 256 * 1024,
    AdaptivePrefetchBudget? budget,
    void Function(Map<String, Object?>)? diagnostic,
  }) async {
    final policy = budget ?? AdaptivePrefetchBudget();
    if (chunkBytes <= 0 ||
        chunkBytes > policy.burstBytes ||
        source.byteLength <= 0) {
      throw ArgumentError('Invalid gateway source');
    }
    if (source is NativeCachedPlayback) source.originBudget = policy;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.idleTimeout = const Duration(seconds: 30);
    final gateway = LoopbackMediaGateway._(
      source,
      server,
      _newPath(),
      policy,
      chunkBytes,
      diagnostic,
    );
    server.listen((request) => unawaited(gateway._handle(request)));
    return gateway;
  }

  static String _newPath() {
    final random = Random.secure();
    final capability = base64Url.encode(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    return '/media/$capability';
  }

  void _log(Map<String, Object?> values) {
    _diagnostic?.call({'generation': _generation, ...values});
  }

  @override
  Future<Uri> rebuildPlaybackUri() async {
    if (_closed) throw StateError('Gateway closed');
    await validate();
    _generation++;
    _path = _newPath();
    for (final request in _requests.keys.toList()) {
      request.cancel();
    }
    _log({'event': 'rotate', 'oldRequests': _requests.length});
    return playbackUri;
  }

  @override
  void playbackProgress(int positionMs, int bufferedMs) =>
      budget.progress(positionMs, bufferedMs);

  @override
  void playbackSeek(int fromMs, int toMs, int bufferedMs) =>
      budget.seek(fromMs, toMs, bufferedMs);

  @override
  void playbackClip(TimeRange? range) => budget.clip(range != null);

  @override
  Uri get playbackUri =>
      Uri(scheme: 'http', host: '127.0.0.1', port: _server.port, path: _path);
  @override
  int get byteLength => source.byteLength;
  @override
  String get contentType => source.contentType;
  @override
  Future<void> validate() => source.validate();
  @override
  Future<Uri?> fallbackUri() =>
      _closed ? Future.value(null) : source.fallbackUri();
  @override
  Stream<List<int>> read(int start, int endExclusive) =>
      source.read(start, endExclusive);
  @override
  void configureDuration(Duration? duration) =>
      budget.configure(bytes: byteLength, duration: duration);
  @override
  void playbackPlaying(bool playing) => budget.setPlaying(playing);
  @override
  void playbackSpeed(double speed) => budget.setSpeed(speed);
  @override
  void playbackDiscontinuity() => budget.interactive();

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final cancellation = RangeCancellation();
    var committed = false;
    var handoff = false;
    var complete = false;
    final generation = _generation;
    final id = ++_sequence;
    var sent = 0;
    var status = 0;
    StreamIterator<List<int>>? iterator;
    Socket? socket;
    StreamSubscription<List<int>>? peer;
    unawaited(
      response.done.then<void>(
        (_) {
          if (!handoff) cancellation.cancel();
        },
        onError: (Object _, StackTrace _) {
          if (!handoff) cancellation.cancel();
        },
      ),
    );
    try {
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.headers.set('X-Content-Type-Options', 'nosniff');
      // One HTTP exchange per socket. After preflight, own the socket so
      // a peer disconnect is observable even while waiting on origin credit.
      response.persistentConnection = false;
      response.bufferOutput = false;
      if (_closed ||
          request.uri.path != _path ||
          request.uri.hasQuery ||
          request.uri.hasFragment ||
          request.headers.value(HttpHeaders.hostHeader) !=
              '127.0.0.1:${_server.port}' ||
          request.headers.value('origin') != null) {
        response.statusCode = 404;
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = 405;
        response.headers.set('allow', 'GET, HEAD');
        return;
      }
      if (_requests.values.where((g) => g == generation).length >= 8) {
        response.statusCode = 503;
        _log({'event': 'overload', 'id': id, 'active': _requests.length});
        return;
      }
      _requests[cancellation] = generation;
      await validate();
      cancellation.check();
      final range = request.headers.value(HttpHeaders.rangeHeader);
      final bounds = parseMediaRange(range, byteLength);
      if (bounds == null) {
        response.statusCode = 416;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$byteLength',
        );
        return;
      }
      final (start, end) = bounds;
      _log({
        'event': 'start',
        'id': id,
        'requestGeneration': generation,
        'start': start,
        'end': end,
        'active': _requests.length,
        'method': request.method,
      });
      response.statusCode = range == null ? 200 : 206;
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.contentType = ContentType.parse(contentType);
      response.contentLength = end - start;
      if (range != null) {
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${end - 1}/$byteLength',
        );
      }
      if (request.method == 'HEAD') return;

      var offset = start;
      while (offset < end) {
        cancellation.check();
        final limit = min(end, (offset ~/ chunkBytes + 1) * chunkBytes);
        // NativeRangeReader charges only actual origin misses. Cached
        // chunks should not compete for the network budget.
        await validate();
        cancellation.check();
        final media = source;
        iterator = StreamIterator(
          media is NativeCachedPlayback
              ? media.readCancellable(offset, limit, cancellation: cancellation)
              : media.read(offset, limit),
        );
        var count = 0;
        while (await Future.any([
          iterator.moveNext(),
          cancellation.whenCancelled.then((_) => false),
        ])) {
          final bytes = iterator.current;
          await validate();
          cancellation.check();
          if (bytes.isEmpty || count + bytes.length > limit - offset) {
            throw const FormatException('Invalid source chunk');
          }
          if (socket == null) {
            handoff = true;
            socket = await response.detachSocket(writeHeaders: true);
            committed = true;
            _sockets[cancellation] = socket;
            final owned = socket;
            unawaited(
              owned.done.then<void>(
                (_) => cancellation.cancel(),
                onError: (Object _, StackTrace _) => cancellation.cancel(),
              ),
            );
            peer = owned.listen(
              (_) {
                // No pipelining or request body on this connection.
                cancellation.cancel();
              },
              onDone: cancellation.cancel,
              onError: (Object _, StackTrace _) => cancellation.cancel(),
            );
            cancellation.check();
          }
          socket.add(bytes);
          // Backpressure + separate budget: flush alone does not guarantee
          // native decoder consumption or prevent eager reads.
          await Future.any([socket.flush(), cancellation.whenCancelled]);
          cancellation.check();
          count += bytes.length;
          deliveredBytes += bytes.length;
          sent += bytes.length;
        }
        cancellation.check();
        await iterator.cancel();
        iterator = null;
        if (count != limit - offset) {
          throw const FormatException('Truncated source chunk');
        }
        offset = limit;
      }
      complete = true;
    } catch (error) {
      _log({
        'event': 'error',
        'id': id,
        'requestGeneration': generation,
        'type': error.runtimeType.toString(),
        'cancelled': cancellation.cancelled,
        'failure': error is RangeFetchException ? error.failure.name : null,
        'sent': sent,
      });
      if (!committed && !cancellation.cancelled) {
        response.headers.removeAll(HttpHeaders.contentRangeHeader);
        response.contentLength = 0;
        response.statusCode =
            error is RangeFetchException &&
                error.failure == RangeFailure.unauthorized
            ? 403
            : 502;
      }
      // Once headers/body have started, a short response is an error, never
      // a successful fake EOF or a redirect to a signed URL.
    } finally {
      status = response.statusCode;
      _log({
        'event': 'end',
        'id': id,
        'requestGeneration': generation,
        'status': status,
        'sent': sent,
        'cancelled': cancellation.cancelled,
      });
      cancellation.cancel();
      _requests.remove(cancellation);
      _sockets.remove(cancellation);
      try {
        await iterator?.cancel();
      } catch (_) {}
      if (socket != null) {
        // All successful body writes were flushed before reaching here.
        // Never leave a detached socket alive after source revocation.
        if (complete) {
          try {
            await socket.flush();
            await socket.close();
          } catch (_) {}
        }
        socket.destroy();
        try {
          await peer?.cancel();
        } catch (_) {}
      } else {
        try {
          await response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    budget.setPlaying(false);
    for (final request in _requests.keys.toList()) {
      request.cancel();
    }
    for (final socket in _sockets.values.toList()) {
      socket.destroy();
    }
    await _server.close(force: true);
  }
}

/// Inclusive HTTP range converted to a half-open interval. No multipart.
(int, int)? parseMediaRange(String? range, int length) {
  if (length <= 0) return null;
  if (range == null) return (0, length);
  final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
  if (match == null) return null;
  final first = match[1]!;
  final last = match[2]!;
  if (first.isEmpty) {
    final suffix = int.tryParse(last);
    if (suffix == null || suffix <= 0) return null;
    return (max(0, length - suffix), length);
  }
  final start = int.tryParse(first);
  final finish = last.isEmpty ? length - 1 : int.tryParse(last);
  if (start == null ||
      finish == null ||
      start < 0 ||
      start >= length ||
      finish < start) {
    return null;
  }
  return (start, min(length - 1, finish) + 1);
}
