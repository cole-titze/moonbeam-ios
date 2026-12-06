#!/bin/bash
# Builds static FreeRDP client libraries for one Apple platform slice.
# Usage: build-freerdp.sh <freerdp-src> <openssl.xcframework> <slice> <out-dir>
#   slice: ios | ios-sim | macos
set -euo pipefail
SRC=$1; SSL_XCF=$2; SLICE=$3; OUT=$4
case "$SLICE" in
  ios)     PLATFORM=OS64;            SSL_DIR=ios-arm64 ;;
  ios-sim) PLATFORM=SIMULATORARM64;  SSL_DIR=ios-arm64_x86_64-simulator ;;
  macos)   PLATFORM=MAC_ARM64;       SSL_DIR=macos-arm64_x86_64 ;;
  *) echo "unknown slice $SLICE"; exit 1 ;;
esac
SSL_FW=$SSL_XCF/$SSL_DIR/OpenSSL.framework
# FreeRDP's find_package(OpenSSL) wants include/openssl/*.h; the framework has Headers/*.h.
SSL_INC=$OUT/openssl-include
mkdir -p "$SSL_INC" && rm -f "$SSL_INC/openssl" && ln -s "$SSL_FW/Headers" "$SSL_INC/openssl"
BUILD=$OUT/build
if [ "$SLICE" = macos ]; then
  # Native build: the iOS toolchain makes CMake function checks pass for missing APIs.
  TARGET_FLAGS="-DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0"
else
  TARGET_FLAGS="-DCMAKE_TOOLCHAIN_FILE=$SRC/cmake/ios.toolchain.cmake -DPLATFORM=$PLATFORM -DDEPLOYMENT_TARGET=15.0 -DENABLE_BITCODE=OFF -DENABLE_ARC=OFF"
fi
# Client channels: RAIL (client/common/client.c needs it to compile), clipboard
# (cliprdr) and sound (rdpsnd, which Windows only uses with rdpdr; drdynvc
# carries it on newer Windows). Everything else is off.
CHANNEL_FLAGS="-DCHANNEL_CLIPRDR=ON -DCHANNEL_CLIPRDR_CLIENT=ON -DCHANNEL_RDPSND=ON -DCHANNEL_RDPSND_CLIENT=ON"
CHANNEL_FLAGS="$CHANNEL_FLAGS -DCHANNEL_RDPDR=ON -DCHANNEL_RDPDR_CLIENT=ON -DCHANNEL_DRDYNVC=ON -DCHANNEL_DRDYNVC_CLIENT=ON"
for c in ainput audin disp drive echo encomsp geometry gfxredir location parallel printer rdp2tcp rdpear rdpecam rdpei rdpemsc rdpewa rdpgfx remdesk serial smartcard sshagent telemetry tsmf urbdrc video; do
  u=$(echo $c | tr a-z A-Z); CHANNEL_FLAGS="$CHANNEL_FLAGS -DCHANNEL_$u=OFF -DCHANNEL_${u}_CLIENT=OFF"
done
cmake -S "$SRC" -B "$BUILD" -G Ninja \
  $TARGET_FLAGS \
  -DCMAKE_BUILD_TYPE=MinSizeRel -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF \
  -DCMAKE_C_FLAGS="-ffile-prefix-map=$SRC=FreeRDP -ffile-prefix-map=$BUILD=build" \
  -DOPENSSL_INCLUDE_DIR="$SSL_INC" -DOPENSSL_CRYPTO_LIBRARY="$SSL_FW/OpenSSL" -DOPENSSL_SSL_LIBRARY="$SSL_FW/OpenSSL" \
  -DWITH_INTERNAL_MD4=ON -DWITH_INTERNAL_RC4=ON -DWITH_INTERNAL_MD5=ON \
  -DWITH_CLIENT=OFF -DWITH_CLIENT_COMMON=ON -DWITH_CLIENT_SDL=OFF -DWITH_SERVER=OFF -DWITH_SAMPLE=OFF \
  -DWITH_CHANNELS=ON -DWITH_CLIENT_CHANNELS=ON -DWITH_SERVER_CHANNELS=OFF -DCHANNEL_RAIL=ON -DCHANNEL_RAIL_CLIENT=ON $CHANNEL_FLAGS \
  -DWITH_FFMPEG=OFF -DWITH_SWSCALE=OFF -DWITH_DSP_FFMPEG=OFF -DWITH_VIDEO_FFMPEG=OFF -DWITH_JPEG=OFF \
  -DWITH_CAIRO=OFF -DWITH_X11=OFF -DWITH_PULSE=OFF -DWITH_ALSA=OFF -DWITH_OSS=OFF -DWITH_MACAUDIO=OFF \
  -DWITH_IOSAUDIO=$([ "$SLICE" = macos ] && echo OFF || echo ON) -DWITH_SDL_AUDIO=OFF \
  -DWITH_KRB5=OFF -DWITH_PCSC=OFF -DWITH_SMARTCARD_PCSC=OFF -DWITH_PKCS11=OFF -DWITH_CUPS=OFF -DWITH_FUSE=OFF \
  -DWITH_URIPARSER=OFF -DWITH_WINPR_TOOLS=OFF -DWITH_WINPR_TOOLS_CLI=OFF -DWITH_MANPAGES=OFF -DWITH_DOCUMENTATION=OFF \
  -DWITH_AAD=OFF -DWITH_JSON_DISABLED=ON -DWITH_TIMEZONE_ICU=OFF -DWITH_OPENCL=OFF -DWITH_RDTK=OFF \
  -DWITH_APPLE_VIDEOTOOLBOX=OFF -DWITH_OPENH264_LOADING=OFF -DWITH_GFX_AV1=OFF -DWITH_RDPEUDP=OFF \
  -DWITH_SIMD=ON -DWITH_VERBOSE_WINPR_ASSERT=OFF -DBUILD_TESTING=OFF -DWITH_LIBRARY_VERSIONING=OFF -DWITH_BINARY_VERSIONING=OFF \
  -DWITH_THIRD_PARTY=OFF
cmake --build "$BUILD"
# Plain Mach-O objects (no LTO bitcode) and no local paths in the output.
cmake --install "$BUILD" --prefix "$OUT/install"
