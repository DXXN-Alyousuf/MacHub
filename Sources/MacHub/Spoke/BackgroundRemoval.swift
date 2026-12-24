import AppKit
import CoreImage
import Vision

/// Cuts the subject out of an image with Vision's foreground mask (macOS 14+). Writes "<name> (no background).png".
enum BackgroundRemoval {
    static func remove(_ input: URL) throws -> URL {
        guard Converter.kind(of: input) == .image,
              let src = CGImageSourceCreateWithURL(input as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw Converter.Failure(message: "\(input.lastPathComponent) isn't an image")
        }
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else {
            throw Converter.Failure(message: "No subject found in \(input.lastPathComponent)")
        }
        let buffer = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false)
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let out = CIContext().createCGImage(ci, from: ci.extent) else {
            throw Converter.Failure(message: "Couldn't render the cut-out")
        }
        let url = Converter.uniqueURL(dir: input.deletingLastPathComponent(),
                                      base: input.deletingPathExtension().lastPathComponent + " (no background)", ext: "png")
        return try Converter.write(out, type: .png, to: url)
    }
}
