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
  const PicamPreview({super.key, required this.image, this.texture});

  final ValueListenable<({int id, int width, int height})?>? texture;

  final ValueListenable<ui.Image?> image;

  @override
  Widget build(BuildContext context) {
    final texture = this.texture;
    if (texture == null) return _cpu();
    return ValueListenableBuilder<({int id, int width, int height})?>(
      valueListenable: texture,
      builder: (context, frame, child) => frame == null
          ? _cpu()
          : FittedBox(
              fit: BoxFit.contain,
              child: SizedBox(
                width: frame.width.toDouble(),
                height: frame.height.toDouble(),
                child: Texture(
                  textureId: frame.id,
                  filterQuality: FilterQuality.low,
                ),
              ),
            ),
    );
  }

  Widget _cpu() {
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
