import ArgumentParser
import XcdevKit

extension SimCommand {
    struct Fold: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Open, half-open, or close a foldable's hinge, or report its posture. "
                + "Only a foldable (iPhone Duo) has a hinge.",
            discussion: """
            Without an argument, prints the posture, the angle, the active display, and the orientation. `closed`, \
            `half`, and `open` set the hinge to 0°, 90°, and 180°; --angle sets any angle from 0° to 180°. The hinge \
            goes through idb's companion, like `xcd ui`, and the command waits up to 5 s for the simulator to report \
            an angle within 5° of the one asked for, and the display that angle lights. Another angle is reported \
            `unverified`, with the angle the simulator shows. 0°, 90°, and 180° verify on both runtimes; on iOS 27.2 \
            other angles rest about 5 % of the travel short and can report `unverified`. Nothing is brought to the \
            foreground. Rotate a foldable with `xcd ui rotate`.
            """)
        @Argument(help: "closed, half, or open (default: report the posture).",
                  completion: .list(Posture.allCases.map(\.rawValue))) var posture: String?
        @Option(help: ArgumentHelp("The hinge angle in degrees, 0 (closed) to 180 (open flat), "
                                       + "instead of a posture word. It is verified when the simulator reports an "
                                       + "angle within 5° of it, and reported unverified with the angle the "
                                       + "simulator shows otherwise. 0°, 90°, and 180° verify on both runtimes; on "
                                       + "iOS 27.2 other angles rest about 5 % of the travel short and can report "
                                       + "`unverified`."))
        var angle: Double?
        @Option(help: "Accepted for scripts that pass it: direct, the only route, which goes through idb's companion.",
                completion: .list(PostureRouteID.allCases.map(\.rawValue))) var route: String?
        @OptionGroup var target: DeviceOption
        @OptionGroup var options: GlobalOptions

        func run() async throws {
            try await Emit.run("sim fold", options) { services in
                let fold = try FoldOptions.parse(posture: posture, angle: angle, route: route, device: target.device)
                var ctx = try await services.open(worktree: options.worktree)
                await Recording.stopOverdue(services, ctx)
                return try await services.ui.fold(fold, in: &ctx)
            }
        }
    }
}
