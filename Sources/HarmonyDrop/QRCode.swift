import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// 用系统 CoreImage 生成二维码，不引入任何第三方库。
enum QRCode {
    static func image(for text: String, scale: CGFloat = 10) -> NSImage? {
        guard let cgImage = cgImage(for: text, scale: scale) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    static func pngData(for text: String, scale: CGFloat = 10) -> Data? {
        guard let cgImage = cgImage(for: text, scale: scale) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    static func cgImage(for text: String, scale: CGFloat) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(scaled, from: scaled.extent)
    }
}
