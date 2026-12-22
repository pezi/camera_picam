// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:dart_picam/dart_picam.dart'
    show PicamErrorCode, PicamException, Resolution;
import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'pixels.dart';
import 'presets.dart';

/// The largest zoom factor offered. dart_picam has no limit of its own; at
/// this factor an 8 megapixel sensor still delivers more pixels than a
/// 640 x 480 picture has.
const double maxZoomFactor = 4;

/// What `camera` has no call for, as it was when the camera was created.
class SessionOptions {
  const SessionOptions({
    required this.outputDirectory,
    this.microphone,
    this.rotate180 = false,
  });

  /// Where photos and videos are written.
  final String outputDirectory;

  /// The microphone for recordings; `null` is the one built into the camera.
  final String? microphone;

  /// The camera is mounted upside down.
  final bool rotate180;
}

/// A failure as the `camera` package reports it. Everything dart_picam and
/// the file system report is turned into a [CameraException].
CameraException cameraExceptionOf(Object error) {
  return switch (error) {
    CameraException() => error,
    PicamException() => CameraException(error.errorCode.name, error.errorMsg),
    FileSystemException() => CameraException('io', error.toString()),
    TimeoutException() => CameraException('timeout', error.message),
    _ => CameraException('error', error.toString()),
  };
}

bool _isCameraFailure(Object error) =>
    error is CameraException ||
    error is PicamException ||
    error is FileSystemException ||
    error is TimeoutException;

/// One camera between `createCamera` and `dispose`.
///
/// A single frame stream of the camera feeds the live picture, the image
/// stream and the frame callback of a recording.
class CameraSession {
  CameraSession({
    required this.cameraId,
    required this.deviceId,
    required Backend backend,
    required this.settings,
    required this.options,
    this.firstFrameTimeout = const Duration(seconds: 10),
    this.firstVideoFrameTimeout = const Duration(seconds: 5),
    this.deviceClosed,
  }) : _backend = backend;

  /// The id the `camera` package knows this camera by.
  final int cameraId;

  /// Stable libcamera id. USB indices can change between listing and opening.
  final String deviceId;

  final Backend _backend;
  final MediaSettings settings;
  final SessionOptions options;

  /// How long [initialize] waits for the first picture.
  final Duration firstFrameTimeout;

  /// How long [stopVideo] waits for a recording to get its first pictures.
  final Duration firstVideoFrameTimeout;

  /// Waits until earlier sessions have let go of the same camera.
  final Future<void> Function()? deviceClosed;

  final StreamController<CameraEvent> _events =
      StreamController<CameraEvent>.broadcast();
  late final StreamController<CameraImageData> _images =
      StreamController<CameraImageData>.broadcast(
        onListen: _syncTexture,
        onCancel: _syncTexture,
      );

  final texture = ValueNotifier<({int id, int width, int height})?>(null);
  int _attempts = 0;
  final _sinceAttempt = Stopwatch();

  void _tryTexture(BackendFrame frame) {
    final camera = _camera;
    if (camera is! TextureBackend || _previewPaused || _attempts >= 4) return;
    if (_attempts > 0 &&
        _sinceAttempt.elapsed < Duration(seconds: 1 << _attempts)) {
      return;
    }
    _attempts++;
    _sinceAttempt
      ..reset()
      ..start();
    final gpu = camera as TextureBackend;
    final id = gpu.attachTexture();
    if (id == null) return;
    _texture = gpu;
    texture.value = (id: id, width: frame.width, height: frame.height);
    _syncTexture();
  }

  TextureBackend? _texture;

  void _syncTexture() {
    final gpu = _texture;
    if (gpu != null &&
        !gpu.updateTexture(
          deliverFrames: _images.hasListener || _recordingCallback != null,
          paused: _previewPaused,
        )) {
      _detachTexture();
    }
  }

  void _detachTexture() {
    _texture?.detachTexture();
    _texture = null;
    texture.value = null;
    _sinceAttempt.reset();
  }

  /// The newest picture, for the preview widget.
  final ValueNotifier<ui.Image?> image = ValueNotifier<ui.Image?>(null);

  static int _fileNumber = 0;

  BackendCamera? _camera;
  PresetSizes _sizes = const PresetSizes.same(Resolution.vga);
  StreamSubscription<BackendFrame>? _frames;
  StreamSubscription<String>? _errors;
  Completer<void>? _decoding;
  bool _disposed = false;
  Future<void>? _initialization;
  Completer<(int, int)>? _waitingForFrame;
  Completer<void>? _startingVideo;
  bool _previewPaused = false;
  String? _recordingPath;
  int _recordingId = 0;
  void Function(CameraImageData image)? _recordingCallback;
  Future<XFile>? _stopping;
  int _jpegQuality = 93;
  double _exposureOffset = 0;

  /// Initialised, closing, error and video events of this camera.
  ///
  /// The stream never ends, also not when the camera is disposed: the
  /// `camera` package waits for the first error of a camera with
  /// `Stream.first`, which fails on a stream that ends without one.
  Stream<CameraEvent> get events => _events.stream;

  /// The image stream: every picture of the camera as BGRA.
  Stream<CameraImageData> get images => _ImageStream(_images.stream, () {
    _open;
    if (_startingVideo != null || isRecording) {
      throw CameraException('busy', 'a video recording is in progress');
    }
  });

  bool get isRecording => _recordingPath != null;

  BackendCamera get _open {
    final camera = _camera;
    if (camera == null || _disposed) {
      throw CameraException(
        'state',
        _disposed ? 'the camera was disposed' : 'the camera is not initialized',
      );
    }
    return camera;
  }

  void _addEvent(CameraEvent event) => _events.add(event);

  /// Runs [action] and reports what dart_picam throws as [CameraException].
  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (error) {
      if (_isCameraFailure(error)) {
        throw cameraExceptionOf(error);
      }
      rethrow;
    }
  }

  T _guardSync<T>(T Function() action) {
    try {
      return action();
    } on PicamException catch (error) {
      throw cameraExceptionOf(error);
    }
  }

  // ---- start and end ---------------------------------------------------------

  bool get initializationStarted => _initialization != null;

  /// Resolve the current index immediately before opening, then check the
  /// device again in case a USB device changed while open was pending.
  Future<void> initialize() => _initialization ??= _guard(_initialize);

  void _checkActive() {
    if (_disposed) {
      throw CameraException('state', 'the camera was disposed');
    }
  }

  Future<void> _initialize() async {
    final devices = await _backend.listCameras();
    _checkActive();
    final device = devices.where((d) => d.id == deviceId).firstOrNull;
    if (device == null) {
      throw CameraException(
        'noCamera',
        'camera "$deviceId" is no longer available',
      );
    }
    await deviceClosed?.call();
    _checkActive();
    final camera = await _backend.open(device.index);
    _camera = camera;
    _checkActive();
    final info = camera.info;
    if (info.id != deviceId) {
      throw CameraException(
        'noCamera',
        'camera "$deviceId" changed while opening',
      );
    }
    _sizes = PresetSizes.of(
      settings.resolutionPreset ?? ResolutionPreset.medium,
      fullWidth: info.fullWidth,
      fullHeight: info.fullHeight,
    );
    if (options.rotate180) {
      await camera.rotate180();
      _checkActive();
    }
    if (info.hasAutofocus) {
      // libcamera starts with a lens that does not move
      try {
        camera.setContinuousFocus(true);
      } on PicamException {
        // the lens stays where it is
      }
    }
    _errors = camera.errors.listen(
      (String message) => _addEvent(CameraErrorEvent(cameraId, message)),
    );
    final first = _waitingForFrame = Completer<(int, int)>();
    _frames = camera
        .frames(
          width: _sizes.preview.width,
          height: _sizes.preview.height,
          fps: settings.fps?.toDouble(),
        )
        .listen(
          (BackendFrame frame) {
            if (!first.isCompleted) {
              first.complete((frame.width, frame.height));
            }
            _onFrame(frame);
          },
          onError: (Object error) {
            if (!first.isCompleted) {
              first.completeError(error);
            } else {
              _addEvent(
                CameraErrorEvent(
                  cameraId,
                  cameraExceptionOf(error).description ?? '$error',
                ),
              );
            }
          },
          onDone: () {
            if (!first.isCompleted) {
              first.completeError(
                CameraException('closed', 'the camera delivered no picture'),
              );
            }
          },
        );
    final (width, height) = await first.future.timeout(
      firstFrameTimeout,
      onTimeout: () => throw CameraException(
        'timeout',
        'the camera delivered no picture within '
            '${firstFrameTimeout.inSeconds} seconds',
      ),
    );
    _waitingForFrame = null;
    _checkActive();
    _addEvent(
      CameraInitializedEvent(
        cameraId,
        width.toDouble(),
        height.toDouble(),
        ExposureMode.auto,
        false,
        info.hasAutofocus ? FocusMode.auto : FocusMode.locked,
        info.supportsFocusPoint,
      ),
    );
  }

  /// Ends the frame stream and closes [camera]. A decode that is under way
  /// finishes first, because it still reads the memory of a frame.
  Future<void> _release(BackendCamera? camera) async {
    _detachTexture();
    final frames = _frames;
    final errors = _errors;
    _frames = null;
    _errors = null;
    try {
      await frames?.cancel();
    } catch (_) {
      // the stream failed already; that was reported
    }
    await errors?.cancel();
    await _decoding?.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    await camera?.dispose();
  }

  /// Closes the camera. A recording in progress is finished.
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    final first = _waitingForFrame;
    if (first != null && !first.isCompleted) {
      first.completeError(CameraException('state', 'the camera was disposed'));
    }
    // The initializer owns any pending open. It reports its own error.
    try {
      await _initialization;
    } catch (_) {
      // Still release a camera acquired before initialization failed.
    }
    final camera = _camera;
    _camera = null;
    _recordingCallback = null;
    _recordingPath = null;
    _addEvent(CameraClosingEvent(cameraId));
    try {
      await _guard(() => _release(camera));
    } finally {
      image.value?.dispose();
      image.value = null;
      unawaited(_images.close());
    }
  }

  // ---- pictures --------------------------------------------------------------

  void _onFrame(BackendFrame frame) {
    if (_disposed) {
      frame.release();
      return;
    }
    if (_texture == null) {
      _tryTexture(frame);
    } else if (!_texture!.textureActive) {
      _detachTexture();
    }
    final callback = _recordingCallback;
    if (callback != null || _images.hasListener) {
      final data = imageDataOf(frame);
      if (callback != null) {
        try {
          callback(data);
        } catch (error, stack) {
          // a failure in the app must not stop the pictures
          Zone.current.handleUncaughtError(error, stack);
        }
      }
      if (_images.hasListener) {
        _images.add(data);
      }
    }
    if (_texture != null || _previewPaused || _decoding != null) {
      // paused, or still busy with the previous picture: leave this one out
      frame.release();
      return;
    }
    final decoding = Completer<void>();
    _decoding = decoding;
    try {
      ui.decodeImageFromPixels(
        frame.pixels,
        frame.width,
        frame.height,
        ui.PixelFormat.rgba8888,
        (ui.Image next) {
          // the engine has its own copy of the pixels now
          frame.release();
          _decoding = null;
          decoding.complete();
          if (_disposed || _previewPaused || _texture != null) {
            next.dispose();
            return;
          }
          final previous = image.value;
          image.value = next;
          previous?.dispose();
        },
      );
    } catch (_) {
      frame.release();
      _decoding = null;
      decoding.complete();
      rethrow;
    }
  }

  /// A frame as the image stream delivers it: one BGRA plane, as on iOS.
  static CameraImageData imageDataOf(BackendFrame frame) {
    return CameraImageData(
      format: const CameraImageFormat(
        ImageFormatGroup.bgra8888,
        raw: bgraFormat,
      ),
      width: frame.width,
      height: frame.height,
      planes: <CameraImagePlane>[
        CameraImagePlane(
          bytes: rgbaToBgra(frame.pixels),
          bytesPerRow: frame.width * 4,
          bytesPerPixel: 4,
          width: frame.width,
          height: frame.height,
        ),
      ],
    );
  }

  /// Keeps the picture that is shown; the camera goes on.
  void pausePreview() {
    _open;
    _previewPaused = true;
    _syncTexture();
  }

  void resumePreview() {
    _open;
    _previewPaused = false;
    _syncTexture();
  }

  // ---- photo -----------------------------------------------------------------

  set jpegQuality(int quality) {
    if (quality < 1 || quality > 100) {
      throw CameraException(
        'invalidArgument',
        'the JPEG quality must be between 1 and 100',
      );
    }
    _jpegQuality = quality;
  }

  /// During a recording, capture the actual video frame (including webcam
  /// size adjustments) without switching to the still configuration.
  ///
  /// While a recording starts or stops, it is not known yet which of the two
  /// sizes the camera will accept, so the photo waits for that to finish.
  Future<XFile> takePicture() async {
    _open;
    await _videoSettled();
    final camera = _open;
    return _guard(() async {
      final path = _newPath('CAP', 'jpg');
      await camera.takePhoto(
        path,
        width: isRecording ? null : _sizes.photo?.width,
        height: isRecording ? null : _sizes.photo?.height,
        quality: _jpegQuality,
      );
      return XFile(path, mimeType: 'image/jpeg');
    });
  }

  Future<void> _videoSettled() async {
    while (true) {
      final change = _startingVideo?.future ?? _stopping;
      if (change == null) {
        return;
      }
      try {
        await change;
      } catch (_) {
        // reported to whoever stopped the recording
      }
    }
  }

  /// `<output directory>/CAP_20261215_101112_001.jpg`
  String _newPath(String prefix, String extension) {
    final directory = Directory(options.outputDirectory);
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final base = directory.path.endsWith('/')
        ? directory.path
        : '${directory.path}/';
    while (true) {
      _fileNumber++;
      final number = _fileNumber.toString().padLeft(3, '0');
      final path = '$base${prefix}_${stamp}_$number.$extension';
      if (!File(path).existsSync()) {
        return path;
      }
    }
  }

  // ---- video -----------------------------------------------------------------

  /// Starts an MP4 recording. With [onFrame], every picture of the camera
  /// is also handed to it while the recording runs.
  ///
  /// `enableAudio` gives a sound track when there is a microphone: the one
  /// of [SessionOptions.microphone] or the one built into the camera. A
  /// video without sound is recorded otherwise, and also when the microphone
  /// cannot be used.
  Future<void> startVideo({
    String? path,
    void Function(CameraImageData image)? onFrame,
  }) async {
    final camera = _open;
    if (_startingVideo != null || isRecording) {
      throw CameraException('busy', 'a recording is already in progress');
    }
    if (_images.hasListener) {
      throw CameraException('busy', 'stop the image stream before recording');
    }
    final starting = _startingVideo = Completer<void>();
    try {
      await _guard(() async {
        final file = path ?? _newPath('REC', 'mp4');
        final hasMicrophone =
            options.microphone != null || camera.info.microphone != null;
        Future<void> start({required bool audio}) => camera.startRecording(
          file,
          width: _sizes.video.width,
          height: _sizes.video.height,
          fps: settings.fps?.toDouble(),
          videoBitrate: settings.videoBitrate ?? 0,
          audio: audio,
          microphone: audio ? options.microphone : null,
          audioBitrate: audio ? settings.audioBitrate ?? 0 : 0,
        );
        if (settings.enableAudio && hasMicrophone) {
          try {
            await start(audio: true);
          } on PicamException catch (error) {
            if (!_audioUnavailable(error)) {
              rethrow;
            }
            debugPrint(
              'camera_picam: recording without sound: ${error.errorMsg}',
            );
            await start(audio: false);
          }
        } else {
          await start(audio: false);
        }
        _checkActive();
        _recordingPath = file;
        _recordingId++;
        // A new configuration can change DMA-BUF availability.
        _attempts = _texture == null ? 0 : 1;
        _recordingCallback = onFrame;
        _syncTexture();
      });
    } finally {
      _startingVideo = null;
      starting.complete();
    }
  }

  // dart_picam uses io for both ALSA/Opus startup and file failures.
  // Match only the native audio diagnostics. Never retry a file write.
  static bool _audioUnavailable(PicamException error) {
    final message = error.errorMsg;
    return switch (error.errorCode) {
      PicamErrorCode.audio => true,
      PicamErrorCode.unsupported => message.startsWith(
        'libpicam was built without sound',
      ),
      PicamErrorCode.invalidArgument => message.startsWith(
        'this camera has no microphone',
      ),
      PicamErrorCode.io =>
        message.startsWith('cannot open the microphone ') ||
            message.startsWith('the microphone ') ||
            message.startsWith('cannot start the microphone:') ||
            message.startsWith('cannot create the Opus encoder:'),
      _ => false,
    };
  }

  // A pause before the first encoded picture would leave an empty video
  // if the user pressed Stop next. Wait just as we do for immediate stops.
  Future<void> _waitForPictures(BackendCamera camera, int id) async {
    final waited = Stopwatch()..start();
    while (!_disposed &&
        isRecording &&
        _recordingId == id &&
        waited.elapsed < firstVideoFrameTimeout &&
        !camera.recordingHasPictures) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    _checkActive();
  }

  Future<void> pauseVideo() async {
    final camera = _open;
    final id = _recordingId;
    if (!isRecording || _stopping != null) {
      throw CameraException('state', 'no active recording');
    }
    await _waitForPictures(camera, id);
    if (!isRecording || _recordingId != id || _stopping != null) {
      throw CameraException('state', 'recording ended while waiting to pause');
    }
    if (!camera.recordingHasPictures) {
      throw CameraException('timeout', 'no encoded picture to pause on');
    }
    await _guard(camera.pauseRecording);
  }

  Future<void> resumeVideo() async {
    if (!isRecording || _stopping != null) {
      throw CameraException('state', 'no active recording');
    }
    await _guard(_open.resumeRecording);
  }

  /// Finishes the recording and returns its file.
  ///
  /// A recording without a single picture cannot be finished: dart_picam
  /// reports that as a failure, and the controller of the camera package
  /// then believes for good that it is still recording. So a stop that
  /// follows the start too closely waits until the video has pictures. A
  /// webcam needs a second or more for that.
  Future<XFile> stopVideo() {
    return _stopping ??= _stopVideo().whenComplete(() => _stopping = null);
  }

  Future<XFile> _stopVideo() async {
    final camera = _open;
    final path = _recordingPath;
    if (path == null) {
      throw CameraException('state', 'no recording is in progress');
    }
    await _waitForPictures(camera, _recordingId);
    _recordingCallback = null;
    _syncTexture();
    try {
      await _guard(camera.stopRecording);
    } finally {
      _recordingPath = null;
      _attempts = _texture == null ? 0 : 1;
    }
    final file = XFile(path, mimeType: 'video/mp4');
    _addEvent(VideoRecordedEvent(cameraId, file, null));
    return file;
  }

  // ---- controls --------------------------------------------------------------

  double get minZoom => 1;

  double get maxZoom => _open.info.hasZoom ? maxZoomFactor : 1;

  void setZoom(double zoom) {
    final camera = _open;
    final max = maxZoom;
    if (zoom.isNaN || zoom < 1 || zoom > max) {
      throw CameraException(
        'ZOOM_ERROR',
        'Zoom level out of bounds (zoom level should be between 1.0 and '
            '$max).',
      );
    }
    if (camera.info.hasZoom) {
      _guardSync(() => camera.setZoom(zoom));
    }
  }

  double get minExposureOffset => _open.info.minExposureOffset;

  double get maxExposureOffset => _open.info.maxExposureOffset;

  /// 0: any value in the range; -1: the camera has no exposure compensation.
  double get exposureOffsetStepSize {
    final info = _open.info;
    return info.maxExposureOffset > info.minExposureOffset ? 0 : -1;
  }

  double setExposureOffset(double offset) {
    final camera = _open;
    final info = camera.info;
    if (offset.isNaN ||
        offset < info.minExposureOffset ||
        offset > info.maxExposureOffset) {
      throw CameraException(
        'exposureOffsetOutOfBounds',
        'The exposure offset must be between ${info.minExposureOffset} and '
            '${info.maxExposureOffset}.',
      );
    }
    if (exposureOffsetStepSize >= 0) {
      _guardSync(() => camera.setExposureOffset(offset));
      _exposureOffset = offset;
    }
    return _exposureOffset;
  }

  void setExposureMode(ExposureMode mode) {
    final camera = _open;
    _guardSync(() => camera.lockExposure(mode == ExposureMode.locked));
  }

  void setFocusPoint((double, double)? point) {
    final camera = _open;
    if (!camera.info.supportsFocusPoint) {
      if (point == null) return;
      throw CameraException(
        'setFocusPointFailed',
        'the camera has no focus point',
      );
    }
    if (point != null &&
        !(point.$1 >= 0 && point.$1 <= 1 && point.$2 >= 0 && point.$2 <= 1)) {
      throw CameraException(
        'setFocusPointFailed',
        'focus coordinates must be between 0 and 1',
      );
    }
    _guardSync(() => camera.setFocusPoint(point));
  }

  /// Without a lens motor there is nothing to set.
  void setFocusMode(FocusMode mode) {
    final camera = _open;
    if (camera.info.hasAutofocus) {
      _guardSync(() => camera.setContinuousFocus(mode == FocusMode.auto));
    }
  }
}

/// A paused broadcast listener would retain every full-size BGRA frame.
/// Reject pause before the underlying subscription can begin buffering.
class _ImageStream extends Stream<CameraImageData> {
  _ImageStream(this._source, this._check);
  final Stream<CameraImageData> _source;
  final void Function() _check;

  @override
  bool get isBroadcast => true;

  @override
  StreamSubscription<CameraImageData> listen(
    void Function(CameraImageData)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    _check();
    return _ImageSubscription(
      _source.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      ),
    );
  }
}

class _ImageSubscription implements StreamSubscription<CameraImageData> {
  _ImageSubscription(this._inner);
  final StreamSubscription<CameraImageData> _inner;

  @override
  void pause([Future<void>? resumeSignal]) {
    throw CameraException(
      'InvalidCall',
      'Cancel the image stream instead of pausing it',
    );
  }

  @override
  bool get isPaused => false;
  @override
  void resume() {}
  @override
  Future<void> cancel() => _inner.cancel();
  @override
  void onData(void Function(CameraImageData)? handleData) =>
      _inner.onData(handleData);
  @override
  void onError(Function? handleError) => _inner.onError(handleError);
  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);
  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture<E>(futureValue);
}
