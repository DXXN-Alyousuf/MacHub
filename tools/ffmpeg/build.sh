#!/bin/bash
# Builds the ffmpeg helper that Mac Hub ships in Contents/Helpers: MP3, WebP, MKV, WebM, OGG, Opus, AVI, WMV and more.
# LGPL parts only (no x264/x265: H.264 and HEVC come from macOS). It has no network code, reads and writes plain files only,
# and leaves out the formats that can make one file open another (playlists, concat, image sequences).
# Takes a few minutes once; the result is kept in tools/ffmpeg/out.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$PWD/out"; SRC="$OUT/src"; PREFIX="$OUT/prefix"
STAMP=$(shasum -a 256 build.sh | cut -c1-64)
[ -x "$OUT/ffmpeg" ] && [ "$(cat "$OUT/stamp" 2>/dev/null)" = "$STAMP" ] && exit 0
mkdir -p "$SRC" "$PREFIX"
JOBS=$(getconf _NPROCESSORS_ONLN)
MAC=(); [ "$(uname)" = Darwin ] && { export MACOSX_DEPLOYMENT_TARGET=14.0; MAC=(--enable-videotoolbox); }

fetch() {      # name, sha256, url
  local file="$SRC/$1.tar"
  [ -f "$file" ] || curl -sSfL --retry 3 -o "$file" "$3"
  echo "$2  $file" | shasum -a 256 -c - >/dev/null || { echo "$1: wrong checksum"; rm -f "$file"; exit 1; }
  rm -rf "$SRC/$1"; mkdir -p "$SRC/$1"; tar -xf "$file" -C "$SRC/$1" --strip-components 1
}
fetch lame   9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11 https://downloads.sourceforge.net/project/lame/lame/4.1/lame-4.1.tar.gz
fetch ogg    83e6704730683d004d20e21b8f7f55dcb3383cdf84c0daedf30bde175f774638 https://github.com/xiph/ogg/releases/download/v1.3.6/libogg-1.3.6.tar.gz
fetch vorbis 0e982409a9c3fc82ee06e08205b1355e5c6aa4c36bca58146ef399621b0ce5ab https://github.com/xiph/vorbis/releases/download/v1.3.7/libvorbis-1.3.7.tar.gz
fetch opus   6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1 https://ftp.osuosl.org/pub/xiph/releases/opus/opus-1.6.1.tar.gz
fetch webp   e4ab7009bf0629fd11982d4c2aa83964cf244cffba7347ecd39019a9e38c4564 https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz
fetch vpx    1020f184046187baa2985dbde38e0691f49c44088bca7a1842b0236c6081dc0a https://github.com/webmproject/libvpx/archive/refs/tags/v1.17.0.tar.gz
fetch ffmpeg 1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433 https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz

# A flag for PowerPC Macs, which today's linker doesn't know any more.
sed 's/-force_cpusubtype_ALL//g' "$SRC/vorbis/configure" >"$SRC/vorbis/configure.new"
cat "$SRC/vorbis/configure.new" >"$SRC/vorbis/configure"      # it stays a program

lib() {      # name, extra configure options…
  local name="$1"; shift
  echo "== $name"
  (cd "$SRC/$name" && ./configure --prefix="$PREFIX" --disable-shared --enable-static "$@" >"$OUT/$name.log" 2>&1 \
    && make -j"$JOBS" >>"$OUT/$name.log" 2>&1 && make install >>"$OUT/$name.log" 2>&1) || { tail -40 "$OUT/$name.log"; exit 1; }
}
lib lame --disable-frontend --disable-decoder --disable-dependency-tracking &
A=$!
lib opus --disable-doc --disable-extra-programs --disable-dependency-tracking &
B=$!
(lib ogg --disable-dependency-tracking; lib vorbis --with-ogg="$PREFIX" --disable-examples --disable-docs --disable-oggtest --disable-dependency-tracking) &
C=$!
lib webp --disable-gl --disable-sdl --disable-png --disable-jpeg --disable-tiff --disable-gif --disable-wic --disable-libwebpdemux \
  --enable-libwebpmux --disable-dependency-tracking &
D=$!
lib vpx --disable-examples --disable-tools --disable-docs --disable-unit-tests --enable-vp9-highbitdepth --enable-pic &
E=$!
for job in $A $B $C $D $E; do wait "$job"; done

# FFmpeg asks pkg-config where the libraries are, and a Mac has none. These are the only ones it needs to know.
cat >"$OUT/pkg-config" <<SHIM
#!/bin/bash
want=""; name=""
for a in "\$@"; do case "\$a" in --cflags|--libs|--exists|--version|--variable=*) want="\$a";; --*) ;; *) [ -n "\$name" ] || name="\${a%% *}";; esac; done
case "\$want" in --version) echo 1.0; exit 0;; --variable=*) echo "$PREFIX/include"; exit 0;; esac
case "\$name" in
  opus) c="-I$PREFIX/include/opus"; l="-lopus -lm";;
  ogg) c=""; l="-logg";;
  vorbis) c=""; l="-lvorbis -logg -lm";;
  vorbisenc) c=""; l="-lvorbisenc -lvorbis -logg -lm";;
  libwebp) c=""; l="-lwebp -lsharpyuv -lm -lpthread";;
  libwebpmux) c=""; l="-lwebpmux -lwebp -lsharpyuv -lm -lpthread";;
  vpx) c=""; l="-lvpx -lm -lpthread";;
  *) exit 1;;
esac
[ "\$want" = --cflags ] && echo "-I$PREFIX/include \$c"
[ "\$want" = --libs ] && echo "-L$PREFIX/lib \$l"
exit 0
SHIM
chmod +x "$OUT/pkg-config"

echo "== ffmpeg"
(cd "$SRC/ffmpeg" && ./configure --prefix="$PREFIX" --pkg-config="$OUT/pkg-config" \
  --extra-cflags="-I$PREFIX/include" --extra-ldflags="-L$PREFIX/lib" --extra-libs="-lm -lpthread" \
  --disable-shared --enable-static --disable-autodetect --disable-debug --disable-doc --disable-ffplay --disable-ffprobe \
  --disable-network --disable-devices --disable-indevs --disable-outdevs --disable-protocols --enable-protocol=file,pipe \
  --disable-demuxer=hls,dash,concat,image2,imf,rtsp,rtp,sdp,sap,ffmetadata,webm_dash_manifest --disable-muxer=hls,dash,tee,rtsp,rtp,rtp_mpegts,sap,smoothstreaming \
  --enable-zlib --enable-bzlib --enable-libmp3lame --enable-libopus --enable-libvorbis --enable-libvpx --enable-libwebp "${MAC[@]+"${MAC[@]}"}" \
  >"$OUT/ffmpeg.log" 2>&1 && make -j"$JOBS" >>"$OUT/ffmpeg.log" 2>&1) || { tail -40 "$OUT/ffmpeg.log" "$SRC/ffmpeg/ffbuild/config.log"; exit 1; }
cp "$SRC/ffmpeg/ffmpeg" "$OUT/ffmpeg.new"
strip "$OUT/ffmpeg.new"
"$OUT/ffmpeg.new" -hide_banner -version | grep -q -- '--enable-gpl\|--enable-nonfree' && { echo "Not an LGPL build"; exit 1; }
mv -f "$OUT/ffmpeg.new" "$OUT/ffmpeg"
echo "$STAMP" >"$OUT/stamp"
rm -rf "$SRC" "$PREFIX"
ls -l "$OUT/ffmpeg"
