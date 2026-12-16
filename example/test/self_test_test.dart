// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

// Runs the app and its self test with a simulated camera. This checks the
// app, the test and the way through the camera package and camera_picam,
// not a real camera: that is what the self test is for on a Raspberry Pi.

import 'dart:io';

import 'package:camera_picam/camera_picam.dart';
import 'package:camera_picam_example/main.dart';
import 'package:camera_picam_example/self_test.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'simulated_camera.dart';

void main() {
  // real time and real frames, as on a device
  final binding = LiveTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('the self test passes with a simulated camera', (
    WidgetTester tester,
  ) async {
    // CAMERA_EXAMPLE_TEST_DIR keeps the screenshots and photos to look at
    final keep = Platform.environment['CAMERA_EXAMPLE_TEST_DIR'];
    final directory = keep == null
        ? Directory.systemTemp.createTempSync('camera_example')
        : (Directory(keep)..createSync(recursive: true));
    final backend = SimulatedBackend();
    CameraPlatform.instance = CameraPicam.withBackend(backend);
    final output = Directory.systemTemp.createTempSync('camera_output');
    addTearDown(() {
      CameraPicam.outputDirectory = null;
      if (output.existsSync()) output.deleteSync(recursive: true);
    });
    CameraPicam.outputDirectory = output.path;
    // flutter-pi runs as Linux; as Android, CameraPreview turns the picture
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;

    await tester.pumpWidget(const CameraApp());
    final page = tester.state<CameraPageState>(find.byType(CameraPage));
    final watch = Stopwatch()..start();
    while (page.controller == null && watch.elapsed.inSeconds < 20) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(page.controller, isNotNull, reason: page.message);

    await tester.pump();
    final rect = tester.getRect(find.byKey(page.previewKey));
    await tester.tapAt(
      rect.topLeft + Offset(rect.width * .25, rect.height * .75),
    );
    await tester.pump();
    expect(backend.camera.focusPoint?.$1, closeTo(.25, .001));
    expect(backend.camera.focusPoint?.$2, closeTo(.75, .001));
    await tester.longPressAt(rect.center);
    await tester.pump();
    expect(backend.camera.focusPoint, isNull);

    final test = SelfTest(page, directory.path);
    await test.run();
    expect(test.failed, isFalse, reason: 'see the SELFTEST lines above');

    expect(output.listSync(), isEmpty);
    expect(
      directory.listSync().where((e) => e.path.endsWith('.mp4')),
      isNotEmpty,
    );

    // Repeated taps while opening must only switch once.
    final previous = page.cameraIndex;
    await Future.wait([page.nextCamera(), page.nextCamera()]);
    expect(page.cameraIndex, isNot(previous));
    expect(page.controller, isNotNull);

    // Simulate a failed write on stop, then try another recording.
    final original = page.controller;
    await page.toggleRecording();
    expect(page.isRecording, isTrue);
    await tester.pump();
    await tester.tap(find.text('Pause'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(page.controller!.value.isRecordingPaused, isTrue);
    await tester.tap(find.text('Resume'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(page.controller!.value.isRecordingPaused, isFalse);
    output.deleteSync();
    await page.toggleRecording();
    expect(page.message, startsWith('io'));
    expect(page.isRecording, isFalse);
    expect(page.controller, isNotNull);
    expect(page.controller, isNot(same(original)));
    output.createSync();
    await page.toggleRecording();
    expect(page.isRecording, isTrue);
    await page.toggleRecording();
    expect(page.isRecording, isFalse);
    expect(File(page.lastFile!).existsSync(), isTrue);
    await tester.pump();

    // and the buttons of the app
    await tester.tap(find.text('Photo'));
    final before = page.lastPhoto;
    while (page.lastPhoto == before && watch.elapsed.inMinutes < 4) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(page.lastPhoto, isNot(before));
    expect(find.text(page.lastPhoto!.split('/').last), findsOneWidget);

    await page.controller!.dispose();
    debugDefaultTargetPlatformOverride = null;
    if (keep == null) {
      directory.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
