import AVKit
import Flutter
import UIKit
import WebKit
import webview_flutter_wkwebview

/// iPhone small window (picture-in-picture) for a GRID huddle.
/// Flutter side: lib/services/call_pip.dart (setHuddlePip) and the GRID page.
///
/// Uses Apple's video-call PiP (AVPictureInPictureVideoCallViewController,
/// iOS 15+). While the window is open, the huddle WebView itself is shown in
/// it, so the page (in its compact `efactor-pip` layout) keeps drawing live.
/// It starts by itself when the user leaves the app during the huddle.
///
/// Reports `pipChanged {inPip, dismissed}` like Android: `dismissed` is true
/// when the window was closed with X (= Leave, agreed with the GRID team),
/// false when the user went back to the app.
///
/// iOS limits (agreed): no buttons in the window; the user's own camera
/// pauses in the background until Apple grants the multitasking camera
/// permission.
final class HuddlePipController: NSObject {
  static let shared = HuddlePipController()

  /// The app's plugin registry (set by AppDelegate), to find the WebView.
  var pluginRegistry: FlutterPluginRegistry?
  /// Sends `pipChanged` to Dart (set by AppDelegate).
  var notify: ((_ inPip: Bool, _ dismissed: Bool) -> Void)?

  private var session: AnyObject?

  /// Huddle joined, or a Circle Connect video call running (active true,
  /// with the page's WebView id), or ended. Huddle: closing the window =
  /// Leave (decided on the Dart side). Call: closing keeps the call.
  func setHuddlePip(active: Bool, webViewId: Int64?) -> Bool {
    guard #available(iOS 15.0, *) else { return false }
    if !active {
      (session as? HuddlePipSession)?.tearDown()
      session = nil
      return true
    }
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      NSLog("[HuddlePip] PiP not supported on this device")
      return false
    }
    guard let id = webViewId, let webView = findWebView(id) else {
      NSLog("[HuddlePip] huddle WebView not found")
      return false
    }
    if let current = session as? HuddlePipSession, current.webView === webView {
      return true
    }
    (session as? HuddlePipSession)?.tearDown()
    let next = HuddlePipSession(webView: webView)
    next.onChange = { [weak self] inPip, dismissed in
      self?.notify?(inPip, dismissed)
    }
    session = next
    return true
  }

  private func findWebView(_ id: Int64) -> WKWebView? {
    guard let registry = pluginRegistry,
          let registrar = registry.registrar(forPlugin: "EfactorHuddlePip") else {
      return nil
    }
    return FWFWebViewFlutterWKWebViewExternalAPI.webView(
      forIdentifier: id, withPluginRegistrar: registrar)
  }
}

@available(iOS 15.0, *)
private final class HuddlePipSession: NSObject, AVPictureInPictureControllerDelegate {
  let webView: WKWebView
  var onChange: ((Bool, Bool) -> Void)?

  private let pipViewController = AVPictureInPictureVideoCallViewController()
  private var controller: AVPictureInPictureController?
  private var restoring = false

  // Where the WebView lives in the app, to put it back exactly.
  private weak var homeSuperview: UIView?
  private var homeIndex = 0
  private var homeFrame = CGRect.zero
  private var homeAutoresizing: UIView.AutoresizingMask = []
  private var movedIntoWindow = false

  init(webView: WKWebView) {
    self.webView = webView
    super.init()
    // Portrait tile; the page's compact layout fills it.
    pipViewController.preferredContentSize = CGSize(width: 360, height: 640)
    let source = AVPictureInPictureController.ContentSource(
      activeVideoCallSourceView: webView,
      contentViewController: pipViewController)
    let pip = AVPictureInPictureController(contentSource: source)
    pip.canStartPictureInPictureAutomaticallyFromInline = true
    pip.delegate = self
    controller = pip
    NSLog("[HuddlePip] ready (starts when leaving the app)")
  }

  func tearDown() {
    if controller?.isPictureInPictureActive == true {
      controller?.stopPictureInPicture()
    }
    moveWebViewHome()
    controller?.delegate = nil
    controller = nil
  }

  private func moveWebViewIntoWindow() {
    guard !movedIntoWindow, let home = webView.superview else { return }
    homeSuperview = home
    homeIndex = home.subviews.firstIndex(of: webView) ?? home.subviews.count
    homeFrame = webView.frame
    homeAutoresizing = webView.autoresizingMask
    webView.removeFromSuperview()
    webView.frame = pipViewController.view.bounds
    webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    pipViewController.view.addSubview(webView)
    movedIntoWindow = true
  }

  private func moveWebViewHome() {
    guard movedIntoWindow else { return }
    movedIntoWindow = false
    webView.removeFromSuperview()
    webView.autoresizingMask = homeAutoresizing
    if let home = homeSuperview {
      home.insertSubview(webView, at: min(homeIndex, home.subviews.count))
      webView.frame = home.bounds.isEmpty ? homeFrame : home.bounds
    }
  }

  // MARK: AVPictureInPictureControllerDelegate

  func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
    moveWebViewIntoWindow()
    NSLog("[HuddlePip] window open")
    onChange?(true, false)
  }

  func pictureInPictureController(
    _ c: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void
  ) {
    restoring = true
    completion(true)
  }

  func pictureInPictureControllerWillStopPictureInPicture(_ c: AVPictureInPictureController) {
    moveWebViewHome()
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
    moveWebViewHome()
    // Closed with X while the app is in the background = Leave. Going back
    // to the app (restore button, or opening the app: .inactive / .active)
    // is not.
    let inBackground = UIApplication.shared.applicationState == .background
    let dismissed = !restoring && inBackground
    restoring = false
    NSLog("[HuddlePip] window closed dismissed=\(dismissed)")
    onChange?(false, dismissed)
  }

  func pictureInPictureController(
    _ c: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    NSLog("[HuddlePip] could not start: \(error.localizedDescription)")
    moveWebViewHome()
    onChange?(false, false)
  }
}
