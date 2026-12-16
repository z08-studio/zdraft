import Combine
import Sparkle
import ZDraftCore

@MainActor
final class ApplicationUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    struct PreparedUpdate {
        let version: String
        fileprivate let install: () -> Void
        var deferred = false
    }

    private var controller: SPUStandardUpdaterController?
    @Published private(set) var prepared: PreparedUpdate?
    @Published private(set) var canCheck = false
    @Published private(set) var automaticChecks = false
    @Published private(set) var automaticDownloads = false
    @Published private(set) var restarting = false

    static func supportsInstallation(in environment: ApplicationEnvironment) -> Bool {
        environment.buildChannel == .production
            && environment.bundleIdentifier == "com.bearwang.zdraft.app"
    }

    var isEnabled: Bool { controller != nil }
    var canPerformAction: Bool { !restarting && (prepared != nil || canCheck) }
    var actionTitle: String { prepared == nil ? "Check for Updates…" : "Restart to Update" }

    func start() {
        guard controller == nil, Self.supportsInstallation(in: .current) else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
        )
        self.controller = controller
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticChecks)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticDownloads)
        controller.startUpdater()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = enabled
    }

    func performAction() {
        guard canPerformAction else { return }
        if let prepared {
            restarting = true
            prepared.install()
        } else {
            controller?.checkForUpdates(nil)
        }
    }

    func deferRestart() {
        prepared?.deferred = true
    }

    func terminationCancelled() {
        restarting = false
    }

    // Sparkle has verified and staged the update. Holding the handler keeps the
    // current cycle alive, including installation on normal quit after Later.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        prepare(version: item.displayVersionString, install: install)
        return true
    }

    func prepare(version: String, install: @escaping () -> Void) {
        prepared = PreparedUpdate(version: version, install: install)
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        // The standard UI can also request a restart after a manual check.
        restarting = true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        prepared = nil
        restarting = false
    }
}
