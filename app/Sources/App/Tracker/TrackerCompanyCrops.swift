import CoreGraphics
import Compression
import CryptoKit
import Foundation
import ImageIO

/// A rectangle shared by every layer and frame of one company pose, in the original canvas's top-left coordinates.
/// Its signature binds it to all the PNGs used to derive it, so changed or missing art falls back to the full canvas.
struct TrackerCompanyCrop: Decodable, Sendable {
    let canvas: [Int]
    let rect: [Int]
    let signature: String
    let rings: [String: [Int]]

    var bounds: CGRect {
        CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
    }

    var decodedBytesPerFrame: Int { rect[2] * rect[3] * 4 }

    /// A compact precomputed ring for one figure. Missing or unreadable metadata uses the normal runtime outline path.
    func ring(named name: String, in archive: Data?) -> [UInt8]? {
        guard let archive, let range = rings[name], range.count == 2,
              range[0] >= 0, range[1] >= 32, range[0] <= archive.count, range[1] <= archive.count - range[0] else { return nil }
        let checksum = archive.subdata(in: range[0]..<(range[0] + 32))
        let data = archive.subdata(in: (range[0] + 32)..<(range[0] + range[1]))
        guard Data(SHA256.hash(data: data)) == checksum else { return nil }
        var bits = [UInt8](repeating: 0, count: (rect[2] * rect[3] + 7) / 8)
        let count = bits.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                guard let target = output.bindMemory(to: UInt8.self).baseAddress,
                      let source = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(target, output.count, source, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return count == bits.count ? bits : nil
    }

    func valid(for files: [URL]) -> Bool {
        guard canvas.count == 2, rect.count == 4, (1...16384).contains(canvas[0]), (1...16384).contains(canvas[1]),
              rect[0] >= 0, rect[1] >= 0, rect[2] > 0, rect[3] > 0,
              rect[0] <= canvas[0], rect[1] <= canvas[1],
              rect[2] <= canvas[0] - rect[0], rect[3] <= canvas[1] - rect[1],
              !files.isEmpty else { return false }
        var digest = SHA256()
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let data = try? Data(contentsOf: file),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width == canvas[0], height == canvas[1] else { return false }
            digest.update(data: Data(file.lastPathComponent.utf8))
            digest.update(data: Data([0]))
            digest.update(data: Data(SHA256.hash(data: data)))
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined() == signature
    }
}

/// Derived from the PNGs already bundled in this repo by `generate-company-crops.swift`. No art pipeline needs these rectangles.
enum TrackerCompanyCropManifest {
    static func load(from root: URL) -> [String: [String: TrackerCompanyCrop]] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("company-crops.json")),
              let crops = try? JSONDecoder().decode([String: [String: TrackerCompanyCrop]].self, from: data) else {
            return [:]
        }
        return crops
    }
}
