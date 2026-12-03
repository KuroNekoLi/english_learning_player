import 'dart:typed_data';

/// Optional, bounded seek hint for a self-contained, unfragmented AAC M4A.
/// Only uses a complete moov and an mdat header in an already cached prefix.
/// No extra origin reads. Unsupported timing or layout returns null.
/// This is a prefetch hint, never a decoder seek or authorization decision.
int? m4aResumeByteOffset(Uint8List prefix, int fileLength, int positionMs) {
  if (positionMs <= 0 ||
      prefix.length > 1024 * 1024 ||
      prefix.length > fileLength ||
      fileLength <= 0) {
    return null;
  }
  try {
    return _Index(prefix, fileLength).offset(positionMs);
  } on FormatException {
    return null;
  } on RangeError {
    return null;
  }
}

typedef _Box = ({String type, int start, int end});

final class _Index {
  _Index(Uint8List bytes, this.fileLength) : data = ByteData.sublistView(bytes);
  final ByteData data;
  final int fileLength;
  static const maxSamples = 262144;
  int u(int at) => data.getUint32(at);
  Never bad() => throw const FormatException('Unsupported M4A index');
  int value(_Box b, int at) {
    if (at < b.start || at + 4 > b.end) bad();
    return u(at);
  }

  _Box box(int at, int limit) {
    if (at + 8 > limit || at + 8 > data.lengthInBytes) bad();
    var length = u(at);
    final type = String.fromCharCodes(
      List.generate(4, (i) => data.getUint8(at + 4 + i)),
    );
    var header = 8;
    if (length == 1) {
      if (at + 16 > limit || at + 16 > data.lengthInBytes) bad();
      length = data.getUint64(at + 8);
      header = 16;
    }
    if (length == 0) length = limit - at;
    if (length < header || length > limit - at || type == 'uuid') bad();
    return (type: type, start: at + header, end: at + length);
  }

  List<_Box> children(_Box parent) {
    if (parent.end > data.lengthInBytes) bad();
    final result = <_Box>[];
    var at = parent.start;
    while (at < parent.end) {
      if (result.length >= 1024) bad();
      final b = box(at, parent.end);
      result.add(b);
      at = b.end;
    }
    return result;
  }

  _Box one(List<_Box> boxes, String type) {
    final found = boxes.where((b) => b.type == type).toList();
    if (found.length != 1) bad();
    return found.single;
  }

  void no(List<_Box> boxes, Set<String> types) {
    if (boxes.any((b) => types.contains(b.type))) bad();
  }

  int count(_Box b, int stride, {int header = 8}) {
    if (value(b, b.start) != 0) bad();
    final n = value(b, b.start + header - 4);
    if (n <= 0 || n > maxSamples || b.end - b.start != header + n * stride) {
      bad();
    }
    return n;
  }

  int timescale(_Box b) {
    final version = value(b, b.start) >> 24;
    final n = value(
      b,
      b.start +
          (version == 0
              ? 12
              : version == 1
              ? 20
              : bad()),
    );
    if (n <= 0 || n > 1000000000) bad();
    return n;
  }

  int? offset(int positionMs) {
    if (positionMs > 7 * 24 * 3600000) return null;
    _Box? moov, mdat;
    var at = 0;
    var topLevelCount = 0;
    while (at + 8 <= data.lengthInBytes) {
      if (++topLevelCount > 1024) return null;
      final b = box(at, fileLength);
      if (b.type == 'moof') return null;
      if (b.type == 'moov') {
        if (moov != null || b.end > data.lengthInBytes) return null;
        moov = b;
      }
      if (b.type == 'mdat') {
        mdat = b;
        break;
      }
      at = b.end;
    }
    if (moov == null || mdat == null || mdat.start < moov.end) return null;
    final movie = children(moov);
    no(movie, {'mvex'});
    final track = children(one(movie, 'trak'));
    final media = children(one(track, 'mdia'));
    final hdlr = one(media, 'hdlr');
    if (value(hdlr, hdlr.start + 8) != 0x736f756e) return null; // soun
    final scale = timescale(one(media, 'mdhd'));
    var target = positionMs * scale ~/ 1000;
    // Only one simple, normal-rate edit is supported. Complex edit lists,
    // empty edits and non-unit rate require decoder-specific mapping.
    final edits = track.where((b) => b.type == 'edts').toList();
    if (edits.isNotEmpty) {
      if (edits.length != 1) return null;
      final elst = one(children(edits.single), 'elst');
      if (value(elst, elst.start) != 0 ||
          value(elst, elst.start + 4) != 1 ||
          elst.end - elst.start != 20 ||
          value(elst, elst.start + 16) != 0x10000) {
        return null;
      }
      final duration = value(elst, elst.start + 8);
      final mediaTime = value(elst, elst.start + 12);
      final movieScale = timescale(one(movie, 'mvhd'));
      if (mediaTime >= 0x80000000 ||
          positionMs * movieScale >= duration * 1000) {
        return null;
      }
      target += mediaTime;
    }
    final minf = children(one(media, 'minf'));
    final stbl = children(one(minf, 'stbl'));
    no(stbl, {'ctts', 'stz2', 'senc', 'saio', 'saiz'});
    final stsd = one(stbl, 'stsd');
    if (value(stsd, stsd.start) != 0 || value(stsd, stsd.start + 4) != 1) {
      return null;
    }
    final entry = box(stsd.start + 8, stsd.end);
    if (entry.type != 'mp4a' ||
        entry.end != stsd.end ||
        entry.start + 8 > entry.end ||
        data.getUint16(entry.start + 6) != 1) {
      return null;
    }
    // Verify self-contained data reference; reject external media.
    final dref = one(children(one(minf, 'dinf')), 'dref');
    if (value(dref, dref.start) != 0 || value(dref, dref.start + 4) != 1) {
      return null;
    }
    final url = box(dref.start + 8, dref.end);
    if (url.type != 'url ' ||
        url.end != dref.end ||
        value(url, url.start) != 1) {
      return null;
    }
    final stts = one(stbl, 'stts');
    final nt = count(stts, 8);
    var elapsed = 0, samples = 0;
    int? selected;
    for (var i = 0; i < nt; i++) {
      final n = value(stts, stts.start + 8 + i * 8),
          delta = value(stts, stts.start + 12 + i * 8);
      if (n <= 0 || delta <= 0 || samples + n > maxSamples) return null;
      final end = elapsed + n * delta;
      if (selected == null && target >= elapsed && target < end) {
        selected = samples + (target - elapsed) ~/ delta;
      }
      elapsed = end;
      samples += n;
    }
    if (selected == null) return null;
    final sz = one(stbl, 'stsz');
    if (value(sz, sz.start) != 0 || value(sz, sz.start + 8) != samples) {
      return null;
    }
    final constant = value(sz, sz.start + 4);
    if (sz.end - sz.start != 12 + (constant == 0 ? samples * 4 : 0)) {
      return null;
    }
    final offsets = stbl
        .where((b) => b.type == 'stco' || b.type == 'co64')
        .toList();
    if (offsets.length != 1) return null;
    final co = offsets.single, stride = co.type == 'co64' ? 8 : 4;
    final chunks = count(co, stride);
    final sc = one(stbl, 'stsc'), runs = count(sc, 12);
    var sample = 0, run = 0, priorEnd = mdat.start;
    int? answer;
    if (value(sc, sc.start + 8) != 1) return null;
    for (var i = 0; i < runs; i++) {
      final first = value(sc, sc.start + 8 + i * 12);
      final per = value(sc, sc.start + 12 + i * 12);
      if (first < 1 ||
          first > chunks ||
          per < 1 ||
          per > samples ||
          value(sc, sc.start + 16 + i * 12) != 1 ||
          (i > 0 && first <= value(sc, sc.start + 8 + (i - 1) * 12))) {
        return null;
      }
    }
    for (var chunk = 1; chunk <= chunks; chunk++) {
      if (run + 1 < runs && value(sc, sc.start + 8 + (run + 1) * 12) == chunk) {
        run++;
      }
      final per = value(sc, sc.start + 12 + run * 12);
      if (sample + per > samples) return null;
      final addr = co.start + 8 + (chunk - 1) * stride;
      var pos = stride == 8 ? data.getUint64(addr) : u(addr);
      if (pos < priorEnd || pos >= mdat.end) return null;
      for (var j = 0; j < per; j++, sample++) {
        final size = constant == 0
            ? value(sz, sz.start + 12 + sample * 4)
            : constant;
        if (size <= 0 || size > mdat.end - pos) return null;
        if (sample == selected) answer = pos;
        pos += size;
      }
      priorEnd = pos;
    }
    return sample == samples ? answer : null;
  }
}
