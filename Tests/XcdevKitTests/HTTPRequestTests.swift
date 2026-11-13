import Foundation
import Testing
@testable import XcdevKit

@Suite struct HTTPRequestTests {
    func parse(_ text: String) -> HTTPParse { HTTPRequestParser.parse(Data(text.utf8)) }

    @Test func aGetWithNoBody() {
        let result = parse("GET /health HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer t\r\n\r\n")
        #expect(result == .request(HTTPRequest(method: "GET", path: "/health",
                                               headers: ["host": "x", "authorization": "Bearer t"], body: Data())))
    }

    @Test func aPostSplitAcrossTwoBuffers() {
        let head = "POST /tap HTTP/1.1\r\nContent-Length: 7\r\n\r\n{\"a\""
        #expect(parse(head) == .needMore)
        guard case .request(let request) = parse(head + "):1") else { Issue.record("expected a request"); return }
        #expect(request.method == "POST" && request.path == "/tap")
        #expect(request.body == Data("{\"a\"):1".utf8))
    }

    @Test func badContentLengthIsMalformed() {
        for value in ["-1", "abc", "", "1.5"] {
            guard case .malformed = parse("POST /x HTTP/1.1\r\nContent-Length: \(value)\r\n\r\n") else {
                Issue.record("Content-Length '\(value)' was not malformed"); continue
            }
        }
    }

    @Test func aRequestLineWithoutAPathIsMalformed() {
        guard case .malformed = parse("GET\r\n\r\n") else { Issue.record("expected malformed"); return }
    }

    @Test func limits() {
        #expect(parse("POST /x HTTP/1.1\r\nContent-Length: \(HTTPRequestParser.maxBodyBytes + 1)\r\n\r\n") == .tooLarge)
        // A 16 MB image for the pasteboard, as base64 inside JSON, fits.
        #expect(parse("POST /x HTTP/1.1\r\nContent-Length: \(16 * 1024 * 1024 / 3 * 4 + 64)\r\n\r\n") == .needMore)
        #expect(HTTPRequestParser.parse(Data(repeating: 0x61, count: 70 * 1024)) == .tooLarge)
        #expect(HTTPRequestParser.parse(Data()) == .needMore)
    }

    @Test func oddBytesNeverTrap() {
        var head = Data("GET /x HTTP/1.1\r\nX: ".utf8)
        head.append(contentsOf: [0xff, 0xfe, 0xc0])
        head.append(Data("\r\nno colon here\r\nA: 1\r\na: 2\r\n\r\n".utf8))
        guard case .request(let request) = HTTPRequestParser.parse(head) else {
            Issue.record("expected a request")
            return
        }
        #expect(request.headers["a"] == "2")
        _ = parse("\r\n\r\n\r\n")
    }

    @Test func headerNamesAreCaseInsensitive() {
        guard case .request(let request) = parse("GET /x HTTP/1.1\r\nAUTHORIZATION: Bearer t\r\n\r\n") else {
            Issue.record("expected a request"); return
        }
        #expect(request.headers["authorization"] == "Bearer t")
    }

    @Test func extraBytesAfterTheBodyAreIgnored() {
        guard case .request(let request) = parse("POST /x HTTP/1.1\r\nContent-Length: 2\r\n\r\nabcdef") else {
            Issue.record("expected a request"); return
        }
        #expect(request.body == Data("ab".utf8))
    }

    @Test func randomBuffersNeverTrap() {
        var state: UInt64 = 0x1234_5678_9abc_def0
        func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        let pieces = ["\r\n", "\r\n\r\n", "Content-Length: ", "-", "9", ": ", "GET ", " ", "/", "\u{0}"]
        for _ in 0..<400 {
            var data = Data()
            for _ in 0..<Int(next() % 40) {
                if next() % 2 == 0 { data.append(UInt8(truncatingIfNeeded: next())) } else {
                    data.append(Data(pieces[Int(next() % UInt64(pieces.count))].utf8))
                }
            }
            _ = HTTPRequestParser.parse(data)
        }
    }

    @Test func contentLengthRules() {
        #expect(parse("POST /x HTTP/1.1\r\nContent-Length: 99999999999999999999\r\n\r\n") == .tooLarge)
        for value in ["+5", "5abc", "1.5"] {
            guard case .malformed = parse("POST /x HTTP/1.1\r\nContent-Length: \(value)\r\n\r\n") else {
                Issue.record("Content-Length '\(value)' was not malformed"); continue
            }
        }
        guard case .request(let request) = parse("POST /x HTTP/1.1\r\nContent-Length:  5 \r\n\r\nabcde") else {
            Issue.record("expected a request"); return
        }
        #expect(request.body == Data("abcde".utf8))
    }

    /// A request head (everything before the blank line) larger than `maxHeaderBytes` is `.tooLarge` however it is
    /// chunked.
    @Test func theHeaderLimitDoesNotDependOnChunking() {
        func head(size: Int) -> Data {
            let line = "GET /x HTTP/1.1\r\nX: "
            return Data((line + String(repeating: "a", count: size - line.utf8.count)).utf8)
        }
        func isRequest(_ parse: HTTPParse) -> Bool {
            if case .request = parse { return true }
            return false
        }
        let terminator = Data("\r\n\r\n".utf8)
        let max = HTTPRequestParser.maxHeaderBytes
        let atLimit = head(size: max)
        let over = head(size: max + 1)
        // A head of exactly the limit is accepted, wherever its terminator is cut.
        #expect(isRequest(HTTPRequestParser.parse(atLimit + terminator)))
        for cut in 0..<terminator.count {
            #expect(HTTPRequestParser.parse(atLimit + terminator.prefix(cut)) == .needMore,
                    "at the limit, \(cut) terminator bytes so far")
        }
        // One byte over is refused: at the latest when the terminator is complete, and never read as a request on the
        // way. It could still be a head of `max` plus "\r".
        #expect(HTTPRequestParser.parse(over) == .needMore)
        for pending in 1...3 {
            let partial = HTTPRequestParser.parse(over + terminator.prefix(pending))
            #expect(partial == (pending < 3 ? .needMore : .tooLarge), "one over, \(pending) terminator bytes so far")
            for arrived in pending...terminator.count {
                #expect(!isRequest(HTTPRequestParser.parse(over + terminator.prefix(arrived))),
                        "one over, \(arrived) terminator bytes")
            }
        }
        #expect(HTTPRequestParser.parse(over + terminator) == .tooLarge)
        // With no terminator at all, the buffer is too large once it can't be a head of `max` plus a partial
        // terminator.
        #expect(HTTPRequestParser.parse(Data(repeating: 0x61, count: max + 3)) == .needMore)
        #expect(HTTPRequestParser.parse(Data(repeating: 0x61, count: max + 4)) == .tooLarge)
    }
}
