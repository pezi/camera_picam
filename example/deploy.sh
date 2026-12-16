#!/bin/sh
# Builds the app for flutter-pi and copies it to the Raspberry Pi:
#
#   ./deploy.sh [user@host] [remote directory]
#
# Needs flutterpi_tool here (flutter pub global activate flutterpi_tool) and
# libpicam.so on the Pi. That library is built there from the dart_picam
# package, see its README; PICAM_REMOTE_PACKAGE names the directory of the
# package on the Pi (default: dart_picam in the home directory).
# PICAM_CPU=pi3 for a Raspberry Pi 3, the default is pi4.
set -e
cd "$(dirname "$0")"
HOST="${1:-${PICAM_HOST:-pi@raspberrypi.local}}"
DIR="${2:-camera_picam_example}"
PACKAGE_DIR="${PICAM_REMOTE_PACKAGE:-dart_picam}"
CPU="${PICAM_CPU:-pi4}"

# 1. the app
flutter pub get
flutterpi_tool build --arch=arm64 --cpu="$CPU" --release
rsync -a "./build/flutter-pi/$CPU-64/" "$HOST:$DIR/"

# 2. libpicam.so; dart_picam looks for it in the directory of the app
ssh "$HOST" "cp $PACKAGE_DIR/native/build/libpicam.so $DIR/"

echo "Start it on the Pi with:  cd ~/$DIR && ./flutter-pi --release ."
