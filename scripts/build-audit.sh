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
test "$(git rev-parse HEAD^{tree})" = 962235e79cbaafe88055d38eba089a4f73117667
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
test "$(git -C vlc rev-parse HEAD^{tree})" = 51cd6594e1e0fde1173801b1b0e1ce0df9dd216c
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
# ZVBI 0.2.35 includes GPL-only packet-830.c in its static library.
assert s.count("--enable-zvbi") == 2
s = s.replace("--enable-zvbi", "--disable-zvbi")
needle = '    symbols=$("\u0024{CROSS_TOOLS}nm" -g $file)'
# Use the unique archive loop anchor from the pinned upstream script.
assert s.count(needle) == 1
guard = '''    # Inspect the license metadata actually embedded in the archive.
    # Known GPL modules are denied even if metadata is absent.
    marker_file="$VU_AUDIT_DIR/.module-strings"
    strings -a "$file" > "$marker_file"
    case "$name" in
        access_realrtsp|dolby_surround_decoder|headphone_channel_mixer|mono|dummy|file_logger|syslog|lua|vod_rtsp|stream_out_cycle|stream_out_rtp|rotate|hqdn3d|deinterlace|zvbi)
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
# Preserve actual linker selection rather than inferring it from a list of -l flags.
p = Path("libvlc/jni/Android.mk")
s = p.read_text()
needle = 'LOCAL_LDFLAGS := -L$(VLC_CONTRIB)/lib'
assert s.count(needle) == 1
s = s.replace(needle, needle + '\nLOCAL_LDFLAGS += -Wl,-Map,/work/audit/libvlc-link.map')
p.write_text(s)
from pathlib import Path
import re
def cut(s, start, end):
    assert s.count(start) == 1 and s.count(end) == 1, (start,end)
    i = s.index(start); j = s.index(end,i)
    return s[:i] + s[j:]
p = Path("libvlc/src/org/videolan/libvlc/RendererDiscoverer.java")
s = p.read_text()
assert "under the terms of the GNU General Public License" in s
p.unlink()
p = Path("libvlc/jni/libvlcjni.c")
s = p.read_text()
s = cut(s, '    GET_CLASS(fields.RendererDiscoverer.clazz,', '    GET_CLASS(fields.Dialog.clazz,')
s = cut(s, '    GET_ID(GetStaticMethodID,\n           fields.RendererDiscoverer.createDescriptionFromNativeID,', '    GET_ID(GetStaticMethodID,\n           fields.Dialog.displayErrorFromNativeID,')
for line in ('    (*env)->DeleteGlobalRef(env, fields.RendererDiscoverer.clazz);\n', '    (*env)->DeleteGlobalRef(env, fields.RendererDiscoverer.Description.clazz);\n'):
    assert s.count(line) == 1
    s = s.replace(line, "")
assert "RendererDiscoverer" not in s
p.write_text(s)
p = Path("libvlc/jni/libvlcjni-rendererdiscoverer.c")
s = p.read_text()
# Retain the original LGPL header and RendererItem release function used by
# MediaPlayer/DisplayManager, but remove the JNI discovery entry points.
s = cut(s, "static const libvlc_event_type_t rd_events[]", "void\nJava_org_videolan_libvlc_RendererItem_nativeReleaseItem")
assert "RendererDiscoverer" not in s and "RendererItem_nativeReleaseItem" in s
p.write_text(s)
p = Path("libvlc/jni/utils.h")
s = p.read_text()
block = """    struct {
        struct {
            jclass clazz;
        } Description;
        jclass clazz;
        jmethodID createDescriptionFromNativeID;
        jmethodID createItemFromNativeID;
    } RendererDiscoverer;
"""
assert s.count(block) == 1
p.write_text(s.replace(block, ""))
for p in Path("libvlc").rglob("*"):
    if p.is_file() and p.suffix in (".java",".c",".h",".mk"):
        assert "RendererDiscoverer" not in p.read_text(errors="replace"), str(p)
print("Local renderer discovery exclusion source checks passed")
# Separate JNI linkage evidence.
p = Path("libvlc/jni/Android.mk")
s = p.read_text()
needle = "LOCAL_LDLIBS := -llog"
assert s.count(needle) == 1
s = s.replace(needle, "LOCAL_LDFLAGS += -Wl,-Map,/work/audit/libvlcjni-link.map\n" + needle)
p.write_text(s)
PY
git diff -- buildsystem/compile-libvlc.sh libvlc/build.gradle libvlc/jni/Android.mk libvlc/jni/libvlcjni.c libvlc/jni/libvlcjni-rendererdiscoverer.c libvlc/jni/utils.h libvlc/src/org/videolan/libvlc/RendererDiscoverer.java > "$audit/local-license-filter.patch"
git -C vlc grep -n -E 'VLC_MODULE_LICENSE|VLC_LICENSE_(GPL|LGPL)' -- include/vlc_plugin.h modules > "$audit/source-license-macros.txt"
printf 'module\tmetadata_screen\n' > "$audit/module-license-screen.tsv"
printf 'module\tarchive_member\n' > "$audit/module-archive-members.tsv"
./buildsystem/compile-libvlc.sh -a armeabi-v7a --license a --release
rm -f "$audit/.module-strings"
test -s "$audit/libvlc-link.map"
test -s "$audit/libvlcjni-link.map"
if grep -Eq '^(hqdn3d|deinterlace|zvbi)[[:space:]]+KEEP_' "$audit/module-license-screen.tsv"; then
    echo 'BLOCK: modules with GPL implementation headers retained.'
    exit 1
fi
if grep -Eq '/lib(hqdn3d|deinterlace|zvbi)_plugin\.a\(|/libzvbi\.a\(' "$audit/libvlc-link.map"; then
    echo 'BLOCK: excluded plugin occurs in final linker map.'
    exit 1
fi
# Compiler-generated dependency records reveal included headers, including
# headers with licenses different from their containing plugin metadata.
# Records cover all compiled modules, including those excluded from final link.
find vlc/build-android-arm-linux-androideabi -type f \
  \( -name '*.Plo' -o -name '*.Po' -o -name '*.d' \) -print0 > "$root/compile-deps.paths"
test -s "$root/compile-deps.paths"
tar -czf "$audit/compile-deps.tar.gz" --null -T "$root/compile-deps.paths"
find vlc/contrib/contrib-android-arm-linux-androideabi -type f \
  \( -name 'CMakeCache.txt' -o -name 'compile_commands.json' -o -name 'link.txt' -o -name 'meson-info.json' -o -name 'intro-targets.json' -o -name 'config.log' -o -name 'config.mak' \) -print0 > "$root/contrib-config.paths"
tar -czf "$audit/contrib-build-configs.tar.gz" --null -T "$root/contrib-config.paths"
# Inventory target archive members. Some archives may be supplied on the
# linker command line but not contribute an object: the map resolves this.
# Record original compilation units from archive DWARF where available.
# This helps resolve duplicate and libtool-renamed object basenames.
# Absence of debug info is not a license pass; warnings stay in evidence.
readelf --version > "$audit/readelf-version.txt"
: > "$audit/dwarf-warnings.txt"
: > "$audit/archive-compilation-units.txt"
while IFS= read -r -d '' archive; do
    printf '\nARCHIVE %s\n' "$archive" >> "$audit/archive-compilation-units.txt"
    if ! readelf --debug-dump=info --dwarf-depth=1 "$archive" 2>> "$audit/dwarf-warnings.txt" | awk '/^File:|Compilation Unit @|DW_TAG_compile_unit|DW_AT_name|DW_AT_comp_dir/' >> "$audit/archive-compilation-units.txt"; then
        printf 'DWARF_READ_FAILED %s\n' "$archive" >> "$audit/dwarf-warnings.txt"
    fi
done < <(find vlc/build-android-arm-linux-androideabi/install/lib/vlc/plugins vlc/contrib/arm-linux-androideabi/lib -maxdepth 1 -type f -name '*.a' -print0; find vlc/build-android-arm-linux-androideabi/src/.libs vlc/build-android-arm-linux-androideabi/lib/.libs vlc/build-android-arm-linux-androideabi/compat/.libs -maxdepth 1 -type f -name '*.a' -print0)
test -s "$audit/archive-compilation-units.txt"
printf 'archive\tmember\n' > "$audit/contrib-archive-members.tsv"
while IFS= read -r -d '' archive; do
    ar t "$archive" | sed "s/^/$(basename "$archive")\t/" >> "$audit/contrib-archive-members.tsv"
done < <(find vlc/contrib/arm-linux-androideabi/lib -maxdepth 1 -type f -name '*.a' -print0)
# NDK runtime and toolchain notices are separate from contrib license files.
find "$ANDROID_NDK" -maxdepth 2 -type f \( -iname 'notice*' -o -iname 'license*' \) -print0 > "$root/ndk-notice.paths"
tar -czf "$audit/ndk-notices.tar.gz" --null -T "$root/ndk-notice.paths"
grep -q 'KEEP_LGPL_METADATA' "$audit/module-license-screen.tsv"
# Ensure the native paths required for the local playback use case survive.
for required in avi avcodec avformat mediacodec android_display mkv mp4 mjpeg; do
    grep -Fxq "$(printf '%s\tKEEP_LGPL_METADATA' "$required")" "$audit/module-license-screen.tsv" || { echo "Missing required playback module: $required"; exit 1; }
done
printf 'sdk.dir=%s\n' "$ANDROID_SDK" > local.properties
# Maven Central may temporarily rate-limit shared hosted runner IPs.
# Retry only transient network failures, never compilation/license failures.
gradle_ok=0
for attempt in 1 2 3 4 5; do
  echo "Gradle packaging attempt $attempt/5"
  if gradle --no-daemon :libvlc:assembleRelease 2>&1 | tee "$audit/gradle-attempt-$attempt.log"; then
    gradle_ok=1
    break
  fi
  if ! grep -Eqi 'status code (429|502|503|504)|Too Many Requests|Connection reset|Read timed out|Connect timed out' "$audit/gradle-attempt-$attempt.log"; then
    echo 'Non-transient Gradle error; stopping.'
    exit 1
  fi
  if [ "$attempt" -lt 5 ]; then
    delay=$((60 * 2 ** (attempt - 1)))
    echo "Temporary repository/network failure; retry in $delay seconds."
    sleep "$delay"
  fi
done
test "$gradle_ok" -eq 1
find libvlc/build/outputs/aar -type f -name '*.aar' -print > "$audit/aar-paths.txt"
test "$(wc -l < "$audit/aar-paths.txt")" -eq 1
aar="$(cat "$audit/aar-paths.txt")"
sha256sum "$aar" > "$audit/aar-sha256.txt"
unzip -l "$aar" > "$audit/aar-contents.txt"
unzip -Z1 "$aar" > "$audit/aar-entry-names.txt"
# Inspect both managed and JNI binary, rather than only Native plugin metadata.
python3 - "$aar" <<'PY'
import io, sys, zipfile
from pathlib import Path
with zipfile.ZipFile(sys.argv[1]) as z:
    with zipfile.ZipFile(io.BytesIO(z.read("classes.jar"))) as classes:
        assert not any("RendererDiscoverer" in n for n in classes.namelist())
        assert not any(b"org/videolan/libvlc/RendererDiscoverer" in classes.read(n) for n in classes.namelist() if n.endswith(".class"))
    b = z.read("jni/armeabi-v7a/libvlcjni.so")
    assert b"org/videolan/libvlc/RendererDiscoverer" not in b
    assert b"Java_org_videolan_libvlc_RendererDiscoverer_" not in b
cfg = Path("vlc/contrib/contrib-android-arm-linux-androideabi/ffmpeg/config.h").read_text()
for flag in ("GPL", "NONFREE", "VERSION3", "POSTPROC", "AVFILTER"):
    assert "#define CONFIG_" + flag + " 0" in cfg, flag
print("Managed, JNI and FFmpeg exclusion checks passed.")
PY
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
python3 - "$audit/contrib-source-sha256.txt" <<'PY'
import hashlib, sys
from pathlib import Path
rows = sorted(Path(sys.argv[1]).read_text().splitlines())
assert len(rows) == 54, len(rows)
assert hashlib.sha256(("\n".join(rows)+"\n").encode()).hexdigest() == "437a5dd5b5056cd5820a9ee58b2d7b021f9aa532fc1cb8282c2b9e2cfdaef0dc", "Contrib source hashes differ from Build #9"
PY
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
echo 'Build completed; archive metadata screen passed. Full source and dependency review still required.'

# Internal test delivery ONLY; public CI never uploads a plaintext AAR.
# The recipient certificate is public, its private key stays on the lab.
bundle="$root/internal-test"
mkdir -p "$bundle/source"
cp "$aar" "$bundle/libvlc-3.6.5-armv7-test.aar"
cp /build-audit.sh "$bundle/source/build-audit.sh"
cp "$audit/local-license-filter.patch" "$bundle/source/"
git archive --format=tar.gz --prefix=libvlcjni/ HEAD > "$bundle/source/libvlcjni.tar.gz"
git -C vlc archive --format=tar.gz --prefix=vlc/ HEAD > "$bundle/source/vlc-patched.tar.gz"
tar -cf "$bundle/source/contrib-downloads.tar" vlc/contrib/tarballs
find vlc/extras/tools -maxdepth 1 -type f \( -name '*.tar*' -o -name '*.zip' \) -print0 > "$root/tool-download-paths"
tar -cf "$bundle/source/tool-downloads.tar" --null -T "$root/tool-download-paths"
# Collect actual source license/notice files for review. Not a complete
# per-file legal audit; retain full source separately inside the envelope.
find vlc/contrib/contrib-android-arm-linux-androideabi -maxdepth 4 -type f \
  \( -iname 'copying*' -o -iname 'license*' -o -iname 'notice*' -o -iname 'copyright*' -o -iname 'patents*' \) -print0 > "$root/license-paths"
find vlc libvlc -maxdepth 1 -type f \
  \( -iname 'copying*' -o -iname 'license*' -o -iname 'notice*' -o -iname 'copyright*' \) -print0 >> "$root/license-paths"
test -s "$root/license-paths"
tar -czf "$audit/source-license-files.tar.gz" --null -T "$root/license-paths"
cp "$audit/source-license-files.tar.gz" "$bundle/source/"
cp "$audit/configs.tar.gz" "$bundle/source/"
for evidence in libvlc-link.map compile-deps.tar.gz contrib-build-configs.tar.gz contrib-archive-members.tsv ndk-notices.tar.gz archive-compilation-units.txt dwarf-warnings.txt readelf-version.txt; do
    cp "$audit/$evidence" "$bundle/source/"
done
cp "$audit/static-modules.c.txt" "$bundle/source/"
cp "$audit/module-license-screen.tsv" "$bundle/source/"
cp "$audit/contrib-source-sha256.txt" "$bundle/source/"
cp "$audit/toolchain.txt" "$bundle/source/"
cp "$audit/vlc-revision.txt" "$bundle/source/"
cp "$audit/image-digests.txt" "$bundle/source/"
# Retain actual post-patch and generated input evidence in the encrypted bundle.
# Never add this expanded evidence or any plaintext binary to the public audit directory.
cp "$audit/libvlcjni-link.map" "$bundle/source/"
python3 - "$bundle/source/contrib-actual-inputs.tar.gz" <<'PY'
import os, re, sys, tarfile
from pathlib import Path
root = Path.cwd()
contrib = root / "vlc/contrib/contrib-android-arm-linux-androideabi"
installed = root / "vlc/contrib/arm-linux-androideabi/include"
ndk = Path(os.environ["ANDROID_NDK"]) / "sources/android/cpufeatures"
suffix = re.compile(r"\.(?:c|cc|cpp|cxx|h|hh|hpp|hxx|inc|inl|tcc|s|asm|in|y|l|cmake|d|plo|po|m4|mk|py|pl|sh)$", re.I)
name = re.compile(r"^(?:Makefile(?:\..*)?|CMakeLists\.txt|meson\.build|configure(?:\.ac|\.in)?|(?:COPYING|LICENSE|LICENCE|NOTICE|PATENTS|COPYRIGHT)(?:[._-].*)?)$", re.I)
count = 0
with tarfile.open(sys.argv[1], "w:gz", compresslevel=3, dereference=False) as t:
    for folder in (contrib, installed):
        assert folder.is_dir(), folder
        for f in folder.rglob("*"):
            if not f.is_file() and not f.is_symlink(): continue
            if installed in f.parents or suffix.search(f.name) or name.match(f.name):
                t.add(f, arcname=str(f.relative_to(root)), recursive=False)
                count += 1
    for f in (ndk / "cpu-features.c", ndk / "cpu-features.h"):
        assert f.is_file(), f
        t.add(f, arcname="ndk-cpufeatures/" + f.name, recursive=False)
        count += 1
    generated_version = [f for f in (root / "vlc/include/vlc/libvlc_version.h", root / "vlc/build-android-arm-linux-androideabi/include/vlc/libvlc_version.h") if f.is_file()]
    assert generated_version, "Missing generated LibVLC version header"
    for f in (root / "vlc/src/revision.c", *generated_version):
        assert f.is_file(), f
        t.add(f, arcname=str(f.relative_to(root)), recursive=False)
        count += 1
    for f in (root / "vlc/build-android-arm-linux-androideabi/ndk").glob("*"):
        if f.is_file() and suffix.search(f.name):
            t.add(f, arcname=str(f.relative_to(root)), recursive=False)
            count += 1
assert count > 1000, count
print("Retained actual source/header/config/dependency entries:", count)
PY
printf '%s\n' 'Internal lab candidate only. Not approved for public binary distribution or production use.' > "$bundle/STATUS.txt"
(cd "$bundle" && find . -type f -print0 | sort -z | xargs -0 sha256sum > "$root/internal-test-sha256.txt")
cp "$root/internal-test-sha256.txt" "$bundle/SHA256SUMS"
tar -cf "$root/internal-test.tar" -C "$bundle" .
sha256sum "$root/internal-test.tar" > "$audit/internal-test-plaintext-sha256.txt"
cat > "$root/recipient.pem" <<'PEM'
-----BEGIN CERTIFICATE-----
MIIERTCCAq2gAwIBAgIUePnd3kC1gyMQLKNagl9TWtqdeLEwDQYJKoZIhvcNAQEL
BQAwMjEwMC4GA1UEAwwnTGliVkxDIGludGVybmFsIHRlc3QgYXJ0aWZhY3QgcmVj
aXBpZW50MB4XDTI2MTIwNTEyNTI1N1oXDTI2MTIxOTEyNTI1N1owMjEwMC4GA1UE
AwwnTGliVkxDIGludGVybmFsIHRlc3QgYXJ0aWZhY3QgcmVjaXBpZW50MIIBojAN
BgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEA0o9klnX2+oW0FL/4UP1/XYbyMbFX
ftvs9pqumAs2D3yrSjd+ZbEWP5ncc31Zme+iSgnpk5bM03FxcDdcUvhi5p4hLA2B
GVkBmFv8FjAjIkItgxbPRLt+/Nvc7pVJdGlsJSQRHV1czYnkh1iz8nMr2Dgn7mtu
1GdTzFGkMRmqx8QrDfaozrz6S0a8kO/i9yJpQc54ePY/uIN1jzgv7lQEKdWE9tGM
Slt0zt1wk8iWlk1QGvxIrYvaesy365shqD4crccly69XGw3UmSFoWY5RtBCFC05Q
mHpQUCzYJcMp/TnYFhuOt32Hq9xGf7yJtA4aYYS6oPBHQi49FazuQATOM9AG1xMk
W7E2onOmrJKJqyIZrbgNrCDJbzeFOfajHDTernQ2nfEqxWBkg+2+0RD6niBJyQsH
VYhuUzPFMfOa7f+tt3MCuHg5Qi3Ajh85Okyfl3FzxmKn+EmXVjO02IeZe1Ixr+ow
765mC86XoPxNb8/7q1omEROVIytFJcaO1tKTAgMBAAGjUzBRMB0GA1UdDgQWBBQP
ZtUhegI7QwoXW+WTV8Pp6AULUTAfBgNVHSMEGDAWgBQPZtUhegI7QwoXW+WTV8Pp
6AULUTAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBgQAPq/K1YWRG
+UpEQP3i9MHJjtFBU9Lcb0Ahp1avpUNyU4cWq9baqjTM46tw2FchvAUvNrCPuMzm
qFNYYE+G2IYKgCdDxFQpvyOR6ie2youU82/e4a7sLXPthoH5Bn38S9aiyOSm618O
QYMPU4DDdSdB/d7iYHbv+nkNMTh6O0AyIV8s2Se7hsm2Cai05pkGRBq0IZHZhjYY
nIzJpX/FL+yv2YKOtNQvLM6OUn3yANxvnkXx8vHR42FD/pPRTcEp86bgqYnQLjXJ
H+O66NzH7mahlK3IK4u7gwKier7s2+AAMWgsPEasEECOdKJSJEc9y2GqfVQEx6td
JLOy5E93uZZQmbGncMz680tbHDv5f6dmnTdG0pAPGLi56vMGXe5Yi4mzEy+o5HsS
9XL420Y7OKw/O+tTubr9DxwYSiitra8RWsK3xfRTyY1CIExcpyDTF8ffsbyULbps
QQtOu26kQLgfeDZbW0Xz89o3IN1x6q5Frt32YKYgQFWx1cnXzSWUbyY=
-----END CERTIFICATE-----
PEM
openssl cms -encrypt -binary -aes-256-gcm -in "$root/internal-test.tar" -outform DER -out "$audit/internal-test.cms" "$root/recipient.pem"
sha256sum "$audit/internal-test.cms" > "$audit/internal-test-cms-sha256.txt"
echo 'Encrypted internal candidate and source evidence prepared; no plaintext binary published.'
