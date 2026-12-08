#!/usr/bin/env bash
# Capture ROOTKIT's .site/ cover, static screenshots, and 1080p60 trailer/loop
# clips on Screen 1 (built-in display) so an external monitor stays free.
set -euo pipefail
cd "$(dirname "$0")/.."

SCREEN="${ROOTKIT_CAPTURE_SCREEN:-1}"
WORK=".tmp/trailer-work"
mkdir -p "$WORK" .site/shots .site/media/clips

# Skip cover if already captured cleanly; pass --all to re-capture cover too.
if [ "${1:-}" = "--all" ]; then
  shift
  echo "==> Capturing 4:3 cover (.site/cover.png) on screen $SCREEN"
  godot --screen "$SCREEN" --windowed --resolution 960x720 --disable-vsync --fixed-fps 60 \
    -s res://tools/rec_trailer_clips.gd -- --clip=cover
elif [ ! -f .site/cover.png ]; then
  echo "==> Capturing 4:3 cover (.site/cover.png) on screen $SCREEN"
  godot --screen "$SCREEN" --windowed --resolution 960x720 --disable-vsync --fixed-fps 60 \
    -s res://tools/rec_trailer_clips.gd -- --clip=cover
fi

if [ "$#" -gt 0 ]; then
  CLIPS=("$@")
else
  CLIPS=(combat compile bench boss_s2 boss_s3 collapse coop)
fi
for clip in "${CLIPS[@]}"; do
  echo "==> Capturing 1080p60 clip '$clip' on screen $SCREEN"
  mkdir -p "$WORK/$clip/frames"
  rm -f "$WORK/$clip/frames/"*.png "$WORK/$clip/frames/"*.jpg "$WORK/$clip/audio.avi"
  # 960x540 logical on 2x Retina = exact 1920x1080 physical framebuffer (zero CPU resize).
  godot --screen "$SCREEN" --windowed --resolution 960x540 --disable-vsync --fixed-fps 60 \
    --write-movie "$WORK/$clip/audio.avi" \
    -s res://tools/rec_trailer_clips.gd -- --clip="$clip"
  # Extract exact 48 kHz stereo live SFX WAV and immediately free the large AVI.
  ffmpeg -y -v error -i "$WORK/$clip/audio.avi" -vn -c:a pcm_s16le "$WORK/$clip/sfx.wav"
  rm -f "$WORK/$clip/audio.avi"
done

echo "==> All clips captured cleanly into $WORK/"
