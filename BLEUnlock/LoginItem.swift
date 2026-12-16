import Foundation
import ServiceManagement
import os.log

@available(macOS 13.0, *)
protocol LoginService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

@available(macOS 13.0, *)
extension SMAppService: LoginService {}

@available(macOS 13.0, *)
struct LoginItem {
    let main: LoginService
    let helper: LoginService

    static var current: LoginItem {
        LoginItem(main: SMAppService.mainApp,
                  helper: SMAppService.loginItem(identifier: Bundle.main.bundleIdentifier! + ".Launcher"))
    }

    enum Failure: Error { case approvalRequired, statusMismatch }

    // A saved preference by itself is not consent to undo a change in System Settings.
    func migrate(previouslyEnabled: Bool) throws {
        guard previouslyEnabled, helper.status == .enabled else { return }
        try setEnabled(true)
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if main.status == .requiresApproval { throw Failure.approvalRequired }
            if main.status != .enabled { try main.register() }
            if main.status == .requiresApproval { throw Failure.approvalRequired }
            guard main.status == .enabled else { throw Failure.statusMismatch }
        } else if main.status == .enabled {
            try main.unregister()
        }

        // Retire the old launchd job only after its replacement is eligible to run.
        if helper.status == .enabled { try helper.unregister() }
        guard (main.status == .enabled) == enabled, helper.status != .enabled else {
            throw Failure.statusMismatch
        }
    }
}

enum LaunchAtLogin {
    static let preference = "launchAtLogin"
    private static let log = Logger(subsystem: "jp.sone.BLEUnlock", category: "LoginItem")

    static var enabled: Bool {
        if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }
        return UserDefaults.standard.bool(forKey: preference)
    }

    static func migrateIfNeeded() {
        guard #available(macOS 13.0, *),
              FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
                .contains(where: { $0.standardizedFileURL.path == Bundle.main.bundleURL.deletingLastPathComponent().standardizedFileURL.path })
        else { return }

        let item = LoginItem.current
        do {
            try item.migrate(previouslyEnabled: UserDefaults.standard.bool(forKey: preference))
        } catch {
            log.error("Legacy migration failed: \(error.localizedDescription, privacy: .public)")
        }
        log.notice("Login status main=\(item.main.status.rawValue, privacy: .public) helper=\(item.helper.status.rawValue, privacy: .public)")
    }

    static func setEnabled(_ value: Bool) throws {
        if #available(macOS 13.0, *) {
            try LoginItem.current.setEnabled(value)
        } else {
            let id = Bundle.main.bundleIdentifier! + ".Launcher"
            guard SMLoginItemSetEnabled(id as CFString, value) else {
                throw CocoaError(.executableLoad)
            }
        }
        UserDefaults.standard.set(value, forKey: preference)
    }
}
