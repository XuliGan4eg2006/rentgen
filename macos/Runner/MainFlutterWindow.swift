import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    flutterViewController.backgroundColor = NSColor(red: 0x0B / 255, green: 0x11 / 255, blue: 0x12 / 255, alpha: 1)
    self.contentViewController = flutterViewController

    // Content draws under a transparent title bar; the empty unified toolbar
    // makes the bar 52 pt tall so the traffic lights line up with the
    // sidebar/top bar from the design.
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    styleMask.insert(.fullSizeContentView)
    let toolbar = NSToolbar(identifier: "RentgenToolbar")
    toolbar.showsBaselineSeparator = false
    self.toolbar = toolbar
    toolbarStyle = .unified
    backgroundColor = NSColor(red: 0x0B / 255, green: 0x11 / 255, blue: 0x12 / 255, alpha: 1)
    appearance = NSAppearance(named: .darkAqua)

    minSize = NSSize(width: 860, height: 600)
    setContentSize(NSSize(width: 1200, height: 760))
    center()
    setFrameAutosaveName("RentgenMainWindow")

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerWindowChannel(flutterViewController)

    super.awakeFromNib()
  }

  private func registerWindowChannel(_ controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "rentgen/window",
      binaryMessenger: controller.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "startDrag":
        if let event = self.currentEvent { self.performDrag(with: event) }
        result(nil)
      case "titleBarDoubleClick":
        // Honour System Settings › Desktop & Dock › "Double-click a window's title bar to".
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        switch action {
        case "Minimize": self.performMiniaturize(nil)
        case "None": break
        default: self.performZoom(nil)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
