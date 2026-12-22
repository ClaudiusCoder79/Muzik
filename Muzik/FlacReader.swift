import Foundation

/// Reads tags, cover art and length from a FLAC file.
/// iOS plays FLAC, but doesn't reliably read its tags, so we do it here.
struct FlacReader {
    var tags: [String: String] = [:]
    var picture: Data?
    var duration: Double = 0

    init?(url: URL) {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }

        func read(_ count: Int) -> [UInt8]? {
            guard count > 0 else { return [] }
            guard let data = try? file.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }

        guard var magic = read(4) else { return nil }
        if magic[0] == 0x49, magic[1] == 0x44, magic[2] == 0x33 {
            // Some programs put an ID3 tag in front. Step over it.
            guard let rest = read(6) else { return nil }
            let size = rest[2..<6].reduce(0) { total, byte in total * 128 + Int(byte) }
            guard (try? file.seek(toOffset: UInt64(10 + size))) != nil, let next = read(4) else { return nil }
            magic = next
        }
        guard magic == [0x66, 0x4C, 0x61, 0x43] else { return nil } // "fLaC"

        var isLast = false
        var hasFrontCover = false
        while !isLast, let header = read(4) {
            isLast = header[0] & 0x80 != 0
            let type = header[0] & 0x7F
            let length = Self.bigEndian(header[1..<4])

            guard type == 0 || type == 4 || type == 6 else {
                guard let here = try? file.offset(),
                      (try? file.seek(toOffset: here + UInt64(length))) != nil else { return }
                continue
            }
            guard let block = read(length) else { return }

            if type == 0 {
                readStreamInfo(block)
            } else if type == 4 {
                readComments(block)
            } else if !hasFrontCover, let found = Self.readPicture(block) {
                picture = found.data
                hasFrontCover = found.isFront
            }
        }
    }

    private static func bigEndian<Bytes: Sequence>(_ bytes: Bytes) -> Int where Bytes.Element == UInt8 {
        var value = 0
        for byte in bytes { value = value * 256 + Int(byte) }
        return value
    }

    private mutating func readStreamInfo(_ b: [UInt8]) {
        guard b.count >= 18 else { return }
        let rate = Self.bigEndian(b[10..<13]) / 16 // first 20 bits
        let samples = Self.bigEndian(b[13..<18]) % 68_719_476_736 // last 36 bits
        if rate > 0 { duration = Double(samples) / Double(rate) }
    }

    private mutating func readComments(_ b: [UInt8]) {
        var pos = 0
        func number() -> Int? {
            guard pos + 4 <= b.count else { return nil }
            let value = Self.bigEndian(b[pos..<(pos + 4)].reversed())
            pos += 4
            return value
        }
        guard let vendor = number(), pos + vendor <= b.count else { return }
        pos += vendor
        guard let count = number() else { return }
        for _ in 0..<count {
            guard let length = number(), pos + length <= b.count else { return }
            let text = String(decoding: b[pos..<(pos + length)], as: UTF8.self)
            pos += length
            guard let equals = text.firstIndex(of: "=") else { continue }
            let key = text[..<equals].uppercased()
            if tags[key] == nil { tags[key] = String(text[text.index(after: equals)...]) }
        }
    }

    private static func readPicture(_ b: [UInt8]) -> (data: Data, isFront: Bool)? {
        var pos = 0
        func number() -> Int? {
            guard pos + 4 <= b.count else { return nil }
            let value = Self.bigEndian(b[pos..<(pos + 4)])
            pos += 4
            return value
        }
        guard let kind = number(), let mime = number() else { return nil }
        pos += mime
        guard let description = number() else { return nil }
        pos += description + 16 // width, height, depth, colours
        guard let length = number(), length > 0, pos + length <= b.count else { return nil }
        return (Data(b[pos..<(pos + length)]), kind == 3)
    }
}
