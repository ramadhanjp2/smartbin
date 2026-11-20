import 'dart:convert';
import 'dart:typed_data';

final _contentLength = RegExp(r'content-length:\s*(\d+)', caseSensitive: false);
const _headerEnd = [13, 10, 13, 10]; // \r\n\r\n
const _maxFrameBytes = 5 * 1024 * 1024;

/// Memecah aliran `multipart/x-mixed-replace` (MJPEG) menjadi frame JPEG.
/// Setiap bagian wajib memiliki header `Content-Length` (dikirim ai_service/backend).
Stream<Uint8List> mjpegFrames(Stream<List<int>> bytes) async* {
  var buffer = Uint8List(0);
  await for (final chunk in bytes) {
    final merged = Uint8List(buffer.length + chunk.length)
      ..setRange(0, buffer.length, buffer)
      ..setRange(buffer.length, buffer.length + chunk.length, chunk);
    buffer = merged;
    while (true) {
      final headerAt = _indexOf(buffer, _headerEnd);
      if (headerAt < 0) {
        // Bukan MJPEG yang valid: buang agar memori tidak membengkak.
        if (buffer.length > 4096) buffer = Uint8List(0);
        break;
      }
      final header = latin1.decode(buffer.sublist(0, headerAt), allowInvalid: true);
      final match = _contentLength.firstMatch(header);
      final start = headerAt + _headerEnd.length;
      if (match == null) {
        buffer = Uint8List.sublistView(buffer, start);
        continue;
      }
      final length = int.parse(match.group(1)!);
      if (length <= 0 || length > _maxFrameBytes) {
        throw const FormatException('Ukuran frame MJPEG tidak valid.');
      }
      if (buffer.length < start + length) break; // frame belum lengkap
      yield Uint8List.fromList(Uint8List.sublistView(buffer, start, start + length));
      buffer = Uint8List.sublistView(buffer, start + length);
    }
  }
}

int _indexOf(Uint8List data, List<int> pattern) {
  final last = data.length - pattern.length;
  for (var i = 0; i <= last; i++) {
    var match = true;
    for (var j = 0; j < pattern.length; j++) {
      if (data[i + j] != pattern[j]) {
        match = false;
        break;
      }
    }
    if (match) return i;
  }
  return -1;
}
