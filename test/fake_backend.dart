// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

// Cameras without hardware: they record what was asked of them and deliver
// the frames a test hands them.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera_picam/src/backend.dart';
import 'package:dart_picam/dart_picam.dart' show PicamErrorCode, PicamException;

/// A Pi camera: 8 megapixels, zoom, exposure compensation, no microphone.
const piCamera = BackendCameraInfo(
  index: 0,
  id: '/base/soc/i2c0mux/i2c@1/imx219@10',
  model: 'imx219',
  fullWidth: 3280,
  fullHeight: 2464,
  hasZoom: true,
  minExposureOffset: -8,
  maxExposureOffset: 8,
);

/// A USB webcam: small, with a microphone, nothing to set.
const webcam = BackendCameraInfo(
  index: 1,
  id: '/base/usb-046d:0825',
  model: 'C270 HD WEBCAM',
  position: CameraPosition.external,
  fullWidth: 1280,
  fullHeight: 960,
  microphone: 'plughw:CARD=U0x46d0x825,DEV=0',
);

class FakeFrame implements BackendFrame {
  FakeFrame(this.width, this.height, this.pixels);

  @override
  final int width;

  @override
  final int height;

  @override
  final Uint8List pixels;

  int releases = 0;

  @override
  void release() => releases++;
}

class FakeBackend implements Backend {
  FakeBackend([this.cameras = const <BackendCameraInfo>[piCamera, webcam]]);

  List<BackendCameraInfo> cameras;

  /// Every camera that was opened, in that order.
  final List<FakeCamera> opened = <FakeCamera>[];

  int lists = 0;
  Object? listError;
  Object? openError;
  BackendCameraInfo? infoAtOpen;

  /// Whether a camera delivers a first frame by itself when it is started.
  bool firstFrame = true;
  bool textures = false;

  /// The size a camera delivers instead of the one asked for, as a webcam
  /// does with its nearest size.
  (int, int)? deliveredSize;

  FakeCamera get camera => opened.last;

  @override
  Future<List<BackendCameraInfo>> listCameras() async {
    lists++;
    final error = listError;
    if (error != null) {
      throw error;
    }
    return cameras;
  }

  @override
  Future<BackendCamera> open(int index) async {
    final error = openError;
    if (error != null) {
      throw error;
    }
    if (opened.any((c) => c.info.index == index && !c.disposed)) {
      throw PicamException(PicamErrorCode.busy, 'the camera is in use');
    }
    final camera = FakeCamera(
      this,
      infoAtOpen ?? cameras.firstWhere((c) => c.index == index),
    );
    opened.add(camera);
    return camera;
  }
}

class FakeCamera implements BackendCamera, TextureBackend {
  @override
  bool textureActive = false;
  bool texturePaused = false;
  bool deliverFrames = false;
  int detachCount = 0;

  @override
  int? attachTexture() {
    textureActive = _backend.textures;
    return textureActive ? 17 : null;
  }

  @override
  bool updateTexture({required bool deliverFrames, required bool paused}) {
    this.deliverFrames = deliverFrames;
    texturePaused = paused;
    return textureActive;
  }

  @override
  void detachTexture() {
    textureActive = false;
    detachCount++;
  }

  FakeCamera(this._backend, this.info);

  final FakeBackend _backend;

  @override
  final BackendCameraInfo info;

  final StreamController<String> _errors = StreamController<String>.broadcast();
  StreamController<BackendFrame>? _frames;

  /// Every frame that was delivered.
  final List<FakeFrame> emitted = <FakeFrame>[];

  bool disposed = false;
  bool rotated = false;
  bool listening = false;
  bool recording = false;
  bool paused = false;
  (double, double)? focusPoint;

  /// What frames() was asked for.
  int? frameWidth;
  int? frameHeight;
  double? frameFps;

  /// The arguments of every takePhoto() and startRecording().
  final List<Map<String, Object?>> photos = <Map<String, Object?>>[];
  final List<Map<String, Object?>> recordings = <Map<String, Object?>>[];

  /// startRecording() throws these, one per call.
  final List<Object> recordingErrors = <Object>[];
  Object? photoError;
  Object? stopError;

  /// When set, dispose() takes until this completes, as closing a real
  /// camera takes a moment.
  Completer<void>? closing;

  /// When set, startRecording() and stopRecording() take until these
  /// complete.
  Completer<void>? starting;
  Completer<void>? stopping;

  /// How often stopRecording() was called.
  int stops = 0;

  /// As dart_picam: a recording that got no picture cannot be finished.
  bool recordingNeedsPictures = false;
  int _emittedAtStart = 0;

  @override
  bool get recordingHasPictures =>
      !recordingNeedsPictures || emitted.length > _emittedAtStart;
  Object? exposureLockError;

  double zoom = 1;
  double exposureOffset = 0;
  bool? exposureLocked;
  bool? continuousFocus;

  @override
  Future<void> rotate180() async => rotated = true;

  @override
  Stream<BackendFrame> frames({
    required int width,
    required int height,
    double? fps,
  }) {
    frameWidth = width;
    frameHeight = height;
    frameFps = fps;
    final controller = StreamController<BackendFrame>();
    controller.onListen = () {
      listening = true;
      if (_backend.firstFrame) {
        emit();
      }
    };
    controller.onCancel = () => listening = false;
    _frames = controller;
    return controller.stream;
  }

  /// Delivers a frame filled with one colour.
  FakeFrame emit({
    int red = 10,
    int green = 20,
    int blue = 30,
    int alpha = 255,
  }) {
    final (width, height) =
        _backend.deliveredSize ?? (frameWidth!, frameHeight!);
    final pixels = Uint8List(width * height * 4);
    for (var i = 0; i < pixels.length; i += 4) {
      pixels[i] = red;
      pixels[i + 1] = green;
      pixels[i + 2] = blue;
      pixels[i + 3] = alpha;
    }
    final frame = FakeFrame(width, height, pixels);
    emitted.add(frame);
    _frames!.add(frame);
    return frame;
  }

  /// The frame stream fails, as it does for a frame rate the camera refuses.
  void failFrames(Object error) {
    _frames!.addError(error);
    _frames!.close();
  }

  void emitError(String message) => _errors.add(message);

  @override
  Future<void> takePhoto(
    String path, {
    int? width,
    int? height,
    required int quality,
  }) async {
    final error = photoError;
    if (error != null) {
      throw error;
    }
    photos.add(<String, Object?>{
      'path': path,
      'width': width,
      'height': height,
      'quality': quality,
    });
    // the smallest thing that starts and ends like a JPEG
    File(path).writeAsBytesSync(<int>[0xFF, 0xD8, 0xFF, 0xD9]);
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
    recordings.add(<String, Object?>{
      'path': path,
      'width': width,
      'height': height,
      'fps': fps,
      'videoBitrate': videoBitrate,
      'audio': audio,
      'microphone': microphone,
      'audioBitrate': audioBitrate,
    });
    if (recordingErrors.isNotEmpty) {
      throw recordingErrors.removeAt(0);
    }
    await starting?.future;
    recording = true;
    _emittedAtStart = emitted.length;
  }

  @override
  Future<void> pauseRecording() async => paused = true;

  @override
  Future<void> resumeRecording() async => paused = false;

  @override
  void setFocusPoint((double, double)? point) => focusPoint = point;

  @override
  Future<void> stopRecording() async {
    paused = false;
    stops++;
    await stopping?.future;
    if (!recording) {
      throw PicamException(PicamErrorCode.state, 'no recording is in progress');
    }
    recording = false;
    final error = stopError;
    if (error != null) {
      throw error;
    }
    if (!recordingHasPictures) {
      throw PicamException(PicamErrorCode.io, 'no video data was recorded');
    }
    File(recordings.last['path']! as String).writeAsBytesSync(<int>[0]);
  }

  @override
  Stream<String> get errors => _errors.stream;

  @override
  void setZoom(double factor) => zoom = factor;

  @override
  void setExposureOffset(double stops) => exposureOffset = stops;

  @override
  void lockExposure(bool locked) {
    final error = exposureLockError;
    if (error != null) {
      throw error;
    }
    exposureLocked = locked;
  }

  @override
  void setContinuousFocus(bool on) => continuousFocus = on;

  @override
  Future<void> dispose() async {
    await closing?.future;
    disposed = true;
    recording = false;
    // not awaited: close() of a stream nobody listens to never completes
    unawaited(_frames?.close());
    unawaited(_errors.close());
  }
}
