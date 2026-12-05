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
# The upstream contrib license switch does not exclude GPL VLC plugins.
# Disable two GPL subsystems at configure time and filter the actual static
# archives before generating the module table / final link. This is a
# conservative screen, not proof of all source/dependency licensing.
export VU_AUDIT_DIR="$audit"
python3 - <<'PY'
from pathlib import Path
p = Path("buildsystem/compile-libvlc.sh")
s = p.read_text()
assert s.count("--enable-lua") >= 1 and "--enable-realrtsp" in s
s = s.replace("--enable-lua", "--disable-lua").replace("--enable-realrtsp", "--disable-realrtsp")
needle = '    symbols=$("\u0024{CROSS_TOOLS}nm" -g $file)'
# Use the unique archive loop anchor from the pinned upstream script.
assert s.count(needle) == 1
guard = '''    # Inspect the license metadata actually embedded in the archive.
    # Known GPL modules are denied even if metadata is absent.
    marker_file="$VU_AUDIT_DIR/.module-strings"
    strings -a "$file" > "$marker_file"
    case "$name" in
        access_realrtsp|dolby_surround_decoder|headphone_channel_mixer|mono|dummy|file_logger|syslog|lua|vod_rtsp|stream_out_cycle|stream_out_rtp|rotate)
            printf '%s\\t%s\\n' "$name" "EXCLUDE_KNOWN_GPL" >> "$VU_AUDIT_DIR/module-license-screen.tsv"
            continue ;;
    esac
    if grep -Fq 'Licensed under the terms of the GNU General Public License' "$marker_file"; then
        printf '%s\\t%s\\n' "$name" "EXCLUDE_GPL_METADATA" >> "$VU_AUDIT_DIR/module-license-screen.tsv"
        continue
    fi
    if ! grep -Fq 'Licensed under the terms of the GNU Lesser General Public License, version 2.1 or later.' "$marker_file"; then
        printf '%s\\t%s\\n' "$name" "EXCLUDE_UNKNOWN_METADATA" >> "$VU_AUDIT_DIR/module-license-screen.tsv"
        continue
    fi
    printf '%s\\t%s\\n' "$name" "KEEP_LGPL_METADATA" >> "$VU_AUDIT_DIR/module-license-screen.tsv"
    ar t "$file" | sed "s/^/$name\\t/" >> "$VU_AUDIT_DIR/module-archive-members.tsv"
'''
s = s.replace(needle, guard + needle)
p.write_text(s)
# The upstream Gradle packaging tasks also copy Lua script assets, even
# when the native plugin is disabled. Do not copy them into the AAR.
p = Path("libvlc/build.gradle")
s = p.read_text()
for task in ("luaPlaylistCopy", "luaMetaCopy", "luaModuleCopy"):
    needle = "                task.dependsOn " + task + "\n"
    assert s.count(needle) == 1
    s = s.replace(needle, "")
p.write_text(s)
PY
git diff -- buildsystem/compile-libvlc.sh libvlc/build.gradle > "$audit/local-license-filter.patch"
git -C vlc grep -n -E 'VLC_MODULE_LICENSE|VLC_LICENSE_(GPL|LGPL)' -- include/vlc_plugin.h modules > "$audit/source-license-macros.txt"
printf 'module\tmetadata_screen\n' > "$audit/module-license-screen.tsv"
printf 'module\tarchive_member\n' > "$audit/module-archive-members.tsv"
./buildsystem/compile-libvlc.sh -a armeabi-v7a --license a --release
rm -f "$audit/.module-strings"
grep -q 'KEEP_LGPL_METADATA' "$audit/module-license-screen.tsv"
# Ensure the native paths required for the local playback use case survive.
for required in avi avcodec avformat mediacodec android_display mkv mp4 mjpeg; do
    grep -Fxq "$(printf '%s\tKEEP_LGPL_METADATA' "$required")" "$audit/module-license-screen.tsv" || { echo "Missing required playback module: $required"; exit 1; }
done
printf 'sdk.dir=%s\n' "$ANDROID_SDK" > local.properties
gradle --no-daemon :libvlc:assembleRelease
find libvlc/build/outputs/aar -type f -name '*.aar' -print > "$audit/aar-paths.txt"
test "$(wc -l < "$audit/aar-paths.txt")" -eq 1
aar="$(cat "$audit/aar-paths.txt")"
sha256sum "$aar" > "$audit/aar-sha256.txt"
unzip -l "$aar" > "$audit/aar-contents.txt"
unzip -Z1 "$aar" > "$audit/aar-entry-names.txt"
if grep -q '^assets/lua/' "$audit/aar-entry-names.txt"; then
  echo 'BLOCK: Lua assets still packaged.'
  exit 1
fi
unzip -p "$aar" jni/armeabi-v7a/libvlc.so > /tmp/libvlc-inspect.so
test -s /tmp/libvlc-inspect.so
file /tmp/libvlc-inspect.so > "$audit/abi.txt"
grep -q 'ARM' "$audit/abi.txt"
sha256sum /tmp/libvlc-inspect.so > "$audit/native-sha256.txt"
strings /tmp/libvlc-inspect.so | grep -E -- '(^.*license: (L?GPL)|--(enable|disable)-(gpl|nonfree|postproc)|Licensed under the terms of the GNU (Lesser )?General Public License|^\.\./configure)' > "$audit/native-license-config.txt" || true
find vlc -type f \( -name 'libvlcjni-modules.c' -o -name config.log -o -name config.mak -o -name config.h \) -print > "$audit/config-paths.txt"
find vlc libvlc -type f -name libvlcjni-modules.c -exec cat {} \; > "$audit/static-modules.c.txt"
test -s "$audit/static-modules.c.txt"
find vlc/contrib/arm-linux-androideabi -type f \( -name '*.pc' -o -name '*.a' \) | sort > "$audit/contrib-files.txt"
find vlc/contrib/tarballs -maxdepth 1 -type f -exec sha256sum {} + > "$audit/contrib-source-sha256.txt"
find vlc/contrib/src -name rules.mak -print | sort > "$audit/contrib-recipe-paths.txt"
# Preserve configuration and module evidence, not candidate binary.
tar -czf "$audit/configs.tar.gz" -T "$audit/config-paths.txt"
rm -f /tmp/libvlc-inspect.so
if grep -Eq -- '--enable-(gpl|nonfree)([[:space:]]|$)|license: GPL|Licensed under the terms of the GNU General Public License' "$audit/native-license-config.txt"; then
  echo 'BLOCK: GPL/nonfree indicators detected; no binary uploaded.'
  exit 1
fi
grep -q 'libavcodec license: LGPL' "$audit/native-license-config.txt"
grep -q 'libavformat license: LGPL' "$audit/native-license-config.txt"
echo 'Build completed; archive metadata screen passed. Full source and dependency review still required. No binary uploaded.'
