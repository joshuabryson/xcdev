import Testing
@testable import XcdevKit

@Suite struct ExpectLineTests {
    @Test(arguments: [
        ("expect id:welcome", ExpectCondition.present),
        ("expect id:spinner gone", .gone),
        ("expect id:count value \"3\"", .value("3")),
        ("expect id:city value~\"new york\"", .valueContains("new york")),
        ("expect \"label~Order\" label \"Order #12\"", .label("Order #12")),
        ("expect id:save enabled", .enabled), ("expect id:save disabled", .disabled),
        ("expect id:tab selected", .selected), ("expect id:tab unselected", .unselected),
    ])
    func readsEachCondition(line: String, condition: ExpectCondition) throws {
        guard case .expect(_, let found, let options) = try ExpectLine.parse(try StepWords.split(line)) else {
            Issue.record("not a check")
            return
        }
        #expect(found == condition && options.timeout == .seconds(5))
    }

    @Test func takesRoleIndexTimeoutAndSystem() throws {
        let words = try StepWords.split("expect label:OK --role button --index=1 --timeout 8s --system")
        guard case .expect(let target, .present, let options) = try ExpectLine.parse(words) else {
            Issue.record("not a check")
            return
        }
        #expect(target == "label:OK" && options.role == "button" && options.index == 1)
        #expect(options.timeout == .seconds(8) && options.system)
    }

    @Test(arguments: [
        ("expect", "expect needs a target"),
        ("expect id:x bogus", "'bogus' is not a check: use gone, value \"<text>\", value~\"<text>\", "
            + "label \"<text>\", enabled, disabled, selected, or unselected"),
        ("expect id:x value", "value needs the text to compare"),
        ("expect id:x label", "label needs the text to compare"),
        ("expect id:x value --role", "value needs the text to compare"),
        ("expect id:x value --index", "value needs the text to compare"),
        ("expect id:x value --timeout", "value needs the text to compare"),
        ("expect id:x value --system", "value needs the text to compare"),
        ("expect id:x value --role=button", "value needs the text to compare"),
        ("expect id:x label", "label needs the text to compare"),
        ("expect id:x label --role", "label needs the text to compare"),
        ("expect id:x label --index", "label needs the text to compare"),
        ("expect id:x label --timeout", "label needs the text to compare"),
        ("expect id:x label --system", "label needs the text to compare"),
        ("expect id:x label --role=button", "label needs the text to compare"),
        ("expect id:x --frame", "'--frame' is not an option of expect: use --role, --index, --timeout, or --system"),
        ("expect id:x --index -1", "--index -1 is not a number from 0 up"),
        ("expect id:x --role blob", "'blob' is not a role"),
    ])
    func refusesWhatItCannotRead(line: String, message: String) throws {
        let words = try StepWords.split(line)
        let thrown = #expect(throws: XcdError.self) { try ExpectLine.parse(words) }
        #expect(thrown?.message == message)
    }
}
