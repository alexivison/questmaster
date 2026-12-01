import CoreGraphics
import Compression
import CryptoKit
import Foundation
import ImageIO

// Derive one common rectangle for each non-idle company pose from the bundled PNGs.
// Two pixels keep the figure outline and a transparent sampling margin inside the original canvas. Figure and
// effects share the rectangle, so their existing layer and animation geometry stays aligned.
struct Crop: Codable {
    let canvas: [Int]
    let rect: [Int]
    let signature: String
    let rings: [String: [Int]]
}

let script = URL(fileURLWithPath: #filePath).standardizedFileURL
let root = script.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/App/Resources/Familiars", isDirectory: true)
let output = root.appendingPathComponent("company-crops.json")
let maskOutput = root.appendingPathComponent("company-outlines.bin")
let manager = FileManager.default
let poseNames = ["02-pondering", "03-working", "11-calling-out", "12-bow"]
let classes = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
var result: [String: [String: Crop]] = [:]
var outlines = Data()

func scan(_ files: [URL]) throws -> Crop {
    var signature = SHA256()
    var canvas: [Int]?
    var x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0
    var masks: [String: [UInt8]] = [:]
    for file in files {
        let data = try Data(contentsOf: file)
        signature.update(data: Data(file.lastPathComponent.utf8))
        signature.update(data: Data([0]))
        signature.update(data: Data(SHA256.hash(data: data)))
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            fatalError("Cannot read \(file.path)")
        }
        let dimensions = [image.width, image.height]
        guard canvas == nil || canvas == dimensions else { fatalError("Canvas mismatch: \(file.path)") }
        canvas = dimensions
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { fatalError("Cannot draw \(file.path)") }
        let figure = !file.lastPathComponent.contains("-front-") && !file.lastPathComponent.contains("-behind-")
        var mask = figure ? [UInt8](repeating: 0, count: (width * height + 7) / 8) : []
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] != 0 {
                x0 = min(x0, x); y0 = min(y0, y)
                x1 = max(x1, x + 1); y1 = max(y1, y + 1)
                if figure {
                    for row in max(0, y - 1)...min(height - 1, y + 1) {
                        for column in max(0, x - 1)...min(width - 1, x + 1) {
                            let index = row * width + column
                            if pixels[index * 4 + 3] == 0 { mask[index / 8] |= UInt8(1 << (index % 8)) }
                        }
                    }
                }
            }
        }
        if figure { masks[file.deletingPathExtension().lastPathComponent] = mask }
    }
    guard let canvas, x0 != Int.max else { fatalError("Empty pose: \(files.first?.path ?? "unknown")") }
    x0 = max(0, x0 - 2); y0 = max(0, y0 - 2)
    x1 = min(canvas[0], x1 + 2); y1 = min(canvas[1], y1 + 2)
    let width = x1 - x0, height = y1 - y0
    var rings: [String: [Int]] = [:]
    for name in masks.keys.sorted() {
        guard let mask = masks[name] else { continue }
        var bits = [UInt8](repeating: 0, count: (width * height + 7) / 8)
        for y in 0..<height {
            for x in 0..<width {
                let original = (y + y0) * canvas[0] + x + x0
                if mask[original / 8] & UInt8(1 << (original % 8)) != 0 {
                    let index = y * width + x
                    bits[index / 8] |= UInt8(1 << (index % 8))
                }
            }
        }
        var compressed = [UInt8](repeating: 0, count: bits.count + 1024)
        let count = compressed.withUnsafeMutableBytes { output in
            bits.withUnsafeBytes { input in
                compression_encode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, output.count,
                                          input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard count > 0 else { fatalError("Cannot compress outline for \(name)") }
        let bytes = Data(compressed.prefix(count))
        let offset = outlines.count
        outlines.append(contentsOf: SHA256.hash(data: bytes))
        outlines.append(bytes)
        rings[name] = [offset, outlines.count - offset]
    }
    return Crop(canvas: canvas, rect: [x0, y0, width, height],
                signature: signature.finalize().map { String(format: "%02x", $0) }.joined(), rings: rings)
}

for classFolder in classes {
    let company = classFolder.appendingPathComponent("company", isDirectory: true)
    guard let sizes = try? manager.contentsOfDirectory(at: company, includingPropertiesForKeys: nil) else { continue }
    for size in sizes.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        let files = try manager.contentsOfDirectory(at: size, includingPropertiesForKeys: nil)
        var poses: [String: Crop] = [:]
        for pose in poseNames {
            let matches = files.filter { $0.pathExtension == "png" && $0.lastPathComponent.hasPrefix(pose + "-") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            if !matches.isEmpty { poses[pose] = try scan(matches) }
        }
        if !poses.isEmpty { result["\(classFolder.lastPathComponent)/\(size.lastPathComponent)"] = poses }
    }
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
func json<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try encoder.encode(value), as: UTF8.self)
}
// Keep each derived pose on one line: the masks' offsets are generated data, but the canvas and crop remain easy to inspect.
var lines = ["{"]
let folders = result.keys.sorted()
for (folderIndex, folder) in folders.enumerated() {
    guard let poses = result[folder] else { continue }
    lines.append("  \(try json(folder)): {")
    let names = poses.keys.sorted()
    for (index, name) in names.enumerated() {
        guard let crop = poses[name] else { continue }
        lines.append("    \(try json(name)): \(try json(crop))\(index + 1 == names.count ? "" : ",")")
    }
    lines.append("  }\(folderIndex + 1 == folders.count ? "" : ",")")
}
lines.append("}")
let data = Data((lines.joined(separator: "\n") + "\n").utf8)
if CommandLine.arguments.contains("--check") {
    guard (try? Data(contentsOf: output)) == data, (try? Data(contentsOf: maskOutput)) == outlines else {
        fputs("Company crop metadata is stale; run swift -O app/Scripts/generate-company-crops.swift\n", stderr)
        exit(1)
    }
    print("Company crop metadata matches the bundled PNGs")
} else {
    try data.write(to: output, options: .atomic)
    try outlines.write(to: maskOutput, options: .atomic)
    print("Wrote \(result.count) company crop sets to \(output.path)")
}
