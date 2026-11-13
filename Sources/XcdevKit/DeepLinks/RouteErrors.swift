enum RouteErrors {
    /// Refuses a link whose own scheme the built app does not register: no real link could reach the app that way.
    /// http and https links are not checked, and neither is an app whose Info.plist cannot be read.
    static func checkScheme(_ url: String, registeredBy product: AppProduct) throws {
        guard let scheme = LinkScheme.of(url), !LinkScheme.isWeb(scheme),
              let registered = AppSchemes.registered(by: product),
              !AppSchemes.registers(scheme, in: registered) else { return }
        let known = registered.isEmpty
            ? "the built app registers no URL scheme (CFBundleURLTypes in its Info.plist): add one and rebuild"
            : "it registers: \(registered.joined(separator: ", "))"
        throw XcdError(.usage, "\(product.bundleId) does not register the scheme '\(scheme)'",
                       next: known + "; for a link meant for another app, use `xcd sim open-url`")
    }

    /// Refuses a custom-scheme link for a watchOS app. A watchOS simulator opens none: `simctl openurl` fails there
    /// for a scheme the installed, running app registers, with or without the approval (seen on watchOS 11.5 and
    /// 27.0). The refusal comes before the app is started or stopped for a link that cannot arrive.
    static func checkPlatform(_ url: String, for product: AppProduct) throws {
        guard product.platform.hasPrefix("watch"), let scheme = LinkScheme.of(url),
              !LinkScheme.isWeb(scheme) else { return }
        throw XcdError(.platformUnsupported,
                       "a watchOS simulator does not open custom-scheme links, "
                           + "so a \(scheme): link cannot reach \(product.bundleId)",
                       next: "reach this screen on the watch with a `launch` route or a `run` route, "
                           + "or open the link on another device with `--device <name>`")
    }

    /// The note on a web link that went out with nothing to look where it landed.
    static let uncheckedWebLink = "nothing checked where this link went: "
        + "an https link opens in Safari unless the app's associated domains "
        + "work on this simulator. Run `xcd ui wait <target>`, or give its route an `expect`"

    /// A `--cold` link after which no process of the app appeared.
    static func notStarted(_ url: String, _ product: AppProduct) -> XcdError {
        var next = "check that the app handles the link when it is not running, and read its log with `xcd logs`"
        if let scheme = LinkScheme.of(url), LinkScheme.isWeb(scheme) {
            next += "; an https link opens in Safari unless the app's associated domains work on this simulator"
        }
        return XcdError(.routeFailed, "the link was sent, but it did not start \(product.bundleId) within 30s",
                        next: next, details: ["url: \(url)"])
    }
}
