# Third-party licenses

ScanForge is an offline app. No third-party service is contacted at runtime.
The following components are bundled or linked into the build.

## Dart / Flutter packages

| Package | Version | License |
| --- | --- | --- |
| Flutter SDK / `material_ui` | 3.50.1 / 1.12.0 | BSD 3-Clause (Flutter Authors) |
| `flutter_riverpod` | 3.5.0 | MIT |
| `go_router` | 18.1.5 | BSD 3-Clause (Flutter Authors) |
| `sqflite` | 2.4.6 | BSD 2-Clause (Alexandre Roux Tekartik) |
| `path_provider` | 2.1.6 | BSD 3-Clause (Flutter Authors) |
| `path` | 1.9.1 | BSD 3-Clause (Dart project authors) |
| `flutter_lints` (dev) | 6.0.0 | BSD 3-Clause (Flutter Authors) |

## Android native

| Component | Version | License |
| --- | --- | --- |
| Google ARCore SDK (`com.google.ar:core`) | 1.57.0 | Google ARCore SDK license / Additional Terms of Service (proprietary) |
| AndroidX CameraX (`camera-core`, `camera-camera2`, `camera-lifecycle`, `camera-view`) | 1.7.0 | Apache License 2.0 |
| AndroidX / Jetpack libraries | as resolved by Gradle | Apache License 2.0 |
| Kotlin standard library & toolchain | 2.4.20 | Apache License 2.0 |
| Android Gradle Plugin / Gradle | 9.3.1 / 9.5.0 | Apache License 2.0 |

## Notes

- ARCore is proprietary and is installed/updated through Google Play Services
  for AR. It is declared `optional` in the manifest; the app remains usable
  without it through the CameraX capture path.
- Full license texts are available from each project's distribution:
  Flutter (`LICENSE` in the SDK), pub packages (`~/.pub-cache/hosted/pub.dev/<pkg>/LICENSE`),
  AndroidX and CameraX (Maven artifacts include `LICENSE`/`NOTICE`), and
  ARCore (Google ARCore SDK download).
