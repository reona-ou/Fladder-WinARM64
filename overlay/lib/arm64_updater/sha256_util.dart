import 'dart:io';
import 'dart:typed_data';

/// Pure-Dart FIPS 180-4 SHA-256 implementation so the overlay requires no extra
/// direct dependencies in upstream `pubspec.yaml`.
Future<String> computeFileSha256(File file) async {
  final hasher = _Sha256Sink();
  await for (final chunk in file.openRead()) {
    hasher.add(chunk);
  }
  return hasher.finalizeHex();
}

String sha256Hex(List<int> data) {
  final hasher = _Sha256Sink()..add(data);
  return hasher.finalizeHex();
}

class _Sha256Sink {
  static const List<int> _k = <int>[
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];

  final Uint32List _state = Uint32List.fromList(<int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ]);

  final Uint8List _buffer = Uint8List(64);
  final Uint32List _w = Uint32List(64);
  int _bufferLen = 0;
  int _totalBytes = 0;

  void add(List<int> data) {
    var offset = 0;
    var remaining = data.length;
    _totalBytes += remaining;

    if (_bufferLen > 0) {
      final take = remaining < (64 - _bufferLen) ? remaining : (64 - _bufferLen);
      _buffer.setRange(_bufferLen, _bufferLen + take, data, offset);
      _bufferLen += take;
      offset += take;
      remaining -= take;
      if (_bufferLen == 64) {
        _processBlock(_buffer, 0);
        _bufferLen = 0;
      }
    }

    while (remaining >= 64) {
      _processBlock(data, offset);
      offset += 64;
      remaining -= 64;
    }

    if (remaining > 0) {
      _buffer.setRange(0, remaining, data, offset);
      _bufferLen = remaining;
    }
  }

  String finalizeHex() {
    final bitLength = _totalBytes * 8;
    add(const <int>[0x80]);

    if (_bufferLen > 56) {
      while (_bufferLen < 64) {
        _buffer[_bufferLen++] = 0;
      }
      _processBlock(_buffer, 0);
      _bufferLen = 0;
    }

    while (_bufferLen < 56) {
      _buffer[_bufferLen++] = 0;
    }

    final highBits = (bitLength / 0x100000000).floor();
    final lowBits = bitLength & 0xFFFFFFFF;
    _buffer[56] = (highBits >> 24) & 0xFF;
    _buffer[57] = (highBits >> 16) & 0xFF;
    _buffer[58] = (highBits >> 8) & 0xFF;
    _buffer[59] = highBits & 0xFF;
    _buffer[60] = (lowBits >> 24) & 0xFF;
    _buffer[61] = (lowBits >> 16) & 0xFF;
    _buffer[62] = (lowBits >> 8) & 0xFF;
    _buffer[63] = lowBits & 0xFF;
    _processBlock(_buffer, 0);

    final out = StringBuffer();
    for (final word in _state) {
      out.write(word.toRadixString(16).padLeft(8, '0'));
    }
    return out.toString();
  }

  static int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xFFFFFFFF;

  void _processBlock(List<int> block, int offset) {
    for (var i = 0; i < 16; i++) {
      final base = offset + (i * 4);
      _w[i] = ((block[base] & 0xFF) << 24) |
          ((block[base + 1] & 0xFF) << 16) |
          ((block[base + 2] & 0xFF) << 8) |
          (block[base + 3] & 0xFF);
    }

    for (var i = 16; i < 64; i++) {
      final s0 = _rotr(_w[i - 15], 7) ^ _rotr(_w[i - 15], 18) ^ (_w[i - 15] >>> 3);
      final s1 = _rotr(_w[i - 2], 17) ^ _rotr(_w[i - 2], 19) ^ (_w[i - 2] >>> 10);
      _w[i] = (_w[i - 16] + s0 + _w[i - 7] + s1) & 0xFFFFFFFF;
    }

    var a = _state[0];
    var b = _state[1];
    var c = _state[2];
    var d = _state[3];
    var e = _state[4];
    var f = _state[5];
    var g = _state[6];
    var h = _state[7];

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e) & g);
      final temp1 = (h + s1 + ch + _k[i] + _w[i]) & 0xFFFFFFFF;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xFFFFFFFF;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xFFFFFFFF;
    }

    _state[0] = (_state[0] + a) & 0xFFFFFFFF;
    _state[1] = (_state[1] + b) & 0xFFFFFFFF;
    _state[2] = (_state[2] + c) & 0xFFFFFFFF;
    _state[3] = (_state[3] + d) & 0xFFFFFFFF;
    _state[4] = (_state[4] + e) & 0xFFFFFFFF;
    _state[5] = (_state[5] + f) & 0xFFFFFFFF;
    _state[6] = (_state[6] + g) & 0xFFFFFFFF;
    _state[7] = (_state[7] + h) & 0xFFFFFFFF;
  }
}
