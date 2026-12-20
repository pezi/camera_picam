// Copyright (c) 2026, the camera_picam authors. All rights reserved. Use of this
// source code is governed by a BSD-style license that can be found in the
// LICENSE file.

import 'dart:io';

import 'package:flutterpi_gstreamer_video_player/flutterpi_gstreamer_video_player.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

final pi4Playback =
    Platform.isLinux &&
    Platform.environment['CAMERA_EXAMPLE_PLAYBACK'] == 'pi4';

void registerPlayback() => FlutterpiVideoPlayer.registerWith();

// Raspberry Pi 4, GStreamer 1.26. The decoder must export DMA buffers in a
// format flutter-pi can import. Only the MP4 video track is connected.
FlutterpiVideoPlayerController pi4Player(String path) {
  final location = path.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
  return FlutterpiVideoPlayerController.withGstreamerPipeline(
    'filesrc location="$location" ! qtdemux ! h264parse ! '
    'v4l2h264dec capture-io-mode=dmabuf ! video/x-raw,format=I420 ! '
    'appsink name=sink sync=true',
  );
}

class PlaybackDialog extends StatefulWidget {
  const PlaybackDialog({super.key, required this.path});

  final String path;

  @override
  State<PlaybackDialog> createState() => _PlaybackDialogState();
}

class _PlaybackDialogState extends State<PlaybackDialog> {
  late final VideoPlayerController _player;
  String? _error;

  @override
  void initState() {
    super.initState();
    _player = pi4Player(widget.path);
    _play();
  }

  Future<void> _play() async {
    try {
      await _player.initialize().timeout(const Duration(seconds: 10));
      if (!mounted) return;
      await _player.setLooping(true);
      if (mounted) await _player.play();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.black,
    child: Stack(
      children: [
        Center(
          child: ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: _player,
            builder: (context, value, _) {
              final error = _error ?? value.errorDescription;
              if (error != null) {
                return Text('Playback failed: $error');
              }
              if (!value.isInitialized) {
                return const CircularProgressIndicator();
              }
              return AspectRatio(
                aspectRatio: value.aspectRatio,
                child: VideoPlayer(_player),
              );
            },
          ),
        ),
        const Positioned(top: 8, right: 8, child: CloseButton()),
      ],
    ),
  );
}
