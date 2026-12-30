// Temporary: what this macOS reads and writes by itself.
import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func exts(_ ids: [String]) -> String {
    ids.map { id in id + "=" + (UTType(id)?.tags[.filenameExtension]?.joined(separator: "/") ?? "?") }.sorted().joined(separator: " ")
}
print("OS", ProcessInfo.processInfo.operatingSystemVersionString)
print("IMAGE READ", exts(CGImageSourceCopyTypeIdentifiers() as! [String]))
print("IMAGE WRITE", exts(CGImageDestinationCopyTypeIdentifiers() as! [String]))
print("AV READ", exts(AVURLAsset.audiovisualTypes().map(\.rawValue)))
let wanted = "webp jxl jxr eps ai psb pcx ppm pgm xcf svgz cr2 cr3 nef arw dng raf rw2 orf pef srw x3f 3fr iiq erf mrw kdc dcr mkv webm avi wmv flv 3gp mpg ts mts m2ts vob mxf ogv mp3 ogg oga opus wma amr ac3 au aifc m4b mka weba epub mobi azw3 fb2 cbz cbr chm xls xlsm ods numbers ppt pps ppsx odp key docm dotx pages wpd tex rst rar 7z xz bz2 zst iso cab deb rpm dmg jar eml msg ics vcf dxf dwg step stp iges 3mf glb gltf fbx ttf otf woff woff2 eot toml ini jsonl geojson ass ssa sbv lrc".split(separator: " ")
print("TYPES", wanted.map { e in
    let t = UTType(filenameExtension: String(e))
    let k = t.map { t in t.conforms(to: .image) ? "image" : t.conforms(to: .movie) || t.conforms(to: .video) ? "video" : t.conforms(to: .audio) ? "audio" : t.conforms(to: .plainText) ? "text" : t.conforms(to: .archive) ? "archive" : t.identifier.hasPrefix("dyn.") ? "unknown" : t.identifier } ?? "none"
    return "\(e)=\(k)"
}.joined(separator: " "))
// Whether a listed writer really writes.
let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
for e in ["webp", "jxl", "avif", "heic", "ktx", "dds", "ppm", "pbm", "psd", "dng"] {
    guard let t = UTType(filenameExtension: e) else { print("WRITE", e, "no type"); continue }
    let data = NSMutableData()
    guard let d = CGImageDestinationCreateWithData(data, t.identifier as CFString, 1, nil) else { print("WRITE", e, "no"); continue }
    CGImageDestinationAddImage(d, ctx.makeImage()!, nil)
    print("WRITE", e, CGImageDestinationFinalize(d) ? "yes \(data.length)" : "failed")
}
