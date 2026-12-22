// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

// The cameras of a Raspberry Pi, through dart_picam. This file is the only
// one that calls libpicam.so, so it runs on a Raspberry Pi only.

import 'package:dart_picam/dart_picam.dart';
import 'package:flutter/foundation.dart';

import 'backend.dart';

class PicamBackend implements Backend {
  bool _prepared = false;

  /// After a hot restart the native library is still loaded and holds the
  /// cameras the previous run opened; they would be busy for this one.
  /// Release builds have no hot restart.
  void _prepare() {
    if (_prepared) {
      return;
    }
    _prepared = true;
    if (kDebugMode) {
      try {
        Picam.reset();
      } on PicamException {
        // the call that follows reports why the library cannot be used
      }
    }
  }

  @override
  Future<List<BackendCameraInfo>> listCameras() async {
    _prepare();
    final cameras = await Picam.listCameras();
    return cameras.map(infoOf).toList();
  }

  @override
  Future<BackendCamera> open(int index) async {
    _prepare();
    return _PicamCamera(await PiCamera.openAsync(index));
  }

  /// What the session needs to know about a camera.
  static BackendCameraInfo infoOf(CameraInfo camera) {
    // the largest picture: a webcam lists it among its modes
    var full = camera.pixelArraySize;
    for (final mode in camera.modes ?? const <SensorMode>[]) {
      if (full == null ||
          mode.size.width * mode.size.height > full.width * full.height) {
        full = mode.size;
      }
    }
    final exposure = camera.controls['ExposureValue'];
    final min = exposure?.min;
    final max = exposure?.max;
    return BackendCameraInfo(
      index: camera.index,
      id: camera.id,
      model: camera.model,
      // libcamera calls the Pi cameras external, too. An app that looks for
      // the back camera, as most apps from a phone do, would find none.
      position: camera.isUsb
          ? CameraPosition.external
          : camera.location == CameraLocation.front
          ? CameraPosition.front
          : CameraPosition.back,
      fullWidth: full?.width ?? 0,
      fullHeight: full?.height ?? 0,
      hasZoom: camera.supports('ScalerCrop'),
      hasAutofocus: camera.hasAutofocus,
      supportsFocusPoint: camera.supportsFocusPoint,
      microphone: camera.microphone,
      minExposureOffset: min is num ? min.toDouble() : 0,
      maxExposureOffset: max is num ? max.toDouble() : 0,
    );
  }
}

// dart_picam 0.4.0–0.4.2 have no texture API. Dart resolves real instance
// members before extension methods, so these fallbacks cost nothing when
// the application resolves a newer version.
extension CpuPreviewCompatibility on PiCamera {
  int? tryCreatePreviewTexture() => null;
  int? get previewTextureId => null;
  bool setTextureMode({required bool deliverFrames, required bool paused}) =>
      false;
  void detachPreviewTexture() {}
}

/// Locks the exposure time and the gain of a camera, two separate controls.
@visibleForTesting
class ExposureLock {
  ExposureLock({required this.setTime, required this.setGain});

  /// Set a control to a fixed value, or with `null` to automatic.
  final void Function(Duration? time) setTime;
  final void Function(double? gain) setGain;

  /// Locks both or, if the camera refuses one of them, none.
  void lock(Duration time, double gain) {
    try {
      setTime(time);
      setGain(gain);
    } on PicamException {
      try {
        unlock();
      } on PicamException {
        // the first failure tells what the camera refused
      }
      rethrow;
    }
  }

  /// Hands both back to the auto exposure. A control the camera does not
  /// have cannot be locked, so there is nothing to hand back.
  void unlock() {
    PicamException? failure;
    for (final reset in [() => setTime(null), () => setGain(null)]) {
      try {
        reset();
      } on PicamException catch (error) {
        if (error.errorCode != PicamErrorCode.unsupported) {
          failure ??= error;
        }
      }
    }
    if (failure != null) {
      throw failure;
    }
  }
}

class _PicamCamera implements BackendCamera, TextureBackend {
  @override
  int? attachTexture() => _camera.tryCreatePreviewTexture();

  @override
  bool get textureActive => _camera.previewTextureId != null;

  @override
  bool updateTexture({required bool deliverFrames, required bool paused}) =>
      _camera.setTextureMode(deliverFrames: deliverFrames, paused: paused);

  @override
  void detachTexture() => _camera.detachPreviewTexture();

  _PicamCamera(this._camera) : info = PicamBackend.infoOf(_camera.info);

  final PiCamera _camera;

  late final ExposureLock _exposure = ExposureLock(
    setTime: (time) => _camera.exposureTime = time,
    setGain: (gain) => _camera.analogueGain = gain,
  );

  @override
  final BackendCameraInfo info;

  @override
  Future<void> rotate180() => _camera.flip(horizontal: true, vertical: true);

  @override
  Stream<BackendFrame> frames({
    required int width,
    required int height,
    double? fps,
  }) {
    return _camera
        .frames(size: Resolution(width, height), fps: fps)
        .map<BackendFrame>(_PicamFrame.new);
  }

  @override
  Future<void> takePhoto(
    String path, {
    int? width,
    int? height,
    required int quality,
  }) {
    return _camera.takePhoto(
      path,
      size: width != null && height != null ? Resolution(width, height) : null,
      quality: quality,
    );
  }

  @override
  Future<void> startRecording(
    String path, {
    required int width,
    required int height,
    double? fps,
    int videoBitrate = 0,
    bool audio = false,
    String? microphone,
    int audioBitrate = 0,
  }) async {
    await _camera.startRecording(
      path,
      size: Resolution(width, height),
      fps: fps,
      options: VideoOptions(
        container: VideoContainer.mp4,
        bitrate: videoBitrate,
        audio: audio
            ? AudioOptions(device: microphone, bitrate: audioBitrate)
            : null,
      ),
    );
  }

  @override
  bool get recordingHasPictures => _camera.recordingHasFrames;

  @override
  Future<void> pauseRecording() => _camera.pauseRecording();

  @override
  Future<void> resumeRecording() => _camera.resumeRecording();

  @override
  Future<void> stopRecording() async {
    await _camera.stopRecording();
  }

  @override
  Stream<String> get errors =>
      _camera.errors.map((PicamException error) => error.errorMsg);

  @override
  void setZoom(double factor) => _camera.zoom = factor;

  @override
  void setExposureOffset(double stops) => _camera.exposureCompensation = stops;

  @override
  void lockExposure(bool locked) {
    if (!locked) {
      _exposure.unlock();
      return;
    }
    final now = _camera.metadata;
    if (now == null || now.exposureTime <= Duration.zero) {
      throw PicamException(
        PicamErrorCode.unsupported,
        'this camera does not report its exposure, so it cannot be locked',
      );
    }
    _exposure.lock(now.exposureTime, now.analogueGain);
  }

  @override
  void setContinuousFocus(bool on) {
    _camera.autofocusMode = on
        ? AutofocusMode.continuous
        : AutofocusMode.manual;
  }

  @override
  void setFocusPoint((double, double)? point) {
    if (point == null) {
      _camera.resetFocusPoint();
    } else {
      _camera.setFocusPoint(point.$1, point.$2);
    }
  }

  @override
  Future<void> dispose() => _camera.dispose();
}

class _PicamFrame implements BackendFrame {
  _PicamFrame(this._frame);

  final CameraFrame _frame;

  @override
  int get width => _frame.width;

  @override
  int get height => _frame.height;

  @override
  Uint8List get pixels => _frame.pixels;

  @override
  void release() => _frame.release();
}
