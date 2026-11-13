import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

extension RunnerEngineTests {
    @Test func aTapOrWaitWithNeitherAnAppNorSystemIsABadRequest() {
        let (engine, device) = make()
        for target in [TargetSpec.label("Settings"), .point(x: 1, y: 2)] {
            let request = TargetRequest(bundleId: nil, system: false, target: target, role: nil, index: nil, timeout: 1,
                                        gone: false)
            guard case .failure(let tap) = engine.tap(request) else { Issue.record("tapped \(target)"); continue }
            #expect(tap.code == RunnerFailure.Code.badRequest
                    && tap.message == "the request names no app and is not for the system")
        }
        let request = TargetRequest(bundleId: nil, system: false, target: .label("Settings"), role: nil, index: nil,
                                    timeout: 1, gone: false)
        guard case .failure(let wait) = engine.wait(request) else { Issue.record("met"); return }
        #expect(wait.code == RunnerFailure.Code.badRequest && device.taps.isEmpty && device.pauses == 0)
    }

    @Test func requestsSentThroughHandleRoundTrip() throws {
        let (engine, device) = make(FakeDevice(app: Self.appWithoutKeyboard, system: Self.home))
        func send(_ path: String, _ target: TargetSpec, gone: Bool = false) throws -> Data {
            let body = try JSONEncoder().encode(request(target, timeout: 0.2, gone: gone))
            return engine.handle(path: path, body: body)
        }
        for target in [TargetSpec.id("signIn"), .label("Sign In"), .labelContains("sign")] {
            let reply = try JSONDecoder().decode(RunnerReply<ActionResult>.self, from: send("/tap", target))
            #expect(reply.ok && reply.result?.x == 201 && reply.result?.y == 725)
        }
        let point = try JSONDecoder().decode(RunnerReply<ActionResult>.self, from: send("/tap", .point(x: 5, y: 6)))
        #expect(point.ok && point.result?.x == 5 && device.taps.count == 4)
        let treeBody = Data(#"{"bundleId":"b","system":false,"all":false}"#.utf8)
        _ = try JSONDecoder().decode(RunnerReply<TreeResult>.self, from: engine.handle(path: "/tree", body: treeBody))
        let ref = try JSONDecoder().decode(RunnerReply<ActionResult>.self, from: send("/tap", .ref("e1")))
        #expect(ref.ok)
        let waited = try JSONDecoder().decode(RunnerReply<ActionResult>.self, from: send("/wait", .id("signIn")))
        #expect(waited.ok && waited.result?.element?.identifier == "signIn")
        let missing = try JSONDecoder().decode(RunnerReply<ActionResult>.self, from: send("/wait", .id("nope")))
        #expect(!missing.ok && missing.failure?.code == RunnerFailure.Code.waitTimeout && missing.result == nil)
        let notPoint = try JSONDecoder().decode(RunnerReply<ActionResult>.self, from: send("/wait", .point(x: 1, y: 1)))
        #expect(notPoint.failure?.code == RunnerFailure.Code.badRequest)
    }

    @Test func theEncodeFallbackIsAValidFailureEnvelope() throws {
        let reply = try JSONDecoder().decode(RunnerReply<TreeResult>.self, from: Data(RunnerEngine.encodeFallback.utf8))
        #expect(!reply.ok && reply.failure?.code == RunnerFailure.Code.internal
                && reply.failure?.message.isEmpty == false)
    }

    @Test func anyRequestGetsAReplyAndNeverThrows() throws {
        let (engine, device) = make()
        func reply(_ path: String, _ body: String) throws -> [String: Any] {
            let data = engine.handle(path: path, body: Data(body.utf8))
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        #expect(try reply("/nope", "{}")["ok"] as? Bool == false)
        #expect(try reply("/tap", "not json")["ok"] as? Bool == false)
        #expect(try reply("/tap", "{}")["ok"] as? Bool == false)
        device.failSnapshots = true
        let failed = try reply("/tree", #"{"bundleId":"b","system":false,"all":false}"#)
        #expect(failed["ok"] as? Bool == false)
        #expect((failed["failure"] as? [String: Any])?["code"] as? String == RunnerFailure.Code.internal)
        device.failSnapshots = false
        let succeeded = try reply("/tree", #"{"bundleId":"b","system":false,"all":false}"#)
        #expect(succeeded["ok"] as? Bool == true
                && (succeeded["result"] as? [String: Any])?["state"] as? String == "foreground")
        let health = try reply("/health", "")
        #expect((health["result"] as? [String: Any])?["protocolVersion"] as? Int == RunnerProtocol.version)
    }
}
