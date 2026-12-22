// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

// The self test of the example, for a Raspberry Pi without anybody in front
// of it. Like the app it uses the camera package only.
//
//   CAMERA_EXAMPLE_SELFTEST=/tmp/selftest ./flutter-pi --release .
//
// It writes a log line per check ("SELFTEST: ok: ..." or "FAILED: ..."),
// screenshots and the photos and the video into that directory, and ends
// the app with exit code 0 if no check failed.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'main.dart';

/// The mean colour of a picture, 0 to 255 per channel.
class MeanColour {
  const MeanColour(this.red, this.green, this.blue);

  final double red;
  final double green;
  final double blue;

  double get brightness => 0.299 * red + 0.587 * green + 0.114 * blue;

  @override
  String toString() =>
      'R ${red.toStringAsFixed(0)} G ${green.toStringAsFixed(0)} '
      'B ${blue.toStringAsFixed(0)}';
}

/// The mean colour of [bytes] with four bytes per pixel; [redAt] and
/// [blueAt] say where red and blue are in a pixel. Every [step]-th pixel
/// is looked at.
MeanColour meanColour(
  Uint8List bytes, {
  required int redAt,
  required int blueAt,
  int step = 7,
}) {
  var red = 0, green = 0, blue = 0, count = 0;
  for (var i = 0; i + 3 < bytes.length; i += 4 * step) {
    red += bytes[i + redAt];
    green += bytes[i + 1];
    blue += bytes[i + blueAt];
    count++;
  }
  final n = math.max(count, 1);
  return MeanColour(red / n, green / n, blue / n);
}

/// The brightness of a BGRA picture in [columns] x [rows] cells, for the
/// part between the given fractions of its width and height.
List<double> brightnessGrid(
  Uint8List bgra,
  int width,
  int height, {
  double left = 0,
  double top = 0,
  double right = 1,
  double bottom = 1,
  int columns = 16,
  int rows = 12,
}) {
  final grid = List<double>.filled(columns * rows, 0);
  final x0 = left * width, y0 = top * height;
  final cellWidth = (right - left) * width / columns;
  final cellHeight = (bottom - top) * height / rows;
  for (var row = 0; row < rows; row++) {
    for (var column = 0; column < columns; column++) {
      var sum = 0.0;
      // 4 x 4 points per cell
      for (var j = 0; j < 4; j++) {
        for (var i = 0; i < 4; i++) {
          final x = (x0 + (column + (i + 0.5) / 4) * cellWidth).floor();
          final y = (y0 + (row + (j + 0.5) / 4) * cellHeight).floor();
          final int at =
              (y.clamp(0, height - 1) * width + x.clamp(0, width - 1)) * 4;
          sum += 0.114 * bgra[at] + 0.587 * bgra[at + 1] + 0.299 * bgra[at + 2];
        }
      }
      grid[row * columns + column] = sum / 16;
    }
  }
  return grid;
}

/// How alike two grids are: 1 for the same pattern, 0 for none in common.
double correlation(List<double> a, List<double> b) {
  final n = a.length;
  final meanA = a.reduce((x, y) => x + y) / n;
  final meanB = b.reduce((x, y) => x + y) / n;
  var ab = 0.0, aa = 0.0, bb = 0.0;
  for (var i = 0; i < n; i++) {
    final da = a[i] - meanA, db = b[i] - meanB;
    ab += da * db;
    aa += da * da;
    bb += db * db;
  }
  return aa == 0 || bb == 0 ? 0 : ab / math.sqrt(aa * bb);
}

/// How much the cells of a grid differ from each other; a plain wall has
/// almost nothing to compare.
double contrastOf(List<double> grid) {
  final mean = grid.reduce((x, y) => x + y) / grid.length;
  var sum = 0.0;
  for (final value in grid) {
    sum += (value - mean) * (value - mean);
  }
  return math.sqrt(sum / grid.length);
}

/// Read the version 0 movie header written by libpicam. Seek past the
/// extended-size mdat box so even a runaway recording uses constant memory.
double movieSeconds(File file) {
  final input = file.openSync();
  try {
    var end = input.lengthSync();
    var inMovie = false;
    while (input.positionSync() + 8 <= end) {
      final start = input.positionSync();
      final header = ByteData.sublistView(input.readSync(8));
      final type = String.fromCharCodes(header.buffer.asUint8List(4, 4));
      var size = header.getUint32(0);
      if (size == 1 && end - start >= 16) {
        size = ByteData.sublistView(input.readSync(8)).getUint64(0);
      }
      if (size < input.positionSync() - start || size > end - start) break;
      if (!inMovie && type == 'moov') {
        end = start + size;
        inMovie = true;
        continue;
      }
      if (inMovie &&
          type == 'mvhd' &&
          start + size - input.positionSync() >= 20) {
        final data = ByteData.sublistView(input.readSync(20));
        final scale = data.getUint32(12);
        if (data.getUint8(0) != 0 || scale == 0) break;
        return data.getUint32(16) / scale;
      }
      input.setPositionSync(start + size);
    }
    throw const FormatException('Missing or invalid MP4 movie header');
  } finally {
    input.closeSync();
  }
}

class SelfTest {
  SelfTest(this.page, this.directory);

  /// Starts the test after the first frame if `CAMERA_EXAMPLE_SELFTEST`
  /// names a directory.
  static void startIfAsked(CameraPageState page) {
    final directory = Platform.environment['CAMERA_EXAMPLE_SELFTEST'];
    if (directory == null || directory.isEmpty) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final test = SelfTest(page, directory);
      try {
        Directory(directory).createSync(recursive: true);
        await test.run();
      } catch (error, stack) {
        test.failed = true;
        test.log('FAILED: the test stopped: $error\n$stack');
      }
      try {
        await page.close();
      } catch (error) {
        test.check(false, 'closing the camera: $error');
      }
      test.log(test.failed ? 'FAILED' : 'PASSED');
      exit(test.failed ? 1 : 0);
    });
  }

  final CameraPageState page;
  final String directory;
  bool failed = false;
  int _screenshots = 0;

  CameraController get camera => page.controller!;

  void log(String text) => stdout.writeln('SELFTEST: $text');

  void check(bool ok, String what) {
    log('${ok ? 'ok' : 'FAILED'}: $what');
    failed = failed || !ok;
  }

  Future<void> pause(int milliseconds) =>
      Future<void>.delayed(Duration(milliseconds: milliseconds));

  /// The failure [call] ends with, or `null`.
  Future<CameraException?> failureOf(Future<void> Function() call) async {
    try {
      await call();
      return null;
    } on CameraException catch (e) {
      return e;
    }
  }

  // ---- pictures --------------------------------------------------------------

  /// The next picture of the image stream.
  Future<CameraImage> frame() async {
    final next = Completer<CameraImage>();
    await camera.startImageStream((CameraImage image) {
      if (!next.isCompleted) {
        next.complete(image);
      }
    });
    try {
      return await next.future.timeout(const Duration(seconds: 5));
    } finally {
      await camera.stopImageStream();
    }
  }

  /// Pictures per second of the image stream, counted for [seconds].
  Future<double> streamRate({int seconds = 2}) async {
    var count = 0;
    await camera.startImageStream((CameraImage image) => count++);
    await pause(seconds * 1000);
    await camera.stopImageStream();
    return count / seconds;
  }

  /// How long the image stream takes to deliver three pictures, in
  /// milliseconds; null when they do not come. After a photo the live
  /// picture starts again, and a webcam can take two seconds for that.
  Future<int?> picturesAgain({int withinMs = 8000}) async {
    final arrived = Completer<void>();
    var count = 0;
    final watch = Stopwatch()..start();
    await camera.startImageStream((CameraImage image) {
      if (++count == 3) {
        arrived.complete();
      }
    });
    try {
      await arrived.future.timeout(Duration(milliseconds: withinMs));
      return watch.elapsedMilliseconds;
    } on TimeoutException {
      return null;
    } finally {
      await camera.stopImageStream();
    }
  }

  Future<ui.Image> _screenImage() async {
    await WidgetsBinding.instance.endOfFrame;
    final boundary =
        page.screenKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    return boundary.toImage();
  }

  Future<void> screen(String name) async {
    final image = await _screenImage();
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final path = '$directory/screen-${++_screenshots}-$name.png';
      await File(path).writeAsBytes(png!.buffer.asUint8List());
      log('screenshot $path');
    } finally {
      image.dispose();
    }
  }

  Future<(Uint8List, int, int)> _screenPixels() async {
    final image = await _screenImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (data!.buffer.asUint8List(), image.width, image.height);
    } finally {
      image.dispose();
    }
  }

  /// Where the live picture is on the screen.
  Rect previewRect() {
    final box =
        page.previewKey.currentContext!.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// The part of the screen that shows the live picture, as RGBA.
  Future<Uint8List> shownPicture() async {
    final (pixels, width, _) = await _screenPixels();
    final rect = previewRect().deflate(2);
    final left = rect.left.round(), top = rect.top.round();
    final w = rect.width.round(), h = rect.height.round();
    final part = Uint8List(w * h * 4);
    for (var row = 0; row < h; row++) {
      final from = ((top + row) * width + left) * 4;
      part.setRange(row * w * 4, (row + 1) * w * 4, pixels, from);
    }
    return part;
  }

  /// Size of an image file, without decoding it.
  Future<(int, int)> sizeOf(String path) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(
      File(path).readAsBytesSync(),
    );
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final size = (descriptor.width, descriptor.height);
    descriptor.dispose();
    buffer.dispose();
    return size;
  }

  /// The mean colour of an image file, from a small decoded copy.
  Future<MeanColour> colourOf(String path) async {
    final codec = await ui.instantiateImageCodec(
      File(path).readAsBytesSync(),
      targetWidth: 320,
    );
    final image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    codec.dispose();
    return meanColour(data!.buffer.asUint8List(), redAt: 0, blueAt: 2, step: 1);
  }

  // The camera plugin chooses the media directory. Keep all test captures
  // together even when CAMERA_PICAM_DIR is unset or points elsewhere.
  Future<XFile> _capture(Future<XFile> Function() capture) async {
    final result = await capture();
    final source = File(result.path);
    if (await FileSystemEntity.identical(source.parent.path, directory)) {
      return result;
    }
    final target = File('$directory/${result.name}');
    await target.create(exclusive: true);
    try {
      await source.rename(target.path);
    } on FileSystemException {
      // The test directory may live on a different file system.
      await source.copy(target.path);
      await source.delete();
    }
    return XFile(target.path);
  }

  // ---- the test --------------------------------------------------------------

  Future<void> run() async {
    final cameras = page.cameras;
    log('${cameras.length} camera(s)');
    for (final c in cameras) {
      log('  ${c.name}, ${c.lensDirection.name}');
    }
    check(cameras.isNotEmpty, 'availableCameras() finds a camera');
    check(
      page.controller != null,
      'the camera of the app is open${page.message.isEmpty ? '' : ' (${page.message})'}',
    );
    if (page.controller == null) {
      return;
    }
    final index = page.cameraIndex;
    final isPiCamera =
        cameras[index].lensDirection != CameraLensDirection.external;
    log('testing camera ${index + 1}: ${cameras[index].name}');

    await _presets(index, isPiCamera);
    await page.open(index, preset: ResolutionPreset.high);
    check(page.controller != null, 'opens again with the preset high');
    await pause(1500);
    await _livePicture();
    await _colours();
    await _zoom();
    await _exposure(isPiCamera);
    await _pausedPreview();
    await _video();
    await _unsupported();
    await _photoWhileRecordingChanges(index);
    await _reopen(index);
    if (cameras.length > 1) {
      await _otherCamera(index);
    }
  }

  /// Every preset: size of the live picture, its rate, a photo.
  Future<void> _presets(int index, bool isPiCamera) async {
    const expected = <ResolutionPreset, (int, int)>{
      ResolutionPreset.low: (320, 240),
      ResolutionPreset.medium: (640, 480),
      ResolutionPreset.high: (1280, 720),
      ResolutionPreset.veryHigh: (1920, 1080),
      ResolutionPreset.ultraHigh: (1920, 1080),
      ResolutionPreset.max: (1920, 1080),
    };
    for (final MapEntry(key: preset, value: (w, h)) in expected.entries) {
      final watch = Stopwatch()..start();
      await page.open(index, preset: preset);
      final opened = watch.elapsedMilliseconds;
      if (page.controller == null) {
        check(false, '${preset.name}: opens (${page.message})');
        continue;
      }
      final size = camera.value.previewSize!;
      final rate = await streamRate();
      final live = '${size.width.round()}x${size.height.round()}';
      // a webcam delivers the nearest size it has
      check(
        isPiCamera
            ? size.width == w && size.height == h
            : size.width > 0 && size.height > 0,
        '${preset.name}: live picture $live after $opened ms, '
        '${rate.toStringAsFixed(1)} pictures/s in the image stream',
      );
      check(rate >= 5, '${preset.name}: at least 5 pictures per second');
      watch.reset();
      final photo = await _capture(camera.takePicture);
      final took = watch.elapsedMilliseconds;
      final (pw, ph) = await sizeOf(photo.path);
      final bytes = File(photo.path).lengthSync();
      final sizeOk =
          preset == ResolutionPreset.max || preset == ResolutionPreset.ultraHigh
          ? pw >= size.width && ph >= size.height
          : !isPiCamera || (pw == w && ph == h);
      check(
        sizeOk && photo.path.endsWith('.jpg'),
        '${preset.name}: photo ${pw}x$ph, ${bytes ~/ 1024} KB in $took ms '
        '(${photo.path.split('/').last})',
      );
      final again = await picturesAgain();
      final after = again == null ? 0.0 : await streamRate(seconds: 1);
      check(
        after >= 5,
        '${preset.name}: the live picture goes on after it: three pictures '
        'after ${again ?? '-'} ms, then ${after.toStringAsFixed(1)}/s',
      );
    }
  }

  Future<void> _livePicture() async {
    final rect = previewRect();
    final size = camera.value.previewSize!;
    check(
      (rect.width / rect.height - size.width / size.height).abs() < 0.02,
      'CameraPreview has the proportions of the picture: '
      '${rect.width.round()}x${rect.height.round()} on the screen for '
      '${size.width.round()}x${size.height.round()}',
    );
    final first = await shownPicture();
    await screen('live');
    await pause(400);
    final second = await shownPicture();
    var changed = 0;
    for (var i = 0; i < first.length; i += 4) {
      if (first[i] != second[i] || first[i + 1] != second[i + 1]) {
        changed++;
      }
    }
    final mean = meanColour(first, redAt: 0, blueAt: 2);
    check(
      changed > 0 && mean.brightness > 3,
      'the live picture is drawn and moves: $changed of '
      '${first.length ~/ 4} pixels differ after 0.4 s, mean $mean',
    );
  }

  /// Red and blue of the image stream are where BGRA has them: the stream,
  /// the picture on the screen and a photo show the same colours.
  Future<void> _colours() async {
    final image = await frame();
    final plane = image.planes.single;
    check(
      image.format.group == ImageFormatGroup.bgra8888 &&
          plane.bytesPerRow == image.width * 4 &&
          plane.bytes.length == image.width * image.height * 4,
      'image stream: ${image.width}x${image.height} ${image.format.group.name}, '
      '${plane.bytes.length} bytes in one plane',
    );
    final stream = meanColour(plane.bytes, redAt: 2, blueAt: 0);
    final shown = meanColour(await shownPicture(), redAt: 0, blueAt: 2);
    final photo = await colourOf((await _capture(camera.takePicture)).path);
    // the next checks need the live picture back
    await picturesAgain();
    log('colours: stream $stream, screen $shown, photo $photo');
    final apart = (shown.red - shown.blue).abs();
    if (apart < 6) {
      log(
        'note: red and blue of this scene are too close to tell them '
        'apart (${apart.toStringAsFixed(1)}); not checked',
      );
      return;
    }
    double off(MeanColour a, MeanColour b) =>
        (a.red - b.red).abs() + (a.blue - b.blue).abs();
    final swapped = MeanColour(stream.blue, stream.green, stream.red);
    check(
      off(stream, shown) < off(swapped, shown) &&
          off(stream, photo) < off(swapped, photo),
      'red and blue of the image stream match the screen and the photo',
    );
  }

  /// At zoom 2 the picture shows the middle of the picture at zoom 1.
  Future<void> _zoom() async {
    final max = await camera.getMaxZoomLevel();
    final min = await camera.getMinZoomLevel();
    log('zoom from $min to $max');
    final tooFar = await failureOf(() => camera.setZoomLevel(max + 1));
    check(tooFar != null, 'a zoom above the maximum is refused');
    if (max < 2) {
      log('note: this camera has no zoom; not checked');
      return;
    }
    final wide = await frame();
    final wideBytes = wide.planes.single.bytes;
    await page.setZoom(2);
    await pause(700);
    final near = await frame();
    final nearGrid = brightnessGrid(
      near.planes.single.bytes,
      near.width,
      near.height,
    );
    final middle = brightnessGrid(
      wideBytes,
      wide.width,
      wide.height,
      left: 0.25,
      top: 0.25,
      right: 0.75,
      bottom: 0.75,
    );
    final whole = brightnessGrid(wideBytes, wide.width, wide.height);
    final withMiddle = correlation(nearGrid, middle);
    final withWhole = correlation(nearGrid, whole);
    await screen('zoom2');
    await page.setZoom(max);
    await pause(400);
    final atMax = await frame();
    check(atMax.width == wide.width, 'zoom $max is accepted');
    await page.setZoom(1);
    await pause(700);
    if (contrastOf(middle) < 4) {
      log(
        'note: the middle of this scene is too plain to compare '
        '(contrast ${contrastOf(middle).toStringAsFixed(1)}); zoom not checked',
      );
      return;
    }
    check(
      withMiddle > 0.7 && withMiddle > withWhole,
      'zoom 2 shows the middle of the picture: likeness '
      '${withMiddle.toStringAsFixed(2)} with the middle, '
      '${withWhole.toStringAsFixed(2)} with the whole',
    );
  }

  Future<void> _exposure(bool isPiCamera) async {
    final min = await camera.getMinExposureOffset();
    final max = await camera.getMaxExposureOffset();
    final step = await camera.getExposureOffsetStepSize();
    final auto = await failureOf(
      () => camera.setExposureMode(ExposureMode.auto),
    );
    check(
      auto == null,
      'automatic exposure is accepted'
      '${auto == null ? '' : ': ${auto.code}: ${auto.description}'}',
    );
    log('exposure offset from $min to $max, step $step');
    if (max <= min) {
      check(step < 0, 'no exposure offset: the step size says so');
      final locked = await failureOf(
        () => camera.setExposureMode(ExposureMode.locked),
      );
      log(
        'exposure lock: ${locked == null ? 'accepted' : '${locked.code}: ${locked.description}'}',
      );
      if (locked == null) {
        await camera.setExposureMode(ExposureMode.auto);
      }
      return;
    }
    Future<double> brightness() async {
      await pause(1500);
      final image = await frame();
      return meanColour(
        image.planes.single.bytes,
        redAt: 2,
        blueAt: 0,
      ).brightness;
    }

    // In dim light the camera already exposes as long as the frame rate
    // allows: a positive offset and a small negative one change nothing
    // then. A large negative one must darken the picture in any light, and
    // no step may go the wrong way.
    final values = <double>[];
    for (final offset in <double>[-4, -2, -1, 0, 2]) {
      await page.setExposure(offset.clamp(min, max));
      values.add(await brightness());
    }
    await page.setExposure(0);
    var ordered = true;
    for (var i = 1; i < values.length; i++) {
      ordered = ordered && values[i] > values[i - 1] - 3;
    }
    check(
      ordered && values[0] < values[3] - 5,
      'exposure offset -4 / -2 / -1 / 0 / +2: brightness '
      '${values.map((v) => v.toStringAsFixed(0)).join(' / ')}',
    );
    if (values[4] < values[3] + 3 || values[2] > values[3] - 3) {
      log(
        'note: not every step changed the picture; in dim light the camera '
        'is at its longest exposure',
      );
    }

    final settled = await brightness();
    final refused = await failureOf(
      () => camera.setExposureMode(ExposureMode.locked),
    );
    if (refused != null && !isPiCamera) {
      // a webcam does not say how it exposes
      log('note: exposure lock refused: ${refused.description}');
      return;
    }
    check(
      refused == null && camera.value.exposureMode == ExposureMode.locked,
      'the exposure can be locked${refused == null ? '' : ': ${refused.description}'}',
    );
    await camera.setExposureMode(ExposureMode.auto);
    final back = await brightness();
    check(
      (back - settled).abs() < 25,
      'and handed back to the camera: brightness '
      '${settled.toStringAsFixed(0)} before, ${back.toStringAsFixed(0)} after',
    );
  }

  Future<void> _pausedPreview() async {
    await camera.pausePreview();
    await pause(300);
    final first = await shownPicture();
    await pause(500);
    final second = await shownPicture();
    var same = true;
    for (var i = 0; i < first.length && same; i++) {
      same = first[i] == second[i];
    }
    check(same, 'a paused preview keeps its picture');
    final rate = await streamRate(seconds: 1);
    check(rate >= 5, 'the image stream goes on meanwhile');
    await camera.resumePreview();
    await pause(500);
    final third = await shownPicture();
    var changed = false;
    for (var i = 0; i < first.length && !changed; i++) {
      changed = first[i] != third[i];
    }
    check(changed, 'and moves again after resumePreview()');
  }

  Future<void> _video() async {
    var pictures = 0;
    final watch = Stopwatch()..start();
    await camera.startVideoRecording(
      onAvailable: (CameraImage image) => pictures++,
    );
    final started = watch.elapsedMilliseconds;
    check(camera.value.isRecordingVideo, 'a recording starts ($started ms)');
    final active = Stopwatch()..start();
    void timing(String step) {
      log(
        'video $step at ${watch.elapsedMilliseconds} ms, $pictures callbacks',
      );
    }

    await pause(2500);
    timing('first interval');
    final photo = await _capture(camera.takePicture);
    timing('snapshot');
    final size = camera.value.previewSize!;
    final dimensions = (size.width.round(), size.height.round());
    check(
      await sizeOf(photo.path) == dimensions && !camera.value.isTakingPicture,
      'snapshot at video resolution $dimensions while recording',
    );
    await camera.pauseVideoRecording();
    active.stop();
    timing('paused');
    final before = pictures;
    await pause(1000);
    final pausedPhoto = await _capture(camera.takePicture);
    check(
      camera.value.isRecordingPaused &&
          pictures > before &&
          await sizeOf(pausedPhoto.path) == dimensions,
      'preview, image callback and snapshot while paused',
    );
    timing('paused snapshot');
    await camera.resumeVideoRecording();
    active.start();
    timing('resumed');
    check(
      !camera.value.isRecordingPaused && camera.value.isRecordingVideo,
      'recording resumes',
    );
    await pause(2500);
    timing('second interval');
    active.stop();
    watch.reset();
    final video = await _capture(camera.stopVideoRecording);
    final bytes = File(video.path).existsSync()
        ? File(video.path).lengthSync()
        : 0;
    check(
      bytes > 50000 && video.path.endsWith('.mp4'),
      'the video is written: ${video.path.split('/').last}, '
      '${bytes ~/ 1024} KB, finished in ${watch.elapsedMilliseconds} ms',
    );
    check(
      pictures >= 25,
      '$pictures pictures went to the callback during the recording',
    );
    final seconds = movieSeconds(File(video.path));
    final elapsed = active.elapsedMilliseconds / 1000;
    // Allow webcam warmup and the in-recording snapshot, but catch stalls
    // even if the file duration agrees with an excessively long wall time.
    check(
      seconds >= 2 &&
          seconds <= 10 &&
          elapsed <= 10 &&
          (seconds - elapsed).abs() <= 3,
      'MP4 ${seconds.toStringAsFixed(2)} s, active ${elapsed.toStringAsFixed(2)} s',
    );
    // Keep GPU readback and PNG encoding outside the timed recording.
    await screen('after-recording');
    final after = await streamRate(seconds: 1);
    check(after >= 5, 'the live picture goes on after the recording');
    final next = await failureOf(() async => _capture(camera.takePicture));
    check(next == null, 'a photo after the recording');
    await picturesAgain();
    log('video file: ${video.path}');
  }

  Future<void> _unsupported() async {
    await camera.setFlashMode(FlashMode.off);
    final flash = await failureOf(() => camera.setFlashMode(FlashMode.torch));
    final point = await failureOf(
      () => camera.setFocusPoint(const Offset(0.5, 0.5)),
    );
    check(flash != null, 'unsupported flash mode is refused');
    check(
      camera.value.focusPointSupported
          ? point == null
          : point?.code == 'setFocusPointFailed',
      'focus point agrees with the advertised capability',
    );
    await camera.setFocusPoint(null);
    await camera.startVideoRecording();
    final stopping = Stopwatch()..start();
    await camera.pauseVideoRecording();
    check(
      camera.value.isRecordingPaused,
      'immediate pause waits for encoded video',
    );
    final short = await _capture(camera.stopVideoRecording);
    stopping.stop();
    final bytes = File(short.path).lengthSync();
    check(
      bytes > 1000 && !camera.value.isRecordingVideo,
      'a recording stopped while paused is still a video: '
      '${short.path.split('/').last}, ${bytes ~/ 1024} KB, the stop took '
      '${stopping.elapsedMilliseconds} ms',
    );
    await camera.setFocusMode(FocusMode.auto);
    await camera.lockCaptureOrientation();
    await camera.unlockCaptureOrientation();
    check(
      !camera.value.hasError,
      'the controller reports no error${camera.value.hasError ? ': ${camera.value.errorDescription}' : ''}',
    );
  }

  /// Photos asked for while a recording is about to start or to stop.
  Future<void> _photoWhileRecordingChanges(int index) async {
    // A webcam makes the video smaller than the photo this preset asks for.
    for (final preset in [ResolutionPreset.low, ResolutionPreset.veryHigh]) {
      await page.open(index, preset: preset);
      final name = preset.name;
      if (page.controller == null) {
        check(false, '$name: opens (${page.message})');
        continue;
      }
      final usual = await sizeOf((await _capture(camera.takePicture)).path);
      XFile? photo;
      final starting = camera.startVideoRecording();
      await pause(1);
      final atStart = await failureOf(
        () async => photo = await _capture(camera.takePicture),
      );
      await starting;
      check(
        atStart == null,
        '$name: a photo while a recording starts'
        '${atStart == null ? ' ${await sizeOf(photo!.path)}' : ': ${atStart.code}: ${atStart.description}'}',
      );
      await pause(2500);
      final stopping = camera.stopVideoRecording();
      await pause(1);
      final atStop = await failureOf(
        () async => photo = await _capture(camera.takePicture),
      );
      await _capture(() => stopping);
      final size = atStop == null ? await sizeOf(photo!.path) : null;
      check(
        size == usual,
        '$name: a photo while a recording stops has the usual size $usual: '
        '${size ?? '${atStop!.code}: ${atStop.description}'}',
      );
    }
    await page.open(index, preset: ResolutionPreset.high);
  }

  Future<void> _reopen(int index) async {
    final watch = Stopwatch()..start();
    for (var i = 0; i < 3; i++) {
      await page.open(index);
      if (page.controller == null) {
        break;
      }
    }
    check(
      page.controller != null,
      'closed and opened three times in ${watch.elapsedMilliseconds} ms',
    );
    if (page.controller != null) {
      final rate = await streamRate(seconds: 1);
      check(rate >= 5, 'and delivers pictures: ${rate.toStringAsFixed(1)}/s');
    }
    // An app that leaves a page cannot wait for the camera to close.
    final closing = page.close();
    await page.open(index);
    await closing;
    check(
      page.controller != null,
      'opened again while it was still closing'
      '${page.controller == null ? ': ${page.message}' : ''}',
    );
    if (page.controller == null) {
      await page.open(index);
    }
  }

  Future<void> _otherCamera(int index) async {
    final other = (index + 1) % page.cameras.length;
    var count = 0;
    void receive(CameraImage image) => count++;
    await camera.startImageStream(receive);
    await camera.switchCamera(page.cameras[other], onAvailable: receive);
    count = 0;
    await pause(1000);
    check(
      count > 0 && camera.value.isStreamingImages,
      'the image stream resumes on the new camera',
    );
    await camera.stopImageStream();
    final size = camera.value.previewSize!;
    final rate = await streamRate(seconds: 1);
    check(
      camera.value.isInitialized && rate >= 5,
      'setDescription() changes to camera ${other + 1}: '
      '${size.width.round()}x${size.height.round()}, '
      '${rate.toStringAsFixed(1)} pictures/s',
    );
    await screen('other-camera');
    await camera.setDescription(page.cameras[index]);
    check(camera.value.isInitialized, 'and back');
  }
}
