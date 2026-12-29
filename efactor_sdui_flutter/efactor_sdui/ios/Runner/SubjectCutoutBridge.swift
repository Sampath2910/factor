import CoreImage
import Flutter
import Foundation
import UIKit
import Vision

/// iOS counterpart to Android `SubjectCutoutBridge` (Grid Chat "Create
/// sticker" auto cut-out). Flutter side: lib/services/subject_cutout_service.dart.
///
/// Uses Apple Vision `VNGenerateForegroundInstanceMaskRequest` (iOS 17+).
/// On older iOS, or when no subject is found, it returns nil and the web
/// editor falls back to manual editing. Nothing leaves the phone.
final class SubjectCutoutBridge {
  static let channelName = "tech.efactor/subject_cutout"

  private let queue = DispatchQueue(label: "tech.efactor.subject_cutout", qos: .userInitiated)

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "removeBackground" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard
        let self,
        let args = call.arguments as? [String: Any],
        let typed = args["bytes"] as? FlutterStandardTypedData,
        !typed.data.isEmpty
      else {
        result(nil)
        return
      }
      let maxDimension = (args["maxDimension"] as? NSNumber)?.intValue ?? 0
      let input = typed.data
      self.queue.async {
        let png = Self.cutout(input, maxDimension: maxDimension)
        DispatchQueue.main.async {
          result(png.map { FlutterStandardTypedData(bytes: $0) })
        }
      }
    }
  }

  private static func cutout(_ data: Data, maxDimension: Int) -> Data? {
    guard #available(iOS 17.0, *) else { return nil }
    guard let image = UIImage(data: data), let cgImage = normalized(image, maxDimension: maxDimension) else {
      return nil
    }
    do {
      let request = VNGenerateForegroundInstanceMaskRequest()
      let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
      try handler.perform([request])
      guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
        return nil
      }
      let buffer = try observation.generateMaskedImage(
        ofInstances: observation.allInstances,
        from: handler,
        croppedToInstancesExtent: false
      )
      let ciImage = CIImage(cvPixelBuffer: buffer)
      let context = CIContext()
      guard let output = context.createCGImage(ciImage, from: ciImage.extent) else { return nil }
      return UIImage(cgImage: output).pngData()
    } catch {
      NSLog("[SubjectCutout] cut-out failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Applies EXIF orientation and shrinks so the longest side is at most
  /// `maxDimension` (0 = keep size).
  private static func normalized(_ image: UIImage, maxDimension: Int) -> CGImage? {
    let size = image.size
    guard size.width > 0, size.height > 0 else { return nil }
    let longest = max(size.width, size.height)
    let scale = (maxDimension > 0 && longest > CGFloat(maxDimension)) ? CGFloat(maxDimension) / longest : 1
    let target = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: target))
    }
    return rendered.cgImage
  }
}
