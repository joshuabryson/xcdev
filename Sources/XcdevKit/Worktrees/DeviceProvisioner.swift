public struct DeviceProvisioner: Sendable {
    public let runner: any ProcessRunning
    public let globalPaths: GlobalPaths
    public let discovery: XcodeDiscovery
    public let sdks: SDKStore
    /// Begins the idle session of each clone this provisioner boots. Nil leases nothing.
    public let sessions: IdleSessions?
    /// The device set's folder, where a clone's settings are written before xcd boots it.
    public let devicesDirectory: String

    public init(runner: any ProcessRunning, globalPaths: GlobalPaths, discovery: XcodeDiscovery? = nil,
                sessions: IdleSessions? = nil, devicesDirectory: String = SimctlClient.defaultDevicesDirectory) {
        self.runner = runner
        self.globalPaths = globalPaths
        self.discovery = discovery ?? XcodeDiscovery(runner: runner)
        self.sdks = SDKStore(runner: runner, cacheDirectory: globalPaths.cacheDirectory)
        self.sessions = sessions
        self.devicesDirectory = devicesDirectory
    }

    /// `--device` value, else `defaultDevice`, else the only device a simulator or the Mac runs: a phone is used only
    /// when it is named. Unless `allowsPhone`, a phone is refused, and the names a `next:` line offers leave it out.
    public func deviceName(_ requested: String?, config: XcdevConfig, allowsPhone: Bool = false) throws -> String {
        let names = (allowsPhone ? config.allDevices : config.devicesOnThisMac).keys.sorted()
        let onThisMac = config.devicesOnThisMac.keys.sorted()
        let name: String
        if let requested {
            guard config.allDevices[requested] != nil else {
                throw XcdError(.deviceUnknown, "no device named '\(requested)' in .xcdev.yml",
                               next: names.isEmpty ? "add a device under `devices:` in .xcdev.yml"
                                                   : "use one of: \(names.joined(separator: ", "))")
            }
            name = requested
        } else if let preferred = config.defaultDevice {
            name = preferred
        } else if onThisMac.count == 1 {
            name = onThisMac[0]
        } else {
            throw XcdError(.usage, "no --device given and no defaultDevice in .xcdev.yml",
                           next: names.isEmpty ? "add a device under `devices:` in .xcdev.yml"
                                               : "pass --device <\(names.joined(separator: "|"))> or set defaultDevice")
        }
        if !allowsPhone, config.allDevices[name]?.isPhone == true { throw DeviceResolver.phoneRefused(name) }
        return name
    }

    /// Resolves the configured Xcode and pins it in worktree.json. Once per command the pin is checked against
    /// `xcode:` and resolved again if it no longer stands for it (`XcodeDiscovery.staleness`): the Xcode at its path
    /// was updated in place, or, with no `xcode:`, xcode-select points to another Xcode.
    public func ensureXcode(_ ctx: inout WorktreeContext) async throws -> XcodeInstall {
        if let override = ctx.xcodeOverride { return override }
        if let pinned = ctx.state.xcode {
            if ctx.xcodePinChecked { return pinned }
            if await discovery.staleness(of: pinned, spec: ctx.config.xcode) == nil {
                ctx.xcodePinChecked = true
                return pinned
            }
        }
        let xcode = try await discovery.resolve(spec: ctx.config.xcode)
        ctx.state.xcode = xcode
        ctx.xcodePinChecked = true
        try WorktreeStateStore.save(ctx.state, ctx.paths)
        return xcode
    }

    public func simctl(for ctx: WorktreeContext) -> SimctlClient {
        SimctlClient(runner: runner, developerDir: ctx.xcode?.developerDir, devicesDirectory: devicesDirectory)
    }

    /// The simulator device `name`, or `device_unknown`, or `platform_unsupported` for a phone or a Mac. Every clone
    /// and boot comes through here, so no command can treat a phone as a simulator.
    private func simulatorSpec(_ name: String, config: XcdevConfig) throws -> DeviceSpec {
        guard let spec = config.allDevices[name] else {
            _ = try deviceName(name, config: config)      // throws device_unknown with suggestions
            throw XcdError(.deviceUnknown, "no device named '\(name)'")
        }
        guard !spec.isPhone else {
            throw DeviceResolver.phoneRefused(name)
        }
        guard !spec.isMac else {
            throw DeviceResolver.macHasNoSimulator(name)
        }
        return spec
    }

    /// This worktree's clone for `name`, cloning (and pairing) it on first use or if it was deleted.
    public func ensure(_ name: String, in ctx: inout WorktreeContext) async throws -> ProvisionedDevice {
        try await provision(name, in: &ctx).device
    }

    /// `ensure`, and whether the clone was shut down when the catalog was read; a clone just made always is.
    func provision(_ name: String,
                   in ctx: inout WorktreeContext) async throws -> (device: ProvisionedDevice, shutDown: Bool) {
        let spec = try simulatorSpec(name, config: ctx.config)
        let xcode = try await ensureXcode(&ctx)
        let simctl = simctl(for: ctx)
        let catalog = try await simctl.catalog()
        let compatibility = RuntimeCompatibility(xcode: xcode, sdks: try await sdks.sdks(for: xcode))
        if let existing = ctx.state.devices[name], let found = catalog.device(udid: existing.udid), found.isAvailable {
            if let runtime = catalog.runtimes.first(where: { $0.identifier == existing.runtimeIdentifier }) {
                let deviceType = catalog.deviceTypes.first { $0.identifier == existing.deviceTypeIdentifier }
                try compatibility.check(runtime, device: name, installed: catalog.runtimes, deviceType: deviceType)
            }
            return (try await pairIfNeeded(name, spec: spec, in: &ctx), found.state == "Shutdown")
        }

        var effective = spec
        if let pinned = ctx.state.devices[name] { effective.runtime = pinned.runtimeIdentifier }
        let resolved = try DeviceResolver.resolve(name: name, spec: effective, catalog: catalog,
                                                  compatibility: compatibility)
        try await clone(resolved, as: name, simctl: simctl, in: &ctx)

        return (try await pairIfNeeded(name, spec: spec, in: &ctx), true)
    }

    /// Clones the template for `resolved` as this worktree's `name`, and records the clone in worktree.json.
    private func clone(_ resolved: ResolvedDevice, as name: String, simctl: SimctlClient,
                       in ctx: inout WorktreeContext) async throws {
        let template = try await TemplateStore(simctl: simctl, locksDirectory: globalPaths.locksDirectory)
            .ensureTemplate(for: resolved)
        let cloneName = SimNaming.clone(project: ctx.state.project, worktree: ctx.state.name, device: name)
        // Never delete by name: another project with the same basename shares it. Orphans are for `xcd doctor`.
        let udid = try await simctl.clone(udid: template, name: cloneName)
        let device = ProvisionedDevice(udid: udid, deviceType: resolved.deviceType.name,
                                       deviceTypeIdentifier: resolved.deviceType.identifier,
                                       runtime: resolved.runtime.name, runtimeIdentifier: resolved.runtime.identifier)
        ctx.state.devices[name] = device
        try WorktreeStateStore.save(ctx.state, ctx.paths)
    }

    /// Pairs a watch with its phone until the pairing is recorded, and again if the phone was re-cloned.
    private func pairIfNeeded(_ name: String, spec: DeviceSpec,
                              in ctx: inout WorktreeContext) async throws -> ProvisionedDevice {
        guard let partner = spec.pairWith, let device = ctx.state.devices[name] else {
            return try requireDevice(name, in: ctx)
        }
        let phone = try await ensure(partner, in: &ctx)
        if device.pairedWith != phone.udid {
            try await simctl(for: ctx).pair(watch: device.udid, phone: phone.udid)
            ctx.state.devices[name]?.pairedWith = phone.udid
            try WorktreeStateStore.save(ctx.state, ctx.paths)
        }
        return try requireDevice(name, in: ctx)
    }

    private func requireDevice(_ name: String, in ctx: WorktreeContext) throws -> ProvisionedDevice {
        guard let device = ctx.state.devices[name] else {
            throw XcdError(.internalError, "device '\(name)' was not recorded after provisioning")
        }
        return device
    }

    public func boot(_ name: String,
                     in ctx: inout WorktreeContext) async throws -> (device: ProvisionedDevice, retries: Int) {
        let (device, shutDown) = try await provision(name, in: &ctx)
        let retries = try await bootClone(device, shutDown: shutDown, in: ctx)
        await leased(name, device, in: ctx)
        return (device, retries)
    }

    /// Boots one of this worktree's clones as `provision` found it. One that is shut down first has its typing
    /// corrections turned off (R15), so `ui type` enters exactly its text; a booted one reads its settings at its next
    /// boot. A failed write never stops the boot; it becomes a note, since the clone then types with corrections.
    func bootClone(_ device: ProvisionedDevice, shutDown: Bool, in ctx: WorktreeContext) async throws -> Int {
        let simctl = simctl(for: ctx)
        if shutDown {
            do {
                try await simctl.turnOffTypingCorrections(udid: device.udid)
            } catch {
                Notes.current?.add(Self.typingCorrectionsLeftOn(error))
            }
        }
        return try await simctl.boot(udid: device.udid)
    }

    /// The note for a clone whose typing corrections could not be turned off.
    static func typingCorrectionsLeftOn(_ error: any Error) -> String {
        "typing corrections left on: \((error as? XcdError)?.message ?? "\(error)"); "
            + "`ui type` text may be autocorrected or capitalized on this clone"
    }

    /// After a boot, or before `xcd test`'s xcodebuild boots the clone: begins or keeps the clone's idle session. A
    /// watchdog that could not start becomes a note, never a failure; this command's `--idle`, when given, is noted
    /// too.
    public func leased(_ name: String, _ device: ProvisionedDevice, in ctx: WorktreeContext) async {
        guard let sessions else { return }
        if let note = await sessions.began(name, device, in: ctx, simctl: simctl(for: ctx)) { Notes.current?.add(note) }
        if let idle = ctx.idleOverride { Notes.current?.add("idle \(IdleThreshold.text(idle))") }
    }
}
