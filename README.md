# Android LibVLC build

Independent, unofficial build recipe for VideoLAN LibVLC 3.6.5 on Android ARMv7 (32-bit).

- Upstream: https://code.videolan.org/videolan/libvlcjni.git
- JNI source revision: `965e8648717076654f463ae64ee1d008d7ff282d`
- VLC base: `c9dde25a62c4612d71250c4eb845154e0ea9e13e`, with upstream JNI patches.
- Build environment: VideoLAN Android 3.0 CI image, tag `20250626142950`.
- License target: upstream `--license a` (LGPL 2.1-compatible contrib selection with advertising clauses). This is a target, not a certification.
- ABI: `armeabi-v7a`.

The first CI build produces audit evidence only. No binary is published until the actual VLC modules, linked dependencies, source correspondence, notices and relinking conditions have been reviewed. The stock upstream AAR is not a suitable substitute for this audit.

## Build
Use the GitHub Actions workflow on a standard Ubuntu runner. It fetches pinned upstream source, builds contribs from source (no prebuilt contrib cache), compiles LibVLC and packages a local candidate AAR. The build retains logs and source/module/configuration evidence for review. No credentials or application source are required.

Upstream software remains under its respective licenses. See [VideoLAN legal information](https://docs.videolan.me/vlc-user/en/support/faq/legalconcerns.html), [FFmpeg legal information](https://ffmpeg.org/legal.html), and [LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html). No affiliation with or endorsement by VideoLAN is implied.
