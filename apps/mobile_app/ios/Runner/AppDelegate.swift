import Flutter
import UIKit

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

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UIDevice.current.isBatteryMonitoringEnabled = true
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerNuraiChannels(messenger: engineBridge.applicationRegistrar.messenger())
  }

  private func registerNuraiChannels(messenger: FlutterBinaryMessenger) {
    let deviceChannel = FlutterMethodChannel(
      name: "com.nurai/device_runtime",
      binaryMessenger: messenger
    )
    deviceChannel.setMethodCallHandler { [weak self] call, result in
      if call.method == "getDeviceTelemetry" {
        result(self?.readDeviceTelemetry() ?? [:])
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let llmChannel = FlutterMethodChannel(
      name: "com.nurai/local_llm",
      binaryMessenger: messenger
    )
    llmChannel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      let host = NuraiNativeRuntimeRegistry.llmHost
      switch call.method {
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
        do {
          let output = try host.runLlamaGbnf(
            modelPath: args["modelPath"] as? String ?? "",
            prompt: args["prompt"] as? String ?? "",
            gbnfGrammar: args["gbnfGrammar"] as? String ?? "",
            maxTokens: args["maxTokens"] as? Int ?? 256,
            contextTokens: args["contextTokens"] as? Int ?? 2048,
            temperature: args["temperature"] as? Double ?? 0.0
          )
          result(output)
        } catch {
          result(FlutterError(code: "INFERENCE_ERROR", message: error.localizedDescription, details: nil))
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
        do {
          let output = try host.runLiteRtStructured(
            taskBundlePath: args["taskBundlePath"] as? String ?? "",
            systemInstruction: args["systemInstruction"] as? String ?? "",
            userPayload: args["userPayload"] as? String ?? "",
            jsonSchema: args["jsonSchema"] as? String ?? "",
            maxOutputTokens: args["maxOutputTokens"] as? Int ?? 256
          )
          result(output)
        } catch {
          result(FlutterError(code: "INFERENCE_ERROR", message: error.localizedDescription, details: nil))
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
    embedderChannel.setMethodCallHandler { call, result in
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
        do {
          let vec = try host.embedFloat32(
            modelRevision: args["modelRevision"] as? String ?? "",
            inputText: args["inputText"] as? String ?? "",
            targetDimensions: args["targetDimensions"] as? Int ?? 256
          )
          result(vec)
        } catch {
          result(FlutterError(code: "EMBED_ERROR", message: error.localizedDescription, details: nil))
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
}
