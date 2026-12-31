import AVFoundation
import CallKit
import Foundation
import PushKit
import UIKit
import UserNotifications
import WebKit

/// iOS VoIP calling: PushKit (wake on a VoIP push while killed/locked) +
/// CallKit (the full-screen system call UI), the iPhone equivalent of the
/// Android full-screen call ring.
///
/// Contract confirmed with the grid-chat team (2026-12-23):
///  - VoIP pushes are 1:1 ONLY. The ring UUID is minted per call_id.
///  - Decline before answer  -> POST call/native_action { action_token, action:"decline" }
///    (signed token, no session needed — works from a killed app).
///  - Hang up after answer    -> POST call/end { call_id, peer_grid_id }.
///    NEVER send conversation_id to call/end (the server treats any
///    conversation_id as a GROUP hang-up). conversation_id is only used to open
///    the chat view on answer.
///  - Teardown push types: MISSED_CALL / CALL_CANCELLED -> report-then-end.
///
/// The web app owns WebRTC media, so answering hands off to the WebView (via
/// Dart) rather than connecting media natively.
final class VoipCallManager: NSObject {
  private let callEndURL = "https://efactor.tech/index.php/grid-chat/api/call/end"
  private let nativeActionURL = "https://efactor.tech/index.php/grid-chat/api/call/native_action"
  private let cookieOrigin = "efactor.tech"

  private weak var appDelegate: AppDelegate?
  private var pushRegistry: PKPushRegistry?
  private var provider: CXProvider?

  private(set) var latestVoipToken: String?

  private var contexts: [UUID: CallContext] = [:]
  private var callIdToUUID: [String: UUID] = [:]

  // GRID huddles (Professional Space) rung over VoIP. Keyed by the huddle tag
  // `grid_huddle_<channelId>` (same tag as the Android ring / FCM contract).
  private var huddles: [UUID: HuddleContext] = [:]
  private var huddleTagToUUID: [String: UUID] = [:]
  private var huddleTimers: [UUID: Timer] = [:]
  /// Circle Connect calls: stop ringing by itself after 60 s if no cancel push
  /// arrives (Circle Connect team).
  private var callTimers: [UUID: Timer] = [:]
  private let callObserver = CXCallObserver()

  private struct HuddleContext {
    let uuid: UUID
    let tag: String
    let channelId: String
    /// The push data, handed to Dart on Accept (target_url, title, ...).
    let payload: [String: Any]
    var hasAnswered: Bool
  }

  /// Unanswered huddle rings stop after this long (GRID contract, = Android).
  static let huddleRingSeconds: TimeInterval = 60
  static let callRingSeconds: TimeInterval = 60

  /// Signed-out safety net: set false by Dart at logout, true when a signed-in
  /// session registers. Unset (an install that hasn't run the new Dart yet)
  /// counts as signed in, so real calls are never dropped.
  static let signedInKey = "efactor.voip.signed_in"
  static var isSignedIn: Bool {
    UserDefaults.standard.object(forKey: signedInKey) as? Bool ?? true
  }
  static func setSignedIn(_ signedIn: Bool) {
    UserDefaults.standard.set(signedIn, forKey: signedInKey)
  }

  private struct CallContext {
    let uuid: UUID
    let callId: String
    let peerGridId: String
    let actionToken: String
    let conversationId: String
    let roomUrl: String
    let callerName: String
    let callerGridId: String
    let isVideo: Bool
    var hasAnswered: Bool

    /// Keys match Dart's IncomingCallData.fromJson so the WebView opens on the
    /// right call when Dart drains the answer hand-off.
    func dartPayload() -> [String: Any] {
      var out: [String: Any] = [
        "call_id": callId,
        "caller_name": callerName,
        "caller_grid_id": callerGridId,
        "call_type": isVideo ? "video" : "audio",
      ]
      if !conversationId.isEmpty { out["conversation_id"] = conversationId }
      if !roomUrl.isEmpty { out["room_url"] = roomUrl }
      if !actionToken.isEmpty { out["action_token"] = actionToken }
      return out
    }
  }

  // MARK: - Lifecycle

  func start(appDelegate: AppDelegate) {
    self.appDelegate = appDelegate

    let config: CXProviderConfiguration
    if #available(iOS 14.0, *) {
      config = CXProviderConfiguration()
    } else {
      config = CXProviderConfiguration(localizedName: appDisplayName())
    }
    config.supportsVideo = true
    config.maximumCallGroups = 1
    config.maximumCallsPerCallGroup = 1
    config.supportedHandleTypes = [.generic]
    if Bundle.main.url(forResource: "call_ringtone", withExtension: "aiff") != nil {
      config.ringtoneSound = "call_ringtone.aiff"
    }
    let provider = CXProvider(configuration: config)
    provider.setDelegate(self, queue: nil)
    self.provider = provider

    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    self.pushRegistry = registry
  }

  var currentEnvironment: String { apsEnvironment() }
  var currentBundleId: String { Bundle.main.bundleIdentifier ?? "com.efactor.sdui" }

  /// Ends the active CallKit call because the web layer reported the call
  /// finished (remote hang-up / local web End). Does NOT post to the server —
  /// the web side already tore the call down.
  func endCallFromWeb(callId: String?) {
    let target: UUID?
    if let callId = callId?.trimmingCharacters(in: .whitespacesAndNewlines), !callId.isEmpty {
      target = callIdToUUID[callId]
    } else {
      target = contexts.keys.first
    }
    guard let uuid = target else { return }
    provider?.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
    removeContext(uuid)
  }

  // MARK: - Incoming push handling

  private func handleIncomingPush(_ payload: [AnyHashable: Any], completion: @escaping () -> Void) {
    let data = flatten(payload)
    let type = strVal(data, ["type", "event"]).uppercased()
    let callId = strVal(data, ["call_id", "callId", "id"])

    let callerName = strVal(data, ["caller_name", "callerName", "title", "name"])

    // Signed out (logout / session expired): a VoIP token doesn't change on
    // logout, so the server may still send. Never ring; report + end at once.
    if !VoipCallManager.isSignedIn {
      NSLog("[VoipCallManager] VoIP push while signed out (\(type)): reported and ended, not rung")
      endCallForTeardown(callId: "", callerName: callerName, missed: false, completion: completion)
      return
    }

    // GRID huddles (type PROFESSIONAL_SPACE_EVENT, kind in `event`).
    if type == "PROFESSIONAL_SPACE_EVENT" {
      handleHuddlePush(data, completion: completion)
      return
    }

    // Any call-end event stops the ring (same list as Dart's
    // CallLifecycleTracker.kEndCallTypes and the Android native ring). Before,
    // only MISSED_CALL / CALL_CANCELLED / CALL_MISSED did; e.g. CALL_HANDLED or
    // HANGUP sent over VoIP would have rung as a new call.
    if VoipCallManager.endCallTypes.contains(type) {
      endCallForTeardown(callId: callId,
                         callerName: callerName,
                         missed: type.contains("MISSED"),
                         completion: completion)
      return
    }
    // Not a Circle Connect call (e.g. a GRID huddle or a chat push sent over
    // VoIP before this build handles it): Apple requires a reported call for
    // every VoIP push, so report it and end it at once instead of ringing it
    // as a 1:1 call.
    if VoipCallManager.notCallTypes.contains(type) {
      NSLog("[VoipCallManager] non-call VoIP push (\(type)): reported and ended, not rung")
      // Empty callId: a non-call push must never end a real call in progress.
      endCallForTeardown(callId: "", callerName: callerName, missed: false, completion: completion)
      return
    }
    reportIncoming(data: data, callId: callId, completion: completion)
  }

  /// CallLifecycleTracker.kEndCallTypes (Dart) / NativeCallRing END_TYPES (Android).
  static let endCallTypes: Set<String> = [
    "MISSED_CALL", "CALL_MISSED", "CALL_HANDLED", "CALL_CANCELLED",
    "CANCEL_CALL", "REJECTED", "HANGUP", "CALL_ENDED",
  ]

  /// Push types that are never a call (Professional Space is handled above).
  static let notCallTypes: Set<String> = [
    "PROFESSIONAL_SPACE_EVENT", "CHAT_MESSAGE", "MESSAGE", "NEW_MESSAGE",
  ]

  // MARK: - GRID huddles

  /// `tag` from the push, else `grid_huddle_<channel_id>`.
  private func huddleTag(_ data: [String: Any]) -> String {
    let tag = strVal(data, ["tag"])
    if !tag.isEmpty { return tag }
    let channelId = strVal(data, ["channel_id", "channelId"])
    return channelId.isEmpty ? "" : "grid_huddle_\(channelId)"
  }

  private func handleHuddlePush(_ data: [String: Any], completion: @escaping () -> Void) {
    let event = strVal(data, ["event"]).uppercased()
    let tag = huddleTag(data)
    let title = strVal(data, ["title", "channel_name"])
    switch event {
    case "HUDDLE_STARTED":
      let ring = strVal(data, ["ring"]).lowercased()
      if (ring == "1" || ring == "true"), !tag.isEmpty {
        reportHuddle(data, tag: tag, completion: completion)
      } else {
        // Not a ring (shouldn't come over VoIP): satisfy PushKit, don't ring.
        endCallForTeardown(callId: "", callerName: title, missed: false, completion: completion)
      }
    case "HUDDLE_ENDED", "HUDDLE_JOINED":
      if let uuid = huddleTagToUUID[tag] {
        endHuddle(uuid, reason: event == "HUDDLE_JOINED" ? .answeredElsewhere : .remoteEnded)
        completion()
      } else {
        endCallForTeardown(callId: "", callerName: title, missed: false, completion: completion)
      }
    default:
      endCallForTeardown(callId: "", callerName: title, missed: false, completion: completion)
    }
  }

  private var anotherCallActive: Bool {
    !contexts.isEmpty || !huddles.isEmpty || callObserver.calls.contains { !$0.hasEnded }
  }

  private func reportHuddle(_ data: [String: Any], tag: String, completion: @escaping () -> Void) {
    guard let provider = provider else { completion(); return }
    var title = strVal(data, ["title", "channel_name"])
    if title.isEmpty { title = "Huddle" }

    // Already ringing this huddle: don't ring twice.
    if huddleTagToUUID[tag] != nil {
      completion()
      return
    }
    // Busy (another call / huddle): quiet notification, no ring (GRID contract).
    if anotherCallActive {
      NSLog("[VoipCallManager] huddle while busy: quiet notification tag=\(tag)")
      postQuietHuddleNotification(data, tag: tag, title: title)
      endCallForTeardown(callId: "", callerName: title, missed: false, completion: completion)
      return
    }

    let uuid = UUID()
    huddles[uuid] = HuddleContext(uuid: uuid, tag: tag,
                                  channelId: strVal(data, ["channel_id", "channelId"]),
                                  payload: data, hasAnswered: false)
    huddleTagToUUID[tag] = uuid

    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: tag)
    update.localizedCallerName = title
    update.hasVideo = false
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false

    provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
      guard let self = self else { completion(); return }
      if let error = error {
        NSLog("[VoipCallManager] huddle reportNewIncomingCall failed: \(error.localizedDescription)")
        self.removeHuddle(uuid)
      } else {
        NSLog("[VoipCallManager] huddle ringing tag=\(tag)")
        self.huddleTimers[uuid] = Timer.scheduledTimer(withTimeInterval: VoipCallManager.huddleRingSeconds, repeats: false) { [weak self] _ in
          guard let self = self, let ctx = self.huddles[uuid], !ctx.hasAnswered else { return }
          NSLog("[VoipCallManager] huddle unanswered after \(Int(VoipCallManager.huddleRingSeconds))s tag=\(ctx.tag)")
          self.endHuddle(uuid, reason: .unanswered)
        }
      }
      completion()
    }
  }

  private func endHuddle(_ uuid: UUID, reason: CXCallEndedReason) {
    provider?.reportCall(with: uuid, endedAt: Date(), reason: reason)
    removeHuddle(uuid)
  }

  private func removeHuddle(_ uuid: UUID) {
    huddleTimers.removeValue(forKey: uuid)?.invalidate()
    if let ctx = huddles.removeValue(forKey: uuid) {
      huddleTagToUUID.removeValue(forKey: ctx.tag)
    }
  }

  /// The huddle page reported the user left / the huddle ended
  /// (huddleLeft / huddleEnded on CircleConnectPushBridge, via Dart).
  func endHuddleFromWeb(channelId: String?, huddleId: String?) {
    let channel = channelId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let target: UUID?
    if !channel.isEmpty {
      target = huddleTagToUUID["grid_huddle_\(channel)"]
        ?? huddles.values.first(where: { $0.channelId == channel })?.uuid
    } else {
      target = huddles.keys.first
    }
    guard let uuid = target else { return }
    NSLog("[VoipCallManager] huddle ended by the page")
    endHuddle(uuid, reason: .remoteEnded)
  }

  /// Fallback for HUDDLE_ENDED / HUDDLE_JOINED delivered as a normal
  /// (background) push instead of VoIP. Returns true when it was a huddle stop.
  @discardableResult
  func endHuddleFromPush(_ userInfo: [AnyHashable: Any]) -> Bool {
    let data = flatten(userInfo)
    guard strVal(data, ["type"]).uppercased() == "PROFESSIONAL_SPACE_EVENT" else { return false }
    let event = strVal(data, ["event"]).uppercased()
    guard event == "HUDDLE_ENDED" || event == "HUDDLE_JOINED" else { return false }
    if let uuid = huddleTagToUUID[huddleTag(data)] {
      NSLog("[VoipCallManager] huddle \(event) via background push: ring stopped")
      endHuddle(uuid, reason: event == "HUDDLE_JOINED" ? .answeredElsewhere : .remoteEnded)
    }
    return true
  }

  /// Busy rule: a silent notification instead of a ring. Its userInfo is the
  /// push data, so a tap opens the huddle through the normal notification path.
  private func postQuietHuddleNotification(_ data: [String: Any], tag: String, title: String) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = strVal(data, ["body", "text", "channel_name"])
    content.sound = nil
    content.threadIdentifier = tag
    var info: [String: Any] = [:]
    for (key, value) in data where value is String || value is NSNumber {
      info[key] = value
    }
    content.userInfo = info
    let request = UNNotificationRequest(identifier: tag, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request) { error in
      if let error = error {
        NSLog("[VoipCallManager] quiet huddle notification failed: \(error.localizedDescription)")
      }
    }
  }

  private func reportIncoming(data: [String: Any], callId: String, completion: @escaping () -> Void) {
    guard let provider = provider else { completion(); return }

    // Duplicate push for a call we're already ringing: must still satisfy the
    // "report a call per push" rule, but don't ring twice.
    if !callId.isEmpty, callIdToUUID[callId] != nil {
      completion()
      return
    }

    let isVideo = strVal(data, ["call_type", "callType", "type"]).lowercased() == "video"
    var callerName = strVal(data, ["caller_name", "callerName", "title", "name"])
    // A name the user saved in the phone's contacts wins (Circle Connect No. 5).
    if let saved = VoipCallManager.savedContactName(strVal(data, ["caller_grid_id", "callerGridId"])) {
      callerName = saved
    }
    if callerName.isEmpty { callerName = "Efactor Member" }
    let callerGridId = strVal(data, ["caller_grid_id", "callerGridId"])
    var peerGridId = strVal(data, ["peer_grid_id", "peerGridId"])
    if peerGridId.isEmpty { peerGridId = callerGridId } // peer = caller, from the callee's side
    let actionToken = strVal(data, ["action_token", "actionToken", "call_token", "token"])
    let conversationId = strVal(data, ["conversation_id", "conversationId"])
    let roomUrl = strVal(data, ["room_url", "roomUrl", "url"])

    let uuid = UUID()
    let ctx = CallContext(uuid: uuid, callId: callId, peerGridId: peerGridId,
                          actionToken: actionToken, conversationId: conversationId,
                          roomUrl: roomUrl, callerName: callerName,
                          callerGridId: callerGridId, isVideo: isVideo, hasAnswered: false)
    contexts[uuid] = ctx
    if !callId.isEmpty { callIdToUUID[callId] = uuid }

    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: callerGridId.isEmpty ? (callId.isEmpty ? callerName : callId) : callerGridId)
    update.localizedCallerName = callerName
    update.hasVideo = isVideo
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false

    provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
      if let error = error {
        NSLog("[VoipCallManager] reportNewIncomingCall failed: \(error.localizedDescription)")
        self?.removeContext(uuid)
      } else if let self = self {
        self.callTimers[uuid] = Timer.scheduledTimer(withTimeInterval: VoipCallManager.callRingSeconds, repeats: false) { [weak self] _ in
          guard let self = self, let ctx = self.contexts[uuid], !ctx.hasAnswered else { return }
          NSLog("[VoipCallManager] call unanswered after \(Int(VoipCallManager.callRingSeconds))s")
          self.provider?.reportCall(with: uuid, endedAt: Date(), reason: .unanswered)
          self.removeContext(uuid)
        }
      }
      completion()
    }
  }

  /// The name saved for [gridId] by Circle Connect's setNames (Flutter
  /// SharedPreferences in UserDefaults: cc_contact_names_active ->
  /// cc_contact_names.<account>).
  static func savedContactName(_ gridId: String) -> String? {
    let id = gridId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !id.isEmpty,
          let account = UserDefaults.standard.string(forKey: "flutter.cc_contact_names_active"),
          let raw = UserDefaults.standard.string(forKey: "flutter.cc_contact_names.\(account)"),
          let data = raw.data(using: .utf8),
          let names = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let name = (names[id] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !name.isEmpty else { return nil }
    return name
  }

  private func endCallForTeardown(callId: String, callerName: String, missed: Bool, completion: @escaping () -> Void) {
    let reason: CXCallEndedReason = missed ? .unanswered : .remoteEnded
    if !callId.isEmpty, let uuid = callIdToUUID[callId] {
      provider?.reportCall(with: uuid, endedAt: Date(), reason: reason)
      removeContext(uuid)
      completion()
      return
    }
    // Unknown call: iOS still requires this VoIP push to report a call, so we
    // report then immediately end it.
    guard let provider = provider else { completion(); return }
    let uuid = UUID()
    let update = CXCallUpdate()
    update.localizedCallerName = callerName.isEmpty ? "Efactor Member" : callerName
    provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] _ in
      self?.provider?.reportCall(with: uuid, endedAt: Date(), reason: reason)
      completion()
    }
  }

  private func removeContext(_ uuid: UUID) {
    callTimers.removeValue(forKey: uuid)?.invalidate()
    if let ctx = contexts.removeValue(forKey: uuid), !ctx.callId.isEmpty {
      callIdToUUID.removeValue(forKey: ctx.callId)
    }
  }

  // MARK: - Server calls (native, so they work from a killed/locked app)

  private func postDecline(actionToken: String) {
    let token = actionToken.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty else {
      NSLog("[VoipCallManager] decline skipped: no action_token (will time out server-side)")
      return
    }
    guard let url = URL(string: nativeActionURL) else { return }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
    req.timeoutInterval = 10
    req.httpBody = try? JSONSerialization.data(withJSONObject: ["action_token": token, "action": "decline"])
    URLSession.shared.dataTask(with: req) { _, resp, err in
      NSLog("[VoipCallManager] call/native_action decline -> \((resp as? HTTPURLResponse)?.statusCode ?? -1) err=\(err?.localizedDescription ?? "none")")
    }.resume()
  }

  private func postHangup(callId: String, peerGridId: String) {
    let cleanId = callId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanId.isEmpty else { return }
    let cleanPeer = peerGridId.trimmingCharacters(in: .whitespacesAndNewlines)
    efactorCookieHeader { [weak self] cookie in
      guard let self = self, let url = URL(string: self.callEndURL) else { return }
      var req = URLRequest(url: url)
      req.httpMethod = "POST"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
      if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
      req.timeoutInterval = 10
      // 1:1 ONLY. Never send conversation_id — call/end reads it as a group hang-up.
      var body: [String: Any] = ["call_id": cleanId]
      if !cleanPeer.isEmpty { body["peer_grid_id"] = cleanPeer }
      req.httpBody = try? JSONSerialization.data(withJSONObject: body)
      URLSession.shared.dataTask(with: req) { _, resp, err in
        NSLog("[VoipCallManager] call/end -> \((resp as? HTTPURLResponse)?.statusCode ?? -1) err=\(err?.localizedDescription ?? "none")")
      }.resume()
    }
  }

  private func efactorCookieHeader(completion: @escaping (String) -> Void) {
    DispatchQueue.main.async {
      WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
        let matched = cookies.filter { cookie in
          let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
          return domain == self.cookieOrigin || domain.hasSuffix("." + self.cookieOrigin) || self.cookieOrigin.hasSuffix("." + domain)
        }
        completion(matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
      }
    }
  }

  // MARK: - Helpers

  private func appDisplayName() -> String {
    return (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
      ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
      ?? "Efactor"
  }

  /// sandbox for development-signed builds (aps-environment=development),
  /// production for TestFlight and the App Store. The server routes each
  /// token to the matching APNs host by this.
  private func apsEnvironment() -> String {
    #if DEBUG
    return "sandbox"
    #else
    guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
          let data = try? Data(contentsOf: url),
          let raw = String(data: data, encoding: .isoLatin1),
          let start = raw.range(of: "<plist"),
          let end = raw.range(of: "</plist>") else {
      return "production"
    }
    let plistStr = String(raw[start.lowerBound..<end.upperBound])
    guard let plistData = plistStr.data(using: .isoLatin1),
          let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
          let entitlements = plist["Entitlements"] as? [String: Any],
          let aps = entitlements["aps-environment"] as? String else {
      return "production"
    }
    return aps == "development" ? "sandbox" : "production"
    #endif
  }

  /// Lifts a nested `data`/`aps` dict to the top level and keeps string-keyed values.
  private func flatten(_ payload: [AnyHashable: Any]) -> [String: Any] {
    var out: [String: Any] = [:]
    for (rawKey, value) in payload {
      guard let key = rawKey as? String else { continue }
      if key == "aps" { continue }
      if key == "data", let nested = value as? [String: Any] {
        for (nk, nv) in nested { out[nk] = nv }
      } else {
        out[key] = value
      }
    }
    return out
  }

  private func strVal(_ dict: [String: Any], _ keys: [String]) -> String {
    for key in keys {
      if let v = dict[key] {
        let s = String(describing: v).trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty && s != "<null>" { return s }
      }
    }
    return ""
  }
}

// MARK: - PKPushRegistryDelegate

extension VoipCallManager: PKPushRegistryDelegate {
  func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
    guard type == .voIP else { return }
    let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
    latestVoipToken = token
    NSLog("[VoipCallManager] VoIP token updated (len=\(token.count))")
    appDelegate?.voipTokenDidUpdate(token: token, environment: currentEnvironment, bundleId: currentBundleId)
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    guard type == .voIP else { return }
    latestVoipToken = nil
    NSLog("[VoipCallManager] VoIP token invalidated")
  }

  // iOS 11+: a VoIP push MUST result in a reported call before completion().
  func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
    guard type == .voIP else { completion(); return }
    handleIncomingPush(payload.dictionaryPayload, completion: completion)
  }
}

// MARK: - CXProviderDelegate

extension VoipCallManager: CXProviderDelegate {
  func providerDidReset(_ provider: CXProvider) {
    contexts.removeAll()
    callIdToUUID.removeAll()
    huddleTimers.values.forEach { $0.invalidate() }
    huddleTimers.removeAll()
    callTimers.values.forEach { $0.invalidate() }
    callTimers.removeAll()
    huddles.removeAll()
    huddleTagToUUID.removeAll()
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    // Huddle: open target_url (the web owns the huddle). The CallKit call
    // stays active for background audio until the page sends huddleLeft /
    // huddleEnded or the user ends it.
    if var huddle = huddles[action.callUUID] {
      huddle.hasAnswered = true
      huddles[action.callUUID] = huddle
      huddleTimers.removeValue(forKey: action.callUUID)?.invalidate()
      appDelegate?.voipHuddleAnswered(huddle.payload)
      action.fulfill()
      return
    }
    guard var ctx = contexts[action.callUUID] else {
      action.fail()
      return
    }
    ctx.hasAnswered = true
    contexts[action.callUUID] = ctx
    callTimers.removeValue(forKey: action.callUUID)?.invalidate()
    // Web owns WebRTC media: hand off to the WebView (buffered if Dart isn't up).
    appDelegate?.voipCallAnswered(ctx.dartPayload())
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    // Only fires when the USER taps End in the CallKit UI. A web-initiated end
    // goes through endCallFromWeb() (reportCall), which does not call this.
    // Huddle Decline / End: just end the call (no server state).
    if huddles[action.callUUID] != nil {
      removeHuddle(action.callUUID)
      action.fulfill()
      return
    }
    if let ctx = contexts[action.callUUID] {
      if ctx.hasAnswered {
        postHangup(callId: ctx.callId, peerGridId: ctx.peerGridId)
      } else {
        postDecline(actionToken: ctx.actionToken)
      }
      removeContext(action.callUUID)
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    // The system activated the call audio session; mirror the ongoing-call
    // configuration so the WebView's WebRTC audio routes correctly.
    do {
      try audioSession.setCategory(.playAndRecord, mode: .voiceChat,
                                   options: [.allowBluetooth, .allowBluetoothA2DP])
    } catch {
      NSLog("[VoipCallManager] didActivate setCategory failed: \(error.localizedDescription)")
    }
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    // No-op: the web layer / call-audio contract tears the session down.
  }
}
