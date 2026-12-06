import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/mesh_3d.dart';

enum RenderMode3D {
  shaded('Mesh'),
  points('Points'),
  wireframe('Wireframe');

  const RenderMode3D(this.label);
  final String label;
}

class Model3DController extends ChangeNotifier {
  Model3DController({
    this.yaw = 0.55,
    this.pitch = 0.38,
    this.zoom = 1.0,
    this.panX = 0.0,
    this.panY = 0.0,
    this.renderMode = RenderMode3D.shaded,
    this.showGrid = true,
    this.showCameras = true,
    this.autoRotate = false,
    this.pointSize = 3.2,
  });

  double yaw;
  double pitch;
  double zoom;
  double panX;
  double panY;
  RenderMode3D renderMode;
  bool showGrid;
  bool showCameras;
  bool autoRotate;
  double pointSize;

  double _defaultYaw = 0.55;
  double _defaultPitch = 0.28;

  void fitToModel(Model3D model) {
    if (model.cameras.isNotEmpty) {
      var avgX = 0.0;
      var avgY = 0.0;
      var avgZ = 0.0;
      for (final c in model.cameras) {
        avgX += c.positionX - model.centerX;
        avgY += c.positionY - model.centerY;
        avgZ += c.positionZ - model.centerZ;
      }
      avgX /= model.cameras.length;
      avgY /= model.cameras.length;
      avgZ /= model.cameras.length;
      if (avgX * avgX + avgZ * avgZ > 1e-5) {
        _defaultYaw = math.atan2(-avgX, avgZ) + 0.22;
        _defaultPitch = (math.atan2(
                  avgY,
                  math.sqrt(avgX * avgX + avgZ * avgZ),
                ) +
                0.15)
            .clamp(-1.2, 1.2);
        yaw = _defaultYaw;
        pitch = _defaultPitch;
      }
    }
  }

  void resetView() {
    yaw = _defaultYaw;
    pitch = _defaultPitch;
    zoom = 1.0;
    panX = 0.0;
    panY = 0.0;
    notifyListeners();
  }

  void setRenderMode(RenderMode3D mode) {
    if (renderMode == mode) return;
    renderMode = mode;
    notifyListeners();
  }

  void toggleGrid() {
    showGrid = !showGrid;
    notifyListeners();
  }

  void toggleCameras() {
    showCameras = !showCameras;
    notifyListeners();
  }

  void toggleAutoRotate() {
    autoRotate = !autoRotate;
    notifyListeners();
  }

  void setPointSize(double size) {
    pointSize = size.clamp(1.5, 8.0);
    notifyListeners();
  }

  void orbit(double dYaw, double dPitch) {
    yaw += dYaw;
    pitch = (pitch + dPitch).clamp(-1.48, 1.48);
    notifyListeners();
  }

  void pan(double dx, double dy) {
    panX += dx;
    panY += dy;
    notifyListeners();
  }

  void zoomBy(double factor) {
    zoom = (zoom * factor).clamp(0.25, 12.0);
    notifyListeners();
  }
}

/// Interactive hardware-accelerated 3D point cloud & mesh viewport built on
/// pure Flutter Canvas (`drawVertices` / `drawRawPoints`) so it runs on every
/// platform without WebView or native GL plugins.
class Model3DViewport extends StatefulWidget {
  const Model3DViewport({
    super.key,
    required this.model,
    this.controller,
    this.compact = false,
  });

  final Model3D model;
  final Model3DController? controller;
  final bool compact;

  @override
  State<Model3DViewport> createState() => _Model3DViewportState();
}

class _Model3DViewportState extends State<Model3DViewport>
    with SingleTickerProviderStateMixin {
  late final Model3DController _ownController;
  late final AnimationController _ticker;

  Model3DController get _ctrl => widget.controller ?? _ownController;

  double _startZoom = 1.0;
  Offset _lastFocal = Offset.zero;
  int _pointerCount = 0;
  bool _interacting = false;

  @override
  void initState() {
    super.initState();
    _ownController = Model3DController(
      autoRotate: widget.compact,
      showCameras: !widget.compact,
    );
    _ctrl.fitToModel(widget.model);
    _ctrl.addListener(_onControllerChanged);
    _ticker = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 60),
    )..addListener(_onTick);
    if (_ctrl.autoRotate) _ticker.repeat();
  }

  @override
  void didUpdateWidget(covariant Model3DViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _ownController).removeListener(
        _onControllerChanged,
      );
      _ctrl.addListener(_onControllerChanged);
    }
    if (oldWidget.model != widget.model && !widget.model.isEmpty) {
      _ctrl.fitToModel(widget.model);
    }
    if (_ctrl.autoRotate && !_ticker.isAnimating) {
      _ticker.repeat();
    } else if (!_ctrl.autoRotate && _ticker.isAnimating) {
      _ticker.stop();
    }
  }

  void _onControllerChanged() {
    if (_ctrl.autoRotate && !_ticker.isAnimating) {
      _ticker.repeat();
    } else if (!_ctrl.autoRotate && _ticker.isAnimating) {
      _ticker.stop();
    }
    if (mounted) setState(() {});
  }

  void _onTick() {
    if (!_ctrl.autoRotate || _interacting) return;
    _ctrl.yaw += 0.0045;
    setState(() {});
  }

  @override
  void dispose() {
    _ticker.dispose();
    _ctrl.removeListener(_onControllerChanged);
    _ownController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (widget.model.isEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFF0A1018),
          borderRadius: BorderRadius.circular(widget.compact ? 18 : 0),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.view_in_ar_outlined,
                size: 38,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                'No 3D geometry could be built from these frames.',
                style: TextStyle(color: scheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return Listener(
      onPointerSignal: (event) {
        if (event is PointerScrollEvent) {
          final factor = event.scrollDelta.dy > 0 ? 0.9 : 1.1;
          _ctrl.zoomBy(factor);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: _ctrl.resetView,
        onScaleStart: (details) {
          _interacting = true;
          _startZoom = _ctrl.zoom;
          _lastFocal = details.localFocalPoint;
          _pointerCount = details.pointerCount;
        },
        onScaleUpdate: (details) {
          final delta = details.localFocalPoint - _lastFocal;
          _lastFocal = details.localFocalPoint;

          if (details.pointerCount >= 2 || _pointerCount >= 2) {
            _ctrl.zoom = (_startZoom * details.scale).clamp(0.25, 12.0);
            _ctrl.pan(delta.dx, delta.dy);
          } else {
            _ctrl.orbit(delta.dx * 0.0085, delta.dy * 0.0085);
          }
        },
        onScaleEnd: (_) {
          _interacting = false;
          _pointerCount = 0;
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(widget.compact ? 18 : 0),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(0, -0.15),
                radius: 1.15,
                colors: [Color(0xFF132030), Color(0xFF070B10)],
              ),
            ),
            child: CustomPaint(
              painter: _Model3DPainter(
                model: widget.model,
                yaw: _ctrl.yaw,
                pitch: _ctrl.pitch,
                zoom: _ctrl.zoom,
                panX: _ctrl.panX,
                panY: _ctrl.panY,
                renderMode: _ctrl.renderMode,
                showGrid: _ctrl.showGrid,
                showCameras: _ctrl.showCameras,
                pointSize: _ctrl.pointSize,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProjResult {
  _ProjResult(this.x, this.y, this.depth);
  final double x;
  final double y;
  final double depth;
}

class _Model3DPainter extends CustomPainter {
  _Model3DPainter({
    required this.model,
    required this.yaw,
    required this.pitch,
    required this.zoom,
    required this.panX,
    required this.panY,
    required this.renderMode,
    required this.showGrid,
    required this.showCameras,
    required this.pointSize,
  });

  final Model3D model;
  final double yaw;
  final double pitch;
  final double zoom;
  final double panX;
  final double panY;
  final RenderMode3D renderMode;
  final bool showGrid;
  final bool showCameras;
  final double pointSize;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;

    final cx = size.width * 0.5 + panX;
    final cy = size.height * 0.5 + panY;
    final minDim = math.min(size.width, size.height);
    final cameraDist = model.radius * 3.1;
    final fovScale = minDim * 1.15 * zoom;

    final cyaw = math.cos(yaw);
    final syaw = math.sin(yaw);
    final cpitch = math.cos(pitch);
    final spitch = math.sin(pitch);

    _ProjResult? project(double wx, double wy, double wz) {
      final dx = wx - model.centerX;
      final dy = wy - model.centerY;
      final dz = wz - model.centerZ;

      final rx = dx * cyaw + dz * syaw;
      final rz1 = -dx * syaw + dz * cyaw;
      final ry = dy * cpitch - rz1 * spitch;
      final rz = dy * spitch + rz1 * cpitch;

      final depth = cameraDist - rz;
      if (depth <= model.radius * 0.12) return null;
      final persp = fovScale / depth;
      return _ProjResult(cx + rx * persp, cy - ry * persp, depth);
    }

    // 1. Ground Grid & Axes
    if (showGrid) {
      _drawGridAndAxes(
        canvas,
        project,
        model.centerX,
        model.minY,
        model.centerZ,
        model.radius,
      );
    }

    // 2. Transform all vertices once into screen-space buffers.
    final vCount = model.vertexCount;
    final sx = Float32List(vCount);
    final sy = Float32List(vCount);
    final sz = Float32List(vCount);
    final valid = Uint8List(vCount);
    final litColors = Int32List(vCount);

    const lx = 0.42;
    const ly = 0.68;
    const lz = 0.60;

    final pos = model.positions;
    final norm = model.normals;
    final col = model.colors;

    for (var i = 0; i < vCount; i++) {
      final p = i * 3;
      final dx = pos[p] - model.centerX;
      final dy = pos[p + 1] - model.centerY;
      final dz = pos[p + 2] - model.centerZ;

      final rx = dx * cyaw + dz * syaw;
      final rz1 = -dx * syaw + dz * cyaw;
      final ry = dy * cpitch - rz1 * spitch;
      final rz = dy * spitch + rz1 * cpitch;

      final depth = cameraDist - rz;
      if (depth > model.radius * 0.12) {
        final persp = fovScale / depth;
        valid[i] = 1;
        sx[i] = cx + rx * persp;
        sy[i] = cy - ry * persp;
        sz[i] = depth;

        final nx0 = norm[p];
        final ny0 = norm[p + 1];
        final nz0 = norm[p + 2];
        final rnx = nx0 * cyaw + nz0 * syaw;
        final rnz1 = -nx0 * syaw + nz0 * cyaw;
        final rny = ny0 * cpitch - rnz1 * spitch;
        final rnz = ny0 * spitch + rnz1 * cpitch;

        final ndotl = (rnx * lx + rny * ly + rnz * lz).abs();
        final shade = (0.45 + 0.55 * ndotl).clamp(0.35, 1.12);
        final argb = col[i];
        final r = (((argb >> 16) & 0xFF) * shade).round().clamp(0, 255);
        final g = (((argb >> 8) & 0xFF) * shade).round().clamp(0, 255);
        final b = ((argb & 0xFF) * shade).round().clamp(0, 255);
        litColors[i] = (0xFF << 24) | (r << 16) | (g << 8) | b;
      }
    }

    final effectiveMode = (renderMode != RenderMode3D.points && !model.hasMesh)
        ? RenderMode3D.points
        : renderMode;

    if (effectiveMode == RenderMode3D.points) {
      _drawPointCloud(canvas, vCount, valid, sx, sy, sz, litColors);
    } else if (effectiveMode == RenderMode3D.shaded) {
      _drawShadedMesh(canvas, sx, sy, sz, valid, litColors);
    } else {
      _drawWireframe(canvas, sx, sy, sz, valid, litColors);
    }

    // 3. Camera trajectory & frustums
    if (showCameras && model.cameras.isNotEmpty) {
      _drawCameras(canvas, project);
    }
  }

  void _drawPointCloud(
    Canvas canvas,
    int vCount,
    Uint8List valid,
    Float32List sx,
    Float32List sy,
    Float32List sz,
    Int32List litColors,
  ) {
    final order = <int>[];
    for (var i = 0; i < vCount; i++) {
      if (valid[i] == 1) order.add(i);
    }
    if (order.isEmpty) return;
    order.sort((a, b) => sz[b].compareTo(sz[a]));

    final n = order.length;
    final verts = Float32List(n * 6);
    final colors = Int32List(n * 3);
    final r = pointSize * 0.62;
    const h = 0.866;

    for (var k = 0; k < n; k++) {
      final idx = order[k];
      final x = sx[idx];
      final y = sy[idx];
      final c = litColors[idx];
      final vo = k * 6;
      verts[vo] = x;
      verts[vo + 1] = y - r;
      verts[vo + 2] = x - r * h;
      verts[vo + 3] = y + r * 0.5;
      verts[vo + 4] = x + r * h;
      verts[vo + 5] = y + r * 0.5;
      final co = k * 3;
      colors[co] = c;
      colors[co + 1] = c;
      colors[co + 2] = c;
    }

    final uiVerts = ui.Vertices.raw(
      ui.VertexMode.triangles,
      verts,
      colors: colors,
    );
    canvas.drawVertices(uiVerts, ui.BlendMode.srcOver, Paint());
    uiVerts.dispose();
  }

  void _drawShadedMesh(
    Canvas canvas,
    Float32List sx,
    Float32List sy,
    Float32List sz,
    Uint8List valid,
    Int32List litColors,
  ) {
    final indices = model.indices;
    final triCount = indices.length ~/ 3;
    final visibleTris = <int>[];
    final triDepths = Float32List(triCount);

    for (var t = 0; t < triCount; t++) {
      final base = t * 3;
      final a = indices[base];
      final b = indices[base + 1];
      final c = indices[base + 2];
      if (valid[a] == 0 || valid[b] == 0 || valid[c] == 0) continue;
      triDepths[t] = (sz[a] + sz[b] + sz[c]) / 3.0;
      visibleTris.add(t);
    }

    if (visibleTris.isEmpty) return;
    visibleTris.sort((a, b) => triDepths[b].compareTo(triDepths[a]));

    final n = visibleTris.length;
    final verts = Float32List(n * 6);
    final colors = Int32List(n * 3);

    for (var k = 0; k < n; k++) {
      final t = visibleTris[k];
      final base = t * 3;
      final a = indices[base];
      final b = indices[base + 1];
      final c = indices[base + 2];
      final vo = k * 6;
      verts[vo] = sx[a];
      verts[vo + 1] = sy[a];
      verts[vo + 2] = sx[b];
      verts[vo + 3] = sy[b];
      verts[vo + 4] = sx[c];
      verts[vo + 5] = sy[c];
      final co = k * 3;
      colors[co] = litColors[a];
      colors[co + 1] = litColors[b];
      colors[co + 2] = litColors[c];
    }

    final uiVerts = ui.Vertices.raw(
      ui.VertexMode.triangles,
      verts,
      colors: colors,
    );
    canvas.drawVertices(uiVerts, ui.BlendMode.srcOver, Paint());
    uiVerts.dispose();
  }

  void _drawWireframe(
    Canvas canvas,
    Float32List sx,
    Float32List sy,
    Float32List sz,
    Uint8List valid,
    Int32List litColors,
  ) {
    final indices = model.indices;
    final triCount = indices.length ~/ 3;
    final step = triCount > 10000 ? (triCount / 10000).ceil() : 1;

    final lineCoords = <double>[];
    for (var t = 0; t < triCount; t += step) {
      final base = t * 3;
      final a = indices[base];
      final b = indices[base + 1];
      final c = indices[base + 2];
      if (valid[a] == 0 || valid[b] == 0 || valid[c] == 0) continue;
      lineCoords.addAll([
        sx[a],
        sy[a],
        sx[b],
        sy[b],
        sx[b],
        sy[b],
        sx[c],
        sy[c],
        sx[c],
        sy[c],
        sx[a],
        sy[a],
      ]);
    }

    if (lineCoords.isEmpty) return;
    final wirePaint = Paint()
      ..color = const Color(0xCC5EEAD4)
      ..strokeWidth = 0.85;
    canvas.drawRawPoints(
      ui.PointMode.lines,
      Float32List.fromList(lineCoords),
      wirePaint,
    );
  }

  void _drawGridAndAxes(
    Canvas canvas,
    _ProjResult? Function(double, double, double) project,
    double cx,
    double floorY,
    double cz,
    double radius,
  ) {
    final extent = math.max(radius * 1.4, 0.35);
    const divisions = 8;
    final step = (extent * 2) / divisions;
    final gridPaint = Paint()
      ..color = const Color(0x2894A3B8)
      ..strokeWidth = 1.0;

    for (var i = 0; i <= divisions; i++) {
      final offset = -extent + i * step;
      final p0 = project(cx - extent, floorY, cz + offset);
      final p1 = project(cx + extent, floorY, cz + offset);
      if (p0 != null && p1 != null) {
        canvas.drawLine(Offset(p0.x, p0.y), Offset(p1.x, p1.y), gridPaint);
      }
      final q0 = project(cx + offset, floorY, cz - extent);
      final q1 = project(cx + offset, floorY, cz + extent);
      if (q0 != null && q1 != null) {
        canvas.drawLine(Offset(q0.x, q0.y), Offset(q1.x, q1.y), gridPaint);
      }
    }

    final axisLen = extent * 0.42;
    final o = project(cx, floorY, cz);
    if (o == null) return;
    final oOff = Offset(o.x, o.y);
    final ax = project(cx + axisLen, floorY, cz);
    final ay = project(cx, floorY + axisLen, cz);
    final az = project(cx, floorY, cz + axisLen);
    if (ax != null) {
      canvas.drawLine(
        oOff,
        Offset(ax.x, ax.y),
        Paint()
          ..color = const Color(0xAAF87171)
          ..strokeWidth = 1.8,
      );
    }
    if (ay != null) {
      canvas.drawLine(
        oOff,
        Offset(ay.x, ay.y),
        Paint()
          ..color = const Color(0xAA4ADE80)
          ..strokeWidth = 1.8,
      );
    }
    if (az != null) {
      canvas.drawLine(
        oOff,
        Offset(az.x, az.y),
        Paint()
          ..color = const Color(0xAA60A5FA)
          ..strokeWidth = 1.8,
      );
    }
  }

  void _drawCameras(
    Canvas canvas,
    _ProjResult? Function(double, double, double) project,
  ) {
    final pathPaint = Paint()
      ..color = const Color(0x88F59E0B)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    final frustumPaint = Paint()
      ..color = const Color(0xBB38BDF8)
      ..strokeWidth = 1.1;
    final dotPaint = Paint()..color = const Color(0xFFFBBF24);

    final frustumLen = math.max(model.radius * 0.14, 0.035);
    final frustumHalf = frustumLen * 0.55;

    final path = Path();
    var started = false;

    for (final cam in model.cameras) {
      final tip = project(cam.positionX, cam.positionY, cam.positionZ);
      if (tip == null) continue;
      final tipPt = Offset(tip.x, tip.y);
      if (!started) {
        path.moveTo(tip.x, tip.y);
        started = true;
      } else {
        path.lineTo(tip.x, tip.y);
      }

      // Compute camera right vector = forward x up
      final rx = cam.forwardY * cam.upZ - cam.forwardZ * cam.upY;
      final ry = cam.forwardZ * cam.upX - cam.forwardX * cam.upZ;
      final rz = cam.forwardX * cam.upY - cam.forwardY * cam.upX;

      final bcx = cam.positionX + cam.forwardX * frustumLen;
      final bcy = cam.positionY + cam.forwardY * frustumLen;
      final bcz = cam.positionZ + cam.forwardZ * frustumLen;

      final c1 = project(
        bcx + rx * frustumHalf + cam.upX * frustumHalf * 0.75,
        bcy + ry * frustumHalf + cam.upY * frustumHalf * 0.75,
        bcz + rz * frustumHalf + cam.upZ * frustumHalf * 0.75,
      );
      final c2 = project(
        bcx - rx * frustumHalf + cam.upX * frustumHalf * 0.75,
        bcy - ry * frustumHalf + cam.upY * frustumHalf * 0.75,
        bcz - rz * frustumHalf + cam.upZ * frustumHalf * 0.75,
      );
      final c3 = project(
        bcx - rx * frustumHalf - cam.upX * frustumHalf * 0.75,
        bcy - ry * frustumHalf - cam.upY * frustumHalf * 0.75,
        bcz - rz * frustumHalf - cam.upZ * frustumHalf * 0.75,
      );
      final c4 = project(
        bcx + rx * frustumHalf - cam.upX * frustumHalf * 0.75,
        bcy + ry * frustumHalf - cam.upY * frustumHalf * 0.75,
        bcz + rz * frustumHalf - cam.upZ * frustumHalf * 0.75,
      );

      if (c1 != null && c2 != null && c3 != null && c4 != null) {
        final o1 = Offset(c1.x, c1.y);
        final o2 = Offset(c2.x, c2.y);
        final o3 = Offset(c3.x, c3.y);
        final o4 = Offset(c4.x, c4.y);
        canvas.drawLine(tipPt, o1, frustumPaint);
        canvas.drawLine(tipPt, o2, frustumPaint);
        canvas.drawLine(tipPt, o3, frustumPaint);
        canvas.drawLine(tipPt, o4, frustumPaint);
        canvas.drawLine(o1, o2, frustumPaint);
        canvas.drawLine(o2, o3, frustumPaint);
        canvas.drawLine(o3, o4, frustumPaint);
        canvas.drawLine(o4, o1, frustumPaint);
      }
      canvas.drawCircle(tipPt, 2.5, dotPaint);
    }

    if (started) {
      canvas.drawPath(path, pathPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _Model3DPainter oldDelegate) {
    return oldDelegate.model != model ||
        oldDelegate.yaw != yaw ||
        oldDelegate.pitch != pitch ||
        oldDelegate.zoom != zoom ||
        oldDelegate.panX != panX ||
        oldDelegate.panY != panY ||
        oldDelegate.renderMode != renderMode ||
        oldDelegate.showGrid != showGrid ||
        oldDelegate.showCameras != showCameras ||
        oldDelegate.pointSize != pointSize;
  }
}
