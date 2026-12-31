import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var windowChannel: FlutterMethodChannel?
  private var trayChannel: FlutterMethodChannel?
  private var trayItem: NSStatusItem?
  private var trayHandler: TrayHandler?
  private var wakeObserver: NSObjectProtocol?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    guard let controller = mainFlutterWindow?.contentViewController as? FlutterViewController else {
      fatalError("FlutterViewController not found")
    }

    windowChannel = FlutterMethodChannel(
      name: "rentgen/window",
      binaryMessenger: controller.engine.binaryMessenger
    )
    windowChannel?.setMethodCallHandler { [weak self] call, result in
      self?.handleWindowCall(call, result: result)
    }

    trayChannel = FlutterMethodChannel(
      name: "rentgen/tray",
      binaryMessenger: controller.engine.binaryMessenger
    )
    trayChannel?.setMethodCallHandler { [weak self] call, result in
      self?.handleTrayCall(call, result: result)
    }

    trayHandler = TrayHandler(
      onToggle: { [weak self] in
        self?.trayChannel?.invokeMethod("toggle", arguments: nil)
      },
      onShow: { [weak self] in
        self?.trayChannel?.invokeMethod("show", arguments: nil)
      }
    )

    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.trayChannel?.invokeMethod("wake", arguments: nil)
    }
  }

  override func applicationWillTerminate(_ notification: Notification) {
    if let observer = wakeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      wakeObserver = nil
    }
    super.applicationWillTerminate(notification)
  }

  private func handleWindowCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startDrag":
      mainFlutterWindow?.performDrag(with: NSEvent())
      result(nil)
    case "titleBarDoubleClick":
      mainFlutterWindow?.zoom(nil)
      result(nil)
    case "show":
      NSApp.activate(ignoringOtherApps: true)
      mainFlutterWindow?.makeKeyAndOrderFront(nil)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleTrayCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "setIcon":
      guard let args = call.arguments as? [String: Any],
            let name = args["name"] as? String else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing icon name", details: nil))
        return
      }
      let template = args["template"] as? Bool ?? false
      setTrayIcon(name: name, template: template)
      result(nil)
    case "setTooltip":
      guard let args = call.arguments as? [String: Any],
            let text = args["text"] as? String else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing tooltip text", details: nil))
        return
      }
      trayItem?.button?.toolTip = text
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func setTrayIcon(name: String, template: Bool) {
    if trayItem == nil {
      trayItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      trayItem?.button?.target = trayHandler
      trayItem?.button?.action = #selector(TrayHandler.trayClicked)
      trayItem?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    if let image = NSImage(named: name) {
      image.isTemplate = template
      trayItem?.button?.image = image
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}

private class TrayHandler {
  let onToggle: () -> Void
  let onShow: () -> Void

  init(onToggle: @escaping () -> Void, onShow: @escaping () -> Void) {
    self.onToggle = onToggle
    self.onShow = onShow
  }

  @objc func trayClicked() {
    guard let event = NSApp.currentEvent else { return }
    if event.type == .rightMouseUp {
      onShow()
    } else {
      onToggle()
    }
  }
}
