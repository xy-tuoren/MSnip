import CryptoKit
import Foundation

/// 简中和英文按同一编号顺序打包，每条以 NUL 结束。只保存一份字节和各条起点。
package struct IndexedStrings: Sendable {
    private let bytes: [UInt8]
    private let offsets: [Int]

    /// 打包和校验时把英文前缀相同的文案放在一起，便于压缩。译文相同时按中文键区分。
    package static func orderedKeys(_ english: [String: String]) -> [String] {
        english.sorted {
            let a = $0.value.utf8, b = $1.value.utf8
            if a.elementsEqual(b) { return $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
            return a.lexicographicallyPrecedes(b)
        }.map(\.key)
    }

    package static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).withUnsafeBytes { Data($0).base64EncodedString() }
    }

    /// 摘要随主程序编译。先核对压缩数据，再解压，以免混用相同条数、不同顺序的旧资源。
    package init?(compressed: Data, digest: String, count: Int) {
        guard Self.digest(compressed) == digest,
              let raw = try? (compressed as NSData).decompressed(using: .lzma) as Data,
              count > 0, count <= raw.count / 2, raw.last == 0,
              String(data: raw, encoding: .utf8) != nil else { return nil }
        let bytes = Array(raw)
        var starts = [0]
        starts.reserveCapacity(count + 1)
        for i in bytes.indices where bytes[i] == 0 {
            guard i > 0, bytes[i - 1] != 0 else { return nil }
            starts.append(i + 1)
        }
        guard starts.count == count + 1 else { return nil }
        self.bytes = bytes
        offsets = starts
    }

    package subscript(_ id: Int) -> String? {
        guard id >= 0, id < offsets.count - 1 else { return nil }
        return String(decoding: bytes[offsets[id]..<(offsets[id + 1] - 1)], as: UTF8.self)
    }
}
