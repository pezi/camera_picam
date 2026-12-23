# camera_picam

[![pub package](https://img.shields.io/pub/v/camera_picam.svg)](https://pub.dev/packages/camera_picam)
[![Pub Points](https://img.shields.io/pub/points/camera_picam)](https://pub.dev/packages/camera_picam/score)
[![BSD License](https://img.shields.io/github/license/pezi/camera_picam)](https://opensource.org/license/bsd-3-clause)


Use the official Flutter [camera](https://pub.dev/packages/camera) plugin on
a Raspberry Pi with Pi cameras and USB webcams through libcamera and
[dart_picam](https://pub.dev/packages/dart_picam).

* **[Linux desktop with Flutter Snap](#linux-desktop-with-flutter-snap)** runs
  the app in a regular desktop window. The Pi 4 passed all
  [62 camera checks](#desktop-test-on-a-raspberry-pi-4) with a Camera Module 2.
* **[flutter-pi](https://github.com/ardera/flutter-pi)** runs the app directly
  on the display without a desktop and supports
  [GPU camera preview](#gpu-preview-on-flutter-pi).

An app that uses `package:camera` keeps its code. `CameraController`,
`CameraPreview`, `takePicture()`, `startVideoRecording()` and
`startImageStream()` work as they are; the app gets one more line in
`pubspec.yaml`.

![Flutter camera calls go through camera_picam on Linux to dart_picam and libcamera.](https://raw.githubusercontent.com/pezi/camera_picam/main/images/camera-stack.svg)

## Moving an app to the Raspberry Pi

1. Add the package. The dependency on `camera` stays.

   ```yaml
   dependencies:
     camera: ^0.12.2
     camera_picam: ^0.3.2
   ```

2. Build `libpicam.so` on the Pi, as the
   [README of dart_picam](https://pub.dev/packages/dart_picam) describes
   (libcamera has no stable binary interface, so the library is built where
   it runs).

3. Follow the build instructions for [Linux desktop](#linux-desktop-with-flutter-snap)
   or [flutter-pi](#building-for-flutter-pi).

Nothing changes in the Dart code:

```dart
import 'package:camera/camera.dart';

final cameras = await availableCameras();
final controller = CameraController(cameras.first, ResolutionPreset.high);
await controller.initialize();
// CameraPreview(controller) shows the live picture
final photo = await controller.takePicture();
```

Flutter registers `CameraPicam` automatically for both targets.

### Linux desktop with Flutter Snap

On the Pi, install the Flutter SDK from Snap and the Linux desktop build
tools. Skip the Snap install if Flutter is already installed.

```bash
sudo snap install flutter --classic
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev
```

Open a terminal in the Pi desktop session. From the Flutter app directory
(or `example/` in this repository), add a Linux runner if the app has none,
then build and run the release version. Adjust the library path to match
the location of the build from step 2.

```bash
[ -d linux ] || flutter create --platforms=linux .
flutter pub get
export PICAM_LIBRARY="$HOME/dart_picam/native/build/libpicam.so"
flutter run -d linux --release
```

The Snap supplies the Flutter SDK. The resulting app is a standard Linux
executable. `CameraPreview` automatically uses CPU-converted RGBA frames on
desktop because the flutter-pi texture bridge is unavailable. Flutter can
still use the GPU to render the window.

### Building for flutter-pi

Build the app with
[flutterpi_tool](https://pub.dev/packages/flutterpi_tool), copy it to
the Pi and put `libpicam.so` into the directory of the app:

```bash
flutterpi_tool build --arch=arm64 --cpu=pi4 --release
rsync -a build/flutter-pi/pi4-64/ pi@raspberrypi.local:my_app/
ssh pi@raspberrypi.local 'cp dart_picam/native/build/libpicam.so my_app/'
```

[example/deploy.sh](https://github.com/pezi/camera_picam/blob/main/example/deploy.sh) does these steps.

### GPU preview on flutter-pi

With **camera_picam 0.3.0** and **dart_picam 0.5.0**, the plugin
automatically tries a flutter-pi OpenGL texture after the first frame.
Existing `CameraPreview` code stays the same. Apps using dart_picam 0.4.x
continue to use CPU preview.

Install `libegl-dev libgles-dev libdrm-dev` on the Pi before rebuilding
`libpicam.so` from dart_picam 0.5.0. Copy the library into each app bundle.
Image streams and video callbacks request CPU pixels only while needed.
After a GPU failure the plugin displays RGBA frames and retries after
2, 4 and 8 seconds. Starting or stopping a recording resets the retry limit.

Set `PICAM_TEXTURE_LOG=1` for diagnostics or `PICAM_DISABLE_TEXTURE=1` to
force CPU preview. The bridge depends on private flutter-pi symbols, so
test when upgrading the embedder.

## What works

| `camera` | On the Raspberry Pi |
|---|---|
| `availableCameras()` | Pi cameras and USB webcams. The name is the model and the libcamera id, e.g. `imx219 (/base/soc/i2c0mux/i2c@1/imx219@10)`. A USB webcam is `external`. A Pi camera is `back`, so that an app which looks for the back camera finds one, or `front` if its device tree says so |
| `ResolutionPreset` | `low` 320x240, `medium` 640x480, `high` 1280x720, `veryHigh` 1920x1080 for live picture, photo and video. `ultraHigh` and `max`: the photo is 3840x2160 or the full size of the sensor; live picture and video stay at 1920x1080. A webcam delivers the nearest size it has |
| `initialize()` | Waits for the first picture, so `value.previewSize` is the size the camera really delivers |
| `CameraPreview`, `buildPreview()` | A widget that draws the pictures |
| `takePicture()` | A JPEG file. During recording, even while paused, this captures a live frame at video resolution. A photo requested while a recording starts or stops waits for that to finish. Outside recording, the preview pauses for [about 0.5 s with a Pi camera and 1.5 to 4 s with a webcam](#on-a-raspberry-pi-4). |
| `setJpegImageQuality()` | JPEG quality of the photos, 93 by default |
| `startVideoRecording()`, `stopVideoRecording()` | H.264 in an MP4 file. `fps`, `videoBitrate` and `audioBitrate` of the controller are used. The callback `onAvailable` gets the pictures during the recording. A stop that follows the start at once waits until the video has its first picture |
| `pauseVideoRecording()`, `resumeVideoRecording()` | Paused time is omitted from both tracks of the MP4. The preview and `onAvailable` continue. You can stop while paused. An immediate pause waits for the first encoded picture. |
| `setFocusPoint()` | Check `value.focusPointSupported` first. Pass a normalised `Offset` from the top left or `null` to restore automatic region selection. |
| `enableAudio` | Sound from the microphone built into a USB webcam, or from the one that was set, see [Settings](#settings). A video without sound otherwise |
| `startImageStream()` | Every picture as `ImageFormatGroup.bgra8888` in one plane, the format an iPhone delivers |
| `setZoomLevel()` | Digital zoom from 1 to 4 for Pi cameras; a webcam has 1 only |
| `setExposureOffset()` | The range of the camera, e.g. -8 to 8 for a Pi camera; any value in between. A webcam has none: minimum and maximum are 0 |
| `setExposureMode()` | `locked` keeps exposure time and gain as they are. Pi cameras only; `auto` is accepted by every camera |
| `setFocusMode()` | Continuous autofocus or a lens that stays, for cameras with a lens motor (Camera Module 3). Ignored for the others |
| `pausePreview()`, `resumePreview()` | The picture on the screen stays; the image stream goes on |
| `setDescription()` | Changes to another camera |
| `dispose()` | A camera can be opened again at once; `initialize()` waits until the previous controller has released it |

## What does not work

These calls end with a `CameraException`:

* `setFlashMode()` with anything but `FlashMode.off`: there is no flash.
* `setFocusPoint()` with a point on cameras without autofocus windows.
* `setExposurePoint()` with a point. `value.exposurePointSupported` is `false`.
* `setDescription()` during a recording.
* `startVideoRecording()` while a separate image stream is active.
  Stop the stream first and pass `onAvailable` to `startVideoRecording()`
  to continue receiving frames while recording.
* `setExposureMode(ExposureMode.locked)` with a USB webcam: it does not
  report its exposure.
* HEIF photos.

Accepted without effect: locking the capture orientation,
`prepareForVideoRecording()`, video stabilisation (no mode is offered).

## Good to know when the app comes from a phone

* **The picture is wider than high and is not turned with the screen.**
  The package reports the orientation as landscape, so `CameraPreview` has
  the right proportions. Layout code that swaps width and height of
  `previewSize` for a portrait phone gives a box of the wrong shape; the
  picture is then shown smaller inside it, not stretched.
* **The image stream is BGRA**, also when the controller asks for
  `ImageFormatGroup.yuv420`, `nv21` or `jpeg`. Code that handles the stream
  of an iPhone handles it. `format.raw` is the number iOS uses for BGRA.
* **When switching cameras with an image stream**, call
  `stopImageStream()`, then `setDescription(next)`, then
  `startImageStream(onFrame)`. Await each call. In `camera` 0.12.2 the
  controller keeps its streaming flag across the switch, but its subscription
  belongs to the old device. See `CameraSwitch` in
  [the example](https://github.com/pezi/camera_picam/blob/main/example/lib/main.dart).
* **To suspend image delivery**, stop the stream and restart it later.
  Pausing a platform subscription throws `CameraException` to prevent
  full-resolution images from accumulating in memory. `pausePreview()`
  freezes only the displayed image.
* **If a USB camera moves to a different index**, the plug-in looks up the
  selected device by its libcamera ID. If it disappears or changes while
  opening, initialization fails with `noCamera`.
* **Files go to the temporary directory**, `/tmp` on Raspberry Pi OS, which
  is often memory. Set another directory for long videos, see below.
* **A Pi camera has no microphone.** `enableAudio` is `true` by default in
  `CameraController`; the video is silent then, and no error is reported.
  Sound also needs a `libpicam.so` built with sound, see dart_picam.
  If microphone setup fails, the plug-in logs the reason and retries
  without audio. File and video encoder errors still reach the caller.
* **A webcam is slower than a phone camera.** Its first picture, a photo
  and the return of the live picture after a photo each take up to two
  seconds. Its video begins a second or so after
  `startVideoRecording()`, because dart_picam leaves out the first pictures
  of a webcam; they stand still.
* **`stopVideoRecording()` right after the start** waits until the video has
  a picture: a quarter of a second with a Pi camera, up to two seconds with
  a webcam. If none comes within five seconds, it ends with a
  `CameraException`. The controller of the camera package then still says
  `isRecordingVideo`, as on every platform after a failed stop; dispose it
  and create a new one. The example does this automatically.
* **Playback** uses the [GStreamer video player](#video-playback-on-flutter-pi)
  provided by flutter-pi. Recording works independently of the player.
* **A video needs an H.264 encoder**: the hardware encoder of the Raspberry
  Pi 4 and earlier, or the software encoder of dart_picam on a Pi 5.
* **Failures** of `availableCameras()` and `initialize()` are
  `CameraException`s whose code is the error code of dart_picam, e.g.
  `libraryNotFound` when `libpicam.so` is missing, `noCamera`, `busy`.

## Video playback on flutter-pi

[flutter-pi](https://github.com/ardera/flutter-pi#gstreamer-video-player)
can play recordings with `video_player`. Use a flutter-pi executable built
with GStreamer support. The Pi 4 test used the executable shipped in the
flutterpi_tool app bundle. Installing runtime packages alone cannot add the
player to an executable built without it.

On Raspberry Pi OS Trixie, install the MP4 and H.264 plugins on the Pi.

```bash
sudo apt install gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-plugins-bad
```

For an app that already uses `video_player`, add the
[flutter-pi adapter](https://pub.dev/packages/flutterpi_gstreamer_video_player)
with `flutter pub add flutterpi_gstreamer_video_player`. In the flutter-pi
entry point, register it before creating any player.

```dart
import 'package:flutterpi_gstreamer_video_player/flutterpi_gstreamer_video_player.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterpiVideoPlayer.registerWith();
  runApp(const MyApp());
}
```

Keep using the usual `VideoPlayer` widget. On our **Pi 4 with GStreamer 1.26**,
`VideoPlayerController.file` failed to negotiate a video format with the
hardware decoder. For H.264 MP4 files, the example uses the
[`pi4Player` helper](https://github.com/pezi/camera_picam/blob/main/example/lib/playback.dart)
to select `v4l2h264dec` and request I420 frames in DMA buffers. To adapt
the official `camera` example, copy the helper and use
`pi4Player(videoFile!.path)` in place of
`VideoPlayerController.file(File(videoFile!.path))` on this target.

This pipeline plays **video only**. It leaves any audio track in the file
intact. It requires the Pi 4 hardware decoder and was tested with local
recordings at 640×480 and 1280×720.

## Settings

For what the camera package has no call. Each one is a field of
`CameraPicam` or an environment variable, so an app that is not changed can
be set up from outside. They are read when a controller is created.

| Field | Environment variable | Meaning |
|---|---|---|
| `CameraPicam.outputDirectory` | `CAMERA_PICAM_DIR` | Where photos (`CAP_...jpg`) and videos (`REC_...mp4`) are written. Default: the temporary directory |
| `CameraPicam.microphone` | `CAMERA_PICAM_MICROPHONE` | The microphone for recordings, an ALSA device such as `plughw:CARD=Device,DEV=0` (`Picam.microphones` of dart_picam lists them). Default: the one built into the camera |
| `CameraPicam.rotate180` | `CAMERA_PICAM_ROTATE=180` | For a camera that is mounted upside down |

```dart
import 'package:camera_picam/camera_picam.dart';

CameraPicam.outputDirectory = '/home/pi/Pictures';
```

This import is the only code that ties an app to the Raspberry Pi; with the
environment variables it is not needed.

## Requirements

* A Raspberry Pi with Raspberry Pi OS and what dart_picam needs:
  `libpicam.so` built on the Pi.
* `camera_platform_interface` 2.14.0 or later, which needs Flutter 3.38.
  flutterpi_tool 0.14 needs Flutter 3.50.
* dart_picam 0.4.x or 0.5.x with the matching native library (ABI 3).

In a debug build the package calls `Picam.reset()` when it is used for the
first time, so that a hot restart does not find the camera still in use. An
app that also uses dart_picam directly should open its own `PiCamera` after
that.

## The example

[example](https://github.com/pezi/camera_picam/tree/main/example) is a small camera app: live picture, photo, video, next
camera, resolution, zoom and exposure. While recording, use Photo for a
snapshot or Pause and Resume to omit part of the recording. On cameras
with focus windows, tap the preview to focus and long press to reset.
All camera operations use `package:camera`.

For **Linux desktop**, follow the [Flutter Snap instructions](#linux-desktop-with-flutter-snap)
from `example/`. To run the self-test in a desktop window, use the same
terminal with `PICAM_LIBRARY` set and run

```bash
flutter build linux --release
CAMERA_EXAMPLE_SELFTEST="$(mktemp -d)" build/linux/arm64/release/bundle/camera_picam_example
```

For **flutter-pi**, deploy from the repository root

```bash
cd example
./deploy.sh pi@raspberrypi.local
# on the Pi
cd ~/camera_picam_example && ./flutter-pi --release .
```

For [video playback on a Pi 4](#video-playback-on-flutter-pi), start the
example from its app directory with the following command. Record a clip,
tap **Stop**, then **Play last video**. Close the looping video with **×**
to return to the camera.

```bash
CAMERA_EXAMPLE_PLAYBACK=pi4 ./flutter-pi --release .
```

Its self test runs without anybody in front of the Pi and without a screen:

```bash
CAMERA_EXAMPLE_SELFTEST=/tmp/selftest ./flutter-pi --release \
  --dummy-display --dummy-display-size "1280,720" .
```

It prints one line per check and collects screenshots, photos and videos
in that directory, even if `CAMERA_PICAM_DIR` points elsewhere. Exit code 0
means the checks and camera shutdown succeeded. A missing camera or a
failure to load the native library gives exit code 1. Use a well-lit scene
with detail and distinct colours for the image checks. It checks the camera
list, every resolution with its rate and a photo, that the picture on the
screen moves, the colours of the image stream against the screen and a
photo, zoom, exposure offset and lock, the paused preview, a recording with
its callback, snapshots during recording and while paused, resume, stop
while paused, focus capability, unsupported controls, photos while a
recording starts and stops, closing and opening, also without waiting,
and restarting the image stream on a second camera if there is one.
`CAMERA_EXAMPLE_CAMERA=1` starts with the second camera.

## What was tested

### On a Mac

With Flutter 3.50.3, camera 0.12.2 and camera_platform_interface 2.15.1
(the library also compiles against 2.14.0):

* `flutter test`: 119 tests. They use the `CameraController` and
  `CameraPreview` of the camera package with a fake camera that records what
  was asked of it.
* `flutter test` in `example`: the app and its self test with a simulated
  camera whose pictures change with zoom and exposure, with real time and
  real frames. The test also exercises tap-to-focus, long press to reset,
  the Pause and Resume buttons and recovery from a failed video write.
* `flutterpi_tool build` of the example. The generated
  `dart_plugin_registrant.dart` registers `CameraPicam` for Linux.

### Desktop test on a Raspberry Pi 4

The release build passed **62 of 62 checks** in a Wayland desktop window
on an HDMI monitor at 1920×1080, 60 Hz. The test used a Camera Module 2
(IMX219), Flutter Snap 3.50.4, Dart 3.14.4, `camera` 0.12.2,
`camera_picam` 0.3.1 and `dart_picam` 0.5.2. Only the Linux runner was
generated. The example's Dart code was unchanged.

| Measurement | Result |
|---|---:|
| 1280×720 image stream (`high`) | 29.5 fps |
| 1920×1080 image stream (`max`) | 26.5 fps |
| 3280×2464 JPEG (`max`) | 625 ms |
| MP4 duration for 5.27 s of active recording | 5.23 s |

The rates measure frames delivered to the image stream callback. The test
also covered zoom, exposure, preview pause, recording pause and resume,
snapshots while recording and paused, and reopening the camera.

### On a Raspberry Pi 4

#### flutter-pi

With version 0.2.0 and dart_picam 0.4.0, the example ran under flutter-pi
with a 1280×720 dummy display. The Logitech C270 and Microsoft LifeCam
HD-3000 both passed the recording, snapshot and focus capability checks.
Both cameras correctly reported that they could not select a focus point.

With a Camera Module 2 (IMX219) and HDMI output, the example recorded
a 720p MP4, played it twice and recorded another clip. In a separate
test, the official `camera` 0.12.2 example used `video_player` 2.14.1,
`flutterpi_gstreamer_video_player` 0.2.0 and the Pi 4 pipeline above.
The rendered thumbnail showed the exposure change halfway through a
four-second clip and returned to the original brightness when it looped.

The following measurements are from version 0.1.0.

Raspberry Pi OS (Debian 13, 64 bit), libcamera 0.8.0, dart_picam 0.3.4 with
`libpicam.so` built on the Pi, flutter-pi from flutterpi_tool 0.14.0 with
`--dummy-display` at 1280x720. Screenshots were used to check the preview
on the Pi 4.

**The self test of the example** passes with each of the three cameras:

| | Camera Module 2 (IMX219) | Microsoft LifeCam HD-3000 | Logitech C270 |
|---|---|---|---|
| Checks passed | 53 of 53 | 50 of 50 | 49 of 49 |
| Live picture, preset `high` | 1280x720, 29.5 per second | 1280x720, 7 per second | 1280x720, 15 per second |
| Live picture, preset `veryHigh` | 1920x1080, 28 per second | 1280x720 | 1280x720 |
| First picture after `initialize()` | 0.15 s | 0.4 to 0.6 s | 0.7 s, at 1280x720 2.0 s |
| Photo, preset `high` | 1280x720 in 0.24 s | 1280x720 in 1.8 s | 1280x720 in 2.3 s |
| Photo, preset `max` | 3280x2464 in 0.5 s | 1280x800 in 1.7 s | 1280x960 in 2.3 s |
| Three live pictures after a photo | 0.1 to 0.2 s | 0.2 to 0.4 s | 0.7 s, at 1280x720 1.9 s |
| Video of 5 seconds, 1280x720 | 168 pictures, no sound | 40 pictures, sound | 57 pictures in 3.8 s, sound |
| Stop right after the start | 0.24 s, a video of one picture | 0.25 to 0.5 s | 0.4 to 2.0 s |
| Zoom | 1 to 4 | none | none |
| Exposure offset | -8 to 8 | none | none |
| Exposure lock | yes | refused | refused |

The videos were checked with `ffprobe` and decoded without an error.
The totals count executed checks. The webcams lack zoom, exposure offset
and exposure lock. The colour check needs a scene with distinct colours.
The first Pi camera run was too dark for the preview and exposure checks.
Repeating it with the light on gave the results above.

* The image stream delivers `bgra8888`, 1280x720 in one plane of 3,686,400
  bytes. The LifeCam passed the red and blue channel check. The scenes on
  the Pi camera and C270 were too grey to distinguish the channels in this
  run. The Pi camera passed this check in an earlier run.
* Zoom 2 shows the middle of the picture. Exposure offsets below 0 darken
  it. Offsets above 0 changed nothing in the dim room of the test, where
  the camera was already at its longest exposure.
* The LifeCam lowered its rate in that room to between 7 and 20 pictures
  per second at 320x240 and 640x480. It also ran at 7 frames per second
  at 1280x720 in low light, down from 15 in an earlier run.
* With a deliberately unavailable ALSA microphone and a custom `.bin` output
  path, the Pi camera produced a silent MP4 with 59 H.264 frames. Starting
  a recording during an independent stream returned `busy` and the stream
  continued delivering frames.
* Closing and opening the camera three times takes 0.4 s with the Pi
  camera, 1.3 s and 5.8 s with the webcams. `setDescription()` changes
  between a Pi camera and a webcam and back.
* The three [settings](#settings) as environment variables: photos and
  videos in a directory that did not exist before, the Pi camera turned by
  180 degrees on the screen and in the photo, and a video of the Pi camera
  with sound from the microphone of a webcam.
* The example app with the Pi camera at 1280x720 and 30 pictures per second
  uses 74 % of one processor core and 128 MB of memory, with the dummy
  display.

**The example app of the camera package**, version 0.12.2, with one line
added to its `pubspec.yaml` (`camera_picam`) and no other change. A second
entry point taps its buttons the way a finger does. It lists the three
cameras, the Pi camera as the back camera. A tap opens the camera and
`CameraPreview` shows a moving picture. The photo button saves a JPEG of
640x480, the video button an MP4 of 640x480 with 123 pictures in 4.1
seconds. After pausing and resuming the preview the picture moves again,
and the example changes to each webcam and takes a photo with it. In this
original run, `video_player` reported `init() has not been implemented`
because the app had no playback adapter registered. See the
[working setup](#video-playback-on-flutter-pi) above.

Three faults showed on the Pi and were fixed before this version:
`CameraPreview` failed for a moment while an app changed the camera, a
recording that was stopped at once left the controller recording for good,
and a Pi camera was reported as external.

### On a Raspberry Pi 3 Model B+

With version 0.3.1, dart_picam 0.5.1, a Camera Module 2 (IMX219) and a
1280x720 dummy display, the example passed all 61 self-test checks in three
runs in a row. The image stream, which converts every picture on the CPU,
delivered:

| Preset | Size | Pictures per second |
|---|---|---:|
| `low` | 320x240 | 30 |
| `medium` | 640x480 | 30 |
| `high` | 1280x720 | 27 to 28 |
| `veryHigh` | 1920x1080 | 14.5 |

A preview without an image stream uses the GPU. At 1280x720 it took 23 to
25 % of one processor core, and 174 to 179 % with `PICAM_DISABLE_TEXTURE=1`.

**Use a good power supply and cable.** With a poor cable the same board
reported undervoltage and ran at 600 MHz instead of 1400 MHz. A self-test
with that cable delivered only 15 pictures per second at 1280x720 and 7 at
1920x1080. `vcgencmd get_throttled` shows undervoltage: the last digit is 1
or 5 while it lasts, and the value contains `0x50000` or `0x10000` if it
happened since the start.

The official `camera` example also ran with its Dart code unchanged.

In a separate run, the example showed the 1280x720 live preview on a
physical HDMI monitor. The Pi drove the monitor at 1920x1080 and 60 Hz.

## What was not tested

* Touch input on a touchscreen.
* A Raspberry Pi 5, where videos use the software encoder, a Pi Zero
  other than the Zero 2 W and other versions of Raspberry Pi OS.
* A camera with autofocus (Camera Module 3). Focus mode and point selection
  were tested with a fake camera.
* A debug build with hot restart.
* Long recordings, hours of running, two controllers at the same time.
* USB webcams and video playback in the Linux desktop build.

## Licence

BSD 3-Clause, see [LICENSE](https://github.com/pezi/camera_picam/blob/main/LICENSE).
