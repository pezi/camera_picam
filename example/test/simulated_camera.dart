// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

// A camera that looks at a drawn scene, so that the self test of the
// example can run on a computer without one. Zoom and exposure change its
// pictures the way they change those of a real camera.

// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera_picam/src/backend.dart';

class SimulatedBackend implements Backend {
  static const cameras = <BackendCameraInfo>[
    BackendCameraInfo(
      index: 0,
      id: '/simulated/0',
      model: 'simulated',
      fullWidth: 1920,
      fullHeight: 1440,
      hasZoom: true,
      hasAutofocus: true,
      supportsFocusPoint: true,
      minExposureOffset: -8,
      maxExposureOffset: 8,
    ),
    BackendCameraInfo(
      index: 1,
      id: '/simulated/1',
      model: 'simulated webcam',
      position: CameraPosition.external,
      fullWidth: 1280,
      fullHeight: 720,
      microphone: 'simulated',
    ),
  ];

  @override
  Future<List<BackendCameraInfo>> listCameras() async => cameras;

  late SimulatedCamera camera;

  @override
  Future<BackendCamera> open(int index) async =>
      camera = SimulatedCamera(cameras[index]);
}

class _Frame implements BackendFrame {
  _Frame(this.width, this.height, this.pixels);

  @override
  final int width;

  @override
  final int height;

  @override
  final Uint8List pixels;

  @override
  void release() {}
}

class SimulatedCamera implements BackendCamera {
  SimulatedCamera(this.info);

  @override
  final BackendCameraInfo info;

  final math.Random _random = math.Random(1);
  final StreamController<String> _errors = StreamController<String>.broadcast();
  StreamController<BackendFrame>? _frames;
  Timer? _timer;
  double _zoom = 1;
  double _exposure = 0;
  String? _recording;
  late int _videoWidth, _videoHeight;

  /// The scene as the camera sees it now, without noise.
  Uint8List? _still;
  (int, int, double, double)? _stillOf;

  /// A chequered wall, more red than blue, that fills the picture at zoom 1.
  Uint8List _render(int width, int height) {
    final key = (width, height, _zoom, _exposure);
    if (_stillOf == key) {
      return _still!;
    }
    final gain = math.pow(2, _exposure).toDouble();
    int level(int value) => math.min(255, (value * gain).round());
    final light = <int>[level(150), level(110), level(50)];
    final dark = <int>[level(60), level(50), level(30)];
    final pixels = Uint8List(width * height * 4);
    var at = 0;
    for (var y = 0; y < height; y++) {
      final v = 0.5 + ((y + 0.5) / height - 0.5) / _zoom;
      final row = (v * 5).floor();
      for (var x = 0; x < width; x++) {
        final u = 0.5 + ((x + 0.5) / width - 0.5) / _zoom;
        final colour = ((u * 7).floor() + row).isEven ? light : dark;
        pixels[at] = colour[0];
        pixels[at + 1] = colour[1];
        pixels[at + 2] = colour[2];
        pixels[at + 3] = 255;
        at += 4;
      }
    }
    _stillOf = key;
    return _still = pixels;
  }

  @override
  Future<void> rotate180() async {}

  @override
  Stream<BackendFrame> frames({
    required int width,
    required int height,
    double? fps,
  }) {
    final controller = StreamController<BackendFrame>();
    controller.onListen = () {
      _timer = Timer.periodic(const Duration(milliseconds: 33), (_) {
        // a little noise, as every sensor has
        final pixels = Uint8List.fromList(_render(width, height));
        for (var i = 0; i < 300; i++) {
          final at = _random.nextInt(width * height) * 4 + 1;
          pixels[at] = (pixels[at] + _random.nextInt(7) - 3).clamp(0, 255);
        }
        controller.add(_Frame(width, height, pixels));
      });
    };
    controller.onCancel = () => _timer?.cancel();
    _frames = controller;
    return controller.stream;
  }

  /// Writes the scene as an image file. It is a PNG whatever the name says;
  /// Flutter reads it all the same.
  @override
  Future<void> takePhoto(
    String path, {
    int? width,
    int? height,
    required int quality,
  }) async {
    if (_recording != null) {
      width = _videoWidth;
      height = _videoHeight;
    }
    final w = width ?? info.fullWidth, h = height ?? info.fullHeight;
    final decoded = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      _render(w, h),
      w,
      h,
      ui.PixelFormat.rgba8888,
      decoded.complete,
    );
    final image = await decoded.future;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File(path).writeAsBytesSync(png!.buffer.asUint8List());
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
    _recording = path;
    _active
      ..reset()
      ..start();
    _videoWidth = width;
    _videoHeight = height;
  }

  @override
  bool get recordingHasPictures => true;

  @override
  Future<void> pauseRecording() async {
    _active.stop();
  }

  @override
  Future<void> resumeRecording() async {
    _active.start();
  }

  final _active = Stopwatch();

  (double, double)? focusPoint;

  @override
  void setFocusPoint((double, double)? point) => focusPoint = point;

  @override
  Future<void> stopRecording() async {
    _active.stop();
    // Minimal movie header and extended-size media box for the duration test.
    final data = ByteData(200 * 1024);
    final offset = data.lengthInBytes - 36;
    data
      ..setUint32(0, 1)
      ..setUint32(4, 0x6d646174)
      ..setUint64(8, offset)
      ..setUint32(offset, 36)
      ..setUint32(offset + 4, 0x6d6f6f76)
      ..setUint32(offset + 8, 28)
      ..setUint32(offset + 12, 0x6d766864)
      ..setUint32(offset + 28, 1000)
      ..setUint32(offset + 32, _active.elapsedMilliseconds);
    File(_recording!).writeAsBytesSync(data.buffer.asUint8List());
    _recording = null;
  }

  @override
  Stream<String> get errors => _errors.stream;

  @override
  void setZoom(double factor) => _zoom = factor;

  @override
  void setExposureOffset(double stops) => _exposure = stops;

  @override
  void lockExposure(bool locked) {}

  @override
  void setContinuousFocus(bool on) {}

  @override
  Future<void> dispose() async {
    _timer?.cancel();
    unawaited(_frames?.close());
    unawaited(_errors.close());
  }
}
