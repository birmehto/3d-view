# ScanForge

Offline Android 3D object scanner. Milestone 1 captures RGB frames, depth
(where available), camera pose and intrinsics to local storage. Reconstruction,
the 3D viewer and GLB export are later milestones and are **not** implemented
or faked in this build.

## Capture modes

The app checks the device at runtime and picks the best mode it can support.

| Mode | Requirements | What is captured |
| --- | --- | --- |
| `depth_ar` | ARCore + Depth API, 3072 MB RAM | RGB, 16-bit depth, ARCore pose, intrinsics |
| `rgb_ar` | ARCore without Depth API, 1024 MB RAM | RGB, ARCore pose, intrinsics |
| `rgb_camera` | Any camera (CameraX), 1024 MB RAM | RGB, rotation-vector orientation, approximate intrinsics |
| `none` | No usable camera | Nothing; the UI explains why |

Depth is not a hard requirement. Devices without ARCore still scan through the
CameraX path. Frames are never fabricated: `frames.jsonl` records
`depthAvailable:false` and `poseSource:"imu"` when metric data is unavailable,
so later photogrammetry knows exactly what it has.

ARCore is declared `optional` in the manifest, so the app installs on
unsupported devices and explains compatibility instead of being hidden.

## Requirements

- Flutter 3.50+ / Dart 3.14+
- Android SDK 36, minSdk 24, AGP 9.3, Kotlin 2.4, Java 21
- Android device or emulator with a camera (API 24+)

## Build and run

```bash
flutter pub get
flutter analyze
flutter test
flutter run                      # debug on a connected device
flutter build apk --debug        # build/app/outputs/flutter-apk/app-debug.apk
```

Install a built APK:

```bash
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb shell am start -n com.example.scanner/.MainActivity
```

## Using the app

1. **Home** lists local scans.
2. **New scan** runs the capability check: ARCore status, Depth API, camera,
   permission, RAM and the selected capture mode. Warnings are informational;
   only a missing camera, denied permission or insufficient RAM blocks capture.
3. **Live scan** shows the native preview with frame/time/size counters and
   Pause/Finish controls.
4. **Project details** shows the capture mode, frame count, storage use and the
   on-disk layout.

Camera permission is requested natively on first use. No internet permission is
declared; all data stays on the device.

## Storage layout

Everything lives under the app's private documents directory:

```
app_flutter/projects/<projectId>/
  images/frame_%06d.jpg
  depth/frame_%06d.bin          # depth_ar only, uint16 millimetres
  depth/frame_%06d_conf.bin     # optional confidence, when enabled
  frames.jsonl                  # one JSON record per frame
  metadata.json                 # project summary, written on finish
```

`frames.jsonl` fields (mode dependent): `index`, `timestampNs`,
`capturedAtMs`, `captureMode`, `image`, `imageWidth`, `imageHeight`,
`imageFormat`, `rotationDegrees`, `poseSource`, `pose`, `orientation`,
`intrinsics`, `depthAvailable`, `depth`, `quality`.

SQLite (`scanforge.db`) stores project metadata only; pixels and depth stay on
the filesystem. The schema is versioned with an `onUpgrade` migration.

## Coordinate conventions

- **ARCore modes** – `pose` is camera-to-world in ARCore's right-handed world
  frame. Intrinsics refer to the CPU RGB image dimensions.
- **CameraX mode** – no metric camera pose is invented. `orientation` is the
  Android `TYPE_ROTATION_VECTOR` quaternion at capture time, `rotationDegrees`
  is the sensor-to-display rotation, and intrinsics are approximate (fx = fy =
  500 px unless the camera exposes better values). This mode is intended for
  photogrammetry, not metric fusion.

## Tests

```bash
flutter test
```

Covers capability parsing and mode selection, blocking/warning logic, scan
progress/summary/event parsing, and scan state transitions. Native capture is
verified end-to-end on an emulator: JPEG frames, `frames.jsonl` and
`metadata.json` are written correctly for the CameraX path.

## Known limitations (Milestone 1)

- No point cloud, TSDF, mesh, texture, viewer or GLB export yet. `reconstruct`,
  `cancelReconstruction` and `exportModel` return `not_implemented` by design.
- ARCore preview/depth still needs validation on physical ARCore hardware; the
  available emulator only exercises the CameraX path.
- RGB-only captures cannot yield metric scale without a later reconstruction
  step.
- Portrait orientation only.

See `THIRD_PARTY_LICENSES.md` for dependency licensing.
