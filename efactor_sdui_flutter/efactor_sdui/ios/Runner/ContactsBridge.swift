import Contacts
import Flutter
import Foundation
import UIKit

/// Names from the phone's contacts for Circle Connect (No. 5), iPhone side.
/// Flutter side: lib/services/circle_connect_contacts_service.dart.
///
/// - Asks only when the page calls request() (never at app start).
/// - getPage: name + phone numbers only, off the main thread. The order is
///   kept in memory while the page reads all pages, then dropped.
/// - With iOS 18 "limited" access, only the contacts the user chose are given.
/// - Contact store changes -> "contactsChanged" to Dart (limited to every 30 s
///   there). Never logs names or numbers.
final class ContactsBridge {
  static let channelName = "tech.efactor/cc_contacts"

  private let store = CNContactStore()
  private let queue = DispatchQueue(label: "tech.efactor.cc_contacts", qos: .userInitiated)
  private var channel: FlutterMethodChannel?
  private var snapshot: [(String, [String])]?
  private var snapshotAt = Date.distantPast
  private var observing = false

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "status":
        result(self.permission())
      case "request":
        self.request(result)
      case "getPage":
        let offset = (args["offset"] as? NSNumber)?.intValue ?? 0
        let limit = (args["limit"] as? NSNumber)?.intValue ?? 500
        self.getPage(offset: offset, limit: limit, result: result)
      case "openSettings":
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url)
        }
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    startObserving()
  }

  private func permission() -> String {
    let status = CNContactStore.authorizationStatus(for: .contacts)
    if #available(iOS 18.0, *), status == .limited { return "limited" }
    switch status {
    case .authorized: return "granted"
    case .notDetermined: return "not_asked"
    default: return "denied"
    }
  }

  private func request(_ result: @escaping FlutterResult) {
    guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined else {
      result(permission()) // iOS won't ask again: answer at once
      return
    }
    store.requestAccess(for: .contacts) { [weak self] _, _ in
      DispatchQueue.main.async {
        guard let self else {
          result("denied")
          return
        }
        result(self.permission())
        self.channel?.invokeMethod("contactsChanged", arguments: nil)
      }
    }
  }

  private func startObserving() {
    guard !observing else { return }
    observing = true
    NotificationCenter.default.addObserver(
      forName: .CNContactStoreDidChange, object: nil, queue: .main
    ) { [weak self] _ in
      self?.snapshot = nil
      self?.channel?.invokeMethod("contactsChanged", arguments: nil)
    }
  }

  private func getPage(offset: Int, limit: Int, result: @escaping FlutterResult) {
    let allowed = ["granted", "limited"].contains(permission())
    guard allowed else {
      snapshot = nil
      result(["error": "denied"])
      return
    }
    queue.async { [weak self] in
      guard let self else { return }
      if self.snapshot == nil || offset == 0 || Date().timeIntervalSince(self.snapshotAt) > 120 {
        self.snapshot = self.readAll()
        self.snapshotAt = Date()
      }
      let list = self.snapshot ?? []
      let from = max(0, min(offset, list.count))
      let to = min(from + max(1, limit), list.count)
      let page = list[from..<to].map { ["name": $0.0, "phones": $0.1] }
      if to >= list.count { self.snapshot = nil } // read finished: drop it
      DispatchQueue.main.async {
        result(["total": list.count, "contacts": page])
      }
    }
  }

  /// All contacts that have a name and a number, in the user's sort order.
  private func readAll() -> [(String, [String])] {
    let keys: [CNKeyDescriptor] = [
      CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
      CNContactOrganizationNameKey as CNKeyDescriptor,
      CNContactPhoneNumbersKey as CNKeyDescriptor,
    ]
    let request = CNContactFetchRequest(keysToFetch: keys)
    request.sortOrder = .userDefault
    var out: [(String, [String])] = []
    do {
      try store.enumerateContacts(with: request) { contact, _ in
        var name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        if name.isEmpty { name = contact.organizationName }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var phones: [String] = []
        for number in contact.phoneNumbers {
          let value = number.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
          if !value.isEmpty, !phones.contains(value) { phones.append(value) }
        }
        if !name.isEmpty, !phones.isEmpty { out.append((name, phones)) }
      }
    } catch {
      NSLog("[CCContacts] read failed")
    }
    return out
  }
}
