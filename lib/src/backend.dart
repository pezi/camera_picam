// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

// What camera_picam needs from a camera. PicamBackend is the real one. The
// tests use a fake, because libpicam.so only exists on a Raspberry Pi.
//
// Failures are reported as PicamException.

import 'dart:typed_data';

/// Where a camera sits.
enum CameraPosition { front, back, external }

/// Describes one camera.
class BackendCameraInfo {
  const BackendCameraInfo({
    required this.index,
    required this.id,
    this.model,
    this.position = CameraPosition.back,
    this.fullWidth = 0,
    this.fullHeight = 0,
    this.hasZoom = false,
    this.hasAutofocus = false,
    this.supportsFocusPoint = false,
    this.microphone,
    this.minExposureOffset = 0,
    this.maxExposureOffset = 0,
  });

  /// Number of the camera, for [Backend.open].
  final int index;

  /// The libcamera id; it stays the same from run to run.
  final String id;

  /// Sensor or product name, if known.
  final String? model;

  final CameraPosition position;

  /// Size of the largest picture, 0 if unknown.
  final int fullWidth;
  final int fullHeight;

  /// Whether the camera has a digital zoom.
  final bool hasZoom;

  /// Whether the camera has a lens motor.
  final bool hasAutofocus;
  final bool supportsFocusPoint;

  /// The microphone built into the camera, as with most USB webcams.
  final String? microphone;

  /// Range of the exposure compensation in stops; both 0 if there is none.
  final double minExposureOffset;
  final double maxExposureOffset;
}

/// One picture of the live stream.
abstract class BackendFrame {
  int get width;
  int get height;

  /// RGBA, four bytes per pixel, rows without padding. Valid until
  /// [release].
  Uint8List get pixels;

  /// Gives the picture back to the camera. Every frame must be released.
  void release();
}

/// The cameras of this system.
abstract class Backend {
  Future<List<BackendCameraInfo>> listCameras();

  /// Opens the camera with [BackendCameraInfo.index].
  Future<BackendCamera> open(int index);
}

/// An opened camera.
abstract class BackendCamera {
  BackendCameraInfo get info;

  /// Turns the picture upside down, for a camera mounted that way. Call it
  /// before [frames].
  Future<void> rotate180();

  /// The live pictures; listening starts the camera. One listener at a
  /// time.
  Stream<BackendFrame> frames({
    required int width,
    required int height,
    double? fps,
  });

  /// Writes a JPEG; without a size, as large as the camera can.
  Future<void> takePhoto(
    String path, {
    int? width,
    int? height,
    required int quality,
  });

  /// Starts an H.264 recording. [microphone] `null` is the one built into
  /// the camera. A bitrate of 0 is the default.
  Future<void> startRecording(
    String path, {
    required int width,
    required int height,
    double? fps,
    int videoBitrate = 0,
    bool audio = false,
    String? microphone,
    int audioBitrate = 0,
  });

  /// Whether the recording that is running has written pictures to its
  /// file yet. A recording without any cannot be finished.
  bool get recordingHasPictures;

  Future<void> pauseRecording();
  Future<void> resumeRecording();
  Future<void> stopRecording();

  /// Failures while a recording runs.
  Stream<String> get errors;

  void setZoom(double factor);

  void setExposureOffset(double stops);

  /// Keeps exposure time and gain as they are now, or hands them back to
  /// the auto exposure.
  void lockExposure(bool locked);

  /// Continuous autofocus on, or the lens stays where it is.
  void setContinuousFocus(bool on);

  /// Normalised coordinates from the top left, or null to reset.
  void setFocusPoint((double, double)? point);

  Future<void> dispose();
}

/// Optional flutter-pi preview. Other backends continue to use RGBA.
abstract interface class TextureBackend {
  int? attachTexture();
  bool get textureActive;
  bool updateTexture({required bool deliverFrames, required bool paused});
  void detachTexture();
}
