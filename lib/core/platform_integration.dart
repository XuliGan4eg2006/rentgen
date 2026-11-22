import 'package:flutter/services.dart';

/// Communicates with the macOS menu-bar item (tray icon).
class TrayBridge {
  TrayBridge({required this.onToggleConnection, required this.onShowWindow}) {
    _channel.setMethodCallHandler(_handle);
  }

  static const _channel = MethodChannel('rentgen/tray');

  final void Function() onToggleConnection;
  final void Function() onShowWindow;

  Future<void> _handle(MethodCall call) async {
    switch (call.method) {
      case 'toggle':
        onToggleConnection();
      case 'show':
        onShowWindow();
    }
  }

  /// Sets the tray icon to the named asset. [template] makes it adapt to light/dark mode.
  void setIcon(String name, {bool template = false}) {
    _channel.invokeMethod<void>('setIcon', {'name': name, 'template': template});
  }

  void setTooltip(String text) {
    _channel.invokeMethod<void>('setTooltip', {'text': text});
  }
}
