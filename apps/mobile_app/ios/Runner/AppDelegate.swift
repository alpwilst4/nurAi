import CoreML
import Darwin
import Flutter
import SafariServices
import UIKit
import UserNotifications

/// Pluggable native iOS runtime hooks for compiled LiteRT-LM / CoreML and llama.cpp XCFrameworks.
protocol NuraiNativeLlmHost: AnyObject {
  func isLlamaReady(modelPath: String) -> Bool
  func runLlamaGbnf(
    modelPath: String,
    prompt: String,
    gbnfGrammar: String,
    maxTokens: Int,
    contextTokens: Int,
    temperature: Double
  ) throws -> String
  func isLiteRtReady(taskBundlePath: String) -> Bool
  func runLiteRtStructured(
    taskBundlePath: String,
    systemInstruction: String,
    userPayload: String,
    jsonSchema: String,
    maxOutputTokens: Int
  ) throws -> String
  func cancelActiveRun()
}

protocol NuraiNativeEmbedderHost: AnyObject {
  func isModelReady(modelRevision: String) -> Bool
  func embedFloat32(
    modelRevision: String,
    inputText: String,
    targetDimensions: Int
  ) throws -> [Double]
}

final class NuraiNativeRuntimeRegistry {
  static var llmHost: NuraiNativeLlmHost?
  static var embedderHost: NuraiNativeEmbedderHost?
}

enum NuraiNativeError: LocalizedError {
  case runtimeNotLinked(String)
  case invalidArtifact(String)

  var errorDescription: String? {
    switch self {
    case let .runtimeNotLinked(msg): return msg
    case let .invalidArtifact(msg): return msg
    }
  }
}

/// Resolves optional C-ABI symbols (`nurai_llama_run_gbnf`, `nurai_llama_free_string`, `nurai_llama_cancel`)
/// from a linked llama.cpp XCFramework via `dlsym` without requiring link-time symbols in CI.
final class LlamaCppDynamicBridge {
  private typealias RunFn = @convention(c) (
    UnsafePointer<CChar>?,
    UnsafePointer<CChar>?,
    UnsafePointer<CChar>?,
    Int32,
    Int32,
    Double
  ) -> UnsafePointer<CChar>?
  private typealias FreeFn = @convention(c) (UnsafePointer<CChar>?) -> Void
  private typealias CancelFn = @convention(c) () -> Void

  private let handle: UnsafeMutableRawPointer?
  private let runFn: RunFn?
  private let freeFn: FreeFn?
  private let cancelFn: CancelFn?

  init() {
    let h = dlopen(nil, RTLD_NOW)
    self.handle = h
    if let h = h {
      self.runFn = unsafeBitCast(dlsym(h, "nurai_llama_run_gbnf"), to: RunFn?.self)
      self.freeFn = unsafeBitCast(dlsym(h, "nurai_llama_free_string"), to: FreeFn?.self)
      self.cancelFn = unsafeBitCast(dlsym(h, "nurai_llama_cancel"), to: CancelFn?.self)
    } else {
      self.runFn = nil
      self.freeFn = nil
      self.cancelFn = nil
    }
  }

  var isLinked: Bool {
    return runFn != nil
  }

  func isValidGgufFile(path: String) -> Bool {
    guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return false }
    guard let fh = FileHandle(forReadingAtPath: path) else { return false }
    defer { try? fh.close() }
    let header = fh.readData(ofLength: 4)
    return header == Data([0x47, 0x47, 0x55, 0x46])
  }

  func runGbnf(
    modelPath: String,
    prompt: String,
    gbnfGrammar: String,
    maxTokens: Int,
    contextTokens: Int,
    temperature: Double
  ) throws -> String {
    guard let runFn = runFn else {
      throw NuraiNativeError.runtimeNotLinked(
        "Native llama.cpp XCFramework (`nurai_llama_run_gbnf`) is not linked in this build."
      )
    }
    guard isValidGgufFile(path: modelPath) else {
      throw NuraiNativeError.invalidArtifact("Invalid or missing GGUF file at \(modelPath)")
    }

    let cOut: UnsafePointer<CChar>? = modelPath.withCString { cModel in
      prompt.withCString { cPrompt in
        gbnfGrammar.withCString { cGrammar in
          runFn(cModel, cPrompt, cGrammar, Int32(maxTokens), Int32(contextTokens), temperature)
        }
      }
    }
    guard let ptr = cOut else {
      throw NuraiNativeError.invalidArtifact("llama.cpp returned null output")
    }
    defer { freeFn?(ptr) }
    return String(cString: ptr)
  }

  func cancel() {
    cancelFn?()
  }
}

final class DynamicIosLlmHost: NuraiNativeLlmHost {
  private let llamaBridge = LlamaCppDynamicBridge()

  var isLlamaNativeLinked: Bool { llamaBridge.isLinked }

  var isLiteRtNativeLinked: Bool {
    return NSClassFromString("TFLInterpreter") != nil
      || NSClassFromString("MPPTextGenerator") != nil
  }

  func isLlamaReady(modelPath: String) -> Bool {
    return isLlamaNativeLinked && llamaBridge.isValidGgufFile(path: modelPath)
  }

  func runLlamaGbnf(
    modelPath: String,
    prompt: String,
    gbnfGrammar: String,
    maxTokens: Int,
    contextTokens: Int,
    temperature: Double
  ) throws -> String {
    return try llamaBridge.runGbnf(
      modelPath: modelPath,
      prompt: prompt,
      gbnfGrammar: gbnfGrammar,
      maxTokens: maxTokens,
      contextTokens: contextTokens,
      temperature: temperature
    )
  }

  func isLiteRtReady(taskBundlePath: String) -> Bool {
    let lower = taskBundlePath.lowercased()
    guard lower.hasSuffix(".litertlm") || lower.hasSuffix(".task") else { return false }
    return FileManager.default.fileExists(atPath: taskBundlePath) && isLiteRtNativeLinked
  }

  func runLiteRtStructured(
    taskBundlePath: String,
    systemInstruction: String,
    userPayload: String,
    jsonSchema: String,
    maxOutputTokens: Int
  ) throws -> String {
    throw NuraiNativeError.runtimeNotLinked(
      "Native LiteRT-LM iOS XCFramework is not linked in this build."
    )
  }

  func cancelActiveRun() {
    llamaBridge.cancel()
  }
}

final class DynamicIosEmbedderHost: NuraiNativeEmbedderHost {
  private typealias EmbedFn = @convention(c) (
    UnsafePointer<CChar>?,
    UnsafePointer<CChar>?,
    UnsafeMutablePointer<Float>?,
    Int32
  ) -> Int32

  private let embedFn: EmbedFn?

  init() {
    if let h = dlopen(nil, RTLD_NOW) {
      self.embedFn = unsafeBitCast(dlsym(h, "nurai_embed_float32"), to: EmbedFn?.self)
    } else {
      self.embedFn = nil
    }
  }

  var isNativeRuntimeLinked: Bool { embedFn != nil }

  private func resolveCoreMlModelUrl(modelRevision: String) -> URL? {
    guard let appSupport = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first else {
      return nil
    }
    let sanitized = modelRevision.replacingOccurrences(
      of: "[^a-zA-Z0-9._-]",
      with: "_",
      options: .regularExpression
    )
    return appSupport
      .appendingPathComponent("embedders", isDirectory: true)
      .appendingPathComponent(sanitized, isDirectory: true)
      .appendingPathComponent("model.mlmodelc", isDirectory: true)
  }

  func isModelReady(modelRevision: String) -> Bool {
    guard !modelRevision.isEmpty else { return false }
    if isNativeRuntimeLinked {
      return true
    }
    guard let url = resolveCoreMlModelUrl(modelRevision: modelRevision) else { return false }
    return FileManager.default.fileExists(atPath: url.path)
  }

  func embedFloat32(
    modelRevision: String,
    inputText: String,
    targetDimensions: Int
  ) throws -> [Double] {
    if let fn = embedFn {
      var buffer = [Float](repeating: 0.0, count: max(1, targetDimensions))
      let written = modelRevision.withCString { cRev in
        inputText.withCString { cText in
          buffer.withUnsafeMutableBufferPointer { ptr in
            fn(cRev, cText, ptr.baseAddress, Int32(targetDimensions))
          }
        }
      }
      if written > 0 {
        return buffer.prefix(Int(written)).map { Double($0) }
      }
      throw NuraiNativeError.invalidArtifact("nurai_embed_float32 returned status \(written)")
    }

    if let url = resolveCoreMlModelUrl(modelRevision: modelRevision),
       FileManager.default.fileExists(atPath: url.path) {
      let config = MLModelConfiguration()
      _ = try MLModel(contentsOf: url, configuration: config)
      throw NuraiNativeError.runtimeNotLinked(
        "CoreML model loaded at \(url.lastPathComponent); attach SentencePiece tokenizer bridge (`nurai_embed_float32`)."
      )
    }

    throw NuraiNativeError.runtimeNotLinked(
      "Native CoreML/ONNX embedder runtime is not linked in this build."
    )
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, SFSafariViewControllerDelegate {
  private let inferenceQueue = DispatchQueue(
    label: "com.nurai.native_inference",
    qos: .userInitiated
  )
  private var deviceChannel: FlutterMethodChannel?
  private weak var activeAuthSafari: SFSafariViewController?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UIDevice.current.isBatteryMonitoringEnabled = true
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerNuraiChannels(messenger: engineBridge.applicationRegistrar.messenger())
  }

  private func registerNuraiChannels(messenger: FlutterBinaryMessenger) {
    if NuraiNativeRuntimeRegistry.llmHost == nil {
      NuraiNativeRuntimeRegistry.llmHost = DynamicIosLlmHost()
    }
    if NuraiNativeRuntimeRegistry.embedderHost == nil {
      NuraiNativeRuntimeRegistry.embedderHost = DynamicIosEmbedderHost()
    }

    let deviceChannel = FlutterMethodChannel(
      name: "com.nurai/device_runtime",
      binaryMessenger: messenger
    )
    self.deviceChannel = deviceChannel
    deviceChannel.setMethodCallHandler { [weak self] call, result in
      if call.method == "getDeviceTelemetry" {
        result(self?.readDeviceTelemetry() ?? [:])
      } else if call.method == "openAuthBrowser",
                let args = call.arguments as? [String: Any],
                let rawUrl = args["url"] as? String,
                let url = URL(string: rawUrl),
                (url.scheme == "https" || url.scheme == "http") {
        self?.presentInAppAuthBrowser(url: url, result: result)
      } else if call.method == "closeAuthBrowser" {
        self?.dismissInAppAuthBrowser(result: result)
      } else if call.method == "openExternalUrl",
                let args = call.arguments as? [String: Any],
                let rawUrl = args["url"] as? String,
                let url = URL(string: rawUrl),
                (url.scheme == "https" || url.scheme == "http") {
        DispatchQueue.main.async {
          UIApplication.shared.open(url, options: [:]) { opened in
            result(opened)
          }
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let llmChannel = FlutterMethodChannel(
      name: "com.nurai/local_llm",
      binaryMessenger: messenger
    )
    llmChannel.setMethodCallHandler { [weak self] call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      let host = NuraiNativeRuntimeRegistry.llmHost
      switch call.method {
      case "getRuntimeCapabilities":
        let dynamicLlm = host as? DynamicIosLlmHost
        let dynamicEmbedder = NuraiNativeRuntimeRegistry.embedderHost as? DynamicIosEmbedderHost
        result([
          "llamaNativeLinked": dynamicLlm?.isLlamaNativeLinked ?? false,
          "liteRtNativeLinked": dynamicLlm?.isLiteRtNativeLinked ?? false,
          "embedderNativeLinked": dynamicEmbedder?.isNativeRuntimeLinked ?? false,
          "platform": "ios",
        ])
      case "isLlamaReady":
        let path = args["modelPath"] as? String ?? ""
        let ready = !path.isEmpty
          && FileManager.default.fileExists(atPath: path)
          && (host?.isLlamaReady(modelPath: path) ?? false)
        result(ready)
      case "runLlamaGbnf":
        guard let host = host else {
          result(FlutterError(
            code: "UNAVAILABLE",
            message: "Native llama.cpp XCFramework is not linked in this build.",
            details: nil
          ))
          return
        }
        let modelPath = args["modelPath"] as? String ?? ""
        let prompt = args["prompt"] as? String ?? ""
        let gbnfGrammar = args["gbnfGrammar"] as? String ?? ""
        let maxTokens = args["maxTokens"] as? Int ?? 256
        let contextTokens = args["contextTokens"] as? Int ?? 2048
        let temperature = args["temperature"] as? Double ?? 0.0
        self?.inferenceQueue.async {
          do {
            let output = try host.runLlamaGbnf(
              modelPath: modelPath,
              prompt: prompt,
              gbnfGrammar: gbnfGrammar,
              maxTokens: maxTokens,
              contextTokens: contextTokens,
              temperature: temperature
            )
            DispatchQueue.main.async { result(output) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(code: "INFERENCE_ERROR", message: error.localizedDescription, details: nil))
            }
          }
        }
      case "isLiteRtReady":
        let path = args["taskBundlePath"] as? String ?? ""
        let ready = !path.isEmpty
          && FileManager.default.fileExists(atPath: path)
          && (host?.isLiteRtReady(taskBundlePath: path) ?? false)
        result(ready)
      case "runLiteRtStructured":
        guard let host = host else {
          result(FlutterError(
            code: "UNAVAILABLE",
            message: "Native LiteRT-LM XCFramework is not linked in this build.",
            details: nil
          ))
          return
        }
        let taskBundlePath = args["taskBundlePath"] as? String ?? ""
        let systemInstruction = args["systemInstruction"] as? String ?? ""
        let userPayload = args["userPayload"] as? String ?? ""
        let jsonSchema = args["jsonSchema"] as? String ?? ""
        let maxOutputTokens = args["maxOutputTokens"] as? Int ?? 256
        self?.inferenceQueue.async {
          do {
            let output = try host.runLiteRtStructured(
              taskBundlePath: taskBundlePath,
              systemInstruction: systemInstruction,
              userPayload: userPayload,
              jsonSchema: jsonSchema,
              maxOutputTokens: maxOutputTokens
            )
            DispatchQueue.main.async { result(output) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(code: "INFERENCE_ERROR", message: error.localizedDescription, details: nil))
            }
          }
        }
      case "cancel":
        host?.cancelActiveRun()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let embedderChannel = FlutterMethodChannel(
      name: "com.nurai/semantic_embedder",
      binaryMessenger: messenger
    )
    embedderChannel.setMethodCallHandler { [weak self] call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      let host = NuraiNativeRuntimeRegistry.embedderHost
      switch call.method {
      case "isModelReady":
        let rev = args["modelRevision"] as? String ?? ""
        result(host?.isModelReady(modelRevision: rev) ?? false)
      case "embedFloat32":
        guard let host = host else {
          result(FlutterError(
            code: "UNAVAILABLE",
            message: "Native ONNX/LiteRT embedder runtime not linked.",
            details: nil
          ))
          return
        }
        let rev = args["modelRevision"] as? String ?? ""
        let inputText = args["inputText"] as? String ?? ""
        let targetDimensions = args["targetDimensions"] as? Int ?? 256
        self?.inferenceQueue.async {
          do {
            let vec = try host.embedFloat32(
              modelRevision: rev,
              inputText: inputText,
              targetDimensions: targetDimensions
            )
            DispatchQueue.main.async { result(vec) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(code: "EMBED_ERROR", message: error.localizedDescription, details: nil))
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func readDeviceTelemetry() -> [String: Any] {
    let totalRamMb = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
    let availBytes = os_proc_available_memory()
    let availRamMb = Int(availBytes / (1024 * 1024))
    let thermal = ProcessInfo.processInfo.thermalState
    let throttled = thermal == .serious || thermal == .critical
    let rawBattery = UIDevice.current.batteryLevel
    let batteryPct = rawBattery >= 0 ? Int(rawBattery * 100.0) : 100

    return [
      "totalRamMb": totalRamMb,
      "availableRamMb": availRamMb,
      "isMemoryUnderPressure": availRamMb > 0 && availRamMb < 768,
      "isThermallyThrottled": throttled,
      "batteryPercent": batteryPct,
      "isLowBattery": batteryPct >= 0 && batteryPct < 15,
      "platform": "ios",
    ]
  }

  private func topMostViewController() -> UIViewController? {
    let windowScenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
    let keyWindow = windowScenes
      .first(where: { $0.activationState == .foregroundActive })?
      .windows.first(where: { $0.isKeyWindow })
      ?? windowScenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })
      ?? windowScenes.flatMap { $0.windows }.first
    var top = keyWindow?.rootViewController
    while let presented = top?.presentedViewController {
      if presented === activeAuthSafari { break }
      top = presented
    }
    return top
  }

  private func presentInAppAuthBrowser(url: URL, result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        result(false)
        return
      }
      let launch = {
        guard let presenter = self.topMostViewController() else {
          UIApplication.shared.open(url, options: [:]) { opened in
            result(opened)
          }
          return
        }
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        config.barCollapsingEnabled = true
        let safari = SFSafariViewController(url: url, configuration: config)
        safari.dismissButtonStyle = .cancel
        safari.modalPresentationStyle = .pageSheet
        safari.delegate = self
        self.activeAuthSafari = safari
        presenter.present(safari, animated: true) {
          result(true)
        }
      }
      if let existing = self.activeAuthSafari, existing.presentingViewController != nil {
        existing.dismiss(animated: false) {
          self.activeAuthSafari = nil
          launch()
        }
      } else {
        launch()
      }
    }
  }

  private func dismissInAppAuthBrowser(result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        result(false)
        return
      }
      if let safari = self.activeAuthSafari, safari.presentingViewController != nil {
        self.activeAuthSafari = nil
        safari.dismiss(animated: true) {
          result(true)
        }
      } else {
        self.activeAuthSafari = nil
        result(true)
      }
    }
  }

  func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
    if activeAuthSafari === controller {
      activeAuthSafari = nil
      deviceChannel?.invokeMethod("authBrowserDismissed", arguments: nil)
    }
  }
}
