import Foundation

/// The config a command uses in a checkout: its own `.xcdev.yml`, or, when its branch has none, the main checkout's.
public struct CheckoutConfig: Sendable {
    public let config: XcdevConfig
    /// The main checkout's `.xcdev.yml`, when it is borrowed.
    public let borrowedFrom: String?
    /// Whether the borrowed config had hooks. They were taken out: a hook's script may not be on this branch.
    let droppedHooks: Bool
    /// The absolute paths of the files merged, in merge order: the user settings file (when there is one), the
    /// `.xcdev.yml` used, and the `.xcdev.local.yml` found.
    public var sources: [String] = []

    /// What every result in the checkout says about a borrowed config.
    public var note: String? {
        guard let borrowedFrom else { return nil }
        let hooks = droppedHooks ? "; its hooks don't run here until this branch has its own" : ""
        return "this branch has no \(ConfigLoader.fileName), so xcd uses the main checkout's (\(borrowedFrom))" + hooks
    }
}

extension ConfigLoader {
    /// The checkout's own config, or the main checkout's without its hooks when the checkout is a worktree whose branch
    /// has no `.xcdev.yml`. `.xcdev.local.yml` is looked for as `load` does, and the user settings file at `userFile`
    /// goes under both; a borrowed config keeps the user's hooks that neither project file sets.
    public static func checkout(worktreeRoot: String, projectRoot: String, userFile: String?) throws -> CheckoutConfig {
        guard worktreeRoot != projectRoot, !Disk.exists(worktreeRoot + "/" + fileName) else {
            let own = try loaded(worktreeRoot: worktreeRoot, projectRoot: projectRoot, userFile: userFile)
            return CheckoutConfig(config: own.config, borrowedFrom: nil, droppedHooks: false, sources: own.sources)
        }
        let borrowed = projectRoot + "/" + fileName
        guard Disk.exists(borrowed) else {
            throw XcdError(.configMissing, "no \(fileName) in this branch or in the main checkout (\(projectRoot))",
                           next: setUp)
        }
        guard let main = try? String(contentsOfFile: borrowed, encoding: .utf8) else {
            throw XcdError(.configInvalid,
                           "xcd could not read the main checkout's \(fileName) (\(borrowed)) as UTF-8 text",
                           next: "ask the user to check \(borrowed); this branch has no \(fileName) of its own "
                               + "and uses that one")
        }
        let local = localFile(worktreeRoot: worktreeRoot, projectRoot: projectRoot)
        let user = try UserSettings.read(userFile)
        let result = try parsed(main: main, local: local?.text, user: user, borrowed: borrowed)
        return CheckoutConfig(config: result.config, borrowedFrom: borrowed, droppedHooks: result.droppedHooks,
                              sources: [user?.path, borrowed, local?.path].compactMap { $0 })
    }

    /// `layered` without the project's hooks, with an error that says the `.xcdev.yml` it names is the main
    /// checkout's, since this branch has none. An error about the user settings file is left as it is.
    static func parsed(main: String, local: String?, user: UserSettingsFile?,
                       borrowed: String) throws -> (config: XcdevConfig, droppedHooks: Bool) {
        do {
            return try layered(main: main, local: local, user: user, dropsProjectHooks: true)
        } catch var error as XcdError where error.code == .configInvalid
                    && !(user.map { error.message.hasPrefix($0.path + " ") } ?? false) {
            error.details.append("this branch has no \(fileName), so xcd uses the main checkout's (\(borrowed))")
            error.next = "fix the file it names; the \(fileName) is the main checkout's (\(borrowed)), "
                + "so ask the user before changing it"
            throw error
        }
    }
}
