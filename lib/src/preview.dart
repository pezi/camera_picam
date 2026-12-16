// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Draws the newest picture of a camera. Empty until the first one is there.
///
/// `CameraPreview` gives it a box with the proportions of the picture. In a
/// box with other proportions the picture keeps its own and is centred.
class PicamPreview extends StatelessWidget {
  const PicamPreview({super.key, required this.image});

  final ValueListenable<ui.Image?> image;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ui.Image?>(
      valueListenable: image,
      builder: (BuildContext context, ui.Image? picture, Widget? child) {
        if (picture == null) {
          return const SizedBox.expand();
        }
        // RawImage keeps its own handle of the picture, so the session may
        // dispose its one when the next picture arrives.
        return RawImage(
          image: picture,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.low,
        );
      },
    );
  }
}
