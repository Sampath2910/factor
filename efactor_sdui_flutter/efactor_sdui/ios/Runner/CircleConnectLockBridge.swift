import Flutter
import Foundation
import LocalAuthentication
import Security

/// Circle Connect App lock + Locked chats (`window.CircleConnectLock`), iOS
/// side. Flutter side: lib/services/circle_connect_lock_service.dart.
///
/// - Locked chats key: 32 random bytes per account in the Keychain, readable
///   only after Face ID / Touch ID or the phone passcode (user presence), on
///   this device only, and only while the phone has a passcode (iOS deletes
///   the item when the passcode is removed). Not in backups. Never logged.
/// - App lock: Face ID / Touch ID only; the fallback button is the page's PIN.
///
/// Errors use the page's codes: cancelled | failed | locked_out | unavailable.
final class CircleConnectLockBridge {
  static let channelName = "tech.efactor/cc_lock"

  private static let service = "tech.efactor.cc_lock"
  private static let namePrefix = "cc_lock_"
  private static let keyBytes = 32
  private static let defaultKeyTitle = "Unlock Locked chats"
  private static let defaultConfirmTitle = "Unlock Circle Connect"
  private static let defaultUsePin = "Use PIN"

  private let queue = DispatchQueue(label: "tech.efactor.cc_lock", qos: .userInitiated)
  /// One prompt at a time (main thread only).
  private var busy = false

  typealias Done = (Any?, String?) -> Void

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterError(code: "failed", message: nil, details: nil))
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      let name = args["name"] as? String ?? ""
      switch call.method {
      case "isAvailable":
        result(self.isAvailable())
      case "getKey":
        let title = Self.text(args["title"], Self.defaultKeyTitle)
        self.exclusive(result) { done in self.getKey(name: name, title: title, done: done) }
      case "confirm":
        let title = Self.text(args["title"], Self.defaultConfirmTitle)
        let usePin = Self.text(args["cancelLabel"], Self.defaultUsePin)
        self.exclusive(result) { done in self.confirm(title: title, usePin: usePin, done: done) }
      case "deleteKey":
        if name.hasPrefix(Self.namePrefix) { Self.deleteItem(name) }
        result(true)
      case "deleteAll":
        SecItemDelete([
          kSecClass: kSecClassGenericPassword,
          kSecAttrService: Self.service,
        ] as CFDictionary)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - Calls

  private func exclusive(_ result: @escaping FlutterResult, _ body: (@escaping Done) -> Void) {
    if busy {
      result(FlutterError(code: "failed", message: nil, details: nil))
      return
    }
    busy = true
    var answered = false
    body { [weak self] value, error in
      DispatchQueue.main.async {
        guard !answered else { return }
        answered = true
        self?.busy = false
        if let error {
          result(FlutterError(code: error, message: nil, details: nil))
        } else {
          result(value)
        }
      }
    }
  }

  private static func text(_ value: Any?, _ fallback: String) -> String {
    let v = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return v.isEmpty ? fallback : v
  }

  /// The phone has a passcode (with or without Face ID / Touch ID).
  private static func deviceSecure() -> Bool {
    LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
  }

  private func isAvailable() -> [String: Any] {
    guard Self.deviceSecure() else {
      return ["available": false, "biometric": false, "reason": "no_screen_lock"]
    }
    let biometric = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    return ["available": true, "biometric": biometric]
  }

  // MARK: - App lock

  private func confirm(title: String, usePin: String, done: @escaping Done) {
    let context = LAContext()
    // Circle Connect team: "Use PIN" is the Cancel button, and iOS shows no
    // "Enter Password" button of its own (the page's PIN is the other way in).
    context.localizedCancelTitle = usePin
    context.localizedFallbackTitle = ""
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
      done(nil, (error as? LAError)?.code == .biometryLockout ? "locked_out" : "unavailable")
      return
    }
    context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: title) { ok, error in
      if ok {
        done(["success": true], nil)
      } else {
        done(nil, Self.code(for: error))
      }
    }
  }

  // MARK: - Locked chats

  private func getKey(name: String, title: String, done: @escaping Done) {
    guard name.hasPrefix(Self.namePrefix) else {
      done(nil, "failed")
      return
    }
    guard Self.deviceSecure() else {
      done(nil, "unavailable")
      return
    }
    queue.async {
      // Reading shows the system prompt itself (user presence).
      let context = LAContext()
      context.localizedReason = title
      var query = Self.baseQuery(name)
      query[kSecReturnData] = true
      query[kSecMatchLimit] = kSecMatchLimitOne
      query[kSecUseAuthenticationContext] = context
      var item: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &item)
      if status != errSecSuccess && status != errSecItemNotFound {
        NSLog("[CCLock] keychain read status %d", Int(status))
      }
      switch status {
      case errSecSuccess:
        if let data = item as? Data, data.count == Self.keyBytes {
          done(["key": data.base64EncodedString(), "created": false], nil)
        } else {
          Self.deleteItem(name)
          self.create(name: name, title: title, done: done)
        }
      case errSecItemNotFound:
        // None yet, or iOS removed it with the passcode: make a new key.
        self.create(name: name, title: title, done: done)
      case errSecUserCanceled:
        done(nil, "cancelled")
      case errSecAuthFailed:
        done(nil, "failed")
      default:
        done(nil, "failed")
      }
    }
  }

  /// Asks first (Face ID / Touch ID / passcode), then stores a new key.
  private func create(name: String, title: String, done: @escaping Done) {
    let context = LAContext()
    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: title) { ok, error in
      guard ok else {
        done(nil, Self.code(for: error))
        return
      }
      var bytes = [UInt8](repeating: 0, count: Self.keyBytes)
      guard SecRandomCopyBytes(kSecRandomDefault, Self.keyBytes, &bytes) == errSecSuccess else {
        done(nil, "failed")
        return
      }
      let data = Data(bytes)
      for i in 0..<bytes.count { bytes[i] = 0 }
      guard let access = SecAccessControlCreateWithFlags(
        nil,
        kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
        .userPresence,
        nil
      ) else {
        done(nil, "failed")
        return
      }
      Self.deleteItem(name)
      var add = Self.baseQuery(name)
      add[kSecValueData] = data
      add[kSecAttrAccessControl] = access
      let status = SecItemAdd(add as CFDictionary, nil)
      if status == errSecSuccess {
        done(["key": data.base64EncodedString(), "created": true], nil)
      } else {
        done(nil, "failed")
      }
    }
  }

  // MARK: - Helpers

  private static func baseQuery(_ name: String) -> [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: name,
    ]
  }

  private static func deleteItem(_ name: String) {
    SecItemDelete(baseQuery(name) as CFDictionary)
  }

  private static func code(for error: Error?) -> String {
    guard let laError = error as? LAError else { return "failed" }
    // The system's reason number only, never any key material.
    NSLog("[CCLock] prompt closed: LAError %ld", laError.code.rawValue)
    switch laError.code {
    case .userCancel, .appCancel, .systemCancel, .userFallback:
      return "cancelled"
    case .biometryLockout:
      return "locked_out"
    case .passcodeNotSet, .biometryNotAvailable, .biometryNotEnrolled:
      return "unavailable"
    default:
      return "failed"
    }
  }
}
