import Foundation

/// The `expect` grammar: `expect <target> [gone | value "<text>" | value~"<text>" | label "<text>" | enabled |
/// disabled | selected | unselected] [--role R] [--index N] [--timeout D] [--system]`.
enum ExpectLine {
    static let defaultTimeout = Duration.seconds(5)

    static func parse(_ words: [String]) throws -> StepAction {
        guard words.count > 1, !words[1].hasPrefix("--") else { throw usage("expect needs a target") }
        let target = words[1]
        var reader = Reader(words: Array(words.dropFirst(2)))
        try reader.run()
        let options = UIOptions(device: nil, bundle: nil, system: reader.system, role: reader.role,
                                index: reader.index, timeout: reader.timeout)
        return .expect(target: target, condition: reader.condition ?? .present, options: options)
    }

    private static func usage(_ message: String) -> XcdError {
        XcdError(.usage, message)
    }

    private struct Reader {
        static let options: Set<String> = ["--system", "--role", "--index", "--timeout"]
        let words: [String]
        var position = 0
        var condition: ExpectCondition?
        var system = false
        var role: String?
        var index: Int?
        var timeout = ExpectLine.defaultTimeout

        init(words: [String]) {
            self.words = words
        }

        mutating func run() throws {
            while position < words.count {
                let word = words[position]
                position += 1
                if word.hasPrefix("--") {
                    try option(word)
                } else {
                    try check(word)
                }
            }
        }

        private mutating func check(_ word: String) throws {
            guard condition == nil else { throw notACheck(word) }
            let plain: [String: ExpectCondition] = [
                "gone": .gone, "enabled": .enabled, "disabled": .disabled,
                "selected": .selected, "unselected": .unselected,
            ]
            switch word {
            case _ where plain[word] != nil: condition = plain[word]
            case "value": condition = .value(try text(after: "value"))
            case "label": condition = .label(try text(after: "label"))
            default:
                guard word.hasPrefix("value~") else { throw notACheck(word) }
                let part = String(word.dropFirst("value~".count))
                guard !part.isEmpty else { throw ExpectLine.usage("value needs the text to compare") }
                condition = .valueContains(part)
            }
        }

        private mutating func text(after name: String) throws -> String {
            let missing = ExpectLine.usage("\(name) needs the text to compare")
            guard position < words.count else { throw missing }
            let next = words[position].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0]
            guard !Self.options.contains(String(next)) else { throw missing }
            position += 1
            return words[position - 1]
        }

        private func notACheck(_ word: String) -> XcdError {
            ExpectLine.usage("'\(word)' is not a check: use gone, value \"<text>\", value~\"<text>\", "
                + "label \"<text>\", enabled, disabled, selected, or unselected")
        }

        private mutating func option(_ word: String) throws {
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            guard Self.options.contains(name) else {
                throw ExpectLine.usage("'\(word)' is not an option of expect: use --role, --index, --timeout, "
                    + "or --system")
            }
            if name == "--system" {
                system = true
                return
            }
            var value = parts.count > 1 ? String(parts[1]) : nil
            if value == nil, position < words.count {
                value = words[position]
                position += 1
            }
            guard let value else { throw ExpectLine.usage("\(name) needs a value") }
            try store(name, value)
        }

        private mutating func store(_ name: String, _ value: String) throws {
            switch name {
            case "--role":
                guard ElementRole.all.contains(value) else { throw ExpectLine.usage("'\(value)' is not a role") }
                role = value
            case "--index":
                guard let number = Int(value), number >= 0 else {
                    throw ExpectLine.usage("--index \(value) is not a number from 0 up")
                }
                index = number
            default:
                guard let duration = DurationText.parse(value) else {
                    throw ExpectLine.usage("--timeout \(value) is not a duration")
                }
                timeout = duration
            }
        }
    }
}
