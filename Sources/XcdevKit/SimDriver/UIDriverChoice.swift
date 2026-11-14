/// What drives a simulator's UI for a `ui` command: the XCUITest runner, or the clone's sim agent.
public enum UIDriver: String, Sendable, CaseIterable {
    case runner, agent
}
