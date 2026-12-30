import AppKit
import VoiceCore

/// Owned by one utterance, including the interval between its end and the final plan.
@MainActor
final class EarlyOpen {
    let original: NSRunningApplication
    private let rules: EarlyDestinations
    private var prefix: Opening
    private var touched = false
    private var target: (name: String, id: String, url: URL?)?
    private var launch: Task<NSRunningApplication?, Never>?
    private var page: String?
    private let trace: (String) -> Void

    init(_ original: NSRunningApplication, rules: EarlyDestinations, trace: @escaping (String) -> Void) {
        self.original = original
        self.rules = rules
        prefix = Opening(names: Parakeet.apps(), sites: Array(rules.sites.keys))
        self.trace = trace
    }

    private var prefixDeclined = false
    func declinePrefix() { prefixDeclined = true }
    var fast: Bool { !touched && !opened && !prefixDeclined && prefix.possible }
    var opened: Bool { target != nil }
    func userInput(moved: Bool = false) {
        guard !moved else { return }
        if fast { trace("early declined: interrupted") }
        touched = true
    }

    private func ready(_ running: NSRunningApplication) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(8)
        while !running.isActive, !running.isTerminated, !touched, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return running.isActive && !touched && !Task.isCancelled && running.bundleIdentifier == target?.id
    }

    static func installed(_ name: String) -> URL? {
        guard let path = NSWorkspace.shared.fullPath(forApplication: name) else { return nil }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        // The system browser is a symlink into the sealed OS cryptex. Accept
        // only that bundle there, not arbitrary links out of Applications.
        let browser = url.path == "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
            && Bundle(url: url)?.bundleIdentifier == "com.apple.Safari"
        guard url.pathExtension == "app", url.deletingPathExtension().lastPathComponent.lowercased() == name.lowercased(),
              browser || ["/Applications/", "/System/Applications/", NSHomeDirectory() + "/Applications/"].contains(where: url.path.hasPrefix)
        else { return nil }
        return url
    }

    func observe(_ text: String) {
        guard fast else { return }
        guard let name = prefix.observe(text) else {
            trace(prefix.possible ? "early declined: incomplete or unstable prefix" : "early declined: prefix veto")
            return
        }
        open(name, text: text)
    }

    func pause(_ plan: Plan, heard: String, policy: PauseRules, settings: @escaping @MainActor () async -> Bool) {
        guard !touched, !opened, original.isActive,
              let name = plan.pauseName(heard, names: prefix, sites: rules.sites, rules: policy) else { return }
        if let page = plan.settingsPage {
            let id = "com.apple.systempreferences"
            // Only the pinned settings action can resolve an installed pane. Never
            // send the blocked Settings app through the ordinary app opener.
            guard original.bundleIdentifier != id else { return }
            self.page = page
            target = (name, id, nil)
            trace("early opening \(name) on “\(heard)”")
            launch = Task { [weak self] in
                guard let self, !touched, original.isActive, await settings() else { return nil }
                return NSRunningApplication.runningApplications(withBundleIdentifier: id).first
            }
        } else {
            open(name, text: heard, address: plan.firstOpening?.url)
        }
    }

    private func open(_ name: String, text: String, address: String? = nil) {
        guard original.isActive else { trace("early declined: focus changed"); return }
        let workspace = NSWorkspace.shared
        let app: URL
        let site: URL?
        if let address {
            guard let url = URL(string: address), let browser = workspace.urlForApplication(toOpen: url) else { return }
            app = browser
            site = url
        } else if let host = rules.sites[name]?.first, let url = URL(string: "https://" + host),
           text.lowercased().contains("open " + name), let browser = workspace.urlForApplication(toOpen: url) {
            app = browser
            site = url
        } else if let installed = Self.installed(name) {
            app = installed
            site = nil
        } else { trace("early declined: not installed"); return }
        guard let bundle = Bundle(url: app), let id = bundle.bundleIdentifier, id != original.bundleIdentifier,
              rules.allows(name, bundle: id), site == nil || rules.browsers.contains(id.lowercased()),
              rules.allows(app.deletingPathExtension().lastPathComponent, bundle: id) else {
            trace("early declined: same or disallowed destination")
            return
        }
        target = (name, id, site)
        trace("early opening \(name) on “\(text)”")
        launch = Task { [weak self] in
            guard let self else { return nil }
            guard !touched, original.isActive else { trace("early declined: context changed"); return nil }
            let config = NSWorkspace.OpenConfiguration()
            config.promptsUserIfNeeded = false
            do {
                let running: NSRunningApplication
                if let site { running = try await workspace.open([site], withApplicationAt: app, configuration: config) }
                else { running = try await workspace.openApplication(at: app, configuration: config) }
                trace("early launched \(name)")
                return running
            } catch { trace("early launch failed"); return nil }
        }
    }

    /// Only restore focus we took ourselves. Never compete with the user's next action.
    func restore() async {
        guard let running = await launch?.value, await ready(running), !original.isTerminated else { return }
        trace("early disagreed; restoring original app")
        if let url = original.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.promptsUserIfNeeded = false
            config.createsNewApplicationInstance = false
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        } else { original.activate(options: []) }
        for _ in 0..<25 where !original.isActive && !touched && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// A compound command outside the local planner can still agree on its first step.
    func continuing(_ request: String) async -> NSRunningApplication? {
        guard let target, page == nil,
              Opening.agrees(request, with: target.name), let running = await launch?.value,
              await ready(running) else { return nil }
        trace("early agreed: \(target.name), continuing in opened app")
        return running
    }

    func reconcile(_ plan: Plan) async throws -> Plan {
        guard let target, let running = await launch?.value else { return plan }
        let opening = plan.firstOpening
        let matches = page.map { plan.settingsPage == $0 } ??
            ((opening?.url == nil && opening?.app?.lowercased() == target.name) ||
             (opening?.app == nil && opening?.url != nil && opening?.url == target.url?.absoluteString))
        guard matches else {
            await restore()
            return plan
        }
        trace("early agreed: \(target.name)")
        guard await ready(running) else {
            throw Problem("The app opened earlier is no longer in front or you took over.")
        }
        var result = plan
        result.openedPID = running.processIdentifier
        return result
    }
}
