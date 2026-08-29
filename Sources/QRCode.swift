import Foundation
import AppKit
import CoreImage
import Vision
import UniformTypeIdentifiers

enum QRCode {

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    // MARK: Generate

    /// Render a string as a crisp QR code image, `points` wide.
    static func image(for string: String, points: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let scale = max(points / output.extent.width, 1)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: points, height: points))
    }

    // MARK: Detect

    /// Every QR payload found in an image, in reading order.
    static func detect(in cgImage: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let observations = (request.results ?? [])
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        return observations.compactMap { $0.payloadStringValue }
    }

    static func detect(inFileAt url: URL) -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        var found = [String]()
        let count = CGImageSourceGetCount(source)
        for i in 0 ..< count {
            if let cg = CGImageSourceCreateImageAtIndex(source, i, nil) {
                found.append(contentsOf: detect(in: cg))
            }
        }
        return found
    }

    static func detect(in nsImage: NSImage) -> [String] {
        var rect = CGRect(origin: .zero, size: nsImage.size)
        guard let cg = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return [] }
        return detect(in: cg)
    }

    /// QR payloads sitting on the pasteboard, whether as an image or as text.
    static func fromPasteboard() -> (payloads: [String], text: String?) {
        let pb = NSPasteboard.general
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage], !images.isEmpty {
            let found = images.flatMap { detect(in: $0) }
            if !found.isEmpty { return (found, nil) }
        }
        if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ([], s)
        }
        return ([], nil)
    }

    // MARK: Screen capture

    /// Interactive region grab via /usr/sbin/screencapture, decoded in memory.
    /// Requires Screen Recording permission the first time; returns [] and a reason if refused.
    static func captureScreenRegion() -> (payloads: [String], error: String?) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("otpferry-\(UUID().uuidString).png")

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-x", tmp.path]
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return ([], "Could not run screencapture: \(error.localizedDescription)")
        }

        defer { try? FileManager.default.removeItem(at: tmp) }

        guard FileManager.default.fileExists(atPath: tmp.path) else {
            return ([], nil)   // user pressed Escape — not an error
        }
        let payloads = detect(inFileAt: tmp)
        if payloads.isEmpty {
            return ([], "No QR code found in that region. Grab the whole code, including its quiet margin.")
        }
        return (payloads, nil)
    }

    static var imageContentTypes: [UTType] { [.image, .png, .jpeg, .tiff, .heic, .gif, .bmp] }
}
