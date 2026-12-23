## 0.3.2

* Documented how to build and run a Linux desktop app on Raspberry Pi
  with the Flutter Snap, alongside the existing flutter-pi instructions.
* Added desktop self-test instructions and Pi 4 measurements. All 62 checks
  passed with a Camera Module 2 (IMX219), Flutter Snap 3.50.4 and
  dart_picam 0.5.2. The desktop preview uses CPU-converted RGBA frames.

This release updates documentation and package metadata only.

## 0.3.1

* Fixed `busy` when a camera is opened again while the previous controller is
  still closing, e.g. after leaving a page whose `State.dispose()` cannot wait.
* Fixed the size of a photo taken while a recording stops, which had the full
  size of the sensor, and `busy` for one taken while a recording starts. Such
  a photo now waits until the recording has started or stopped.
* `setExposureMode(ExposureMode.auto)` no longer fails with `unsupported` on
  webcams without exposure controls.
* When a camera refuses to lock its gain, the exposure time goes back to
  automatic instead of staying locked.
* The self-test of the example checks these cases on the device, except for
  the refused gain.

Tested with dart_picam 0.5.1 on a Pi 4 with an IMX219 and three USB webcams,
a Pi 3 B+ with an IMX219 and a Zero 2 W with an OV5647, using a virtual
display. The checks for these fixes passed with all six cameras. One webcam
stayed at 4 to 5 pictures per second at 1280x720, before and after the
change, which is at the limit of 5 that the self-test asks for.

## 0.3.0

* Use a GPU texture automatically for `CameraPreview` on compatible
  flutter-pi builds with dart_picam 0.5.0. Existing apps keep their
  `camera` code. With dart_picam 0.4.x the plugin uses CPU preview.
* Preserve the camera aspect ratio, support preview pause and resume,
  and deliver BGRA frames for image streams and recording callbacks.
* Fall back to CPU preview on GPU errors and retry after 2, 4 and 8 seconds.
* Check MP4 duration against active recording time in the example self-test.
  Save the screenshot after stopping so screen capture cannot extend the video.

For GPU preview, install `libegl-dev libgles-dev libdrm-dev` and rebuild
`libpicam.so` from dart_picam 0.5.0. The native ABI remains at version 3.
Tested on a Pi 4, Pi 3 B+ and Zero 2 W using a virtual display.

## 0.2.1

* Correct the README to explain how flutter-pi supports `video_player`
  through GStreamer and how to register the playback adapter.
* Add **Play last video** to the example. Set `CAMERA_EXAMPLE_PLAYBACK=pi4`
  to enable looping, video-only playback with the Pi 4 H.264 decoder.
  Recordings keep their audio tracks.

Tested playback of 640×480 and 1280×720 recordings on a Raspberry Pi 4
with a Camera Module 2 and HDMI output. The camera API and native ABI
are unchanged.

## 0.2.0

**Upgrade required.** This version uses [dart_picam 0.4.0](https://pub.dev/packages/dart_picam/versions/0.4.0).
Rebuild `libpicam.so` on the Pi for ABI 3 and copy it into the app bundle.

* Pause and resume a recording in one MP4 file. The live preview and
  `onAvailable` callback continue. An immediate pause waits for encoded video.
* Take JPEG snapshots at video resolution during recording or while paused.
* Set and reset a focus point on cameras with autofocus windows. The example
  adds tap-to-focus, long press to reset, and Pause and Resume buttons.

The example passed 53 checks on each of two USB webcams on a Raspberry Pi 4.
Focus gestures and point selection passed the simulated tests. Physical
autofocus still needs testing with a motorised lens.

## 0.1.0

* First version: the `camera` plugin for flutter-pi on a Raspberry Pi, on top
  of dart_picam. Camera list, live preview, photo, MP4 video with sound,
  image stream as BGRA, zoom, exposure offset and lock, focus mode, paused
  preview.
* Not available: pausing a recording, flash, focus point and exposure point.
* Three settings for what the camera package has no call: output
  directory, microphone, rotation by 180 degrees.
* Tested with a Camera Module 2 on a Raspberry Pi 3 Model B+ and a Pi 4,
  and with two USB webcams on the Pi 4. The Pi 3 also ran the live preview
  on an HDMI monitor. The official `camera` example ran on both boards
  with its Dart code unchanged.
* Verify camera identity on open, reject overlapping initialization and
  release failed sessions before retrying.
* Prevent image subscriptions from buffering paused frames and reject
  conflicting stream and recording requests.
* Always write MP4, including custom paths. Retry without audio when
  microphone setup fails.
* The example recovers from failed video writes and demonstrates switching
  cameras with a live image stream. Its self test covers all six presets,
  collects captures in the requested directory and reports startup and
  shutdown failures through its exit code.
