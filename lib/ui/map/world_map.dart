import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../models/server.dart';
import '../../theme/tokens.dart';
import 'land_mask.g.dart';

/// Land cells (lat, lon) decoded once from the generated bitmask.
final Float32List _landCells = () {
  final bits = base64Decode(kLandMaskBase64);
  final out = <double>[];
  for (var r = 0; r < kLandRows; r++) {
    for (var c = 0; c < kLandCols; c++) {
      final i = r * kLandCols + c;
      if (bits[i >> 3] & (1 << (i & 7)) != 0) {
        out
          ..add((kLandLatTop - r).toDouble())
          ..add((kLandLonLeft + c).toDouble());
      }
    }
  }
  return Float32List.fromList(out);
}();

/// Reusable scratch buffer for projecting land dots without per-frame allocation.
final Float32List _projectedLandScratch = Float32List(_landCells.length);

/// Where the map looks: geographic centre + zoom (1 = design scale).
@immutable
class _Camera {
  const _Camera(this.lat, this.lon, this.zoom);
  final double lat, lon, zoom;

  static _Camera lerp(_Camera a, _Camera b, double t) => _Camera(
    ui.lerpDouble(a.lat, b.lat, t)!,
    ui.lerpDouble(a.lon, b.lon, t)!,
    ui.lerpDouble(a.zoom, b.zoom, t)!,
  );

  /// Frames the route between [a] and [b] like the design: midpoint at the
  /// artboard's focus point, zooming out only if the pair would not fit.
  /// With one point it centres on it; with none it shows Europe.
  factory _Camera.frame(GeoPoint? a, GeoPoint? b) {
    if (a == null && b == null) return const _Camera(52, 23, 1);
    if (a == null || b == null) {
      final p = (a ?? b)!;
      return _Camera(p.lat, p.lon, 1);
    }
    final dLon = (a.lon - b.lon).abs();
    final dLat = (a.lat - b.lat).abs();
    var zoom = 1.0;
    if (dLon > 0) zoom = math.min(zoom, (0.55 * _artW) / (dLon * _degPx));
    if (dLat > 0) zoom = math.min(zoom, (0.30 * _artH) / (dLat * _degPx));
    return _Camera(
      (a.lat + b.lat) / 2,
      (a.lon + b.lon) / 2,
      zoom.clamp(0.3, 1.0),
    );
  }
}

// Design artboard (macOS map area) and its projection parameters.
const _artW = 980.0, _artH = 760.0, _degPx = 8.0;
const _focusX = 522.0, _focusY = 322.0;

/// The selected server as shown on the map.
@immutable
class MapTarget {
  const MapTarget({
    required this.id,
    required this.position,
    required this.label,
  });
  final String id;
  final GeoPoint position;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is MapTarget &&
      other.id == id &&
      other.label == label &&
      other.position.lat == position.lat &&
      other.position.lon == position.lon;

  @override
  int get hashCode => Object.hash(id, label, position.lat, position.lon);
}

bool _samePoint(GeoPoint? a, GeoPoint? b) =>
    (a == null && b == null) ||
    (a != null && b != null && a.lat == b.lat && a.lon == b.lon);

bool _samePointList(List<GeoPoint> a, List<GeoPoint> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].lat != b[i].lat || a[i].lon != b[i].lon) return false;
  }
  return true;
}

/// Shared projection math used by both static and animated map layers.
class _MapProjection {
  _MapProjection(Size size, _Camera cam)
    : k = math.max(size.width / _artW, size.height / _artH),
      cam = cam {
    ox = (size.width - _artW * k) / 2;
    oy = (size.height - _artH * k) / 2;
    s = _degPx * k * cam.zoom;
    fx = ox + _focusX * k;
    fy = oy + _focusY * k;
  }

  final double k;
  final _Camera cam;
  late final double ox, oy, s, fx, fy;

  Offset project(double lat, double lon) =>
      Offset(fx + (lon - cam.lon) * s, fy - (lat - cam.lat) * s);

  Path routePath(Offset pUser, Offset pServer) {
    final mid = Offset((pUser.dx + pServer.dx) / 2, (pUser.dy + pServer.dy) / 2);
    final dist = (pServer - pUser).distance;
    final lift = (dist * 0.35).clamp(46.0, 80.0);
    final control = Offset(mid.dx, math.min(pUser.dy, pServer.dy) - lift);
    return Path()
      ..moveTo(pUser.dx, pUser.dy)
      ..quadraticBezierTo(control.dx, control.dy, pServer.dx, pServer.dy);
  }
}

/// Dotted world map with the route from the user to the selected server.
///
/// Split into a static base layer (land dots, pins, glow, labels) that only
/// repaints on camera/connection changes, and a lightweight overlay layer for
/// the continuous marching route dashes and connecting pulse.
class WorldMap extends StatefulWidget {
  const WorldMap({
    super.key,
    required this.user,
    required this.target,
    required this.others,
    required this.connected,
    required this.connecting,
  });

  /// User location; null until known.
  final GeoPoint? user;

  /// Selected server; null if there is none or its location is unknown.
  final MapTarget? target;

  /// Other servers' approximate locations.
  final List<GeoPoint> others;
  final bool connected;
  final bool connecting;

  @override
  State<WorldMap> createState() => _WorldMapState();
}

class _WorldMapState extends State<WorldMap>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _conn = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
    value: widget.connected ? 1 : 0,
  );
  late final AnimationController _pan = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
    value: 1,
  );
  // Continuous phase for the marching dashes and the connecting pulse.
  late final AnimationController _flow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  late _Camera _from = _target, _to = _target;
  bool _appVisible = true;

  _Camera get _target => _Camera.frame(widget.user, widget.target?.position);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncFlow();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    if (visible != _appVisible) {
      _appVisible = visible;
      _syncFlow();
    }
  }

  @override
  void didUpdateWidget(WorldMap old) {
    super.didUpdateWidget(old);
    if (widget.connected != old.connected) {
      widget.connected ? _conn.forward() : _conn.reverse();
    }
    if (!_samePoint(widget.target?.position, old.target?.position) ||
        !_samePoint(widget.user, old.user)) {
      _from = _Camera.lerp(
        _from,
        _to,
        Curves.easeInOutCubic.transform(_pan.value),
      );
      _to = _target;
      _pan.forward(from: 0);
    }
    _syncFlow();
  }

  void _syncFlow() {
    final animate = _appVisible && (widget.connected || widget.connecting);
    if (animate && !_flow.isAnimating) {
      _flow.repeat();
    } else if (!animate && _flow.isAnimating) {
      _flow.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _conn.dispose();
    _pan.dispose();
    _flow.dispose();
    super.dispose();
  }

  _Camera _currentCamera() =>
      _Camera.lerp(_from, _to, Curves.easeInOutCubic.transform(_pan.value));
  double _currentConn() => Curves.easeInOut.transform(_conn.value);

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              size: Size.infinite,
              painter: _StaticMapPainter(
                repaint: Listenable.merge([_conn, _pan]),
                camera: _currentCamera,
                conn: _currentConn,
                user: widget.user,
                target: widget.target,
                others: widget.others,
                palette: AppColors.active,
              ),
            ),
          ),
          RepaintBoundary(
            child: CustomPaint(
              size: Size.infinite,
              painter: _FlowOverlayPainter(
                repaint: Listenable.merge([_conn, _pan, _flow]),
                camera: _currentCamera,
                conn: _currentConn,
                flow: () => _flow.value,
                connecting: widget.connecting,
                user: widget.user,
                target: widget.target,
                palette: AppColors.active,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Heavy static/camera layer: land dots, glow, route halo, pins, and labels.
/// Never repaints on the continuous `_flow` ticker.
class _StaticMapPainter extends CustomPainter {
  _StaticMapPainter({
    required Listenable repaint,
    required this.camera,
    required this.conn,
    required this.user,
    required this.target,
    required this.others,
    required this.palette,
  }) : super(repaint: repaint);

  final _Camera Function() camera;
  final double Function() conn;
  final GeoPoint? user;
  final MapTarget? target;
  final List<GeoPoint> others;
  final AppPalette palette;

  static final _labelCache = <String, TextPainter>{};

  @override
  void paint(Canvas canvas, Size size) {
    final cam = camera();
    final t = conn();
    final proj = _MapProjection(size, cam);

    final pUser = user == null ? null : proj.project(user!.lat, user!.lon);
    final pServer = target == null
        ? null
        : proj.project(target!.position.lat, target!.position.lon);
    final mid = pUser != null && pServer != null
        ? Offset((pUser.dx + pServer.dx) / 2, (pUser.dy + pServer.dy) / 2)
        : (pServer ?? pUser);

    // 1. Radial glow between user and server.
    if (t > 0 && mid != null) {
      final r = 320 * proj.k;
      canvas.drawCircle(
        mid,
        r,
        Paint()
          ..shader = ui.Gradient.radial(mid, r, [
            AppColors.primary.withValues(alpha: 0.30 * t),
            AppColors.primary.withValues(alpha: 0),
          ]),
      );
    }

    // 2. Land dots, faded out towards the bottom.
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());
    final dot = 4.2 * proj.k * cam.zoom;
    final pts = _projectedLandScratch;
    var n = 0;
    final pad = dot;
    for (var i = 0; i < _landCells.length; i += 2) {
      final x = proj.fx + (_landCells[i + 1] - cam.lon) * proj.s;
      final y = proj.fy - (_landCells[i] - cam.lat) * proj.s;
      if (x < -pad ||
          y < -pad ||
          x > size.width + pad ||
          y > size.height + pad) {
        continue;
      }
      pts[n++] = x;
      pts[n++] = y;
    }
    canvas.drawRawPoints(
      ui.PointMode.points,
      Float32List.sublistView(pts, 0, n),
      Paint()
        ..color = Color.lerp(
          AppColors.mapDotDisconnected,
          AppColors.mapDotConnected,
          t,
        )!
        ..strokeWidth = dot
        ..strokeCap = StrokeCap.round,
    );
    final fadeTop = proj.oy + 0.62 * _artH * proj.k;
    final fadeBottom = proj.oy + 0.86 * _artH * proj.k;
    canvas.drawRect(
      bounds,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = ui.Gradient.linear(
          Offset(0, fadeTop),
          Offset(0, fadeBottom),
          [const Color(0xFFFFFFFF), const Color(0x00FFFFFF)],
        ),
    );
    canvas.restore();

    // 3. Other servers: small hollow pins (one per location).
    final hollowFill = Paint()..color = AppColors.background;
    final hollowStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = AppColors.otherServerPin;
    for (final o in others) {
      final p = proj.project(o.lat, o.lon);
      if (pServer != null && (p - pServer).distance < 6) continue;
      canvas.drawCircle(p, 4, hollowFill);
      canvas.drawCircle(p, 4, hollowStroke);
    }

    // 4. Static glowing route arc halo.
    if (pUser != null &&
        pServer != null &&
        t > 0 &&
        (pServer - pUser).distance > 2) {
      final route = proj.routePath(pUser, pServer);
      final metric = route.computeMetrics().first;
      final drawn = metric.length * t;
      canvas.drawPath(
        metric.extractPath(0, drawn),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7
          ..color = AppColors.primary.withValues(alpha: 0.7 * t)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }

    // 5. Server pin.
    if (pServer != null) {
      if (t > 0) {
        canvas.drawCircle(
          pServer,
          24,
          Paint()
            ..color = AppColors.primary.withValues(alpha: 0.55 * t)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
        );
      }
      canvas.drawCircle(
        pServer,
        7.5,
        Paint()
          ..color = Color.lerp(
            AppColors.disabledPin,
            AppColors.onPrimaryContainer,
            t,
          )!,
      );
      canvas.drawCircle(
        pServer,
        7.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = AppColors.background,
      );
    }

    // 6. User pin.
    if (pUser != null) {
      canvas.drawCircle(pUser, 6, Paint()..color = AppColors.background);
      canvas.drawCircle(
        pUser,
        6,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = AppColors.onSurface,
      );
    }

    // 7. Labels, each on the side facing away from the other pin.
    final serverOnLeft =
        pServer != null && pUser != null && pServer.dx <= pUser.dx;
    if (pUser != null) {
      _label(
        canvas,
        'You',
        AppColors.onSurfaceVariant,
        pUser,
        13,
        !serverOnLeft,
      );
    }
    if (pServer != null) {
      _label(canvas, target!.label, AppColors.onSurface, pServer, 15, serverOnLeft);
    }
  }

  void _label(
    Canvas canvas,
    String text,
    Color color,
    Offset at,
    double gap,
    bool toLeft,
  ) {
    final key = '$text|${color.toARGB32()}';
    if (_labelCache.length > 200) _labelCache.clear();
    final tp = _labelCache.putIfAbsent(
      key,
      () => TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(),
    );
    final dx = toLeft ? at.dx - gap - tp.width : at.dx + gap;
    tp.paint(canvas, Offset(dx, at.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(_StaticMapPainter old) =>
      old.palette != palette ||
      old.target != target ||
      !_samePoint(old.user, user) ||
      !_samePointList(old.others, others);
}

/// Lightweight animated layer: only marching route dashes and connecting ring.
class _FlowOverlayPainter extends CustomPainter {
  _FlowOverlayPainter({
    required Listenable repaint,
    required this.camera,
    required this.conn,
    required this.flow,
    required this.connecting,
    required this.user,
    required this.target,
    required this.palette,
  }) : super(repaint: repaint);

  final _Camera Function() camera;
  final double Function() conn;
  final double Function() flow;
  final bool connecting;
  final GeoPoint? user;
  final MapTarget? target;
  final AppPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final t = conn();
    if (t <= 0 && !connecting) return;
    final cam = camera();
    final proj = _MapProjection(size, cam);
    final pUser = user == null ? null : proj.project(user!.lat, user!.lon);
    final pServer = target == null
        ? null
        : proj.project(target!.position.lat, target!.position.lon);

    if (pUser != null &&
        pServer != null &&
        t > 0 &&
        (pServer - pUser).distance > 2) {
      final route = proj.routePath(pUser, pServer);
      final metric = route.computeMetrics().first;
      final drawn = metric.length * t;
      final dash = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..color = AppColors.onPrimaryContainer.withValues(alpha: 0.85 * t);
      const on = 6.0, period = 12.0;
      var d = -period + flow() * period;
      while (d < drawn) {
        final a = math.max(0.0, d), b = math.min(drawn, d + on);
        if (b > a) canvas.drawPath(metric.extractPath(a, b), dash);
        d += period;
      }

      // Glowing packet pulse traveling smoothly along the active tunnel arc
      // (matching the website's live traffic pulse animation).
      if (t >= 0.9 && drawn > 8) {
        final pulsePos = flow() * drawn;
        final trailStart = math.max(0.0, pulsePos - math.min(36.0, drawn * 0.25));
        if (pulsePos > trailStart) {
          canvas.drawPath(
            metric.extractPath(trailStart, pulsePos),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3.2
              ..strokeCap = StrokeCap.round
              ..color = AppColors.onPrimaryContainer.withValues(alpha: 0.92 * t)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
          );
        }
        final tangent = metric.getTangentForOffset(pulsePos);
        if (tangent != null) {
          canvas.drawCircle(
            tangent.position,
            7.5,
            Paint()
              ..color = AppColors.primary.withValues(alpha: 0.65 * t)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
          );
          canvas.drawCircle(
            tangent.position,
            3.6,
            Paint()..color = AppColors.onPrimaryContainer.withValues(alpha: t),
          );
        }
      }
    }

    if (pServer != null && (connecting || t >= 0.9)) {
      final ph = connecting ? (flow() * 2 % 1) : flow();
      final maxAlpha = connecting ? 0.7 : 0.48 * t;
      canvas.drawCircle(
        pServer,
        8 + 20 * ph,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = AppColors.primary.withValues(alpha: maxAlpha * (1 - ph)),
      );
    }
  }

  @override
  bool shouldRepaint(_FlowOverlayPainter old) =>
      old.palette != palette ||
      old.target != target ||
      !_samePoint(old.user, user) ||
      old.connecting != connecting;
}
