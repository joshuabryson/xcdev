private enum SplitState {
    case plain, single, double
}

/// Splits one step-file line into words the way a shell does, and expands nothing:
/// no `$`, globs or `~`.
enum StepWords {
    struct Problem: Error, Equatable {
        let message: String
    }

    static func split(_ line: String) throws -> [String] {
        var splitter = Splitter(characters: line.makeIterator())
        return try splitter.run()
    }

    private struct Splitter {
        var characters: String.Iterator
        var words: [String] = []
        var word = ""
        var inWord = false
        var state = SplitState.plain

        init(characters: String.Iterator) {
            self.characters = characters
        }

        mutating func run() throws -> [String] {
            while let character = characters.next() {
                switch state {
                case .plain: try plain(character)
                case .single: single(character)
                case .double: try double(character)
                }
            }
            if state != .plain { throw Problem(message: "a quote is never closed") }
            endWord()
            return words
        }

        mutating func endWord() {
            if inWord { words.append(word) }
            word = ""
            inWord = false
        }

        mutating func plain(_ character: Character) throws {
            switch character {
            case " ", "\t": endWord()
            case "'": open(.single)
            case "\"": open(.double)
            case "\\":
                guard let next = characters.next() else {
                    throw Problem(message: "the line ends with a backslash")
                }
                word.append(next)
                inWord = true
            default:
                word.append(character)
                inWord = true
            }
        }

        mutating func open(_ quote: SplitState) {
            state = quote
            inWord = true
        }

        mutating func single(_ character: Character) {
            if character == "'" { state = .plain } else { word.append(character) }
        }

        mutating func double(_ character: Character) throws {
            switch character {
            case "\"": state = .plain
            case "\\":
                guard let next = characters.next() else {
                    throw Problem(message: "a quote is never closed")
                }
                if next != "\"" && next != "\\" { word.append(character) }
                word.append(next)
            default: word.append(character)
            }
        }
    }
}
