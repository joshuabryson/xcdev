import Foundation

extension RunnerEngine {
    /// Keys as a hardware keyboard sends them (`XCUIKeyboardKey`'s raw values).
    enum Keys {
        static let delete = "\u{8}"
        static let enter = "\r"
    }

    /// Seconds to wait for the keyboard before pasting instead of typing.
    static let keyboardWait = 1.5
    /// Never sent to xcd: what a look for the keyboard says while there is none.
    static let noKeyboard = RunnerFailure(code: "no_keyboard", message: "no keyboard is on screen")
    static let nothingFocused = RunnerFailure(code: RunnerFailure.Code.nothingFocused,
                                              message: "nothing has keyboard focus")

    /// How text can be entered: as keys, by pasting, or not at all.
    enum TextEntry {
        case keys, paste, nowhere
    }

    public func enterText(_ request: TypeRequest) -> Result<ActionResult, RunnerFailure> {
        let scope = request.scope
        if let refusal = refusal(scope) { return .failure(refusal) }
        // Text the device cannot type is refused before the focusing tap and the Command-A of `--clear`, so a field is
        // never left selected or half typed.
        if let refusal = device.refusal(forText: request.text) { return .failure(refusal) }
        let start = device.now()
        var focused = ActionResult(element: nil, x: nil, y: nil, ms: 0)
        if let into = request.into {
            switch focus(into, scope) {
            case .failure(let failure): return .failure(failure)
            case .success(let result): focused = result
            }
        }
        switch textEntry(scope) {
        case .failure(let failure):
            return .failure(failure)
        case .success(.nowhere):
            return .failure(Self.nothingFocused)
        case .success(let entry):
            let keys = entry == .keys
            return performed("typing", { Int((self.device.now() - start) * 1000) },
                             { try self.entered(request, keys: keys, into: focused) })
                .flatMap { finished($0, scope, what: "typing", appWasRunning: true) }
        }
    }

    /// Taps the field so it takes keyboard focus. The tap sends no tree back: the typing does, at the end.
    func focus(_ query: ElementQuery, _ scope: ActionScope) -> Result<ActionResult, RunnerFailure> {
        var scope = scope
        scope.tree = false
        return onElement(query, scope, what: "tap") { node, scene in
            try self.device.focus(node: node)
            return ActionResult(element: TreeBuilder.element(node, ref: nil, screen: scene.screen), x: node.frame.midX,
                                y: node.frame.midY, ms: 0)
        }
    }

    /// How text can be entered, looking for a keyboard for up to `keyboardWait` seconds. An app that isn't in front is
    /// a failure. The one-time tip card over a new simulator's keyboard is dismissed on the way. With a keyboard up
    /// the text goes in as keys. With none, what the last look says about keyboard focus decides. An element has it:
    /// keys still reach it, as a hardware keyboard's would; iOS keeps the keyboard minimized while it takes one to be
    /// attached, and a field can have an input view of its own. None has it: there is nowhere to type,
    /// and a paste would go nowhere without XCTest reporting a problem. The device can't say: the text is
    /// pasted, since XCTest fails a `typeText` when nothing has focus.
    func textEntry(_ scope: ActionScope) -> Result<TextEntry, RunnerFailure> {
        guard device.keyboardAppears else { return typedWithoutKeyboard(scope) }
        var scope = scope
        scope.timeout = Self.keyboardWait
        var focus: Bool?
        let found = poll(scope, what: "typing") { scene, elapsedMs in
            if scene.appAway { return .retry(self.appAwayFailure(scene)) }
            focus = Self.keyboardFocus(in: scene)
            if let card = self.tipCardButton(in: scene) {
                try? self.device.tap(x: card.frame.midX, y: card.frame.midY)
                return .retry(Self.noKeyboard)
            }
            guard self.keyboardArea(in: scene) != nil else { return .retry(Self.noKeyboard) }
            return .done(.success(ActionResult(element: nil, x: nil, y: nil, ms: elapsedMs())))
        }
        switch found {
        case .success: return .success(.keys)
        case .failure(let failure) where failure.code != Self.noKeyboard.code: return .failure(failure)
        case .failure:
            guard let focus else { return .success(.paste) }
            return .success(focus ? .keys : .nowhere)
        }
    }

    /// No keyboard will come (a Mac): the focused element, if any, takes the keys.
    private func typedWithoutKeyboard(_ scope: ActionScope) -> Result<TextEntry, RunnerFailure> {
        do {
            let scene = try readScene(bundleId: scope.bundleId, system: scope.system, forAction: true)
            return .success(Self.keyboardFocus(in: scene) == true ? .keys : .nowhere)
        } catch {
            return .failure(RunnerFailure(code: RunnerFailure.Code.internal, message: "the typing failed: \(error)"))
        }
    }

    /// Whether an element on screen has keyboard focus; nil when the device doesn't say so for every element.
    static func keyboardFocus(in scene: Scene) -> Bool? {
        if scene.nodes.contains(where: { $0.focused == true }) { return true }
        return scene.nodes.isEmpty || scene.nodes.contains(where: { $0.focused == nil }) ? nil : false
    }

    /// The Continue button of the tip card ("Speed up your typing…") a new simulator shows over its keyboard once.
    func tipCardButton(in scene: Scene) -> FlatNode? {
        guard scene.nodes.contains(where: { $0.label.hasPrefix("Speed up your typing") }) else { return nil }
        return scene.nodes.first {
            $0.role == "button" && $0.label == "Continue" && TreeBuilder.isOnScreen($0, screen: scene.screen)
        }
    }

    /// Enters the text: as keys in one `typeText` call, or by pasting, which never calls `typeText`. `--clear` selects
    /// everything first, so what follows replaces it. Either way it ends once the keyboard is on screen
    /// (`awaitKeyboard`), unless no key was pressed: there was nothing to type, clear, or submit.
    func entered(_ request: TypeRequest, keys: Bool, into focused: ActionResult) throws -> ActionResult {
        if request.clear { try device.pressKey("a", command: true) }
        if keys {
            let text = (request.clear ? Keys.delete : "") + request.text + (request.submit ? "\n" : "")
            if !text.isEmpty { try device.typeText(text) }
        } else {
            try paste(request)
        }
        if device.keyboardAppears, request.clear || request.submit || !request.text.isEmpty {
            awaitKeyboard(request.scope)
        }
        var result = focused
        result.method = keys ? "keyboard" : "paste"
        return result
    }

    /// Seconds the keyboard gets to be on screen after the typing's keys: over twice what it took.
    static let keyboardReturn = 3.0

    /// Waits up to `keyboardReturn` seconds for the keyboard to be on screen. iOS can take the typing's keys for a
    /// hardware keyboard's: it then minimizes the software keyboard, and brings it back about a second after the
    /// typing has returned. A keyboard that iOS minimized when a hardware keyboard was attached can
    /// stay down when a field is tapped, and the next key press, the text's own or a paste's Command-V, brings it up
    /// about a second later. A tree read in between would say that no keyboard is up, and a tap would
    /// be aimed at a screen about to change. Nothing with keyboard focus means the typing closed the keyboard
    /// (Return in a single-line field), so none is coming; nor is one when the app has left the screen.
    func awaitKeyboard(_ scope: ActionScope) {
        var scope = scope
        scope.timeout = Self.keyboardReturn
        _ = poll(scope, what: "typing") { scene, _ in
            let settled = scene.appAway || self.keyboardArea(in: scene) != nil || Self.keyboardFocus(in: scene) == false
            guard settled else { return .retry(Self.noKeyboard) }
            return .done(.success(ActionResult(element: nil, x: nil, y: nil, ms: 0)))
        }
    }

    func paste(_ request: TypeRequest) throws {
        if !request.text.isEmpty {
            device.setPasteboard(text: request.text)
            try device.pressKey("v", command: true)
        } else if request.clear {
            try device.pressKey(Keys.delete, command: false)
        }
        if request.submit { try device.pressKey(Keys.enter, command: false) }
    }
}
