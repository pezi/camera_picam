// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

import 'dart:typed_data';

/// The value iOS reports for its BGRA frames (`kCVPixelFormatType_32BGRA`,
/// the characters 'BGRA'). Code written for the image stream of an iPhone
/// recognises the frames by it.
const int bgraFormat = 0x42475241;

/// A copy of an RGBA picture with red and blue swapped: BGRA, the layout of
/// `ImageFormatGroup.bgra8888`.
Uint8List rgbaToBgra(Uint8List rgba) {
  final length = rgba.length - rgba.length % 4;
  final bgra = Uint8List(length);
  if (Endian.host == Endian.little && rgba.offsetInBytes % 4 == 0) {
    // one pixel per step: about four times as fast as byte by byte
    final source = rgba.buffer.asUint32List(rgba.offsetInBytes, length >> 2);
    final target = bgra.buffer.asUint32List();
    for (var i = 0; i < source.length; i++) {
      final pixel = source[i];
      target[i] =
          (pixel & 0xFF00FF00) |
          ((pixel & 0x000000FF) << 16) |
          ((pixel & 0x00FF0000) >> 16);
    }
  } else {
    for (var i = 0; i < length; i += 4) {
      bgra[i] = rgba[i + 2];
      bgra[i + 1] = rgba[i + 1];
      bgra[i + 2] = rgba[i];
      bgra[i + 3] = rgba[i + 3];
    }
  }
  return bgra;
}
