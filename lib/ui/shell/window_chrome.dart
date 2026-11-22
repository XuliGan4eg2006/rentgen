import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Bridge to the native window (see macos/Runner/MainFlutterWindow.swift).
abstract final class WindowChrome {
  static const _channel = MethodChannel('rentgen/window');

  static bool get isMacOS => !kIsWeb && Platform.isMacOS;

  static void startDrag() {
    if (isMacOS) _channel.invokeMethod<void>('startDrag');
  }

  /// Brings the main window to the front (e.g. from the menu-bar item).
  static void show() {
    if (isMacOS) _channel.invokeMethod<void>('show');
  }

  static void titleBarDoubleClick() {
    if (isMacOS) _channel.invokeMethod<void>('titleBarDoubleClick');
  }
}

/// Empty space that moves the window when dragged and zooms it on
/// double-click, like a native title bar. Interactive children placed in
/// [child] keep receiving their own clicks.
class WindowDragArea extends StatelessWidget {
  const WindowDragArea({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => WindowChrome.startDrag(),
            onDoubleTap: WindowChrome.titleBarDoubleClick,
          ),
        ),
        child,
      ],
    );
  }
}
