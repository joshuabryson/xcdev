import Foundation

/// Actions on the device itself: hardware buttons, rotation, and the pasteboard.
extension RunnerEngine {
    func unknownName(_ request: DeviceRequest, _ kind: String, _ names: [String]) -> RunnerFailure {
        RunnerFailure(code: RunnerFailure.Code.badRequest,
                      message: "'\(request.name)' is not \(kind); use one of: \(names.joined(separator: ", "))")
    }

    public func button(_ request: DeviceRequest) -> Result<ActionResult, RunnerFailure> {
        if let refusal = refusal(request.scope) { return .failure(refusal) }
        guard let button = HardwareButton(rawValue: request.name) else {
            return .failure(unknownName(request, "a button", HardwareButton.allCases.map(\.rawValue)))
        }
        // A button the device lacks ends the action here: nothing was pressed, so no tree is read afterwards.
        return direct(request.scope, what: "button press") {
            guard try self.device.pressButton(button) else {
                throw RunnerFailure(code: RunnerFailure.Code.unsupported,
                                    message: "this device has no \(button.rawValue) button")
            }
            if button == .home { self.waitForAppToLeave(request.scope) }
            return ActionResult(element: nil, x: nil, y: nil, ms: 0)
        }
    }

    /// Home sends the app in front to the background a moment after the press returns (seen: still in front
    /// 0.3 s later, and over 2 s later on GitHub's busy runner). Waits up to ten seconds for that, so a tree read
    /// next shows where the device ended up. A look can take its whole deadline while the app leaves (seen on a busy
    /// Mac), so the ten seconds are counted on the clock as well as in polls; a device that stopped answering is not
    /// waited for.
    func waitForAppToLeave(_ scope: ActionScope) {
        guard !scope.system, let bundleId = scope.bundleId else { return }
        let end = device.now() + 10
        var polls = Int((10 / Self.pollInterval).rounded())
        while device.appState(bundleId) == .foreground, !device.connectionLost, polls > 0, device.now() < end {
            device.pause(Self.pollInterval)
            polls -= 1
        }
    }

    public func rotate(_ request: DeviceRequest) -> Result<ActionResult, RunnerFailure> {
        if let refusal = refusal(request.scope) { return .failure(refusal) }
        guard let orientation = DeviceOrientation(rawValue: request.name) else {
            return .failure(unknownName(request, "an orientation", DeviceOrientation.allCases.map(\.rawValue)))
        }
        return direct(request.scope, what: "rotation") {
            try self.device.rotate(to: orientation)
            return ActionResult(element: nil, x: nil, y: nil, ms: 0)
        }
    }

    public func pasteboard(_ request: PasteboardRequest) -> Result<PasteboardResult, RunnerFailure> {
        guard device.setPasteboard(image: request.image) else {
            return .failure(RunnerFailure(code: RunnerFailure.Code.badRequest, message: PasteboardRequest.notAnImage))
        }
        return .success(PasteboardResult(hasImages: true))
    }
}
