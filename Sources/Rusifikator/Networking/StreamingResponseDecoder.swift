import Foundation
import Darwin

/// Incremental SSE framing works in bytes, so UTF-8 scalars may cross callbacks.
struct StreamingResponseDecoder {
    static let maximumEventBytes = 1_024 * 1_024
    static let maximumTextBytes = 4 * 1_024 * 1_024
    private let jsonDecoder = JSONDecoder()
    private var line: [UInt8] = []
    private var event: [UInt8] = []
    private var hasData = false
    private var eventBytes = 0
    private var textBytes = 0
    private var sawCR = false
    private var firstLine = true
    private var stopped = false
    private var done = false
    private(set) var text = ""

    mutating func append(_ bytes: Data) throws -> String? {
        let oldBytes = textBytes
        try bytes.withUnsafeBytes { raw in
            let buffer = raw.bindMemory(to: UInt8.self)
            guard let base = raw.baseAddress, !buffer.isEmpty else { return }
            var start = 0
            if sawCR {
                sawCR = false
                if buffer[0] == 10 { start = 1 }
            }
            func position(of byte: Int32, from start: Int) -> Int? {
                guard start < buffer.count else { return nil }
                return memchr(base.advanced(by: start), byte, buffer.count - start)
                    .map { base.distance(to: UnsafeRawPointer($0)) }
            }
            // Cache both next separators: an absent CR must not cause a new
            // full suffix scan for every LF in a large comment-only body.
            var lf = position(of: 10, from: start)
            var cr = position(of: 13, from: start)
            while start < buffer.count {
                let end = min(lf ?? buffer.count, cr ?? buffer.count)
                try appendLine(buffer, from: start, to: end)
                guard end < buffer.count else { break }
                try endLine()
                sawCR = buffer[end] == 13
                start = end + 1
                if sawCR && start < buffer.count {
                    sawCR = false
                    if buffer[start] == 10 { start += 1 }
                }
                if let next = lf, next < start { lf = position(of: 10, from: start) }
                if let next = cr, next < start { cr = position(of: 13, from: start) }
            }
        }
        return oldBytes == textBytes ? nil : text
    }

    private mutating func appendLine(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) throws {
        let count = end - start
        guard count <= Self.maximumEventBytes - eventBytes - line.count else {
            throw APIError.responseTooLarge
        }
        if count > 0 {
            line.append(contentsOf: UnsafeBufferPointer(start: bytes.baseAddress! + start, count: count))
        }
    }

    mutating func finish() throws -> String {
        if !line.isEmpty { try endLine() }
        guard !hasData, stopped, done else { throw APIError.invalidStreamingResponse }
        guard !text.isEmpty else { throw APIError.emptyResponse }
        return text
    }

    private mutating func endLine() throws {
        if firstLine {
            firstLine = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }
        if line.isEmpty {
            try dispatchEvent()
            eventBytes = 0
            return
        }
        guard line.count + 1 <= Self.maximumEventBytes - eventBytes else { throw APIError.responseTooLarge }
        eventBytes += line.count + 1
        let colon = line.firstIndex(of: 58) ?? line.endIndex
        guard line[..<colon].elementsEqual([100, 97, 116, 97]) else {
            guard String(bytes: line, encoding: .utf8) != nil else { throw APIError.invalidStreamingResponse }
            line.removeAll(keepingCapacity: true)
            return
        }
        var valueStart = colon == line.endIndex ? line.endIndex : line.index(after: colon)
        if valueStart < line.endIndex, line[valueStart] == 32 { valueStart += 1 }
        if hasData {
            event.append(10)
            event.append(contentsOf: line[valueStart...])
        } else {
            event.append(contentsOf: line[valueStart...])
        }
        hasData = true
        line.removeAll(keepingCapacity: true)
    }

    private mutating func dispatchEvent() throws {
        guard hasData else { return }
        hasData = false
        guard !event.isEmpty else { return }
        guard !done else { throw APIError.invalidStreamingResponse }
        if event.elementsEqual([91, 68, 79, 78, 69, 93]) {
            guard stopped else { throw APIError.invalidStreamingResponse }
            done = true
            event.removeAll(keepingCapacity: true)
            return
        }
        let chunk: Chunk
        if let fast = event.withUnsafeBufferPointer({ FastReader.parse(UnsafeRawBufferPointer($0)) }) {
            chunk = fast
        } else {
            guard event.withUnsafeBufferPointer({
                FastReader.isValidUTF8(UnsafeRawBufferPointer($0))
            }) else { throw APIError.invalidStreamingResponse }
            do { chunk = try jsonDecoder.decode(Chunk.self, from: Data(event)) }
            catch { throw APIError.invalidStreamingResponse }
        }
        event.removeAll(keepingCapacity: true)
        if chunk.choices.isEmpty { return }
        guard chunk.choices.count == 1, let choice = chunk.choices.first,
              choice.index == 0, choice.delta.toolCalls == nil,
              choice.delta.functionCall == nil else { throw APIError.invalidStreamingResponse }
        if let content = choice.delta.content, !content.isEmpty {
            guard !stopped else { throw APIError.invalidStreamingResponse }
            let count = content.utf8.count
            guard count <= Self.maximumTextBytes - textBytes else { throw APIError.responseTooLarge }
            text.append(content)
            textBytes += count
        }
        if let reason = choice.finishReason {
            guard reason == "stop", !stopped else { throw APIError.invalidStreamingResponse }
            stopped = true
        }
    }

    private struct Chunk: Decodable { let choices: [Choice] }
    private struct Choice: Decodable {
        let index: Int
        let delta: Delta
        let finishReason: String?
        enum CodingKeys: String, CodingKey { case index, delta; case finishReason = "finish_reason" }
    }
    private struct Delta: Decodable {
        let content: String?
        let toolCalls: [IgnoredValue]?
        let functionCall: IgnoredValue?
        enum CodingKeys: String, CodingKey { case content; case toolCalls = "tool_calls"; case functionCall = "function_call" }
    }
    private struct IgnoredValue: Decodable {}

    /// Strict recogniser for the provider's streaming envelope. It accepts only
    /// the canonical shape this client actually consumes and returns `nil` for
    /// everything else, so `JSONDecoder` keeps its exact acceptance rules for
    /// exotic payloads and malformed input.
    private enum FastReader {
        static func isValidUTF8(_ raw: UnsafeRawBufferPointer) -> Bool {
            let reader = Reader(bytes: raw)
            return reader.isValidUTF8()
        }

        static func parse(_ raw: UnsafeRawBufferPointer) -> Chunk? {
            var reader = Reader(bytes: raw)
            guard reader.isValidUTF8() else { return nil }
            reader.skipWhitespace()
            guard let chunk = reader.parseEnvelope() else { return nil }
            reader.skipWhitespace()
            guard reader.isAtEnd else { return nil }
            return chunk
        }

        private struct Key {
            let start: Int
            let end: Int
        }

        private struct Reader {
            let bytes: UnsafeRawBufferPointer
            var index = 0

            var isAtEnd: Bool { index >= bytes.count }
            var current: UInt8? { index < bytes.count ? bytes[index] : nil }

            mutating func skipWhitespace() {
                while index < bytes.count {
                    switch bytes[index] {
                    case 32, 9, 10, 13: index += 1
                    default: return
                    }
                }
            }

            mutating func expect(_ byte: UInt8) -> Bool {
                guard index < bytes.count, bytes[index] == byte else { return false }
                index += 1
                return true
            }

            func isValidUTF8() -> Bool {
                var i = 0
                let count = bytes.count
                while i < count {
                    let lead = bytes[i]
                    if lead < 0x80 { i += 1; continue }
                    if lead < 0xC2 { return false }
                    if lead < 0xE0 {
                        guard i + 1 < count, bytes[i + 1] & 0xC0 == 0x80 else { return false }
                        i += 2
                    } else if lead < 0xF0 {
                        guard i + 2 < count else { return false }
                        let second = bytes[i + 1], third = bytes[i + 2]
                        guard second & 0xC0 == 0x80, third & 0xC0 == 0x80 else { return false }
                        if lead == 0xE0, second < 0xA0 { return false }
                        if lead == 0xED, second >= 0xA0 { return false }
                        i += 3
                    } else if lead < 0xF5 {
                        guard i + 3 < count else { return false }
                        let second = bytes[i + 1], third = bytes[i + 2], fourth = bytes[i + 3]
                        guard second & 0xC0 == 0x80, third & 0xC0 == 0x80,
                              fourth & 0xC0 == 0x80 else { return false }
                        if lead == 0xF0, second < 0x90 { return false }
                        if lead == 0xF4, second >= 0x90 { return false }
                        i += 4
                    } else {
                        return false
                    }
                }
                return true
            }

            // MARK: envelope

            mutating func parseEnvelope() -> Chunk? {
                guard expect(0x7B) else { return nil }
                skipWhitespace()
                guard current != 0x7D else { return nil }
                var choices: [Choice]?
                while true {
                    guard let key = parseKey() else { return nil }
                    skipWhitespace()
                    guard expect(0x3A) else { return nil }
                    skipWhitespace()
                    if keyMatches(key, "choices") {
                        // Foundation keeps the first value of a duplicated key.
                        if choices == nil {
                            guard let parsed = parseChoices() else { return nil }
                            choices = parsed
                        } else {
                            // Duplicate keys are left to JSONDecoder's rules.
                            return nil
                        }
                    } else {
                        guard parseUnknownValue(depth: 0) else { return nil }
                    }
                    skipWhitespace()
                    guard let separator = current else { return nil }
                    if separator == 0x2C {
                        index += 1
                        skipWhitespace()
                        continue
                    }
                    if separator == 0x7D {
                        index += 1
                        break
                    }
                    return nil
                }
                guard let choices else { return nil }
                return Chunk(choices: choices)
            }

            mutating func parseChoices() -> [Choice]? {
                guard expect(0x5B) else { return nil }
                skipWhitespace()
                if current == 0x5D {
                    index += 1
                    return []
                }
                guard let choice = parseChoice() else { return nil }
                skipWhitespace()
                // More than one choice is outside the supported shape.
                guard expect(0x5D) else { return nil }
                return [choice]
            }

            mutating func parseChoice() -> Choice? {
                guard expect(0x7B) else { return nil }
                skipWhitespace()
                var sawIndex = false
                var delta: Delta?
                var finishReason: String?
                var sawFinishReason = false
                while true {
                    guard let key = parseKey() else { return nil }
                    skipWhitespace()
                    guard expect(0x3A) else { return nil }
                    skipWhitespace()
                    if keyMatches(key, "index") {
                        if sawIndex { return nil }
                        else {
                            guard current == 0x30 else { return nil }
                            index += 1
                            // `0.5`, `01` and friends are not the canonical token.
                            skipWhitespace()
                            guard let next = current, next == 0x2C || next == 0x7D else { return nil }
                            sawIndex = true
                        }
                    } else if keyMatches(key, "delta") {
                        if delta != nil { return nil }
                        else {
                            guard let parsed = parseDelta() else { return nil }
                            delta = parsed
                        }
                    } else if keyMatches(key, "finish_reason") {
                        if sawFinishReason { return nil }
                        else {
                            guard parseStringOrNull(into: &finishReason) else { return nil }
                            sawFinishReason = true
                        }
                    } else {
                        guard parseUnknownValue(depth: 0) else { return nil }
                    }
                    skipWhitespace()
                    guard let separator = current else { return nil }
                    if separator == 0x2C {
                        index += 1
                        skipWhitespace()
                        continue
                    }
                    if separator == 0x7D {
                        index += 1
                        break
                    }
                    return nil
                }
                guard sawIndex, let delta else { return nil }
                return Choice(index: 0, delta: delta, finishReason: finishReason)
            }

            mutating func parseDelta() -> Delta? {
                guard expect(0x7B) else { return nil }
                skipWhitespace()
                if current == 0x7D {
                    index += 1
                    return Delta(content: nil, toolCalls: nil, functionCall: nil)
                }
                var content: String?
                var sawContent = false
                var sawToolCalls = false
                var sawFunctionCall = false
                while true {
                    guard let key = parseKey() else { return nil }
                    skipWhitespace()
                    guard expect(0x3A) else { return nil }
                    skipWhitespace()
                    if keyMatches(key, "content") {
                        if sawContent { return nil }
                        else {
                            guard parseStringOrNull(into: &content) else { return nil }
                            sawContent = true
                        }
                    } else if keyMatches(key, "tool_calls") {
                        if sawToolCalls { return nil }
                        else {
                            // `null` is the only supported value; anything else is
                            // rejected by the caller through the JSONDecoder path.
                            guard current == 0x6E, skipLiteral("null") else { return nil }
                            sawToolCalls = true
                        }
                    } else if keyMatches(key, "function_call") {
                        if sawFunctionCall { return nil }
                        else {
                            guard current == 0x6E, skipLiteral("null") else { return nil }
                            sawFunctionCall = true
                        }
                    } else {
                        guard parseUnknownValue(depth: 0) else { return nil }
                    }
                    skipWhitespace()
                    guard let separator = current else { return nil }
                    if separator == 0x2C {
                        index += 1
                        skipWhitespace()
                        continue
                    }
                    if separator == 0x7D {
                        index += 1
                        break
                    }
                    return nil
                }
                return Delta(content: content, toolCalls: nil, functionCall: nil)
            }

            // MARK: primitives

            mutating func parseKey() -> Key? {
                guard expect(0x22) else { return nil }
                let start = index
                while index < bytes.count {
                    let byte = bytes[index]
                    if byte == 0x22 {
                        let end = index
                        index += 1
                        return Key(start: start, end: end)
                    }
                    // Escaped keys fall back so JSONDecoder keeps deciding.
                    if byte == 0x5C || byte < 0x20 { return nil }
                    index += 1
                }
                return nil
            }

            func keyMatches(_ key: Key, _ literal: StaticString) -> Bool {
                let count = key.end - key.start
                guard count == literal.utf8CodeUnitCount else { return false }
                let pointer = literal.utf8Start
                for offset in 0..<count {
                    if bytes[key.start + offset] != pointer[offset] { return false }
                }
                return true
            }

            mutating func parseStringOrNull(into output: inout String?) -> Bool {
                if current == 0x6E {
                    guard skipLiteral("null") else { return false }
                    output = nil
                    return true
                }
                var value: String?
                guard parseString(into: &value) else { return false }
                output = value
                return true
            }

            mutating func parseString(into output: inout String?) -> Bool {
                guard expect(0x22) else { return false }
                let start = index
                var escaped = false
                while index < bytes.count {
                    let byte = bytes[index]
                    if byte == 0x22 {
                        let end = index
                        index += 1
                        if escaped {
                            guard let value = decodeEscapedString(from: start, to: end) else { return false }
                            output = value
                        } else {
                            output = String(decoding: bytes[start..<end], as: UTF8.self)
                        }
                        return true
                    }
                    if byte == 0x5C {
                        escaped = true
                        index += 2
                        continue
                    }
                    if byte < 0x20 { return false }
                    index += 1
                }
                return false
            }

            mutating func skipLiteral(_ literal: StaticString) -> Bool {
                let count = literal.utf8CodeUnitCount
                guard index + count <= bytes.count else { return false }
                let pointer = literal.utf8Start
                for offset in 0..<count {
                    if bytes[index + offset] != pointer[offset] { return false }
                }
                index += count
                return true
            }

            mutating func parseUnknownValue(depth: Int) -> Bool {
                guard depth < 64, let byte = current else { return false }
                switch byte {
                case 0x7B: return skipContainer(open: 0x7B, close: 0x7D, depth: depth + 1)
                case 0x5B: return skipContainer(open: 0x5B, close: 0x5D, depth: depth + 1)
                case 0x22:
                    var discarded: String?
                    return parseString(into: &discarded)
                case 0x74: return skipLiteral("true")
                case 0x66: return skipLiteral("false")
                case 0x6E: return skipLiteral("null")
                default: return skipNumber()
                }
            }

            mutating func skipContainer(open: UInt8, close: UInt8, depth: Int) -> Bool {
                guard expect(open) else { return false }
                skipWhitespace()
                if current == close {
                    index += 1
                    return true
                }
                let isObject = open == 0x7B
                while true {
                    if isObject {
                        guard parseKey() != nil else { return false }
                        skipWhitespace()
                        guard expect(0x3A) else { return false }
                        skipWhitespace()
                    }
                    guard parseUnknownValue(depth: depth) else { return false }
                    skipWhitespace()
                    guard let separator = current else { return false }
                    if separator == 0x2C {
                        index += 1
                        skipWhitespace()
                        continue
                    }
                    if separator == close {
                        index += 1
                        return true
                    }
                    return false
                }
            }

            mutating func skipNumber() -> Bool {
                guard let first = current else { return false }
                if first == 0x2D { index += 1 }
                guard let digit = current, digit >= 0x30, digit <= 0x39 else { return false }
                if digit == 0x30 {
                    index += 1
                } else {
                    while let byte = current, byte >= 0x30, byte <= 0x39 { index += 1 }
                }
                if current == 0x2E {
                    index += 1
                    guard let byte = current, byte >= 0x30, byte <= 0x39 else { return false }
                    while let byte = current, byte >= 0x30, byte <= 0x39 { index += 1 }
                }
                if let byte = current, byte == 0x65 || byte == 0x45 {
                    index += 1
                    if let sign = current, sign == 0x2B || sign == 0x2D { index += 1 }
                    guard let byte = current, byte >= 0x30, byte <= 0x39 else { return false }
                    while let byte = current, byte >= 0x30, byte <= 0x39 { index += 1 }
                }
                return true
            }

            // MARK: escaped strings

            func decodeEscapedString(from start: Int, to end: Int) -> String? {
                var output: [UInt8] = []
                output.reserveCapacity(end - start)
                var i = start
                while i < end {
                    let byte = bytes[i]
                    if byte != 0x5C {
                        output.append(byte)
                        i += 1
                        continue
                    }
                    i += 1
                    guard i < end else { return nil }
                    switch bytes[i] {
                    case 0x22: output.append(0x22); i += 1
                    case 0x5C: output.append(0x5C); i += 1
                    case 0x2F: output.append(0x2F); i += 1
                    case 0x62: output.append(0x08); i += 1
                    case 0x66: output.append(0x0C); i += 1
                    case 0x6E: output.append(0x0A); i += 1
                    case 0x72: output.append(0x0D); i += 1
                    case 0x74: output.append(0x09); i += 1
                    case 0x75:
                        guard i + 4 < end, let unit = hexQuad(at: i + 1) else { return nil }
                        i += 5
                        var scalar = UInt32(unit)
                        if unit >= 0xD800, unit <= 0xDBFF {
                            guard i + 5 < end, bytes[i] == 0x5C, bytes[i + 1] == 0x75,
                                  let low = hexQuad(at: i + 2), low >= 0xDC00, low <= 0xDFFF else { return nil }
                            scalar = 0x10000 + (UInt32(unit - 0xD800) << 10) + UInt32(low - 0xDC00)
                            i += 6
                        } else if unit >= 0xDC00, unit <= 0xDFFF {
                            return nil
                        }
                        appendUTF8(scalar, to: &output)
                    default:
                        return nil
                    }
                }
                return String(decoding: output, as: UTF8.self)
            }

            func hexQuad(at position: Int) -> UInt16? {
                guard position + 3 < bytes.count else { return nil }
                var value: UInt16 = 0
                for offset in 0..<4 {
                    let byte = bytes[position + offset]
                    let nibble: UInt16
                    switch byte {
                    case 0x30...0x39: nibble = UInt16(byte - 0x30)
                    case 0x41...0x46: nibble = UInt16(byte - 0x41 + 10)
                    case 0x61...0x66: nibble = UInt16(byte - 0x61 + 10)
                    default: return nil
                    }
                    value = value << 4 | nibble
                }
                return value
            }

            func appendUTF8(_ scalar: UInt32, to output: inout [UInt8]) {
                switch scalar {
                case ..<0x80:
                    output.append(UInt8(scalar))
                case ..<0x800:
                    output.append(0xC0 | UInt8(scalar >> 6))
                    output.append(0x80 | UInt8(scalar & 0x3F))
                case ..<0x10000:
                    output.append(0xE0 | UInt8(scalar >> 12))
                    output.append(0x80 | UInt8((scalar >> 6) & 0x3F))
                    output.append(0x80 | UInt8(scalar & 0x3F))
                default:
                    output.append(0xF0 | UInt8(scalar >> 18))
                    output.append(0x80 | UInt8((scalar >> 12) & 0x3F))
                    output.append(0x80 | UInt8((scalar >> 6) & 0x3F))
                    output.append(0x80 | UInt8(scalar & 0x3F))
                }
            }
        }
    }
}
