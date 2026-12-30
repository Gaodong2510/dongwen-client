import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var windowChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "dongwen/window",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      let isFs = self.styleMask.contains(.fullScreen)
      switch call.method {
      case "isFullscreen":
        result(isFs)
      case "setFullscreen":
        let args = call.arguments as? [String: Any]
        let want = (args?["enabled"] as? Bool) ?? false
        if want != isFs {
          self.toggleFullScreen(nil)
        }
        result(want)
      case "toggleFullscreen":
        self.toggleFullScreen(nil)
        result(!isFs)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.windowChannel = channel

    super.awakeFromNib()
  }
}
