// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

// A camera app for flutter-pi that uses the camera package for capture:
// live picture, photo, video, zoom and exposure. The same code runs on a
// phone. On a Raspberry Pi the package camera_picam connects it to the
// camera; it is named in pubspec.yaml and nowhere in this code.
//
//   CAMERA_EXAMPLE_PLAYBACK=pi4     enables silent MP4 playback on a Pi 4
//   CAMERA_EXAMPLE_CAMERA=1          starts with the second camera
//   CAMERA_EXAMPLE_SELFTEST=/tmp/t   runs the self test, see self_test.dart

import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import 'playback.dart';
import 'self_test.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (pi4Playback) registerPlayback();
  runApp(const CameraApp());
}

class CameraApp extends StatelessWidget {
  const CameraApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'camera on flutter-pi',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.teal,
        brightness: Brightness.dark,
      ),
      home: const CameraPage(),
    );
  }
}

class CameraPage extends StatefulWidget {
  const CameraPage({super.key});

  @override
  State<CameraPage> createState() => CameraPageState();
}

class CameraPageState extends State<CameraPage> {
  /// Around the whole screen and around the live picture, for the self test.
  final GlobalKey screenKey = GlobalKey();
  final GlobalKey previewKey = GlobalKey();

  List<CameraDescription> cameras = <CameraDescription>[];
  CameraController? controller;
  int cameraIndex = 0;
  ResolutionPreset preset = ResolutionPreset.high;

  /// What the app is doing or what went wrong; empty when all is well.
  String message = 'Looking for cameras';
  String? lastFile;
  String? lastPhoto;
  String? lastVideo;

  double zoom = 1;
  double maxZoom = 1;
  double exposure = 0;
  double minExposure = 0;
  double maxExposure = 0;

  Stopwatch? _recordingTimer;
  Timer? _ticker;
  bool _opening = false;
  bool _recordingChange = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    controller?.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      cameras = await availableCameras();
    } on CameraException catch (e) {
      _say('${e.code}: ${e.description}');
      if (mounted) SelfTest.startIfAsked(this);
      return;
    }
    if (cameras.isEmpty) {
      _say('No camera found');
      if (mounted) SelfTest.startIfAsked(this);
      return;
    }
    if (!mounted) return;
    final wanted =
        int.tryParse(Platform.environment['CAMERA_EXAMPLE_CAMERA'] ?? '') ?? 0;
    await open(wanted.clamp(0, cameras.length - 1));
    if (mounted) {
      SelfTest.startIfAsked(this);
    }
  }

  void _say(String text) {
    if (mounted) {
      setState(() => message = text);
    }
  }

  /// Closes the camera in use and opens the one with [index].
  Future<void> open(int index, {ResolutionPreset? preset}) async {
    if (_opening || _recordingChange || !mounted) return;
    setState(() => _opening = true);
    try {
      await _open(index, preset: preset);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _open(int index, {ResolutionPreset? preset}) async {
    final previous = controller;
    setState(() {
      controller = null;
      message = 'Starting the camera';
    });
    try {
      await previous?.dispose();
    } on CameraException catch (e) {
      _say('${e.code}: ${e.description}');
      return;
    }
    if (!mounted) return;
    this.preset = preset ?? this.preset;
    final next = CameraController(cameras[index], this.preset);
    try {
      await next.initialize();
      maxZoom = await next.getMaxZoomLevel();
      minExposure = await next.getMinExposureOffset();
      maxExposure = await next.getMaxExposureOffset();
    } on CameraException catch (e) {
      await next.dispose();
      _say('${e.code}: ${e.description}');
      return;
    }
    if (!mounted) {
      await next.dispose();
      return;
    }
    setState(() {
      controller = next;
      cameraIndex = index;
      zoom = 1;
      exposure = 0;
      message = '';
    });
  }

  /// Takes the live picture off the screen, then closes the camera. In
  /// this order: a CameraPreview must not be built for a controller that
  /// was disposed.
  Future<void> close() async {
    final camera = controller;
    setState(() {
      controller = null;
      message = 'Camera closed';
    });
    await camera?.dispose();
  }

  /// Runs a camera call and shows its failure instead of crashing.
  Future<void> _try(Future<void> Function(CameraController camera) call) async {
    final camera = controller;
    if (camera == null) {
      return;
    }
    try {
      await call(camera);
      if (camera == controller) _say('');
    } on CameraException catch (e) {
      _say('${e.code}: ${e.description}');
    }
  }

  Future<void> takePhoto() => _try((camera) async {
    final photo = await camera.takePicture();
    if (!mounted || controller != camera) return;
    setState(() {
      lastPhoto = photo.path;
      lastFile = photo.path;
    });
  });

  bool get isRecording => controller?.value.isRecordingVideo ?? false;

  void _focusAt(TapUpDetails details) {
    final size = previewKey.currentContext?.size;
    if (size == null || size.isEmpty) return;
    final p = details.localPosition;
    final point = Offset(
      (p.dx / size.width).clamp(0, 1),
      (p.dy / size.height).clamp(0, 1),
    );
    _try((camera) => camera.setFocusPoint(point));
  }

  Future<void> togglePause() async {
    if (!isRecording || _opening || _recordingChange) return;
    setState(() => _recordingChange = true);
    try {
      await _try((camera) async {
        if (camera.value.isRecordingPaused) {
          await camera.resumeVideoRecording();
          _recordingTimer?.start();
        } else {
          await camera.pauseVideoRecording();
          _recordingTimer?.stop();
        }
      });
    } finally {
      if (mounted) setState(() => _recordingChange = false);
    }
  }

  Future<void> toggleRecording() async {
    final camera = controller;
    if (camera == null || _opening || _recordingChange) return;
    final stopping = camera.value.isRecordingVideo;
    setState(() => _recordingChange = true);
    try {
      if (stopping) {
        final video = await camera.stopVideoRecording();
        if (mounted) lastFile = lastVideo = video.path;
      } else {
        await camera.startVideoRecording();
        if (!mounted || camera != controller) return;
        _ticker = Timer.periodic(
          const Duration(seconds: 1),
          (_) => setState(() {}),
        );
        _recordingTimer = Stopwatch()..start();
      }
      _say('');
    } on CameraException catch (e) {
      // camera 0.12.2 keeps isRecordingVideo set after a failed stop.
      // Reopen the device so the user can start another recording.
      if (stopping && mounted && camera == controller) {
        await _open(cameraIndex);
      }
      _say('${e.code}: ${e.description}');
    } finally {
      if (stopping) {
        _ticker?.cancel();
        _ticker = null;
        _recordingTimer = null;
      }
      if (mounted) setState(() => _recordingChange = false);
    }
  }

  Future<void> setZoom(double value) => _try((camera) async {
    await camera.setZoomLevel(value);
    if (mounted && camera == controller) setState(() => zoom = value);
  });

  Future<void> setExposure(double value) => _try((camera) async {
    await camera.setExposureOffset(value);
    if (mounted && camera == controller) setState(() => exposure = value);
  });

  Future<void> nextCamera() => open((cameraIndex + 1) % cameras.length);

  @override
  Widget build(BuildContext context) {
    final camera = controller;
    return RepaintBoundary(
      key: screenKey,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Row(
          children: <Widget>[
            Expanded(
              child: Center(
                child: camera == null
                    ? Text(message, textAlign: TextAlign.center)
                    : KeyedSubtree(
                        key: previewKey,
                        child: GestureDetector(
                          onTapUp: camera.value.focusPointSupported
                              ? _focusAt
                              : null,
                          onLongPress: !camera.value.focusPointSupported
                              ? null
                              : () => _try((c) => c.setFocusPoint(null)),
                          child: CameraPreview(camera),
                        ),
                      ),
              ),
            ),
            SizedBox(width: 250, child: _panel(camera)),
          ],
        ),
      ),
    );
  }

  Widget _panel(CameraController? camera) {
    final timer = _recordingTimer;
    final paused = camera?.value.isRecordingPaused ?? false;
    final busy = _opening || _recordingChange;
    final size = camera?.value.previewSize;
    return ColoredBox(
      color: const Color(0xFF16201F),
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: <Widget>[
          Text(
            cameras.isEmpty
                ? 'No camera'
                : 'Camera ${cameraIndex + 1} of ${cameras.length}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (camera != null)
            Text(
              '${camera.description.name.split(' (').first}\n'
              '${size == null ? '' : '${size.width.round()} x ${size.height.round()}'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: camera == null || busy ? null : takePhoto,
            icon: const Icon(Icons.photo_camera),
            label: const Text('Photo'),
          ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: camera == null || busy ? null : toggleRecording,
            icon: Icon(isRecording ? Icons.stop : Icons.videocam),
            label: Text(
              timer == null ? 'Video' : 'Stop  ${timer.elapsed.inSeconds} s',
            ),
          ),
          const SizedBox(height: 8),
          if (pi4Playback && lastVideo != null && !isRecording) ...[
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () => showDialog<void>(
                      context: context,
                      builder: (_) => PlaybackDialog(path: lastVideo!),
                    ),
              icon: const Icon(Icons.play_arrow),
              label: const Text('Play last video'),
            ),
            const SizedBox(height: 8),
          ],
          if (isRecording) ...[
            OutlinedButton.icon(
              onPressed: busy ? null : togglePause,
              icon: Icon(paused ? Icons.play_arrow : Icons.pause),
              label: Text(paused ? 'Resume' : 'Pause'),
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            onPressed: cameras.length < 2 || busy || isRecording
                ? null
                : nextCamera,
            icon: const Icon(Icons.cameraswitch),
            label: const Text('Next camera'),
          ),
          const SizedBox(height: 12),
          DropdownButton<ResolutionPreset>(
            value: preset,
            isExpanded: true,
            onChanged: camera == null || busy || isRecording
                ? null
                : (ResolutionPreset? value) => open(cameraIndex, preset: value),
            items: <DropdownMenuItem<ResolutionPreset>>[
              for (final value in ResolutionPreset.values)
                DropdownMenuItem<ResolutionPreset>(
                  value: value,
                  child: Text(value.name),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text('Zoom  ${zoom.toStringAsFixed(1)}x'),
          Slider(
            value: zoom.clamp(1, maxZoom),
            min: 1,
            max: maxZoom > 1 ? maxZoom : 2,
            onChanged: camera == null || maxZoom <= 1 ? null : setZoom,
          ),
          Text('Exposure  ${exposure.toStringAsFixed(1)} EV'),
          Slider(
            value: exposure.clamp(minExposure, maxExposure),
            min: minExposure < maxExposure ? minExposure : -1,
            max: minExposure < maxExposure ? maxExposure : 1,
            onChanged: camera == null || minExposure >= maxExposure
                ? null
                : setExposure,
          ),
          if (camera != null && message.isNotEmpty)
            Text(
              message,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (lastFile != null)
            Text(
              lastFile!.split('/').last,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (lastPhoto != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Image.file(
                File(lastPhoto!),
                key: ValueKey<String>(lastPhoto!),
                cacheWidth: 250,
              ),
            ),
        ],
      ),
    );
  }
}

/// camera 0.12.2 disposes the old session during setDescription but retains
/// the streaming flag. Only the app has the callback to attach to the new one.
extension CameraSwitch on CameraController {
  Future<void> switchCamera(
    CameraDescription target, {
    void Function(CameraImage image)? onAvailable,
  }) async {
    final streaming = value.isStreamingImages && !value.isRecordingVideo;
    if (streaming) await stopImageStream();
    await setDescription(target);
    if (streaming && onAvailable != null) await startImageStream(onAvailable);
  }
}
