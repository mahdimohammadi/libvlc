#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
export GRADLE_ABI=armeabi-v7a
root=/work
audit="$root/audit"
mkdir -p "$audit"
exec > >(tee "$audit/build.log") 2>&1
git config --global user.name 'LibVLC build'
git config --global user.email 'build@example.invalid'
git clone --single-branch --branch libvlcjni-3.x --no-tags https://code.videolan.org/videolan/libvlcjni.git "$root/upstream"
cd "$root/upstream"
git checkout --detach 965e8648717076654f463ae64ee1d008d7ff282d
test "$(git rev-parse HEAD)" = 965e8648717076654f463ae64ee1d008d7ff282d
test -n "${ANDROID_SDK:-}"
test -n "${ANDROID_NDK:-}"
{
  git rev-parse HEAD
  cat "$ANDROID_NDK/source.properties"
  java -version
  gradle --version
  uname -a
} > "$audit/toolchain.txt" 2>&1
./buildsystem/get-vlc.sh
git -C vlc merge-base --is-ancestor c9dde25a62c4612d71250c4eb845154e0ea9e13e HEAD
git -C vlc log -1 --format='%H %T %s' > "$audit/vlc-revision.txt"
git -C vlc diff --stat c9dde25a62c4612d71250c4eb845154e0ea9e13e HEAD >> "$audit/vlc-revision.txt"
./buildsystem/compile-libvlc.sh -a armeabi-v7a --license a --release
printf 'sdk.dir=%s\n' "$ANDROID_SDK" > local.properties
gradle --no-daemon :libvlc:assembleRelease
find libvlc/build/outputs/aar -type f -name '*.aar' -print > "$audit/aar-paths.txt"
test "$(wc -l < "$audit/aar-paths.txt")" -eq 1
aar="$(cat "$audit/aar-paths.txt")"
sha256sum "$aar" > "$audit/aar-sha256.txt"
unzip -l "$aar" > "$audit/aar-contents.txt"
unzip -p "$aar" jni/armeabi-v7a/libvlc.so > /tmp/libvlc-inspect.so
test -s /tmp/libvlc-inspect.so
file /tmp/libvlc-inspect.so > "$audit/abi.txt"
grep -q 'ARM' "$audit/abi.txt"
sha256sum /tmp/libvlc-inspect.so > "$audit/native-sha256.txt"
strings /tmp/libvlc-inspect.so | grep -E -- '(^.*license: (L?GPL)|--(enable|disable)-(gpl|nonfree|postproc)|^\.\./configure)' > "$audit/native-license-config.txt" || true
find vlc -type f \( -name 'libvlcjni-modules.c' -o -name config.log -o -name config.mak -o -name config.h \) -print > "$audit/config-paths.txt"
find vlc libvlc -type f -name libvlcjni-modules.c -exec cat {} \; > "$audit/static-modules.c.txt"
test -s "$audit/static-modules.c.txt"
find vlc/contrib/arm-linux-androideabi -type f \( -name '*.pc' -o -name '*.a' \) | sort > "$audit/contrib-files.txt"
find vlc/contrib/tarballs -maxdepth 1 -type f -exec sha256sum {} + > "$audit/contrib-source-sha256.txt"
find vlc/contrib/src -name rules.mak -print | sort > "$audit/contrib-recipe-paths.txt"
# Preserve configuration and module evidence, not candidate binary.
tar -czf "$audit/configs.tar.gz" -T "$audit/config-paths.txt"
rm -f /tmp/libvlc-inspect.so
if grep -Eq -- '--enable-(gpl|nonfree)([[:space:]]|$)|license: GPL' "$audit/native-license-config.txt"; then
  echo 'BLOCK: GPL/nonfree indicators detected; no binary uploaded.'
  exit 1
fi
echo 'Build completed; full module and license review still required. No binary uploaded.'
