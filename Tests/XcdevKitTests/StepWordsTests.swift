import Testing
@testable import XcdevKit

@Suite struct StepWordsTests {
    @Test(arguments: [
        ("tap id:signInButton", ["tap", "id:signInButton"]),
        ("tap \"label:Sign In\"", ["tap", "label:Sign In"]),
        ("tap 'label:It''s'", ["tap", "label:Its"]),
        ("type 'a \"b\" c' --into id:x", ["type", "a \"b\" c", "--into", "id:x"]),
        ("type \"say \\\"hi\\\" \\\\ ok\"", ["type", "say \"hi\" \\ ok"]),
        ("tap label:Sign\\ In", ["tap", "label:Sign In"]),
        ("expect id:city value~\"New York\"", ["expect", "id:city", "value~New York"]),
        ("tap \"label:Item #3\"", ["tap", "label:Item #3"]),
        ("tap\tid:x  \t --index 1", ["tap", "id:x", "--index", "1"]),
        ("type '$HOME ~ *'", ["type", "$HOME ~ *"]),
        ("type $HOME", ["type", "$HOME"]),
        ("type \"\" --submit", ["type", "", "--submit"]),
        ("type \"café ☕\"", ["type", "café ☕"]),
        ("tap 'a\\b'", ["tap", "a\\b"]),
        ("type \"a\\nb\"", ["type", "a\\nb"]),
        ("tap a\"\"b", ["tap", "ab"]),
        ("  tap id:x  ", ["tap", "id:x"]),
        ("", []),
        ("   \t", []),
    ])
    func splitsLikeAShellWithoutExpanding(line: String, words: [String]) throws {
        #expect(try StepWords.split(line) == words)
    }

    @Test(arguments: [("tap \"label:Sign In", "a quote is never closed"),
                      ("tap 'x", "a quote is never closed"),
                      ("type \"abc\\", "a quote is never closed"),
                      ("tap id:x\\", "the line ends with a backslash"),
    ])
    func refusesWhatAShellWouldNotClose(line: String, message: String) {
        #expect(throws: StepWords.Problem(message: message)) { try StepWords.split(line) }
    }
}
