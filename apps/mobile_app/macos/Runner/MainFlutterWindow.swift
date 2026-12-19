import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let runtimeChannel = FlutterMethodChannel(
      name: "com.nurai/device_runtime",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    runtimeChannel.setMethodCallHandler { call, result in
      if call.method == "getDeviceTelemetry" {
        let totalRamMb = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
        let thermalState = ProcessInfo.processInfo.thermalState
        let throttled = (thermalState == .serious || thermalState == .critical)
        result([
          "totalRamMb": totalRamMb,
          "availableRamMb": max(1024, totalRamMb / 2),
          "isMemoryUnderPressure": false,
          "isThermallyThrottled": throttled,
          "batteryPercent": 100,
          "isLowBattery": false,
          "platform": "macos",
        ])
      } else if (call.method == "openAuthBrowser" || call.method == "openExternalUrl"),
                let args = call.arguments as? [String: Any],
                let rawUrl = args["url"] as? String,
                let url = URL(string: rawUrl),
                (url.scheme == "https" || url.scheme == "http") {
        let opened = NSWorkspace.shared.open(url)
        result(opened)
      } else if call.method == "closeAuthBrowser" {
        result(true)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
