import Foundation
import XCTest
@testable import Rusifikator

final class StreamingResponseTests: XCTestCase {
    private let fragment = #"data: {"choices":[{"index":0,"delta":{"content":"Привет 👋\n"}}]}"# + "\n\n"
    private let end = #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"

    func testEveryByteSplitPreservesUTF8CRLFBOMAndFinal() throws {
        for newline in ["\n", "\r", "\r\n"] {
            let data = Data(("\u{FEFF}: comment\n\n" + fragment + end).replacingOccurrences(of: "\n", with: newline).utf8)
            for split in 0...data.count {
                var decoder = StreamingResponseDecoder()
                _ = try decoder.append(data.prefix(split))
                _ = try decoder.append(data.dropFirst(split))
                XCTAssertEqual(try decoder.finish(), "Привет 👋\n")
            }
        }
    }

    func testEOFWithoutStopOrDoneIsNotSuccess() throws {
        for body in [fragment, fragment + #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"# + "\n\n"] {
            var decoder = StreamingResponseDecoder()
            XCTAssertEqual(try decoder.append(Data(body.utf8)), "Привет 👋\n")
            XCTAssertThrowsError(try decoder.finish())
        }
    }
    func testMultipleDataLinesCommentsAndEmptyDeltas() throws {
        let body = ": ping\n\ndata: {\n" + #"data: "choices":[{"index":0,"delta":{}}]}"# + "\n\n" + fragment + end
        var decoder = StreamingResponseDecoder()
        XCTAssertEqual(try decoder.append(Data(body.utf8)), "Привет 👋\n")
        XCTAssertEqual(try decoder.finish(), "Привет 👋\n")
    }

    func testMalformedAndUnconfirmedEventsAreRejected() throws {
        let invalid = [
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"length"}]}"#,
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"content_filter"}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"function_call":{}}}]}"#,
            #"{"choices":[{"index":1,"delta":{"content":"wrong"}}]}"#,
            #"{"choices":[{"index":0,"delta":{}},{"index":1,"delta":{}}]}"#,
            "broken", "[DONE]"
        ]
        for event in invalid {
            var decoder = StreamingResponseDecoder()
            _ = try decoder.append(Data(fragment.utf8))
            XCTAssertThrowsError(try decoder.append(Data(("data: " + event + "\n\n").utf8)))
        }
        var decoder = StreamingResponseDecoder()
        _ = try decoder.append(Data((fragment + end).utf8))
        XCTAssertThrowsError(try decoder.append(Data(fragment.utf8)))
        var utf8 = StreamingResponseDecoder()
        XCTAssertThrowsError(try utf8.append(Data([0xFF,10])))
        let prefix = Data(#"data: {"choices":[{"index":0,"delta":{"content":""#.utf8)
        let suffix = Data((#""}}]}"# + "\n\n").utf8)
        var payloadUTF8 = StreamingResponseDecoder()
        XCTAssertThrowsError(try payloadUTF8.append(prefix + Data([0xFF]) + suffix))
    }

    func testEventLimitIncludesCommentsAndResultLimitAccumulates() throws {
        var exact = StreamingResponseDecoder()
        _ = try exact.append(Data((":" + String(repeating: "x", count: 1_024 * 1_024 - 2) + "\n\n").utf8))
        var oversized = StreamingResponseDecoder()
        XCTAssertThrowsError(try oversized.append(Data((":" + String(repeating: "x", count: 1_024 * 1_024 - 1) + "\n\n").utf8)))
        let content = String(repeating: "x", count: 500_000)
        let chunk = Data((#"data: {"choices":[{"index":0,"delta":{"content":""# + content + #""}}]}"# + "\n\n").utf8)
        var text = StreamingResponseDecoder()
        for _ in 0..<8 { _ = try text.append(chunk) }
        XCTAssertThrowsError(try text.append(chunk))
    }

    @MainActor
    func testBurstPublishesOnlyLatestAndCancelledPublicationCannotResume() async throws {
        var publications: [String] = []
        let publication = PreviewPublication { publications.append($0) }
        for i in 0..<10_000 { publication.receive("fragment \(i)") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while publications.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(publications, ["fragment 9999"])
        publication.receive("late fragment")
        publication.cancel()
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(publications, ["fragment 9999"])
    }

    func testDoneMustBeACompleteSSEEventAndEmptyDataLinesAreNotDropped() throws {
        let stop = #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"# + "\n\n"
        for body in [fragment + stop + "data: [DONE]", fragment + stop + "data: [DONE]\n", fragment + stop + "data:\ndata: [DONE]\n\n"] {
            var decoder = StreamingResponseDecoder()
            do {
                _ = try decoder.append(Data(body.utf8))
                _ = try decoder.finish()
                XCTFail("Incomplete or multiline DONE must not confirm a stream")
            } catch { XCTAssertEqual(error as? APIError, .invalidStreamingResponse) }
        }
    }

    func testEscapedContentUnknownFieldsAndWhitespaceDecode() throws {
        let body = #"data: {"id":"chatcmpl-1","object":"chat.completion.chunk","created":1728000000,"model":"gpt","usage":{"prompt_tokens":1,"completion_tokens":2,"total_tokens":3},"choices":[ {"index":0,"logprobs":null,"delta":{"role":"assistant","content":"a\nb\"c\\d\u041F\ud83d\udc4b"},"finish_reason":null} ]}"# + "\n\n"
        let tail = #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
        var decoder = StreamingResponseDecoder()
        XCTAssertEqual(try decoder.append(Data((body + tail).utf8)), "a\nb\"c\\dП👋")
        XCTAssertEqual(try decoder.finish(), "a\nb\"c\\dП👋")
    }

    func testMalformedJSONInsideConsumedAndIgnoredFieldsIsRejected() throws {
        let payloads = [
            #"{"choices":[{"index":0,"delta":{"content":"a\qb"}}]}"#,
            "{\"choices\":[{\"index\":0,\"delta\":{\"content\":\"a\nb\"}}]}",
            #"{"choices":[{"index":0,"delta":{"content":"\ud83d"}}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":"x","tool_calls":5}}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":"x","function_call":"y"}}]}"#
        ]
        for payload in payloads {
            var decoder = StreamingResponseDecoder()
            XCTAssertThrowsError(try decoder.append(Data(("data: " + payload + "\n\n").utf8)))
        }
        let invalidUTF8 = Data(#"data: {"choices":[{"index":0,"delta":{"content":""#.utf8) + Data([0xFF])
            + Data(#""}}]}"#.utf8) + Data("\n\n".utf8)
        var decoder = StreamingResponseDecoder()
        XCTAssertThrowsError(try decoder.append(invalidUTF8))
        let unknownArrays = #"data: {"choices":[{"index":0,"delta":{"content":"ok"},"provider":{"nested":[true,false,null,{"deep":[1,2.5e-3]}]}}]}"# + "\n\n"
        var nested = StreamingResponseDecoder()
        XCTAssertEqual(try nested.append(Data(unknownArrays.utf8)), "ok")
    }

    func testFieldTypesRejectBooleanIndexAndPreserveNullServiceFields() throws {
        let invalid = [
            #"{"choices":[{"index":false,"delta":{"content":"wrong"}}]}"#,
            #"{"choices":[{"index":"0","delta":{"content":"wrong"}}]}"#,
            #"{"choices":[{"index":0.5,"delta":{"content":"wrong"}}]}"#,
            #"{"choices":[{"index":null,"delta":{"content":"wrong"}}]}"#,
            #"{"choices":{}}"#, #"{"choices":null}"#,
            #"{"choices":[null]}"#, #"{"choices":[[]]}"#,
            #"{"choices":[{"index":0,"delta":null}]}"#,
            #"{"choices":[{"index":0,"delta":[]}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":7}}]}"#,
            #"{"choices":[{"index":0,"delta":{},"finish_reason":7}]}"#
        ]
        for value in invalid {
            var decoder = StreamingResponseDecoder()
            XCTAssertThrowsError(try decoder.append(Data(("data: " + value + "\n\n").utf8)))
        }
        var decoder = StreamingResponseDecoder()
        let service = #"data: {"choices":[{"index":0,"delta":{"content":null,"tool_calls":null,"function_call":null},"finish_reason":null}]}"# + "\n\n"
        XCTAssertNil(try decoder.append(Data(service.utf8)))
        _ = try decoder.append(Data((fragment + end).utf8))
        XCTAssertEqual(try decoder.finish(), "Привет 👋\n")
    }

    func testOuterWhitespaceEmptyDeltaAndBothNullFlagsDecode() throws {
        let first = "data: \t" + #"{"choices":[{"index":0,"delta":{"content":"a","tool_calls":null,"function_call":null}}]}"# + " \t\n\n"
        let second = "data: " + #"{"choices":[{"index":0,"delta":{ }}]}"# + "\n\n"
        let third = #"data: {"choices":[{"index":0,"delta":{"function_call":null,"content":null,"tool_calls":null}}]}"# + "\n\n"
        let stop = #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
        var decoder = StreamingResponseDecoder()
        XCTAssertEqual(try decoder.append(Data((first + second + third + stop).utf8)), "a")
        XCTAssertEqual(try decoder.finish(), "a")
    }

    func testDuplicateDeltaKeysStillFollowJSONDecoderRules() throws {
        let duplicateContent = #"data: {"choices":[{"index":0,"delta":{"content":"first","content":"second","tool_calls":null,"function_call":null}}]}"# + "\n\n"
        let duplicateToolCalls = #"data: {"choices":[{"index":0,"delta":{"content":"ok","tool_calls":null,"tool_calls":null}}]}"# + "\n\n"
        let duplicateFunctionCall = #"data: {"choices":[{"index":0,"delta":{"content":"ok","function_call":null,"function_call":null}}]}"# + "\n\n"
        let tail = #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
        var content = StreamingResponseDecoder()
        XCTAssertEqual(try content.append(Data((duplicateContent + tail).utf8)), "first")
        XCTAssertEqual(try content.finish(), "first")
        var tools = StreamingResponseDecoder()
        XCTAssertEqual(try tools.append(Data((duplicateToolCalls + duplicateFunctionCall + tail).utf8)), "okok")
        XCTAssertEqual(try tools.finish(), "okok")
    }

    func testFastAndFallbackParsersMatchAcrossEdgePayloadsAndChunkSplits() {
        let depth100 = String(repeating: "[", count: 100) + String(repeating: "]", count: 100)
        let scenarios: [PayloadScenario] = [
            .init("escaped surrogate pair", payload: #"{"choices":[{"index":0,"delta":{"content":"\ud83d\udc4b"}}]}"#, expected: .text("base👋")),
            .init("uppercase surrogate pair", payload: #"{"choices":[{"index":0,"delta":{"content":"\uD83D\uDE00"}}]}"#, expected: .text("base😀")),
            .init("multiple surrogate pairs", payload: #"{"choices":[{"index":0,"delta":{"content":"\ud83d\ude00\ud83c\uddf7\ud83c\uddfa"}}]}"#, expected: .text("base😀🇷🇺")),
            .init("raw multibyte content", payload: #"{"choices":[{"index":0,"delta":{"content":"Привет 👋"}}]}"#, expected: .text("baseПривет 👋")),
            .init("escaped mix content", payload: #"{"choices":[{"index":0,"delta":{"content":"a\nb\"c\\d\u041F\ud83d\udc4b"}}]}"#, expected: .text("basea\nb\"c\\dП👋")),
            .init("escaped NUL and controls", payload: #"{"choices":[{"index":0,"delta":{"content":"x\u0000y\u0008\u000c"}}]}"#, expected: .text("basex\u{0}y\u{8}\u{c}")),
            .init(
                "numbers in ignored fields",
                payload: #"{"choices":[{"index":0,"delta":{"content":"n","provider":{"nums":[0,-0,1,-1,1.5,1.2e-3,1E+3,1e999,-1e999,999999999999999999999999999999],"ok":true,"no":false,"nil":null}}}]}"#,
                expected: .text("basen")
            ),
            .init(
                "envelope metadata and numbers",
                payload: #"{"id":"chatcmpl-1","object":"chat.completion.chunk","created":1728000000,"model":"gpt","usage":{"prompt_tokens":1,"completion_tokens":2,"total_tokens":3},"choices":[{"index":0,"delta":{"content":"e"},"logprobs":null}],"extra":-0.0e+10}"#,
                expected: .text("basee")
            ),
            .init(
                "nested objects and arrays",
                payload: #"{"choices":[{"index":0,"delta":{"content":"ok"},"provider":{"nested":[true,false,null,{"deep":[1,2.5e-3,{"s":"\ud83d\udc4b"}]}]}}],"meta":{"a":{"b":{"c":[[]]}}}}"#,
                expected: .text("baseok")
            ),
            .init(
                "escaped surrogate in ignored value",
                payload: #"{"choices":[{"index":0,"delta":{"content":"x","ignored":"\ud83d\udc4b\u041F\"\\"}}],"note":"\n\t"}"#,
                expected: .text("basex")
            ),
            .init("deep ignored nesting", payload: #"{"choices":[{"index":0,"delta":{"content":"deep","d":"# + depth100 + #"}}]}"#, expected: .text("basedeep")),
            .init("duplicate unknown envelope keys", payload: #"{"choices":[{"index":0,"delta":{"content":"d"}}],"extra":1,"extra":2}"#, expected: .text("based")),
            .init("duplicate unknown choice keys", payload: #"{"choices":[{"index":0,"delta":{"content":"d"},"extra":1,"extra":2}]}"#, expected: .text("based")),
            .init("duplicate unknown delta keys", payload: #"{"choices":[{"index":0,"delta":{"content":"d","extra":1,"extra":2}}]}"#, expected: .text("based")),
            .init("duplicate unknown nested keys", payload: #"{"choices":[{"index":0,"delta":{"content":"d","extra":{"k":1,"k":2}}}]}"#, expected: .text("based")),
            .init("duplicate content keeps first", payload: #"{"choices":[{"index":0,"delta":{"content":"first","content":"second"}}]}"#, expected: .text("basefirst")),
            .init("duplicate content null keeps first", payload: #"{"choices":[{"index":0,"delta":{"content":null,"content":"second"}}]}"#, expected: .text("base")),
            .init("duplicate choices keeps first populated", payload: #"{"choices":[{"index":0,"delta":{"content":"one"}}],"choices":[]}"#, expected: .text("baseone")),
            .init("duplicate choices keeps first empty", payload: #"{"choices":[],"choices":[{"index":0,"delta":{"content":"one"}}]}"#, expected: .text("base")),
            .init("duplicate index keeps first zero", payload: #"{"choices":[{"index":0,"index":1,"delta":{"content":"i"}}]}"#, expected: .text("basei")),
            .init("duplicate delta keeps first", payload: #"{"choices":[{"index":0,"delta":{"content":"a"},"delta":{"content":"b"}}]}"#, expected: .text("basea")),
            .init("duplicate finish_reason keeps first null", payload: #"{"choices":[{"index":0,"delta":{"content":"f"},"finish_reason":null,"finish_reason":"stop"}]}"#, expected: .text("basef")),
            .init("escaped content key", payload: #"{"choices":[{"index":0,"delta":{"cont\u0065nt":"esc"}}]}"#, expected: .text("baseesc")),
            .init("escaped index key", payload: #"{"choices":[{"\u0069ndex":0,"delta":{"content":"i"}}]}"#, expected: .text("basei")),
            .init("escaped delta key", payload: #"{"choices":[{"index":0,"\u0064elta":{"content":"d"}}]}"#, expected: .text("based")),
            .init("escaped finish_reason key", payload: #"{"choices":[{"index":0,"delta":{"content":"r"},"finish\u005freason":null}]}"#, expected: .text("baser")),
            .init("escaped tool_calls key null", payload: #"{"choices":[{"index":0,"delta":{"content":"t","tool_\u0063alls":null}}]}"#, expected: .text("baset")),
            .init("single tool_calls null", payload: #"{"choices":[{"index":0,"delta":{"content":"t","tool_calls":null}}]}"#, expected: .text("baset")),
            .init("both service fields null", payload: #"{"choices":[{"index":0,"delta":{"content":null,"tool_calls":null,"function_call":null},"finish_reason":null}]}"#, expected: .text("base")),
            .init("empty choices", payload: #"{"choices":[]}"#, expected: .text("base")),
            .init("empty delta", payload: #"{"choices":[{"index":0,"delta":{}}]}"#, expected: .text("base")),
            .init("JSON whitespace", payload: #"{"choices" : [ { "index" : 0 , "delta" : { "content" : "ws" } } ] }"#, expected: .text("basews")),
            .init("lone high surrogate", payload: #"{"choices":[{"index":0,"delta":{"content":"\ud83d"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("lone low surrogate", payload: #"{"choices":[{"index":0,"delta":{"content":"\udc4b"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("reversed surrogate pair", payload: #"{"choices":[{"index":0,"delta":{"content":"\udc4b\ud83d"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("high surrogate before letter", payload: #"{"choices":[{"index":0,"delta":{"content":"\ud83dx"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("high surrogate before non-low", payload: #"{"choices":[{"index":0,"delta":{"content":"\ud83d\u0041"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("invalid escape in content", payload: #"{"choices":[{"index":0,"delta":{"content":"a\qb"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("raw control in content", payload: "{\"choices\":[{\"index\":0,\"delta\":{\"content\":\"a\u{1}b\"}}]}", expected: .error(.invalidStreamingResponse)),
            .init("tool_calls array", payload: #"{"choices":[{"index":0,"delta":{"tool_calls":[]}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("function_call object", payload: #"{"choices":[{"index":0,"delta":{"function_call":{}}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("tool_calls number", payload: #"{"choices":[{"index":0,"delta":{"content":"x","tool_calls":5}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("function_call string", payload: #"{"choices":[{"index":0,"delta":{"content":"x","function_call":"y"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("boolean index", payload: #"{"choices":[{"index":false,"delta":{"content":"wrong"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("string index", payload: #"{"choices":[{"index":"0","delta":{"content":"wrong"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("fractional index", payload: #"{"choices":[{"index":0.5,"delta":{"content":"wrong"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("null index", payload: #"{"choices":[{"index":null,"delta":{"content":"wrong"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("nonzero index", payload: #"{"choices":[{"index":1,"delta":{"content":"wrong"}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("two choices", payload: #"{"choices":[{"index":0,"delta":{}},{"index":1,"delta":{}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("object choices", payload: #"{"choices":{}}"#, expected: .error(.invalidStreamingResponse)),
            .init("null choices", payload: #"{"choices":null}"#, expected: .error(.invalidStreamingResponse)),
            .init("null choice element", payload: #"{"choices":[null]}"#, expected: .error(.invalidStreamingResponse)),
            .init("array choice element", payload: #"{"choices":[[]]}"#, expected: .error(.invalidStreamingResponse)),
            .init("null delta", payload: #"{"choices":[{"index":0,"delta":null}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("array delta", payload: #"{"choices":[{"index":0,"delta":[]}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("number content", payload: #"{"choices":[{"index":0,"delta":{"content":7}}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("number finish_reason", payload: #"{"choices":[{"index":0,"delta":{},"finish_reason":7}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("non-stop finish_reason", payload: #"{"choices":[{"index":0,"delta":{},"finish_reason":"length"}]}"#, expected: .error(.invalidStreamingResponse)),
            .init("missing choices", payload: #"{"id":"chatcmpl-1"}"#, expected: .error(.invalidStreamingResponse)),
            .init("trailing garbage", payload: #"{"choices":[{"index":0,"delta":{"content":"x"}}]}x"#, expected: .error(.invalidStreamingResponse)),
            .init("truncated object", payload: #"{"choices":[{"index":0,"delta":{"content":"x"}}]"#, expected: .error(.invalidStreamingResponse))
        ]

        for scenario in scenarios {
            let pair = makeStream(payloads: [bytes(scenario.payload)])
            XCTAssertNotEqual(pair.fast, pair.fallback, "Fallback variant must escape a known key for \(scenario.name)")
            for variant in splitVariants(pair.fast) {
                let fast = decode(pair.fast, splitPoints: variant.points)
                let fallback = decode(pair.fallback, splitPoints: variant.points.map(pair.mapCut))
                XCTAssertEqual(fast, fallback, "\(scenario.name) at \(variant.name)")
                switch scenario.expected {
                case .text(let expected):
                    XCTAssertNil(fast.error, "\(scenario.name) at \(variant.name)")
                    XCTAssertEqual(fast.finalText, expected, "\(scenario.name) at \(variant.name)")
                case .error(let expected):
                    XCTAssertEqual(fast.error, expected, "\(scenario.name) at \(variant.name)")
                    XCTAssertNil(fast.finalText, "\(scenario.name) at \(variant.name)")
                }
            }
        }
    }

    func testFastAndFallbackPublishIdenticalPreviewsAtEventBoundaries() throws {
        let payloads = [
            #"{"choices":[{"index":0,"delta":{"content":"one"}}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":null}}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":""}}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":"два 👋"}}]}"#,
            #"{"choices":[]}"#,
            #"{"choices":[{"index":0,"delta":{"content":"three\n"}}]}"#
        ] + completionPayloads
        let fastEvents = payloads.map { Data(("data: " + $0 + "\n\n").utf8) }
        let fallbackEvents = payloads.map { Data(("data: " + forcedFallback($0) + "\n\n").utf8) }
        let fast = decode(chunks: fastEvents)
        let fallback = decode(chunks: fallbackEvents)
        XCTAssertEqual(fast, fallback)
        XCTAssertNil(fast.error)
        XCTAssertEqual(fast.publications, ["one", "oneдва 👋", "oneдва 👋three\n"])
        XCTAssertEqual(fast.finalText, "oneдва 👋three\n")
    }

    func testInvalidUTF8IsRejectedInKeysAndIgnoredValuesAcrossParserPathsAndSplits() {
        let payloads: [(String, [UInt8])] = [
            ("content string", bytes(#"{"choices":[{"index":0,"delta":{"content":""#) + [0xFF] + bytes(#""}}]}"#)),
            ("ignored delta value", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok","note":""#) + [0xFE] + bytes(#""}}]}"#)),
            ("ignored envelope value", bytes(#"{"id":""#) + [0xFF] + bytes(#"","choices":[{"index":0,"delta":{"content":"ok"}}]}"#)),
            ("ignored nested array", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok","provider":{"items":[""#) + [0xC0, 0xAF] + bytes(#""]}}}]}"#)),
            ("ignored key name", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok",""#) + [0xFF] + bytes(#"":"v"}}]}"#)),
            ("choice unknown key", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok"},""#) + [0xFF] + bytes(#"":1}]}"#)),
            ("envelope key name", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok"}}],""#) + [0x80] + bytes(#"":1}"#)),
            ("UTF8-encoded surrogate ignored", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok","note":""#) + [0xED, 0xA0, 0x80] + bytes(#""}}]}"#)),
            ("truncated UTF8 ignored", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok","note":""#) + [0xE2, 0x82] + bytes(#""}}]}"#)),
            ("continuation byte ignored", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok","note":""#) + [0x80] + bytes(#""}}]}"#)),
            ("overlong key", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok",""#) + [0xC0, 0x80] + bytes(#"":"v"}}]}"#)),
            ("beyond U+10FFFF ignored", bytes(#"{"choices":[{"index":0,"delta":{"content":"ok","note":""#) + [0xF4, 0x90, 0x80, 0x80] + bytes(#""}}]}"#))
        ]

        for (name, payload) in payloads {
            let pair = makeStream(payloads: [payload])
            XCTAssertNotEqual(pair.fast, pair.fallback, "Fallback variant must escape a known key for \(name)")
            for variant in splitVariants(pair.fast) {
                let fast = decode(pair.fast, splitPoints: variant.points)
                let fallback = decode(pair.fallback, splitPoints: variant.points.map(pair.mapCut))
                XCTAssertEqual(fast, fallback, "\(name) at \(variant.name)")
                XCTAssertEqual(fast.error, .invalidStreamingResponse, "\(name) at \(variant.name)")
                XCTAssertNil(fast.finalText, "\(name) at \(variant.name)")
            }
        }
    }

    // MARK: differential helpers

    private let basePayload = #"{"choices":[{"index":0,"delta":{"content":"base"}}]}"#
    private let stopPayload = #"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#
    private let completionPayloads = [
        #"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#,
        "[DONE]"
    ]

    private func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }

    private func forcedFallback(_ payload: String) -> String {
        if let range = payload.range(of: "\"choices\"") {
            return payload.replacingCharacters(in: range, with: "\"\\u0063hoices\"")
        }
        if let range = payload.range(of: "\"index\"") {
            return payload.replacingCharacters(in: range, with: "\"\\u0069ndex\"")
        }
        return payload
    }

    private func escapingChoices(_ data: Data) -> Data {
        let needle = Data("\"choices\"".utf8)
        guard let range = data.range(of: needle) else { return data }
        var result = data
        result.replaceSubrange(range, with: Data("\"\\u0063hoices\"".utf8))
        return result
    }

    private func eventWire(_ payload: [UInt8], fallback: Bool) -> Data {
        let raw = fallback ? [UInt8](escapingChoices(Data(payload))) : payload
        var data = Data("data: ".utf8)
        data.append(contentsOf: raw)
        data.append(Data("\n\n".utf8))
        return data
    }

    private func makeStream(payloads: [[UInt8]]) -> StreamPair {
        var fast = Data()
        var fallback = Data()
        var eventPairs: [(fast: Range<Int>, fallback: Range<Int>)] = []
        for payload in [bytes(basePayload)] + payloads + completionPayloads.map({ bytes($0) }) {
            let fastEvent = eventWire(payload, fallback: false)
            let fallbackEvent = eventWire(payload, fallback: true)
            eventPairs.append((
                fast.startIndex + fast.count ..< fast.startIndex + fast.count + fastEvent.count,
                fallback.startIndex + fallback.count ..< fallback.startIndex + fallback.count + fallbackEvent.count
            ))
            fast.append(fastEvent)
            fallback.append(fallbackEvent)
        }
        return StreamPair(fast: fast, fallback: fallback) { cut in
            for pair in eventPairs {
                if cut == pair.fast.lowerBound { return pair.fallback.lowerBound }
                if cut == pair.fast.upperBound { return pair.fallback.upperBound }
                if cut < pair.fast.upperBound {
                    let local = max(0, cut - pair.fast.lowerBound)
                    return pair.fallback.lowerBound + min(local, pair.fallback.count)
                }
            }
            return fallback.count
        }
    }

    private func splitVariants(_ data: Data) -> [(name: String, points: [Int])] {
        let count = data.count
        var variants: [(name: String, points: [Int])] = [("whole", [])]
        if count > 1 {
            variants.append(("byteByByte", Array(1..<count)))
            for split in 1..<count {
                variants.append(("split-\(split)", [split]))
            }
        }
        var points: [Int] = []
        var cursor = 0
        let steps = [1, 2, 3, 5, 8, 13, 21, 4, 7, 11]
        var stepIndex = 0
        while true {
            let next = cursor + steps[stepIndex % steps.count]
            guard next < count else { break }
            points.append(next)
            cursor = next
            stepIndex += 1
        }
        variants.append(("irregular", points))
        return variants
    }

    private func decode(_ data: Data, splitPoints: [Int]) -> DecoderOutcome {
        let count = data.count
        let boundaries = Array(Set(splitPoints.filter { $0 > 0 && $0 < count })).sorted() + [count]
        var chunks: [Data] = []
        var start = 0
        for boundary in boundaries {
            chunks.append(Data(data[start..<boundary]))
            start = boundary
        }
        return decode(chunks: chunks)
    }

    private func decode(chunks: [Data]) -> DecoderOutcome {
        var decoder = StreamingResponseDecoder()
        var outcome = DecoderOutcome()
        for chunk in chunks {
            do {
                if let preview = try decoder.append(chunk) {
                    outcome.publications.append(preview)
                }
            } catch {
                let apiError = error as? APIError
                if apiError == nil { XCTFail("Unexpected non-APIError: \(error)") }
                outcome.error = apiError
                return outcome
            }
        }
        do { outcome.finalText = try decoder.finish() }
        catch {
            let apiError = error as? APIError
            if apiError == nil { XCTFail("Unexpected non-APIError: \(error)") }
            outcome.error = apiError
        }
        return outcome
    }
}

private struct PayloadScenario {
    enum Expected {
        case text(String)
        case error(APIError)
    }

    let name: String
    let payload: String
    let expected: Expected

    init(_ name: String, payload: String, expected: Expected) {
        self.name = name
        self.payload = payload
        self.expected = expected
    }
}

private struct DecoderOutcome: Equatable {
    var publications: [String] = []
    var finalText: String?
    var error: APIError?
}

private struct StreamPair {
    let fast: Data
    let fallback: Data
    let mapCut: (Int) -> Int
}
