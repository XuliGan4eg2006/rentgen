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
    return _Camera((a.lat + b.lat) / 2, (a.lon + b.lon) / 2, zoom.clamp(0.3, 1.0));
  }
}

// Design artboard (macOS map area) and its projection parameters.
const _artW = 980.0, _artH = 760.0, _degPx = 8.0;
const _focusX = 522.0, _focusY = 322.0;

/// The selected server as shown on the map.
@immutable
class MapTarget {
  const MapTarget({required this.id, required this.position, required this.label});
  final String id;
  final GeoPoint position;
  final String label;
}

/// Dotted world map with the route from the user to the selected server.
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

class _WorldMapState extends State<WorldMap> with TickerProviderStateMixin {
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

  _Camera get _target => _Camera.frame(widget.user, widget.target?.position);

  @override
  void initState() {
    super.initState();
    _syncFlow();
  }

  bool _samePoint(GeoPoint? a, GeoPoint? b) =>
      (a == null && b == null) || (a != null && b != null && a.lat == b.lat && a.lon == b.lon);

  @override
  void didUpdateWidget(WorldMap old) {
    super.didUpdateWidget(old);
    if (widget.connected != old.connected) {
      widget.connected ? _conn.forward() : _conn.reverse();
    }
    if (!_samePoint(widget.target?.position, old.target?.position) || !_samePoint(widget.user, old.user)) {
      _from = _Camera.lerp(_from, _to, Curves.easeInOutCubic.transform(_pan.value));
      _to = _target;
      _pan.forward(from: 0);
    }
    _syncFlow();
  }

  void _syncFlow() {
    final animate = widget.connected || widget.connecting;
    if (animate && !_flow.isAnimating) {
      _flow.repeat();
    } else if (!animate && _flow.isAnimating) {
      _flow.stop();
    }
  }

  @override
  void dispose() {
    _conn.dispose();
    _pan.dispose();
    _flow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _MapPainter(
            repaint: Listenable.merge([_conn, _pan, _flow]),
            camera: () => _Camera.lerp(_from, _to, Curves.easeInOutCubic.transform(_pan.value)),
            conn: () => Curves.easeInOut.transform(_conn.value),
            flow: () => _flow.value,
            connecting: widget.connecting,
            user: widget.user,
            target: widget.target,
            others: widget.others,
          ),
        ),
      ),
    );
  }
}

class _MapPainter extends CustomPainter {
  _MapPainter({
    required Listenable repaint,
    required this.camera,
    required this.conn,
    required this.flow,
    required this.connecting,
    required this.user,
    required this.target,
    required this.others,
  }) : super(repaint: repaint);

  final _Camera Function() camera;
  final double Function() conn;
  final double Function() flow;
  final bool connecting;
  final GeoPoint? user;
  final MapTarget? target;
  final List<GeoPoint> others;

  static final _labelCache = <String, TextPainter>{};

  @override
  void paint(Canvas canvas, Size size) {
    final cam = camera();
    final t = conn();

    // "slice" fit of the design artboard into the widget.
    final k = math.max(size.width / _artW, size.height / _artH);
    final ox = (size.width - _artW * k) / 2;
    final oy = (size.height - _artH * k) / 2;
    final s = _degPx * k * cam.zoom;
    final fx = ox + _focusX * k, fy = oy + _focusY * k;

    Offset project(double lat, double lon) => Offset(fx + (lon - cam.lon) * s, fy - (lat - cam.lat) * s);

    final pUser = user == null ? null : project(user!.lat, user!.lon);
    final pServer = target == null ? null : project(target!.position.lat, target!.position.lon);
    final mid = pUser != null && pServer != null
        ? Offset((pUser.dx + pServer.dx) / 2, (pUser.dy + pServer.dy) / 2)
        : (pServer ?? pUser);

    // 1. Radial glow between user and server.
    if (t > 0 && mid != null) {
      final r = 320 * k;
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
    final dot = 4.2 * k * cam.zoom;
    final pts = Float32List(_landCells.length);
    var n = 0;
    final pad = dot;
    for (var i = 0; i < _landCells.length; i += 2) {
      final x = fx + (_landCells[i + 1] - cam.lon) * s;
      final y = fy - (_landCells[i] - cam.lat) * s;
      if (x < -pad || y < -pad || x > size.width + pad || y > size.height + pad) continue;
      pts[n++] = x;
      pts[n++] = y;
    }
    canvas.drawRawPoints(
      ui.PointMode.points,
      Float32List.sublistView(pts, 0, n),
      Paint()
        ..color = Color.lerp(AppColors.mapDotDisconnected, AppColors.mapDotConnected, t)!
        ..strokeWidth = dot
        ..strokeCap = StrokeCap.round,
    );
    final fadeTop = oy + 0.62 * _artH * k, fadeBottom = oy + 0.86 * _artH * k;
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
      final p = project(o.lat, o.lon);
      if (pServer != null && (p - pServer).distance < 6) continue;
      canvas.drawCircle(p, 4, hollowFill);
      canvas.drawCircle(p, 4, hollowStroke);
    }

    // 4. Route arc, drawn in with the connection progress.
    if (pUser != null && pServer != null && mid != null && t > 0 && (pServer - pUser).distance > 2) {
      final dist = (pServer - pUser).distance;
      final lift = (dist * 0.35).clamp(46.0, 80.0);
      final control = Offset(mid.dx, math.min(pUser.dy, pServer.dy) - lift);
      final route = Path()
        ..moveTo(pUser.dx, pUser.dy)
        ..quadraticBezierTo(control.dx, control.dy, pServer.dx, pServer.dy);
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
      final dash = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..color = AppColors.onPrimaryContainer.withValues(alpha: t);
      const on = 6.0, period = 12.0;
      // Dashes march from the user towards the server.
      var d = -period + flow() * period;
      while (d < drawn) {
        final a = math.max(0.0, d), b = math.min(drawn, d + on);
        if (b > a) canvas.drawPath(metric.extractPath(a, b), dash);
        d += period;
      }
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
      if (connecting) {
        final ph = flow() * 2 % 1;
        canvas.drawCircle(
          pServer,
          8 + 22 * ph,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = AppColors.primary.withValues(alpha: 0.7 * (1 - ph)),
        );
      }
      canvas.drawCircle(
        pServer,
        7.5,
        Paint()..color = Color.lerp(AppColors.disabledPin, AppColors.onPrimaryContainer, t)!,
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
    final serverOnLeft = pServer != null && pUser != null && pServer.dx <= pUser.dx;
    if (pUser != null) _label(canvas, 'You', AppColors.onSurfaceVariant, pUser, 13, !serverOnLeft);
    if (pServer != null) _label(canvas, target!.label, AppColors.onSurface, pServer, 15, serverOnLeft);
  }

  void _label(Canvas canvas, String text, Color color, Offset at, double gap, bool toLeft) {
    final key = '$text|${color.toARGB32()}';
    if (_labelCache.length > 200) _labelCache.clear();
    final tp = _labelCache.putIfAbsent(
      key,
      () => TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: color),
        ),
        textDirection: TextDirection.ltr,
      )..layout(),
    );
    final dx = toLeft ? at.dx - gap - tp.width : at.dx + gap;
    tp.paint(canvas, Offset(dx, at.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(_MapPainter old) =>
      old.target != target || old.user != user || old.others != others || old.connecting != connecting;
}
