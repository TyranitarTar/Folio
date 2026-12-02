import Foundation

/// NFC and byte-level BPE for the same pinned Danish tokenizers used by Android Folio.
struct PicoTokenizer {
    private let vocabulary: [String: Int32]
    private let ranks: [String: Int]
    private let startText: Int32
    private let startAudio: Int32
    let audioEnd: Int?
    private static let separator = "\u{0000}"
    private static let visible = Set(Array(33...126) + Array(161...172) + Array(174...255))
    private static let bytes: [String] = {
        var extra = 256
        return (0...255).map { byte in
            if visible.contains(byte) { return String(UnicodeScalar(byte)!) }
            defer { extra += 1 }
            return String(UnicodeScalar(extra)!)
        }
    }()
    private static let tokenizerPattern = try! NSRegularExpression(
        pattern: #"'s|'t|'re|'ve|'m|'ll|'d| ?\p{L}+| ?\p{N}+| ?[^\p{Z}\t\n\u000B\u000C\r\u0085\p{L}\p{N}]+|[\p{Z}\t\n\u000B\u000C\r\u0085]+(?![^\p{Z}\t\n\u000B\u000C\r\u0085])|[\p{Z}\t\n\u000B\u000C\r\u0085]+"#
    )
    private static let spaces = try! NSRegularExpression(pattern: #"\s+"#)
    private static let numbers = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])[+-]?[0-9]{1,12}(?:,[0-9]{1,6})?(?![\p{L}\p{N}])"#
    )

    init(_ raw: Data) throws {
        guard let data = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let model = data["model"] as? [String: Any], model["type"] as? String == "BPE",
              let normalizer = data["normalizer"] as? [String: Any], normalizer["type"] as? String == "NFC",
              let pre = data["pre_tokenizer"] as? [String: Any], pre["type"] as? String == "ByteLevel",
              pre["add_prefix_space"] as? Bool == false,
              let vocab = model["vocab"] as? [String: Int32],
              let merges = model["merges"] as? [Any],
              let tokens = data["added_tokens"] as? [[String: Any]] else {
            throw FolioImportError.invalid("The Danish tokenizer has an unsupported format.")
        }
        vocabulary = vocab
        var ranks: [String: Int] = [:]
        for (index, entry) in merges.enumerated() {
            let pair: [String]
            if let parts = entry as? [String] { pair = parts }
            else if let value = entry as? String { pair = value.split(separator: " ", maxSplits: 1).map(String.init) }
            else { throw FolioImportError.invalid("A Danish tokenizer merge is invalid.") }
            guard pair.count == 2 else { throw FolioImportError.invalid("A Danish tokenizer merge is incomplete.") }
            ranks[pair.joined(separator: Self.separator)] = index
        }
        self.ranks = ranks
        var special: [String: Int] = [:]
        for item in tokens {
            if let name = item["content"] as? String, let id = item["id"] as? Int { special[name] = id }
        }
        guard special["<eos>"] == 0, special["<audio_0>"] == 8002, special["<audio_12799>"] == 20801,
              let text = special["<text>"], let audio = special["<audio>"],
              let textID = Int32(exactly: text), let audioID = Int32(exactly: audio),
              special["</audio>"] == nil || special["</audio>"] == 21223 else {
            throw FolioImportError.invalid("The Danish tokenizer does not match the voice pack.")
        }
        startText = textID
        startAudio = audioID
        audioEnd = special["</audio>"]
    }

    func encode(_ text: String) throws -> [Int32] {
        let value = text.precomposedStringWithCanonicalMapping
        let matches = Self.tokenizerPattern.matches(in: value, range: NSRange(value.startIndex..<value.endIndex, in: value))
        let utf16 = value as NSString
        var output: [Int32] = []
        for match in matches {
            // ICU can split CRLF inside a Swift grapheme. Keep its UTF-16 boundaries intact.
            let part = utf16.substring(with: match.range)
            var symbols = part.utf8.map { Self.bytes[Int($0)] }.filter { vocabulary[$0] != nil }
            while symbols.count > 1 {
                var best: (index: Int, rank: Int)?
                for index in 0..<(symbols.count - 1) {
                    if let rank = ranks[symbols[index] + Self.separator + symbols[index + 1]],
                       rank < (best?.rank ?? .max) {
                        best = (index, rank)
                    }
                }
                guard let best else { break }
                let trailing = symbols.remove(at: best.index + 1)
                symbols[best.index] += trailing
            }
            for symbol in symbols {
                guard let token = vocabulary[symbol] else { throw FolioImportError.invalid("A Danish tokenizer token is missing.") }
                output.append(token)
            }
        }
        return output
    }

    func prompt(_ text: String) throws -> [Int32] { try [startText] + encode(text) + [startAudio] }

    static func normalize(_ raw: String) -> String {
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = spaces.stringByReplacingMatches(in: base, range: NSRange(base.startIndex..<base.endIndex, in: base),
                                                   withTemplate: " ")
        var spoken = text
        let matches = numbers.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: spoken) else { continue }
            let raw = String(spoken[range])
            let parts = raw.trimmingCharacters(in: CharacterSet(charactersIn: "+-")).split(separator: ",")
            guard let first = parts.first, let value = Int64(first) else { continue }
            var replacement = raw.hasPrefix("-") ? "minus " : (raw.hasPrefix("+") ? "plus " : "")
            replacement += spell(value)
            if parts.count == 2 {
                replacement += " komma " + parts[1].compactMap(\.wholeNumberValue).map { small[$0] }.joined(separator: " ")
            }
            spoken.replaceSubrange(range, with: replacement)
        }
        return spoken.last.map { ".!?…”»\"".contains($0) } == true ? spoken : spoken + "."
    }

    private static let small = ["nul", "en", "to", "tre", "fire", "fem", "seks", "syv", "otte", "ni", "ti",
                                "elleve", "tolv", "tretten", "fjorten", "femten", "seksten", "sytten", "atten", "nitten"]
    private static let tens = ["", "", "tyve", "tredive", "fyrre", "halvtreds", "tres", "halvfjerds", "firs", "halvfems"]

    private static func spell(_ number: Int64) -> String {
        if number < 20 { return small[Int(number)] }
        if number < 100 { return (number % 10 == 0 ? "" : small[Int(number % 10)] + "og") + tens[Int(number / 10)] }
        if number < 1_000 {
            return (number / 100 == 1 ? "et" : spell(number / 100)) + " hundrede" +
                (number % 100 == 0 ? "" : " og " + spell(number % 100))
        }
        let scale: Int64 = number >= 1_000_000_000 ? 1_000_000_000 : (number >= 1_000_000 ? 1_000_000 : 1_000)
        let count = number / scale
        let remainder = number % scale
        let label = if scale == 1_000 { "tusind" }
                    else if scale == 1_000_000 { count == 1 ? "million" : "millioner" }
                    else { count == 1 ? "milliard" : "milliarder" }
        let prefix = count == 1 ? (scale == 1_000 ? "et" : "en") : spell(count)
        return prefix + " " + label + (remainder == 0 ? "" : (remainder < 100 ? " og " : " ") + spell(remainder))
    }
}

enum PicoPadding {
    static func trim(_ samples: [Float], rate: Int) -> [Float] {
        guard rate > 0, !samples.isEmpty else { return samples }
        let window = max(1, rate / 100)
        let levels = stride(from: 0, to: samples.count, by: window).map { start in
            let frame = samples[start..<min(samples.count, start + window)]
            let energy = frame.reduce(0.0) { $0 + Double($1) * Double($1) }
            return sqrt(energy / Double(frame.count))
        }
        let threshold = min(0.003981071706, (levels.max() ?? 0) * 0.025118864315)
        guard let first = levels.firstIndex(where: { $0 > threshold }),
              let last = levels.lastIndex(where: { $0 > threshold }) else { return samples }
        var start = max(0, first * window - rate / 5)
        var end = min(samples.count, (last + 1) * window + rate * 120 / 1_000)
        if start < rate * 60 / 1_000 { start = 0 }
        if samples.count - end < rate * 60 / 1_000 { end = samples.count }
        guard end - start >= rate / 5 else { return samples }
        return Array(samples[start..<end])
    }
}
