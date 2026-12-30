import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var displayChannel: FlutterMethodChannel?
  private var playbackHolders: Int = 0
  private var savedSystemBrightness: CGFloat?
  private var brightnessOverridden: Bool = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    configurePlaybackAudioSession()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "dongwen/display",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "enterPlayback":
        self.playbackHolders += 1
        if self.playbackHolders == 1 {
          self.savedSystemBrightness = self.activeScreen().brightness
          self.brightnessOverridden = false
        }
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = true
          self.configurePlaybackAudioSession()
        }
        result([String: Any]())

      case "exitPlayback":
        if self.playbackHolders > 0 {
          self.playbackHolders -= 1
        }
        if self.playbackHolders == 0 {
          let restore = self.brightnessOverridden ? self.savedSystemBrightness : nil
          self.savedSystemBrightness = nil
          self.brightnessOverridden = false
          DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = false
            if let b = restore {
              self.activeScreen().brightness = min(max(b, 0.01), 1.0)
            }
          }
        }
        result(true)

      case "getScreenBrightness":
        result(Double(min(max(self.activeScreen().brightness, 0.01), 1.0)))

      case "setScreenBrightness":
        let args = call.arguments as? [String: Any]
        let raw = (args?["brightness"] as? NSNumber)?.doubleValue ?? -1.0
        DispatchQueue.main.async {
          if raw < 0 {
            if let saved = self.savedSystemBrightness {
              self.activeScreen().brightness = min(max(saved, 0.01), 1.0)
            }
            self.brightnessOverridden = false
          } else {
            if self.savedSystemBrightness == nil {
              self.savedSystemBrightness = self.activeScreen().brightness
            }
            self.brightnessOverridden = true
            self.activeScreen().brightness = CGFloat(min(max(raw, 0.01), 1.0))
          }
        }
        result(true)

      case "getDisplayModes":
        result([String: Any]())

      case "setPlaybackMode", "setHdrColorMode":
        result(true)

      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.displayChannel = channel
  }

  private func activeScreen() -> UIScreen {
    for scene in UIApplication.shared.connectedScenes {
      if let windowScene = scene as? UIWindowScene,
         windowScene.activationState == .foregroundActive {
        return windowScene.screen
      }
    }
    return UIScreen.main
  }

  private func configurePlaybackAudioSession() {
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(
        .playback,
        mode: .moviePlayback,
        options: [.allowAirPlay, .allowBluetoothA2DP]
      )
      try session.setActive(true)
    } catch {
      // 部分设备在启动极早期或系统通话占用时暂不可激活，安全忽略
    }
  }
}
