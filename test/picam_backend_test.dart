// What the plug-in reads from the camera descriptions of dart_picam. The
// descriptions below are shortened copies of what a Raspberry Pi 4 reports
// for a Camera Module 2 and for two USB webcams.

import 'package:camera_picam/src/backend.dart';
import 'package:camera_picam/src/picam_backend.dart';
import 'package:dart_picam/dart_picam.dart';
import 'package:flutter_test/flutter_test.dart';

const String _piCamera = '''
{"index": 0, "id": "/base/soc/i2c0mux/i2c@1/imx219@10", "model": "imx219",
 "h264Encoder": true, "softwareH264Encoder": true,
 "properties": {"PipelineHandler": "rpi/vc4", "Rotation": 180, "Location": 2,
   "PixelArrayActiveAreas": [{"x": 8, "y": 8, "width": 3280, "height": 2464}],
   "Model": "imx219"},
 "controls": {
   "ScalerCrop": {"min": {"x": 8, "y": 8, "width": 64, "height": 64},
     "max": {"x": 8, "y": 8, "width": 3280, "height": 2464},
     "default": {"x": 8, "y": 10, "width": 3280, "height": 2460}},
   "ExposureValue": {"min": -8, "max": 8, "default": 0}},
 "modes": [
   {"width": 640, "height": 480, "bitDepth": 10, "format": "SRGGB10_CSI2P"},
   {"width": 3280, "height": 2464, "bitDepth": 8, "format": "SRGGB8",
    "maxFps": 21.19}]}
''';

const String _webcam = '''
{"index": 1, "id": "/base/scb/pcie@7d500000/pci@0,0/usb@0,0-1.1:1.0-045e:0779",
 "model": "Microsoft LifeCam HD-3000: Mi",
 "microphone": "plughw:CARD=HD3000,DEV=0",
 "h264Encoder": true, "softwareH264Encoder": true,
 "properties": {"PipelineHandler": "uvcvideo", "Location": 2,
   "PixelArrayActiveAreas": [{"x": 0, "y": 0, "width": 1280, "height": 800}]},
 "controls": {"Brightness": {"min": -1, "max": 1, "default": 0}},
 "modes": [
   {"width": 1280, "height": 720, "bitDepth": 0, "format": "MJPEG"},
   {"width": 1280, "height": 800, "bitDepth": 0, "format": "YUYV"},
   {"width": 640, "height": 480, "bitDepth": 0, "format": "YUYV"}]}
''';

void main() {
  test('a camera on the camera connector is the back camera', () {
    // libcamera calls it external (Location 2), as it does a webcam; an app
    // from a phone looks for the back camera
    final info = PicamBackend.infoOf(CameraInfo.fromJson(_piCamera));
    expect(info.position, CameraPosition.back);
    expect(info.index, 0);
    expect(info.id, '/base/soc/i2c0mux/i2c@1/imx219@10');
    expect(info.model, 'imx219');
  });

  test('a camera that says it faces the front is the front camera', () {
    final info = PicamBackend.infoOf(
      CameraInfo.fromJson(
        _piCamera.replaceFirst('"Location": 2', '"Location": 0'),
      ),
    );
    expect(info.position, CameraPosition.front);
  });

  test('a camera that says nothing about its place is the back camera', () {
    final info = PicamBackend.infoOf(
      CameraInfo.fromJson(_piCamera.replaceFirst('"Location": 2,', '')),
    );
    expect(info.position, CameraPosition.back);
  });

  test('a USB webcam is external', () {
    final info = PicamBackend.infoOf(CameraInfo.fromJson(_webcam));
    expect(info.position, CameraPosition.external);
  });

  test('the Pi camera: full size, zoom and exposure offset', () {
    final info = PicamBackend.infoOf(CameraInfo.fromJson(_piCamera));
    expect((info.fullWidth, info.fullHeight), (3280, 2464));
    expect(info.hasZoom, isTrue);
    expect(info.hasAutofocus, isFalse);
    expect(info.microphone, isNull);
    expect((info.minExposureOffset, info.maxExposureOffset), (-8.0, 8.0));
  });

  test('the webcam: its largest mode, no zoom, no offset, a microphone', () {
    final info = PicamBackend.infoOf(CameraInfo.fromJson(_webcam));
    expect((info.fullWidth, info.fullHeight), (1280, 800));
    expect(info.hasZoom, isFalse);
    expect(info.hasAutofocus, isFalse);
    expect(info.microphone, 'plughw:CARD=HD3000,DEV=0');
    expect((info.minExposureOffset, info.maxExposureOffset), (0.0, 0.0));
  });

  test('a camera with a lens motor has autofocus', () {
    final info = PicamBackend.infoOf(
      CameraInfo.fromJson(
        _piCamera.replaceFirst(
          '"ExposureValue"',
          '"AfMode": {"min": 0, "max": 2, "default": 0}, "ExposureValue"',
        ),
      ),
    );
    expect(info.hasAutofocus, isTrue);
  });

  group('exposure lock', () {
    Duration? time;
    double? gain;
    PicamException? timeError;
    PicamException? gainError;
    final unsupported = PicamException(PicamErrorCode.unsupported, 'no');

    setUp(() {
      time = null;
      gain = null;
      timeError = null;
      gainError = null;
    });

    final exposure = ExposureLock(
      setTime: (value) => timeError != null ? throw timeError! : time = value,
      setGain: (value) => gainError != null ? throw gainError! : gain = value,
    );

    test('sets both and hands both back', () {
      exposure.lock(const Duration(milliseconds: 10), 2);
      expect((time, gain), (const Duration(milliseconds: 10), 2));
      exposure.unlock();
      expect((time, gain), (null, null));
    });

    test('automatic is accepted by a camera without the controls', () {
      timeError = unsupported;
      gainError = unsupported;
      expect(exposure.unlock, returnsNormally);
    });

    test('a camera that refuses the gain keeps its automatic time', () {
      gainError = unsupported;
      expect(
        () => exposure.lock(const Duration(milliseconds: 10), 2),
        throwsA(same(unsupported)),
      );
      expect(time, isNull);
    });

    test('another failure is reported, and the gain is reset all the same', () {
      exposure.lock(const Duration(milliseconds: 10), 2);
      timeError = PicamException(PicamErrorCode.state, 'closed');
      expect(exposure.unlock, throwsA(same(timeError)));
      expect(gain, isNull);
    });
  });
}
