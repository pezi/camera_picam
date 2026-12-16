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
