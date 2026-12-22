// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

// The plug-in as an app sees it: through the CameraController and the
// CameraPreview of the camera package, with cameras that are not real.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:camera_picam/camera_picam.dart';
import 'package:camera_picam/src/backend.dart';
import 'package:camera_picam/src/pixels.dart';
import 'package:camera_picam/src/preview.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart'
    show
        CameraPlatform,
        ImageFileFormat,
        VideoCaptureOptions,
        VideoRecordedEvent;
import 'package:dart_picam/dart_picam.dart' show PicamErrorCode, PicamException;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show DeviceOrientation, PlatformException;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_backend.dart';

/// A matcher for a [CameraException] with [code].
Matcher throwsCamera(String code) =>
    throwsA(isA<CameraException>().having((e) => e.code, 'code', code));

/// A matcher for a [PlatformException] with [code]: what the plug-in hands
/// to the controller, which makes a [CameraException] of it.
Matcher throwsPlatform(String code) =>
    throwsA(isA<PlatformException>().having((e) => e.code, 'code', code));

/// Waits until [condition] holds; pictures are decoded by the engine, which
/// takes a moment of real time.
Future<void> until(bool Function() condition, {String? what}) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      fail('timed out waiting for ${what ?? 'a condition'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeBackend backend;
  late CameraPicam platform;
  late Directory directory;
  final controllers = <CameraController>[];

  setUp(() {
    backend = FakeBackend();
    platform = CameraPicam.withBackend(backend);
    CameraPlatform.instance = platform;
    directory = Directory.systemTemp.createTempSync('camera_picam_test');
    CameraPicam.outputDirectory = directory.path;
    CameraPicam.microphone = null;
    CameraPicam.rotate180 = null;
  });

  tearDown(() async {
    for (final controller in controllers) {
      await controller.dispose();
    }
    controllers.clear();
    directory.deleteSync(recursive: true);
  });

  /// A controller for the camera with [index], as an app creates it.
  Future<CameraController> create({
    int index = 0,
    ResolutionPreset preset = ResolutionPreset.medium,
    bool enableAudio = true,
    int? fps,
    int? videoBitrate,
    int? audioBitrate,
  }) async {
    final cameras = await availableCameras();
    final controller = CameraController(
      cameras[index],
      preset,
      enableAudio: enableAudio,
      fps: fps,
      videoBitrate: videoBitrate,
      audioBitrate: audioBitrate,
    );
    controllers.add(controller);
    return controller;
  }

  Future<CameraController> start({
    int index = 0,
    ResolutionPreset preset = ResolutionPreset.medium,
    bool enableAudio = true,
    int? fps,
    int? videoBitrate,
    int? audioBitrate,
  }) async {
    final controller = await create(
      index: index,
      preset: preset,
      enableAudio: enableAudio,
      fps: fps,
      videoBitrate: videoBitrate,
      audioBitrate: audioBitrate,
    );
    await controller.initialize();
    return controller;
  }

  /// The picture the preview of [controller] shows.
  ValueListenable<ui.Image?> shown(CameraController controller) =>
      (controller.buildPreview() as PicamPreview).image;

  test('texture handles pause, image stream and disposal', () async {
    backend.textures = true;
    final controller = await start();
    final camera = backend.camera;
    final view = controller.buildPreview() as PicamPreview;
    expect(view.texture!.value?.id, 17);
    expect(camera.deliverFrames, isFalse);
    await controller.pausePreview();
    expect(camera.texturePaused, isTrue);
    await controller.resumePreview();
    expect(camera.texturePaused, isFalse);
    final image = Completer<CameraImage>();
    await controller.startImageStream(image.complete);
    expect(camera.deliverFrames, isTrue);
    camera.emit();
    await image.future;
    expect(view.image.value, isNull);
    await controller.stopImageStream();
    expect(camera.deliverFrames, isFalse);
    await controller.dispose();
    expect(camera.detachCount, 1);
    expect(view.texture!.value?.id, isNull);
  });

  test('a failed texture resumes CPU preview on the next frame', () async {
    backend.textures = true;
    final controller = await start();
    final view = controller.buildPreview() as PicamPreview;
    backend.camera.textureActive = false;
    backend.camera.emit();
    await until(() => view.image.value != null);
    expect(view.texture!.value?.id, isNull);
    expect(backend.camera.detachCount, 1);
  });

  testWidgets('a 4:3 texture stays centred in a wide preview', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 450));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      PicamPreview(
        image: ValueNotifier<ui.Image?>(null),
        texture: ValueNotifier((id: 17, width: 640, height: 480)),
      ),
    );
    final widget = find.byType(Texture);
    final box = tester.renderObject<RenderBox>(widget);
    final origin = box.localToGlobal(Offset.zero);
    final end = box.localToGlobal(box.size.bottomRight(Offset.zero));
    expect((end.dx - origin.dx) / (end.dy - origin.dy), closeTo(4 / 3, .001));
    expect(
      Offset.lerp(origin, end, .5),
      tester.getCenter(find.byType(PicamPreview)),
    );
  });

  test(
    'texture retries after a failure and still delivers analysis frames',
    () async {
      backend.textures = true;
      final controller = await start();
      final camera = backend.camera;
      final view = controller.buildPreview() as PicamPreview;
      camera.textureActive = false;
      camera.emit();
      await until(() => view.image.value != null);
      camera.emit();
      expect(view.texture!.value, isNull);
      await controller.startImageStream((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 2050));
      camera.emit();
      await until(() => view.texture!.value != null);
      expect(camera.deliverFrames, isTrue);
      await controller.stopImageStream();
    },
  );

  group('camera list', () {
    test('names, positions and upright pictures', () async {
      final cameras = await availableCameras();
      expect(cameras, hasLength(2));
      expect(cameras[0].name, 'imx219 (/base/soc/i2c0mux/i2c@1/imx219@10)');
      expect(cameras[0].lensDirection, CameraLensDirection.back);
      expect(cameras[0].sensorOrientation, 0);
      expect(cameras[1].name, 'C270 HD WEBCAM (/base/usb-046d:0825)');
      expect(cameras[1].lensDirection, CameraLensDirection.external);
    });

    test('a camera without a model is named by its id', () async {
      backend.cameras = const [BackendCameraInfo(index: 0, id: '/base/x')];
      expect((await availableCameras()).single.name, '/base/x');
    });

    test('no cameras is an empty list', () async {
      backend.cameras = const [];
      expect(await availableCameras(), isEmpty);
    });

    test('a missing libpicam.so is reported with its reason', () async {
      backend.listError = PicamException(
        PicamErrorCode.libraryNotFound,
        'libpicam.so was not found',
      );
      await expectLater(
        availableCameras(),
        throwsA(
          isA<CameraException>()
              .having((e) => e.code, 'code', 'libraryNotFound')
              .having(
                (e) => e.description,
                'description',
                contains('libpicam'),
              ),
        ),
      );
    });

    test('a camera plugged in after the list was read is found', () async {
      backend.cameras = const [piCamera];
      await availableCameras();
      backend.cameras = const [piCamera, webcam];
      final controller = CameraController(
        const CameraDescription(
          name: 'C270 HD WEBCAM (/base/usb-046d:0825)',
          lensDirection: CameraLensDirection.external,
          sensorOrientation: 0,
        ),
        ResolutionPreset.medium,
      );
      controllers.add(controller);
      await controller.initialize();
      expect(backend.camera.info.index, 1);
    });

    test('an unknown camera is refused', () async {
      final controller = CameraController(
        const CameraDescription(
          name: 'nothing',
          lensDirection: CameraLensDirection.back,
          sensorOrientation: 0,
        ),
        ResolutionPreset.medium,
      );
      controllers.add(controller);
      await expectLater(controller.initialize(), throwsCamera('noCamera'));
    });
  });

  group('initialize', () {
    test('a new device at a stale index is never opened', () async {
      final controller = await create(index: 1);
      backend.cameras = const [
        piCamera,
        BackendCameraInfo(index: 1, id: 'replacement'),
      ];
      await expectLater(controller.initialize(), throwsCamera('noCamera'));
      expect(backend.opened, isEmpty);
    });

    test('finds the same device after its index changes', () async {
      final controller = await create(index: 1);
      backend.cameras = [BackendCameraInfo(index: 0, id: webcam.id)];
      await controller.initialize();
      expect(backend.camera.info.id, webcam.id);
      expect(backend.camera.info.index, 0);
    });

    test('checks the device again after the asynchronous open', () async {
      final controller = await create();
      backend.infoAtOpen = webcam;
      await expectLater(controller.initialize(), throwsCamera('noCamera'));
      expect(backend.camera.disposed, isTrue);
      expect(backend.camera.listening, isFalse);
    });

    test(
      'retrying initialization leaves no session under the old id',
      () async {
        final controller = await create();
        backend.openError = PicamException(PicamErrorCode.busy, 'in use');
        await expectLater(controller.initialize(), throwsCamera('busy'));
        final failedId = controller.cameraId;
        backend.openError = null;
        await controller.initialize();
        expect(controller.cameraId, isNot(failedId));
        expect(platform.buildPreview(failedId), isA<SizedBox>());
        expect(controller.value.isInitialized, isTrue);
      },
    );

    test('a second initializer cannot take over a pending open', () async {
      final id = await platform.createCamera(
        (await availableCameras()).first,
        ResolutionPreset.low,
      );
      addTearDown(() => platform.dispose(id));
      final first = platform.initializeCamera(id);
      await expectLater(platform.initializeCamera(id), throwsCamera('state'));
      await first;
      expect(backend.opened, hasLength(1));
      expect(backend.camera.listening, isTrue);
    });

    test(
      'disposing while waiting for a frame cancels initialization',
      () async {
        backend.firstFrame = false;
        final id = await platform.createCamera(
          (await availableCameras()).first,
          ResolutionPreset.low,
        );
        final opening = expectLater(
          platform.initializeCamera(id),
          throwsCamera('state'),
        );
        await until(
          () => backend.opened.isNotEmpty && backend.camera.listening,
        );
        await platform.dispose(id).timeout(const Duration(seconds: 2));
        await opening;
        expect(backend.camera.disposed, isTrue);
      },
    );

    test('reports the size of the pictures and a landscape picture', () async {
      final controller = await start();
      expect(controller.value.isInitialized, isTrue);
      expect(controller.value.previewSize, const Size(640, 480));
      expect(controller.value.aspectRatio, closeTo(4 / 3, 1e-9));
      expect(
        controller.value.deviceOrientation,
        DeviceOrientation.landscapeRight,
      );
      expect(controller.value.exposureMode, ExposureMode.auto);
      expect(controller.value.focusMode, FocusMode.locked);
      expect(controller.value.exposurePointSupported, isFalse);
      expect(controller.value.focusPointSupported, isFalse);
      expect(backend.camera.listening, isTrue);
      expect(backend.camera.rotated, isFalse);
      expect(backend.camera.continuousFocus, isNull);
    });

    test('every preset asks the camera for its size', () async {
      const sizes = <ResolutionPreset, Size>{
        ResolutionPreset.low: Size(320, 240),
        ResolutionPreset.medium: Size(640, 480),
        ResolutionPreset.high: Size(1280, 720),
        ResolutionPreset.veryHigh: Size(1920, 1080),
        ResolutionPreset.ultraHigh: Size(1920, 1080),
        ResolutionPreset.max: Size(1920, 1080),
      };
      for (final MapEntry(key: preset, value: size) in sizes.entries) {
        final controller = await start(preset: preset);
        expect(controller.value.previewSize, size, reason: '$preset');
        expect(backend.camera.frameWidth, size.width, reason: '$preset');
        expect(backend.camera.frameHeight, size.height, reason: '$preset');
        await controller.dispose();
      }
    });

    test(
      'reports the size the camera delivers, not the one asked for',
      () async {
        backend.deliveredSize = (800, 600);
        final controller = await start(index: 1, preset: ResolutionPreset.high);
        expect(backend.camera.frameWidth, 1280);
        expect(controller.value.previewSize, const Size(800, 600));
      },
    );

    test('passes the frame rate on', () async {
      await start(fps: 15);
      expect(backend.camera.frameFps, 15);
    });

    test('without a frame rate the camera chooses', () async {
      await start();
      expect(backend.camera.frameFps, isNull);
    });

    test(
      'a camera with a lens motor starts with continuous autofocus',
      () async {
        backend.cameras = const [
          BackendCameraInfo(index: 0, id: 'af', hasAutofocus: true),
        ];
        final controller = await start();
        expect(backend.camera.continuousFocus, isTrue);
        expect(controller.value.focusMode, FocusMode.auto);
      },
    );

    test('turns the picture of a camera mounted upside down', () async {
      CameraPicam.rotate180 = true;
      await start();
      expect(backend.camera.rotated, isTrue);
    });

    test('a camera in use is reported as busy', () async {
      await start();
      final second = await create();
      await expectLater(second.initialize(), throwsCamera('busy'));
      expect(second.value.isInitialized, isFalse);
    });

    test('a camera without a picture gives up and is closed again', () async {
      backend.firstFrame = false;
      platform.firstFrameTimeout = const Duration(milliseconds: 50);
      final controller = await create();
      await expectLater(controller.initialize(), throwsCamera('timeout'));
      expect(backend.camera.disposed, isTrue);
      expect(backend.camera.listening, isFalse);
    });

    test(
      'a frame stream that fails is reported and the camera closed',
      () async {
        backend.firstFrame = false;
        final controller = await create(fps: 500);
        final result = controller.initialize();
        await until(
          () => backend.opened.isNotEmpty && backend.camera.listening,
        );
        backend.camera.failFrames(
          PicamException(PicamErrorCode.config, 'no mode with 500 fps'),
        );
        await expectLater(result, throwsCamera('config'));
        expect(backend.camera.disposed, isTrue);
      },
    );

    test('after a failure the same camera can be opened', () async {
      backend.openError = PicamException(PicamErrorCode.libcamera, 'failed');
      final first = await create();
      await expectLater(first.initialize(), throwsCamera('libcamera'));
      backend.openError = null;
      final second = await start();
      expect(second.value.isInitialized, isTrue);
    });
  });

  group('preview', () {
    test('shows the newest picture and releases every frame', () async {
      final controller = await start();
      final image = shown(controller);
      await until(() => image.value != null, what: 'the first picture');
      expect(image.value!.width, 640);
      expect(image.value!.height, 480);

      final first = image.value;
      final camera = backend.camera;
      camera.emit(red: 200);
      await until(() => !identical(image.value, first), what: 'the second');
      await until(() => camera.emitted.every((f) => f.releases == 1));
      expect(camera.emitted, hasLength(2));
    });

    test('frames that arrive while one is decoded are left out', () async {
      final controller = await start();
      final image = shown(controller);
      await until(() => image.value != null);
      final camera = backend.camera;
      // three at once: the first is decoded, the others are given back
      final burst = [camera.emit(), camera.emit(), camera.emit()];
      await until(() => burst.every((f) => f.releases == 1));
      // one new picture, not three
      final shownNow = image.value;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(image.value, same(shownNow));
    });

    test('a paused preview keeps its picture', () async {
      final controller = await start();
      final image = shown(controller);
      await until(() => image.value != null);
      final camera = backend.camera;
      await until(() => camera.emitted.every((f) => f.releases == 1));

      await controller.pausePreview();
      expect(controller.value.isPreviewPaused, isTrue);
      final kept = image.value;
      final ignored = camera.emit(red: 200);
      await until(() => ignored.releases == 1);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(image.value, same(kept));

      await controller.resumePreview();
      camera.emit(red: 100);
      await until(() => !identical(image.value, kept), what: 'a new picture');
    });

    testWidgets('CameraPreview has the proportions of the picture', (
      WidgetTester tester,
    ) async {
      // flutter-pi runs as Linux. The tests run as Android otherwise, where
      // CameraPreview turns the picture with the device.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      late CameraController controller;
      await tester.runAsync(() async {
        controller = await start(preset: ResolutionPreset.high);
        await until(() => shown(controller).value != null);
      });
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: CameraPreview(controller)),
        ),
      );
      final box = tester.widget<AspectRatio>(find.byType(AspectRatio));
      expect(box.aspectRatio, closeTo(16 / 9, 1e-9));
      final picture = tester.widget<RawImage>(find.byType(RawImage));
      expect(picture.image!.width, 1280);
      expect(picture.image!.height, 720);
      // the picture fills the box: 800 x 600 gives 800 x 450
      expect(tester.getSize(find.byType(RawImage)), const Size(800, 450));
      await tester.runAsync(controller.dispose);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('in a box of another shape the picture is not stretched', (
      WidgetTester tester,
    ) async {
      late CameraController controller;
      await tester.runAsync(() async {
        controller = await start();
        await until(() => shown(controller).value != null);
      });
      // the layout of a phone app: a box that is higher than wide
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 240,
              height: 320,
              child: controller.buildPreview(),
            ),
          ),
        ),
      );
      final picture = tester.widget<RawImage>(find.byType(RawImage));
      expect(picture.fit, BoxFit.contain);
      await tester.runAsync(controller.dispose);
    });

    testWidgets('stays on the screen while the app changes the camera', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      late CameraController controller;
      await tester.runAsync(() async {
        controller = await start();
        await until(() => shown(controller).value != null);
      });
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: CameraPreview(controller)),
        ),
      );
      expect(find.byType(RawImage), findsOneWidget);

      final cameras = await tester.runAsync(availableCameras);
      // the first camera is being closed, the second one is not open yet
      final first = backend.camera..closing = Completer<void>();
      Future<void>? change;
      await tester.runAsync(() async {
        change = controller.setDescription(cameras![1]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      expect(backend.opened, hasLength(1));
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: CameraPreview(controller)),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(RawImage), findsNothing);

      await tester.runAsync(() async {
        first.closing!.complete();
        await change;
        await until(() => shown(controller).value != null);
      });
      expect(backend.camera.info.index, 1);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: CameraPreview(controller)),
        ),
      );
      expect(find.byType(RawImage), findsOneWidget);
      await tester.runAsync(controller.dispose);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('is empty before the first picture', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        PicamPreview(image: ValueNotifier<ui.Image?>(null)),
      );
      expect(find.byType(RawImage), findsNothing);
    });
  });

  group('photo', () {
    test('writes a JPEG into the output directory', () async {
      final controller = await start();
      final photo = await controller.takePicture();
      expect(photo.path, startsWith('${directory.path}/CAP_'));
      expect(photo.path, endsWith('.jpg'));
      expect(photo.mimeType, 'image/jpeg');
      expect(File(photo.path).existsSync(), isTrue);
      expect(backend.camera.photos.single, {
        'path': photo.path,
        'width': 640,
        'height': 480,
        'quality': 93,
      });
    });

    test('two photos in the same second get two files', () async {
      final controller = await start();
      final first = await controller.takePicture();
      final second = await controller.takePicture();
      expect(second.path, isNot(first.path));
    });

    test('creates an output directory that does not exist', () async {
      CameraPicam.outputDirectory = '${directory.path}/a/b';
      final controller = await start();
      final photo = await controller.takePicture();
      expect(photo.path, startsWith('${directory.path}/a/b/CAP_'));
      expect(File(photo.path).existsSync(), isTrue);
    });

    test('max takes the full size of the sensor', () async {
      final controller = await start(preset: ResolutionPreset.max);
      await controller.takePicture();
      expect(backend.camera.photos.single['width'], isNull);
      expect(backend.camera.photos.single['height'], isNull);
    });

    test('ultraHigh is 3840 x 2160 where the sensor has that', () async {
      backend.cameras = const [
        BackendCameraInfo(
          index: 0,
          id: 'hq',
          fullWidth: 4056,
          fullHeight: 3040,
        ),
      ];
      final controller = await start(preset: ResolutionPreset.ultraHigh);
      await controller.takePicture();
      expect(backend.camera.photos.single['width'], 3840);
      expect(backend.camera.photos.single['height'], 2160);
    });

    test('ultraHigh is the full size of a smaller sensor', () async {
      final controller = await start(preset: ResolutionPreset.ultraHigh);
      await controller.takePicture();
      expect(backend.camera.photos.single['width'], isNull);
    });

    test('the JPEG quality can be set', () async {
      final controller = await start();
      await controller.setJpegImageQuality(70);
      await controller.takePicture();
      expect(backend.camera.photos.single['quality'], 70);
    });

    test('a failure of the camera is a CameraException', () async {
      final controller = await start();
      backend.camera.photoError = PicamException(
        PicamErrorCode.io,
        'no space left on device',
      );
      await expectLater(controller.takePicture(), throwsCamera('io'));
      // the controller is ready for the next photo
      expect(controller.value.isTakingPicture, isFalse);
      backend.camera.photoError = null;
      final photo = await controller.takePicture();
      expect(File(photo.path).existsSync(), isTrue);
    });

    test('a directory that cannot be created is a CameraException', () async {
      final blocker = File('${directory.path}/file')..writeAsStringSync('x');
      CameraPicam.outputDirectory = '${blocker.path}/below';
      final controller = await start();
      await expectLater(controller.takePicture(), throwsCamera('io'));
    });

    test('only JPEG files', () async {
      final controller = await start();
      await platform.setImageFileFormat(
        controller.cameraId,
        ImageFileFormat.jpeg,
      );
      await expectLater(
        platform.setImageFileFormat(controller.cameraId, ImageFileFormat.heif),
        throwsPlatform('unsupported'),
      );
    });

    test('there is no flash', () async {
      final controller = await start();
      await controller.setFlashMode(FlashMode.off);
      await expectLater(
        controller.setFlashMode(FlashMode.torch),
        throwsCamera('setFlashModeFailed'),
      );
    });
  });

  group('video', () {
    test('records an MP4 with the settings of the controller', () async {
      final controller = await start(
        preset: ResolutionPreset.high,
        fps: 25,
        videoBitrate: 4000000,
        audioBitrate: 96000,
      );
      await controller.startVideoRecording();
      expect(controller.value.isRecordingVideo, isTrue);
      final camera = backend.camera;
      expect(camera.recording, isTrue);
      final video = await controller.stopVideoRecording();
      expect(controller.value.isRecordingVideo, isFalse);
      expect(video.path, startsWith('${directory.path}/REC_'));
      expect(video.path, endsWith('.mp4'));
      expect(video.mimeType, 'video/mp4');
      expect(File(video.path).existsSync(), isTrue);
      expect(camera.recordings.single, {
        'path': video.path,
        'width': 1280,
        'height': 720,
        'fps': 25.0,
        'videoBitrate': 4000000,
        // a Pi camera has no microphone
        'audio': false,
        'microphone': null,
        'audioBitrate': 0,
      });
    });

    test('a webcam records the sound of its own microphone', () async {
      final controller = await start(index: 1, audioBitrate: 96000);
      await controller.startVideoRecording();
      expect(backend.camera.recordings.single['audio'], isTrue);
      // null is the microphone built into the camera
      expect(backend.camera.recordings.single['microphone'], isNull);
      expect(backend.camera.recordings.single['audioBitrate'], 96000);
    });

    test('enableAudio: false gives a silent video', () async {
      final controller = await start(index: 1, enableAudio: false);
      await controller.startVideoRecording();
      expect(backend.camera.recordings.single['audio'], isFalse);
    });

    test('a Pi camera records the microphone that was set', () async {
      CameraPicam.microphone = 'plughw:CARD=Device,DEV=0';
      final controller = await start();
      await controller.startVideoRecording();
      expect(backend.camera.recordings.single['audio'], isTrue);
      expect(
        backend.camera.recordings.single['microphone'],
        'plughw:CARD=Device,DEV=0',
      );
    });

    test('a microphone that cannot be used gives a silent video', () async {
      for (final failure in [
        PicamException(PicamErrorCode.audio, 'no sound'),
        PicamException(
          PicamErrorCode.unsupported,
          'libpicam was built without sound',
        ),
        PicamException(
          PicamErrorCode.io,
          'cannot open the microphone plughw:9',
        ),
        PicamException(PicamErrorCode.io, 'cannot start the microphone: busy'),
        PicamException(
          PicamErrorCode.invalidArgument,
          'this camera has no microphone',
        ),
      ]) {
        final controller = await start(index: 1);
        final camera = backend.camera;
        camera.recordingErrors.add(failure);
        await controller.startVideoRecording();
        expect(camera.recordings, hasLength(2));
        expect(camera.recordings[0]['audio'], isTrue);
        expect(camera.recordings[1]['audio'], isFalse);
        expect(camera.recordings[1]['path'], camera.recordings[0]['path']);
        expect(camera.recording, isTrue);
        await controller.stopVideoRecording();
        await controller.dispose();
      }
    });

    test('a file error is never retried without audio', () async {
      final controller = await start(index: 1);
      final camera = backend.camera;
      camera.recordingErrors.add(
        PicamException(PicamErrorCode.io, 'cannot open output file'),
      );
      await expectLater(controller.startVideoRecording(), throwsCamera('io'));
      expect(camera.recordings, hasLength(1));
      expect(controller.value.isRecordingVideo, isFalse);
    });

    test('a recording that cannot start is a CameraException', () async {
      final controller = await start(index: 1);
      final camera = backend.camera;
      camera.recordingErrors.add(
        PicamException(PicamErrorCode.encoder, 'no H.264 encoder'),
      );
      await expectLater(
        controller.startVideoRecording(),
        throwsCamera('encoder'),
      );
      expect(controller.value.isRecordingVideo, isFalse);
      // no second try without sound for a failure that is not the sound
      expect(camera.recordings, hasLength(1));
      // and the next one starts
      await controller.startVideoRecording();
      expect(camera.recording, isTrue);
    });

    test('a recording that cannot be finished is a CameraException', () async {
      final controller = await start();
      await controller.startVideoRecording();
      backend.camera.stopError = PicamException(PicamErrorCode.io, 'disk full');
      await expectLater(controller.stopVideoRecording(), throwsCamera('io'));
      // camera 0.12.2 needs a fresh controller after a failed stop.
      await controller.dispose();
      final next = await start();
      await next.startVideoRecording();
      expect(backend.camera.recording, isTrue);
    });

    test('a stop right after the start waits for the first pictures', () async {
      platform.firstVideoFrameTimeout = const Duration(seconds: 5);
      final controller = await start();
      final camera = backend.camera..recordingNeedsPictures = true;
      await controller.startVideoRecording();
      var stopped = false;
      final result = controller.stopVideoRecording().whenComplete(
        () => stopped = true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(stopped, isFalse);
      expect(camera.recording, isTrue);
      // a second stop meanwhile is the same stop
      final again = controller.stopVideoRecording();
      camera.emit();
      final video = await result;
      expect((await again).path, video.path);
      expect(camera.stops, 1);
      expect(File(video.path).existsSync(), isTrue);
      expect(controller.value.isRecordingVideo, isFalse);
    });

    test('a recording that gets no pictures fails after the wait', () async {
      platform.firstVideoFrameTimeout = const Duration(milliseconds: 100);
      final controller = await start();
      backend.camera.recordingNeedsPictures = true;
      await controller.startVideoRecording();
      await expectLater(controller.stopVideoRecording(), throwsCamera('io'));
      // The controller of the camera package keeps its flag after a failed
      // stop, on every platform; the README says what to do then.
      expect(controller.value.isRecordingVideo, isTrue);
      // the plug-in is not left with half a recording
      expect(
        platform.stopVideoRecording(controller.cameraId),
        throwsPlatform('state'),
      );
    });

    test('dispose ends the wait of a stop', () async {
      platform.firstVideoFrameTimeout = const Duration(seconds: 30);
      final controller = await start();
      backend.camera.recordingNeedsPictures = true;
      await controller.startVideoRecording();
      final stop = expectLater(
        platform.stopVideoRecording(controller.cameraId),
        throwsPlatform('state'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await controller.dispose();
      await stop;
    });

    test('reports the finished video as an event', () async {
      final controller = await start();
      final events = <VideoRecordedEvent>[];
      final subscription = platform
          .onVideoRecordedEvent(controller.cameraId)
          .listen(events.add);
      await controller.startVideoRecording();
      final video = await controller.stopVideoRecording();
      await Future<void>.delayed(Duration.zero);
      expect(events.single.file.path, video.path);
      await subscription.cancel();
    });

    test('writes to the path the app names', () async {
      final controller = await start();
      final path = '${directory.path}/mine.mp4';
      await platform.startVideoCapturing(
        VideoCaptureOptions(controller.cameraId, videoOutputPath: path),
      );
      expect(backend.camera.recordings.single['path'], path);
      final video = await platform.stopVideoRecording(controller.cameraId);
      expect(video.path, path);
    });

    test('hands the pictures to the callback while it records', () async {
      final controller = await start();
      final camera = backend.camera;
      final seen = <CameraImage>[];
      await controller.startVideoRecording(onAvailable: seen.add);
      camera.emit();
      camera.emit();
      await until(() => seen.length == 2, what: 'two pictures');
      expect(seen.first.width, 640);
      expect(seen.first.format.group, ImageFormatGroup.bgra8888);
      await controller.stopVideoRecording();
      final after = camera.emit();
      await until(() => after.releases == 1);
      expect(seen, hasLength(2));
    });

    test('a failing callback does not stop the pictures', () async {
      // the failure is reported in the zone the camera was started in
      final uncaught = <Object>[];
      await runZonedGuarded(() async {
        final controller = await start();
        final camera = backend.camera;
        await controller.startVideoRecording(
          onAvailable: (CameraImage image) => throw StateError('app'),
        );
        camera.emit();
        await until(() => uncaught.isNotEmpty, what: 'the failure');
        final next = camera.emit();
        await until(() => next.releases == 1);
        expect(camera.listening, isTrue);
      }, (Object error, StackTrace stack) => uncaught.add(error));
      expect(uncaught, everyElement(isStateError));
      expect(uncaught, hasLength(2));
    });

    test('a second recording at the same time is refused', () async {
      final controller = await start();
      await controller.startVideoRecording();
      await expectLater(
        platform.startVideoCapturing(VideoCaptureOptions(controller.cameraId)),
        throwsPlatform('busy'),
      );
    });

    test('stopping without a recording is refused', () async {
      final controller = await start();
      await expectLater(
        platform.stopVideoRecording(controller.cameraId),
        throwsPlatform('state'),
      );
    });

    test(
      'recording pauses, snapshots work, then resume and stop paused',
      () async {
        final controller = await start(preset: ResolutionPreset.high);
        await controller.startVideoRecording();
        await controller.takePicture();
        await controller.pauseVideoRecording();
        expect(controller.value.isRecordingPaused, isTrue);
        expect(backend.camera.paused, isTrue);
        await controller.takePicture();
        expect(backend.camera.photos, hasLength(2));
        for (final photo in backend.camera.photos) {
          expect(photo['width'], isNull);
          expect(photo['height'], isNull);
        }
        await controller.resumeVideoRecording();
        expect(controller.value.isRecordingPaused, isFalse);
        expect(backend.camera.paused, isFalse);
        await controller.pauseVideoRecording();
        final file = await controller.stopVideoRecording();
        expect(file.path, backend.camera.recordings.single['path']);
        expect(controller.value.isRecordingVideo, isFalse);
        await controller.startVideoRecording();
        expect(controller.value.isRecordingPaused, isFalse);
        await controller.stopVideoRecording();
      },
    );

    test('immediate pause waits for a real video frame', () async {
      final controller = await start();
      final camera = backend.camera..recordingNeedsPictures = true;
      await controller.startVideoRecording();
      final paused = controller.pauseVideoRecording();
      expect(camera.paused, isFalse);
      camera.emit();
      await paused;
      expect(camera.paused, isTrue);
      await controller.stopVideoRecording();
    });

    test(
      'pause timeout leaves the recording running and can be retried',
      () async {
        platform.firstVideoFrameTimeout = const Duration(milliseconds: 50);
        final controller = await start();
        backend.camera.recordingNeedsPictures = true;
        await controller.startVideoRecording();
        await expectLater(
          controller.pauseVideoRecording(),
          throwsCamera('timeout'),
        );
        expect(controller.value.isRecordingPaused, isFalse);
        expect(backend.camera.paused, isFalse);
        backend.camera.emit();
        await controller.pauseVideoRecording();
        expect(backend.camera.paused, isTrue);
        await controller.stopVideoRecording();
      },
    );

    test('stop cancels a pause waiting for its first frame', () async {
      final controller = await start();
      backend.camera.recordingNeedsPictures = true;
      await controller.startVideoRecording();
      final pending = expectLater(
        controller.pauseVideoRecording(),
        throwsCamera('state'),
      );
      final stopping = controller.stopVideoRecording();
      backend.camera.emit();
      await stopping;
      await pending;
      expect(backend.camera.paused, isFalse);
    });

    test('focus points are advertised, forwarded and cleared', () async {
      backend.cameras = const [
        BackendCameraInfo(
          index: 0,
          id: 'af',
          hasAutofocus: true,
          supportsFocusPoint: true,
        ),
      ];
      final controller = await start();
      expect(controller.value.focusPointSupported, isTrue);
      await controller.setFocusPoint(const Offset(.1, .95));
      expect(backend.camera.focusPoint, (.1, .95));
      await controller.setFocusPoint(null);
      expect(backend.camera.focusPoint, isNull);
    });

    test('the camera cannot be changed during a recording', () async {
      final controller = await start();
      await controller.startVideoRecording();
      final cameras = await availableCameras();
      await expectLater(
        controller.setDescription(cameras[1]),
        throwsCamera('unsupported'),
      );
    });

    test('a failure during the recording reaches the controller', () async {
      final controller = await start();
      await controller.startVideoRecording();
      backend.camera.emitError('the recording failed; stop it for details');
      await until(() => controller.value.hasError);
      expect(controller.value.errorDescription, contains('recording failed'));
    });
  });

  group('image stream', () {
    test('refuses recording without orphaning an independent stream', () async {
      final controller = await start();
      final frames = <CameraImage>[];
      await controller.startImageStream(frames.add);
      await expectLater(controller.startVideoRecording(), throwsCamera('busy'));
      expect(controller.value.isStreamingImages, isTrue);
      expect(backend.camera.recordings, isEmpty);
      backend.camera.emit();
      await until(() => frames.isNotEmpty);
      await controller.stopImageStream();
      await controller.startVideoRecording();
      await controller.stopVideoRecording();
      expect(controller.value.isStreamingImages, isFalse);
    });

    test(
      'a previously obtained stream cannot subscribe during recording',
      () async {
        final controller = await start();
        final stream = platform.onStreamedFrameAvailable(controller.cameraId);
        final starting = controller.startVideoRecording();
        expect(() => stream.listen((_) {}), throwsCamera('busy'));
        await starting;
        expect(() => stream.listen((_) {}), throwsCamera('busy'));
        await controller.stopVideoRecording();
        await stream.listen((_) {}).cancel();
      },
    );

    test('a paused listener cannot buffer images or block disposal', () async {
      final controller = await start();
      final ended = Completer<void>();
      final stream = platform.onStreamedFrameAvailable(controller.cameraId);
      final subscription = stream.listen((_) {}, onDone: ended.complete);
      expect(() => subscription.pause(), throwsCamera('InvalidCall'));
      expect(subscription.isPaused, isFalse);
      await controller.dispose().timeout(const Duration(seconds: 2));
      await ended.future.timeout(const Duration(seconds: 2));
    });

    test('delivers BGRA, as an iPhone does', () async {
      final controller = await start(preset: ResolutionPreset.low);
      expect(controller.supportsImageStreaming(), isTrue);
      final images = <CameraImage>[];
      await controller.startImageStream(images.add);
      expect(controller.value.isStreamingImages, isTrue);
      final frame = backend.camera.emit(red: 1, green: 2, blue: 3, alpha: 4);
      await until(() => images.isNotEmpty);

      final image = images.single;
      expect(image.width, 320);
      expect(image.height, 240);
      expect(image.format.group, ImageFormatGroup.bgra8888);
      expect(image.format.raw, 1111970369);
      expect(image.planes, hasLength(1));
      final plane = image.planes.single;
      expect(plane.bytesPerRow, 320 * 4);
      expect(plane.bytesPerPixel, 4);
      expect(plane.width, 320);
      expect(plane.height, 240);
      expect(plane.bytes, hasLength(320 * 240 * 4));
      expect(plane.bytes.sublist(0, 4), [3, 2, 1, 4]);
      expect(plane.bytes.sublist(plane.bytes.length - 4), [3, 2, 1, 4]);
      // a copy: the frame of the camera can be given back
      expect(identical(plane.bytes, frame.pixels), isFalse);
      await until(() => frame.releases == 1);
    });

    test('ends when the app stops it', () async {
      final controller = await start();
      final images = <CameraImage>[];
      await controller.startImageStream(images.add);
      backend.camera.emit();
      await until(() => images.length == 1);
      await controller.stopImageStream();
      backend.camera.emit();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(images, hasLength(1));
      // the live picture goes on
      expect(backend.camera.listening, isTrue);
    });

    test('goes on while the preview is paused', () async {
      final controller = await start();
      final images = <CameraImage>[];
      await controller.startImageStream(images.add);
      await controller.pausePreview();
      backend.camera.emit();
      await until(() => images.isNotEmpty);
    });

    test('asks for no other format than BGRA', () async {
      final cameras = await availableCameras();
      final controller = CameraController(
        cameras[0],
        ResolutionPreset.low,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      controllers.add(controller);
      await controller.initialize();
      final images = <CameraImage>[];
      await controller.startImageStream(images.add);
      backend.camera.emit();
      await until(() => images.isNotEmpty);
      expect(images.single.format.group, ImageFormatGroup.bgra8888);
    });
  });

  group('zoom, exposure and focus', () {
    test('zoom of a Pi camera', () async {
      final controller = await start();
      expect(await controller.getMinZoomLevel(), 1);
      expect(await controller.getMaxZoomLevel(), 4);
      await controller.setZoomLevel(2.5);
      expect(backend.camera.zoom, 2.5);
      await expectLater(
        controller.setZoomLevel(0.5),
        throwsCamera('ZOOM_ERROR'),
      );
      await expectLater(
        controller.setZoomLevel(4.1),
        throwsCamera('ZOOM_ERROR'),
      );
      expect(backend.camera.zoom, 2.5);
    });

    test('a camera without zoom offers 1 only', () async {
      final controller = await start(index: 1);
      expect(await controller.getMaxZoomLevel(), 1);
      await controller.setZoomLevel(1);
      await expectLater(controller.setZoomLevel(2), throwsCamera('ZOOM_ERROR'));
    });

    test('exposure offset in the range of the camera', () async {
      final controller = await start();
      expect(await controller.getMinExposureOffset(), -8);
      expect(await controller.getMaxExposureOffset(), 8);
      expect(await controller.getExposureOffsetStepSize(), 0);
      expect(await controller.setExposureOffset(-1.5), -1.5);
      expect(backend.camera.exposureOffset, -1.5);
      await expectLater(
        controller.setExposureOffset(9),
        throwsCamera('exposureOffsetOutOfBounds'),
      );
    });

    test('a camera without exposure compensation says so', () async {
      final controller = await start(index: 1);
      expect(await controller.getMinExposureOffset(), 0);
      expect(await controller.getMaxExposureOffset(), 0);
      expect(await controller.getExposureOffsetStepSize(), -1);
      expect(await controller.setExposureOffset(0), 0);
      await expectLater(
        platform.setExposureOffset(controller.cameraId, 1),
        throwsPlatform('exposureOffsetOutOfBounds'),
      );
    });

    test(
      'a photo asked for while a recording stops has the size of a photo',
      () async {
        final controller = await start(preset: ResolutionPreset.low);
        await controller.startVideoRecording();
        final stopping = backend.camera.stopping = Completer<void>();
        final video = controller.stopVideoRecording();
        await pumpEventQueue();
        expect(backend.camera.stops, 1);
        final photo = controller.takePicture();
        await pumpEventQueue();
        expect(backend.camera.photos, isEmpty, reason: 'waits for the stop');
        stopping.complete();
        await video;
        await photo;
        expect(backend.camera.photos.single['width'], 320);
        expect(backend.camera.photos.single['height'], 240);
      },
    );

    test(
      'a photo asked for while a recording starts has the size of the video',
      () async {
        final controller = await start(preset: ResolutionPreset.low);
        final starting = backend.camera.starting = Completer<void>();
        final recording = controller.startVideoRecording();
        final photo = controller.takePicture();
        await pumpEventQueue();
        expect(backend.camera.photos, isEmpty, reason: 'waits for the start');
        starting.complete();
        await recording;
        await photo;
        expect(backend.camera.photos.single['width'], isNull);
        expect(backend.camera.photos.single['height'], isNull);
      },
    );

    test('a recording that does not start or stop holds up no photo', () async {
      final controller = await start(preset: ResolutionPreset.low);
      backend.camera.recordingErrors.add(
        PicamException(PicamErrorCode.encoder, 'no encoder'),
      );
      final failedStart = expectLater(
        controller.startVideoRecording(),
        throwsCamera('encoder'),
      );
      await controller.takePicture();
      await failedStart;
      expect(backend.camera.photos.last['width'], 320);

      await controller.startVideoRecording();
      backend.camera.stopError = PicamException(PicamErrorCode.io, 'disk full');
      final failedStop = expectLater(
        controller.stopVideoRecording(),
        throwsCamera('io'),
      );
      await controller.takePicture();
      await failedStop;
      expect(backend.camera.photos.last['width'], 320);
    });

    test('locks the exposure and hands it back', () async {
      final controller = await start();
      await controller.setExposureMode(ExposureMode.locked);
      expect(backend.camera.exposureLocked, isTrue);
      expect(controller.value.exposureMode, ExposureMode.locked);
      await controller.setExposureMode(ExposureMode.auto);
      expect(backend.camera.exposureLocked, isFalse);
    });

    test('a camera whose exposure cannot be locked says so', () async {
      final controller = await start(index: 1);
      backend.camera.exposureLockError = PicamException(
        PicamErrorCode.unsupported,
        'this camera does not report its exposure',
      );
      await expectLater(
        controller.setExposureMode(ExposureMode.locked),
        throwsCamera('unsupported'),
      );
    });

    test('focus mode moves a lens motor only', () async {
      final fixed = await start();
      await fixed.setFocusMode(FocusMode.auto);
      await fixed.setFocusMode(FocusMode.locked);
      expect(backend.camera.continuousFocus, isNull);
      await fixed.dispose();

      backend.cameras = const [
        BackendCameraInfo(index: 0, id: 'af', hasAutofocus: true),
      ];
      final motor = await start();
      await motor.setFocusMode(FocusMode.locked);
      expect(backend.camera.continuousFocus, isFalse);
      await motor.setFocusMode(FocusMode.auto);
      expect(backend.camera.continuousFocus, isTrue);
    });

    test('there is no focus point and no exposure point', () async {
      final controller = await start();
      await controller.setFocusPoint(null);
      await controller.setExposurePoint(null);
      await expectLater(
        controller.setFocusPoint(const Offset(0.5, 0.5)),
        throwsCamera('setFocusPointFailed'),
      );
      await expectLater(
        controller.setExposurePoint(const Offset(0.5, 0.5)),
        throwsCamera('setExposurePointFailed'),
      );
    });

    test('the orientation calls are accepted', () async {
      final controller = await start();
      await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
      await controller.unlockCaptureOrientation();
      await controller.prepareForVideoRecording();
    });
  });

  group('dispose', () {
    test('closes the camera and gives every frame back', () async {
      final controller = await start();
      final camera = backend.camera;
      camera.emit();
      camera.emit();
      // delivered: one is being decoded, the other was left out
      await pumpEventQueue();
      final closing = platform.onCameraClosing(controller.cameraId).first;
      await controller.dispose();
      expect(camera.disposed, isTrue);
      expect(camera.listening, isFalse);
      expect(camera.emitted.every((f) => f.releases == 1), isTrue);
      expect((await closing).cameraId, controller.cameraId);
    });

    test('the picture of the preview is gone afterwards', () async {
      final controller = await start();
      final image = shown(controller);
      await until(() => image.value != null);
      await controller.dispose();
      expect(image.value, isNull);
    });

    test('a call after dispose is refused', () async {
      final controller = await start();
      final id = controller.cameraId;
      await controller.dispose();
      await expectLater(platform.takePicture(id), throwsPlatform('state'));
      // but its preview can still be built; it is empty
      expect(platform.buildPreview(id), isA<SizedBox>());
      // the events of a camera that is gone neither fire nor fail
      await expectLater(
        platform
            .onCameraError(id)
            .first
            .timeout(const Duration(milliseconds: 50)),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('the camera can be opened again', () async {
      final first = await start();
      await first.dispose();
      final second = await start();
      expect(second.value.isInitialized, isTrue);
      expect(backend.opened, hasLength(2));
      expect(second.cameraId, isNot(first.cameraId));
    });

    test('ends a recording that is still running', () async {
      final controller = await start();
      await controller.startVideoRecording();
      final camera = backend.camera;
      await controller.dispose();
      expect(camera.disposed, isTrue);
      expect(camera.recording, isFalse);
    });

    test('an app can change to another camera', () async {
      final controller = await start();
      final first = backend.camera;
      final cameras = await availableCameras();
      await controller.setDescription(cameras[1]);
      expect(first.disposed, isTrue);
      expect(backend.camera.info.index, 1);
      expect(backend.camera.listening, isTrue);
      expect(controller.value.isInitialized, isTrue);
      expect(controller.description, cameras[1]);
    });

    test('the camera can be opened while it is still closing', () async {
      final first = await start();
      final old = backend.camera;
      final closing = old.closing = Completer<void>();
      final closed = first.dispose();
      final next = start();
      await pumpEventQueue();
      expect(backend.opened, hasLength(1), reason: 'waits for the first');
      closing.complete();
      final second = await next;
      expect(old.disposed, isTrue);
      expect(second.value.isInitialized, isTrue);
      expect(backend.opened, hasLength(2));
      await closed;
    });

    test('also when closing the camera before failed', () async {
      final first = await start();
      final closing = backend.camera.closing = Completer<void>();
      final closed = expectLater(first.dispose(), throwsCamera('io'));
      final next = start();
      await pumpEventQueue();
      backend.camera.disposed = true;
      closing.completeError(PicamException(PicamErrorCode.io, 'disk full'));
      expect((await next).value.isInitialized, isTrue);
      await closed;
    });

    test('a camera that is closing does not hold up another one', () async {
      final first = await start();
      final closing = backend.camera.closing = Completer<void>();
      final closed = first.dispose();
      expect((await start(index: 1)).value.isInitialized, isTrue);
      closing.complete();
      await closed;
    });

    test('disposed while it waits for the camera to close', () async {
      final first = await start();
      final closing = backend.camera.closing = Completer<void>();
      final closed = first.dispose();
      final cameras = await availableCameras();
      final id = await platform.createCamera(
        cameras[0],
        ResolutionPreset.medium,
      );
      final waiting = expectLater(
        platform.initializeCamera(id),
        throwsCamera('state'),
      );
      await pumpEventQueue();
      final gone = platform.dispose(id);
      closing.complete();
      await Future.wait([closed, waiting, gone]);
      expect(backend.opened, hasLength(1), reason: 'never opened');
      expect((await start()).value.isInitialized, isTrue);
    });

    test('two cameras at the same time', () async {
      final first = await start(index: 0);
      final second = await start(index: 1, preset: ResolutionPreset.low);
      expect(first.cameraId, isNot(second.cameraId));
      await first.takePicture();
      expect(backend.opened[0].photos, hasLength(1));
      expect(backend.opened[1].photos, isEmpty);
      expect(second.value.previewSize, const Size(320, 240));
    });
  });

  group('settings', () {
    test('the temporary directory by default', () {
      CameraPicam.outputDirectory = null;
      final options = CameraPicam.optionsFrom(const {});
      expect(options.outputDirectory, Directory.systemTemp.path);
      expect(options.microphone, isNull);
      expect(options.rotate180, isFalse);
    });

    test('from the environment', () {
      CameraPicam.outputDirectory = null;
      final options = CameraPicam.optionsFrom(const {
        'CAMERA_PICAM_DIR': '/home/pi/Pictures',
        'CAMERA_PICAM_MICROPHONE': ' plughw:1 ',
        'CAMERA_PICAM_ROTATE': '180',
      });
      expect(options.outputDirectory, '/home/pi/Pictures');
      expect(options.microphone, 'plughw:1');
      expect(options.rotate180, isTrue);
    });

    test('what the app sets comes first', () {
      CameraPicam.outputDirectory = '/data';
      CameraPicam.microphone = 'plughw:2';
      CameraPicam.rotate180 = false;
      final options = CameraPicam.optionsFrom(const {
        'CAMERA_PICAM_DIR': '/home/pi/Pictures',
        'CAMERA_PICAM_MICROPHONE': 'plughw:1',
        'CAMERA_PICAM_ROTATE': '180',
      });
      expect(options.outputDirectory, '/data');
      expect(options.microphone, 'plughw:2');
      expect(options.rotate180, isFalse);
    });

    test('an empty or other value is no setting', () {
      CameraPicam.outputDirectory = null;
      final options = CameraPicam.optionsFrom(const {
        'CAMERA_PICAM_DIR': '',
        'CAMERA_PICAM_MICROPHONE': '  ',
        'CAMERA_PICAM_ROTATE': '90',
      });
      expect(options.outputDirectory, Directory.systemTemp.path);
      expect(options.microphone, isNull);
      expect(options.rotate180, isFalse);
    });
  });

  test('registerWith() puts the plug-in under the camera package', () {
    CameraPicam.registerWith();
    expect(CameraPlatform.instance, isA<CameraPicam>());
    expect(CameraPlatform.instance, isNot(same(platform)));
  });

  group('pixels', () {
    test('red and blue change places', () {
      final rgba = Uint8List.fromList([1, 2, 3, 4, 250, 251, 252, 253]);
      expect(rgbaToBgra(rgba), [3, 2, 1, 4, 252, 251, 250, 253]);
      expect(rgba, [1, 2, 3, 4, 250, 251, 252, 253]);
    });

    test('also in memory that does not start at a word', () {
      final memory = Uint8List.fromList([9, 1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 9]);
      final rgba = Uint8List.sublistView(memory, 1, 9);
      expect(rgba.offsetInBytes, 1);
      expect(rgbaToBgra(rgba), [3, 2, 1, 4, 7, 6, 5, 8]);
    });

    test('half a pixel at the end is left out', () {
      final rgba = Uint8List.fromList([1, 2, 3, 4, 5, 6]);
      expect(rgbaToBgra(rgba), [3, 2, 1, 4]);
    });

    test('the format number spells BGRA', () {
      expect(bgraFormat, 1111970369);
      expect(
        String.fromCharCodes([
          bgraFormat >> 24,
          (bgraFormat >> 16) & 0xFF,
          (bgraFormat >> 8) & 0xFF,
          bgraFormat & 0xFF,
        ]),
        'BGRA',
      );
    });
  });
}
