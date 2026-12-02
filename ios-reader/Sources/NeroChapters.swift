import Foundation

/// Reads Nero chapter lists from MP4 metadata without reading any audio payload.
enum NeroChapters {
    private struct Box {
        let name: String
        let start: UInt64
        let end: UInt64
    }

    static func read(from url: URL, durationMs: Int) throws -> [FolioBook.ChapterMarker] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        var scanned = 0

        func read(at offset: UInt64, count: Int) throws -> Data {
            guard offset <= size, UInt64(count) <= size - offset else { throw CocoaError(.fileReadCorruptFile) }
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: count), data.count == count else { throw CocoaError(.fileReadCorruptFile) }
            return data
        }

        func box(named name: String, from start: UInt64, to end: UInt64) throws -> Box? {
            var offset = start
            while offset <= end && end - offset >= 8 {
                scanned += 1
                guard scanned <= 30_000 else { throw CocoaError(.fileReadCorruptFile) }
                let header = try read(at: offset, count: 8)
                let kind = String(decoding: header.suffix(4), as: UTF8.self)
                let short = number(in: header.prefix(4))
                let width: UInt64 = short == 1 ? 16 : 8
                let length: UInt64
                if short == 0 { length = end - offset }
                else if short == 1 { length = number(in: try read(at: offset + 8, count: 8)) }
                else { length = short }
                guard length >= width, length <= end - offset else { throw CocoaError(.fileReadCorruptFile) }
                let result = Box(name: kind, start: offset + width, end: offset + length)
                if result.name == name { return result }
                offset += length
            }
            return nil
        }

        guard let movie = try box(named: "moov", from: 0, to: size),
              let userData = try box(named: "udta", from: movie.start, to: movie.end),
              let chapterList = try box(named: "chpl", from: userData.start, to: userData.end),
              chapterList.end - chapterList.start <= 128 * 1024 else { return [] }
        return try decode(read(at: chapterList.start, count: Int(chapterList.end - chapterList.start)), durationMs: durationMs)
    }

    static func decode(_ data: Data, durationMs: Int) throws -> [FolioBook.ChapterMarker] {
        let bytes = [UInt8](data)
        guard let version = bytes.first else { throw CocoaError(.fileReadCorruptFile) }
        var offset = version == 0 ? 4 : 8
        guard offset < bytes.count else { throw CocoaError(.fileReadCorruptFile) }
        let count = Int(bytes[offset])
        offset += 1
        var markers: [FolioBook.ChapterMarker] = []
        var seen = Set<Int>()
        for index in 0..<count {
            guard bytes.count - offset >= 9 else { throw CocoaError(.fileReadCorruptFile) }
            let time = number(in: bytes[offset..<(offset + 8)]) / 10_000
            let nameSize = Int(bytes[offset + 8])
            offset += 9
            guard bytes.count - offset >= nameSize else { throw CocoaError(.fileReadCorruptFile) }
            let nameData = Data(bytes[offset..<(offset + nameSize)])
            offset += nameSize
            guard durationMs > 0, time < UInt64(durationMs), seen.insert(Int(time)).inserted else { continue }
            let utf16 = nameData.starts(with: [0xfe, 0xff]) || nameData.starts(with: [0xff, 0xfe])
            let title = (String(data: nameData, encoding: utf16 ? .utf16 : .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            markers.append(.init(title: title.isEmpty ? "Chapter \(index + 1)" : title, startMs: Int(time)))
        }
        return markers.sorted { $0.startMs < $1.startMs }
    }

    private static func number<T: Sequence>(in bytes: T) -> UInt64 where T.Element == UInt8 {
        bytes.reduce(0) { ($0 << 8) | UInt64($1) }
    }
}
