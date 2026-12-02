import CryptoKit
import DeviceCheck
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PrivoraRewardDevice") {
      FlutterMethodChannel(name: "kz.privora/reward_device", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { [weak self] call, result in
          guard call.method == "prove" else { result(FlutterMethodNotImplemented); return }
          guard #available(iOS 14.0, *), let args = call.arguments as? [String: Any],
            let nonce = args["nonce"] as? String, let installation = args["installation"] as? String,
            DCAppAttestService.shared.isSupported, DCDevice.current.isSupported else {
            result(FlutterError(code: "DEVICE_UNAVAILABLE", message: "App Attest or DeviceCheck unavailable", details: nil))
            return
          }
          self?.attest(nonce: nonce, installation: installation, needEnrollment: args["enroll"] as? Bool ?? true, result: result)
        }
    }
  }

  @available(iOS 14.0, *)
  private func attest(nonce: String, installation: String, needEnrollment: Bool, result: @escaping FlutterResult) {
    let service = DCAppAttestService.shared
    let defaults = UserDefaults.standard
    let storage = "privora.reward.attestKey"
    let data = Data(SHA256.hash(data: Data("\(nonce):\(installation)".utf8)))
    let failure = FlutterError(code: "DEVICE_UNAVAILABLE", message: "Could not verify this installation", details: nil)
    func fail() { DispatchQueue.main.async { result(failure) } }
    func finish(_ key: String, _ evidence: Data, _ enrolled: Bool) {
      DCDevice.current.generateToken { token, _ in
        guard let token = token else { fail(); return }
        DispatchQueue.main.async {
          result(["keyId": key, "evidence": evidence.base64EncodedString(),
            "attestation": enrolled, "deviceToken": token.base64EncodedString()])
        }
      }
    }
    if let key = defaults.string(forKey: storage) {
      service.generateAssertion(key, clientDataHash: data) { evidence, _ in
        guard let evidence = evidence else {
          defaults.removeObject(forKey: storage)
          fail()
          return
        }
        finish(key, evidence, false)
      }
    } else if needEnrollment {
      service.generateKey { key, _ in
        guard let key = key else { fail(); return }
        service.attestKey(key, clientDataHash: data) { evidence, _ in
          guard let evidence = evidence else { fail(); return }
          defaults.set(key, forKey: storage)
          finish(key, evidence, true)
        }
      }
    } else { fail() }
  }
}
