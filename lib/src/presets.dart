// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:dart_picam/dart_picam.dart' show Resolution;

/// The picture sizes of a [ResolutionPreset].
class PresetSizes {
  const PresetSizes({required this.preview, required this.video, this.photo});

  /// Sizes for [preset] and a camera whose largest picture is [fullWidth] x
  /// [fullHeight] (0 if unknown).
  ///
  /// Up to `veryHigh`, live picture, photo and video have the same size.
  /// Above that only the photo grows: the live picture is drawn by Flutter
  /// frame by frame and the hardware H.264 encoder ends at 1920 x 1080.
  factory PresetSizes.of(
    ResolutionPreset preset, {
    int fullWidth = 0,
    int fullHeight = 0,
  }) {
    const uhd = Resolution(3840, 2160);
    switch (preset) {
      case ResolutionPreset.low:
        return const PresetSizes.same(Resolution(320, 240));
      case ResolutionPreset.medium:
        return const PresetSizes.same(Resolution.vga);
      case ResolutionPreset.high:
        return const PresetSizes.same(Resolution.hd);
      case ResolutionPreset.veryHigh:
        return const PresetSizes.same(Resolution.fullHd);
      case ResolutionPreset.ultraHigh:
        final known = fullWidth > 0 && fullHeight > 0;
        final fits = fullWidth >= uhd.width && fullHeight >= uhd.height;
        return PresetSizes(
          preview: Resolution.fullHd,
          video: Resolution.fullHd,
          // a smaller sensor gives what it has
          photo: !known || fits ? uhd : null,
        );
      case ResolutionPreset.max:
        return const PresetSizes(
          preview: Resolution.fullHd,
          video: Resolution.fullHd,
        );
    }
  }

  const PresetSizes.same(Resolution size)
    : preview = size,
      video = size,
      photo = size;

  /// Size of the live picture and of the frames of the image stream.
  final Resolution preview;

  /// Size of a recording.
  final Resolution video;

  /// Size of a photo; `null` is the full size of the sensor.
  final Resolution? photo;
}
