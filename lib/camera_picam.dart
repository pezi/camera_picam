// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

/// The `camera` plugin on a Raspberry Pi: Pi cameras and USB webcams through
/// libcamera and dart_picam.
///
/// An app does not use this library directly. It adds `camera_picam` to its
/// dependencies and goes on using `package:camera/camera.dart`.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' show Point;

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/services.dart'
    show DeviceOrientation, PlatformException;
import 'package:flutter/widgets.dart';

import 'src/backend.dart';
import 'src/picam_backend.dart';
import 'src/preview.dart';
import 'src/session.dart';

/// The implementation of [CameraPlatform] for the Raspberry Pi.
///
/// Flutter registers it for Linux when the app depends on this package;
/// with flutter-pi that is the case, too.
class CameraPicam extends CameraPlatform {
  CameraPicam() : this.withBackend(PicamBackend());

  /// With another source of cameras than dart_picam, for tests.
  @visibleForTesting
  CameraPicam.withBackend(this._backend);

  /// Called by Flutter before `main()`.
  static void registerWith() {
    CameraPlatform.instance = CameraPicam();
  }

  // ---- what `camera` has no call for -----------------------------------------

  /// The directory photos and videos are written to. Without it, the
  /// environment variable `CAMERA_PICAM_DIR`, then the temporary directory
  /// of the system. On a Raspberry Pi that is often memory, not the card.
  static String? outputDirectory;

  /// The microphone for recordings, an ALSA capture device such as
  /// `plughw:CARD=Device,DEV=0`. Without it, the environment variable
  /// `CAMERA_PICAM_MICROPHONE`, then the microphone built into the camera.
  /// A Pi camera has none; its videos are silent without this setting.
  static String? microphone;

  /// Turns the picture upside down, for a camera that is mounted that way.
  /// Without it, the environment variable `CAMERA_PICAM_ROTATE` (`180`).
  static bool? rotate180;

  /// The settings in force, from the fields above and [environment].
  @visibleForTesting
  static SessionOptions optionsFrom(Map<String, String> environment) {
    String? text(String? value) =>
        value == null || value.trim().isEmpty ? null : value.trim();
    return SessionOptions(
      outputDirectory:
          text(outputDirectory) ??
          text(environment['CAMERA_PICAM_DIR']) ??
          Directory.systemTemp.path,
      microphone:
          text(microphone) ?? text(environment['CAMERA_PICAM_MICROPHONE']),
      rotate180: rotate180 ?? text(environment['CAMERA_PICAM_ROTATE']) == '180',
    );
  }

  // ---- cameras ---------------------------------------------------------------

  final Backend _backend;
  final Map<int, CameraSession> _sessions = <int, CameraSession>{};

  /// Sessions that were disposed but still hold their camera, by device.
  final Map<String, Set<Future<void>>> _closing = <String, Set<Future<void>>>{};

  /// Completes when every session that was closing the device is done with
  /// it. How that ended is reported to whoever disposed the session.
  Future<void> _closed(String deviceId) async {
    for (final closing in <Future<void>>[...?_closing[deviceId]]) {
      try {
        await closing;
      } catch (_) {
        // the camera is released all the same
      }
    }
  }

  /// How long `initialize()` waits for the first picture of a camera.
  @visibleForTesting
  Duration firstFrameTimeout = const Duration(seconds: 10);

  /// How long pause and stop wait for the first encoded picture of a
  /// recording that was started just before.
  @visibleForTesting
  Duration firstVideoFrameTimeout = const Duration(seconds: 5);
  List<BackendCameraInfo>? _cameras;
  int _nextCameraId = 1;

  /// The name an app sees: the model, and the libcamera id that tells two
  /// cameras of the same model apart.
  static String _nameOf(BackendCameraInfo camera) {
    final model = camera.model;
    return model == null || model.isEmpty ? camera.id : '$model (${camera.id})';
  }

  Future<List<BackendCameraInfo>> _listCameras() async {
    try {
      return _cameras = await _backend.listCameras();
    } catch (error) {
      throw cameraExceptionOf(error);
    }
  }

  @override
  Future<List<CameraDescription>> availableCameras() async {
    final cameras = await _listCameras();
    return <CameraDescription>[
      for (final camera in cameras)
        CameraDescription(
          name: _nameOf(camera),
          lensDirection: switch (camera.position) {
            CameraPosition.front => CameraLensDirection.front,
            CameraPosition.back => CameraLensDirection.back,
            CameraPosition.external => CameraLensDirection.external,
          },
          // the pictures arrive upright
          sensorOrientation: 0,
        ),
    ];
  }

  @override
  Future<int> createCamera(
    CameraDescription cameraDescription,
    ResolutionPreset? resolutionPreset, {
    bool enableAudio = false,
  }) {
    return createCameraWithSettings(
      cameraDescription,
      MediaSettings(
        resolutionPreset: resolutionPreset,
        enableAudio: enableAudio,
      ),
    );
  }

  @override
  Future<int> createCameraWithSettings(
    CameraDescription cameraDescription,
    MediaSettings mediaSettings,
  ) async {
    BackendCameraInfo? find(List<BackendCameraInfo> cameras) {
      for (final camera in cameras) {
        if (_nameOf(camera) == cameraDescription.name) {
          return camera;
        }
      }
      return null;
    }

    // a camera that was plugged in after the last list is found, too
    final camera =
        find(_cameras ?? const <BackendCameraInfo>[]) ??
        find(await _listCameras());
    if (camera == null) {
      throw CameraException(
        'noCamera',
        'there is no camera named "${cameraDescription.name}"',
      );
    }
    final cameraId = _nextCameraId++;
    _sessions[cameraId] = CameraSession(
      cameraId: cameraId,
      deviceId: camera.id,
      backend: _backend,
      settings: mediaSettings,
      options: optionsFrom(Platform.environment),
      firstFrameTimeout: firstFrameTimeout,
      firstVideoFrameTimeout: firstVideoFrameTimeout,
      deviceClosed: () => _closed(camera.id),
    );
    return cameraId;
  }

  CameraSession _session(int cameraId) {
    final session = _sessions[cameraId];
    if (session == null) {
      throw CameraException(
        'state',
        'there is no camera with the id $cameraId; was it disposed?',
      );
    }
    return session;
  }

  /// Runs [action] for a camera and reports a failure as the `camera`
  /// package expects it from a platform: as a [PlatformException].
  ///
  /// Its controller turns that into a [CameraException] for the app, and
  /// only then puts its own state right; after another kind of exception
  /// from `takePicture`, for example, it would refuse every further photo.
  Future<T> _call<T>(
    int cameraId,
    FutureOr<T> Function(CameraSession session) action,
  ) async {
    try {
      return await action(_session(cameraId));
    } on CameraException catch (error) {
      throw PlatformException(code: error.code, message: error.description);
    }
  }

  /// Like [_call] for the few calls the controller passes on as they are:
  /// there the app gets the [CameraException] directly.
  Future<T> _callDirectly<T>(
    int cameraId,
    FutureOr<T> Function(CameraSession session) action,
  ) async {
    return action(_session(cameraId));
  }

  /// The image stream delivers BGRA whatever [imageFormatGroup] asks for;
  /// dart_picam has no other format.
  @override
  Future<void> initializeCamera(
    int cameraId, {
    ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown,
  }) async {
    final session = _session(cameraId);
    // A competing call must not release the session owned by the first call.
    if (session.initializationStarted) {
      throw CameraException('state', 'camera initialization already started');
    }
    try {
      await session.initialize();
    } catch (_) {
      // CameraController assigns a different id when initialization is retried.
      await dispose(cameraId);
      rethrow;
    }
  }

  @override
  Future<void> dispose(int cameraId) async {
    final session = _sessions.remove(cameraId);
    if (session == null) {
      return;
    }
    // An app often opens the camera again without waiting for this, for
    // example because State.dispose() cannot wait.
    final closing = session.dispose();
    final sameDevice = _closing.putIfAbsent(session.deviceId, () => {});
    sameDevice.add(closing);
    try {
      await closing;
    } finally {
      sameDevice.remove(closing);
      if (sameDevice.isEmpty) {
        _closing.remove(session.deviceId);
      }
    }
  }

  // ---- events ----------------------------------------------------------------

  Stream<T> _events<T extends CameraEvent>(int cameraId) {
    final session = _sessions[cameraId];
    if (session == null) {
      // A camera that is gone has no events. The stream stays open, as the
      // one of a camera does, see [CameraSession.events].
      return StreamController<T>().stream;
    }
    return session.events.where((CameraEvent event) => event is T).cast<T>();
  }

  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      _events<CameraInitializedEvent>(cameraId);

  @override
  Stream<CameraResolutionChangedEvent> onCameraResolutionChanged(
    int cameraId,
  ) => _events<CameraResolutionChangedEvent>(cameraId);

  @override
  Stream<CameraClosingEvent> onCameraClosing(int cameraId) =>
      _events<CameraClosingEvent>(cameraId);

  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) =>
      _events<CameraErrorEvent>(cameraId);

  @override
  Stream<VideoRecordedEvent> onVideoRecordedEvent(int cameraId) =>
      _events<VideoRecordedEvent>(cameraId);

  /// The pictures of a camera are wider than high and are not turned with
  /// the screen. `CameraPreview` takes its proportions from this.
  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() {
    return Stream<DeviceOrientationChangedEvent>.value(
      const DeviceOrientationChangedEvent(DeviceOrientation.landscapeRight),
    );
  }

  @override
  Future<void> lockCaptureOrientation(
    int cameraId,
    DeviceOrientation orientation,
  ) {
    return _call(cameraId, (session) {});
  }

  @override
  Future<void> unlockCaptureOrientation(int cameraId) {
    return _call(cameraId, (session) {});
  }

  // ---- preview ---------------------------------------------------------------

  /// Never fails: while an app changes to another camera with
  /// `setDescription()`, `CameraPreview` is still built for the camera that
  /// was just closed. It is empty then, like the texture of a camera that
  /// is gone on a phone.
  @override
  Widget buildPreview(int cameraId) {
    final session = _sessions[cameraId];
    if (session == null) {
      return const SizedBox.expand();
    }
    return PicamPreview(image: session.image, texture: session.texture);
  }

  @override
  Future<void> pausePreview(int cameraId) {
    return _call(cameraId, (session) => session.pausePreview());
  }

  @override
  Future<void> resumePreview(int cameraId) {
    return _call(cameraId, (session) => session.resumePreview());
  }

  // ---- photo -----------------------------------------------------------------

  @override
  Future<XFile> takePicture(int cameraId) {
    return _call(cameraId, (session) => session.takePicture());
  }

  @override
  Future<void> setJpegImageQuality(int cameraId, int quality) {
    return _call(cameraId, (session) => session.jpegQuality = quality);
  }

  @override
  Future<void> setImageFileFormat(int cameraId, ImageFileFormat format) {
    return _call(cameraId, (session) {
      if (format != ImageFileFormat.jpeg) {
        throw CameraException(
          'unsupported',
          'photos are JPEG files; ${format.name} is not available',
        );
      }
    });
  }

  /// A Raspberry Pi camera has no flash.
  @override
  Future<void> setFlashMode(int cameraId, FlashMode mode) {
    return _call(cameraId, (session) {
      if (mode != FlashMode.off) {
        throw CameraException(
          'setFlashModeFailed',
          'the camera has no flash; only FlashMode.off is available',
        );
      }
    });
  }

  // ---- video -----------------------------------------------------------------

  @override
  Future<void> prepareForVideoRecording() async {}

  @override
  Future<void> startVideoRecording(
    int cameraId, {
    @Deprecated(
      'This parameter is unused, and will be ignored on all platforms',
    )
    Duration? maxVideoDuration,
  }) {
    return startVideoCapturing(VideoCaptureOptions(cameraId));
  }

  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) {
    return _call(
      options.cameraId,
      (session) => session.startVideo(
        path: options.videoOutputPath,
        onFrame: options.streamCallback,
      ),
    );
  }

  @override
  Future<XFile> stopVideoRecording(int cameraId) {
    return _call(cameraId, (session) => session.stopVideo());
  }

  @override
  Future<void> pauseVideoRecording(int cameraId) {
    return _call(cameraId, (session) => session.pauseVideo());
  }

  @override
  Future<void> resumeVideoRecording(int cameraId) {
    return _call(cameraId, (session) => session.resumeVideo());
  }

  @override
  Future<void> setDescriptionWhileRecording(
    CameraDescription description,
  ) async {
    throw CameraException(
      'unsupported',
      'the camera cannot be changed during a recording',
    );
  }

  // ---- image stream ----------------------------------------------------------

  @override
  bool supportsImageStreaming() => true;

  @override
  Stream<CameraImageData> onStreamedFrameAvailable(
    int cameraId, {
    CameraImageStreamOptions? options,
  }) {
    return _session(cameraId).images;
  }

  // ---- exposure, focus, zoom -------------------------------------------------

  @override
  Future<void> setExposureMode(int cameraId, ExposureMode mode) {
    return _call(cameraId, (session) => session.setExposureMode(mode));
  }

  @override
  Future<void> setExposurePoint(int cameraId, Point<double>? point) {
    return _call(cameraId, (session) {
      if (point != null) {
        throw CameraException(
          'setExposurePointFailed',
          'the camera has no exposure point',
        );
      }
    });
  }

  @override
  Future<double> getMinExposureOffset(int cameraId) {
    return _call(cameraId, (session) => session.minExposureOffset);
  }

  @override
  Future<double> getMaxExposureOffset(int cameraId) {
    return _call(cameraId, (session) => session.maxExposureOffset);
  }

  @override
  Future<double> getExposureOffsetStepSize(int cameraId) {
    return _call(cameraId, (session) => session.exposureOffsetStepSize);
  }

  @override
  Future<double> setExposureOffset(int cameraId, double offset) {
    return _call(cameraId, (session) => session.setExposureOffset(offset));
  }

  @override
  Future<void> setFocusMode(int cameraId, FocusMode mode) {
    return _call(cameraId, (session) => session.setFocusMode(mode));
  }

  @override
  Future<void> setFocusPoint(int cameraId, Point<double>? point) {
    return _call(
      cameraId,
      (session) =>
          session.setFocusPoint(point == null ? null : (point.x, point.y)),
    );
  }

  // The controller passes the zoom calls on without a look at their
  // failures, so these report a CameraException themselves.

  @override
  Future<double> getMinZoomLevel(int cameraId) {
    return _callDirectly(cameraId, (session) => session.minZoom);
  }

  @override
  Future<double> getMaxZoomLevel(int cameraId) {
    return _callDirectly(cameraId, (session) => session.maxZoom);
  }

  @override
  Future<void> setZoomLevel(int cameraId, double zoom) {
    return _callDirectly(cameraId, (session) => session.setZoom(zoom));
  }
}
