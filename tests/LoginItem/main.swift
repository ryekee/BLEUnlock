import ServiceManagement

@available(macOS 13.0, *)
final class Stub: LoginService {
    var status: SMAppService.Status
    var registerResult: SMAppService.Status = .enabled
    var fail = false
    var registrations = 0
    var removals = 0
    init(_ status: SMAppService.Status) { self.status = status }
    func register() throws {
        registrations += 1
        if fail { throw LoginItem.Failure.statusMismatch }
        status = registerResult
    }
    func unregister() throws {
        removals += 1
        if fail { throw LoginItem.Failure.statusMismatch }
        status = .notRegistered
    }
}

if #available(macOS 13.0, *) {
    let app = Stub(.notRegistered)
    let helper = Stub(.enabled)
    let item = LoginItem(main: app, helper: helper)
    try item.migrate(previouslyEnabled: false)
    precondition(app.registrations == 0 && helper.removals == 0)
    for status in [SMAppService.Status.notRegistered, .requiresApproval, .notFound] {
        helper.status = status
        try item.migrate(previouslyEnabled: true)
        precondition(app.registrations == 0 && helper.removals == 0)
    }
    helper.status = .enabled
    app.status = .requiresApproval
    do { try item.migrate(previouslyEnabled: true); fatalError("approval missing") }
    catch LoginItem.Failure.approvalRequired {}
    precondition(app.registrations == 0 && helper.removals == 0)
    app.status = .notRegistered
    app.fail = true
    do { try item.migrate(previouslyEnabled: true); fatalError("registration should fail") }
    catch LoginItem.Failure.statusMismatch {}
    precondition(helper.removals == 0)
    app.fail = false
    app.registerResult = .requiresApproval
    do { try item.migrate(previouslyEnabled: true); fatalError("approval missing") }
    catch LoginItem.Failure.approvalRequired {}
    precondition(helper.removals == 0)
    app.status = .notRegistered
    app.registerResult = .enabled
    try item.migrate(previouslyEnabled: true)
    precondition(app.status == .enabled && helper.status == .notRegistered)
    let previous = app.registrations
    try item.migrate(previouslyEnabled: true)
    precondition(app.registrations == previous && helper.removals == 1)
    // Removing the main app in System Settings must survive the next launch.
    app.status = .notRegistered
    try item.migrate(previouslyEnabled: true)
    precondition(app.status == .notRegistered && app.registrations == previous)
    try item.setEnabled(true)
    try item.setEnabled(false)
    precondition(app.status == .notRegistered && app.removals == 1)
    app.status = .enabled
    helper.status = .enabled
    helper.fail = true
    do { try item.migrate(previouslyEnabled: true); fatalError("cleanup should fail") }
    catch LoginItem.Failure.statusMismatch {}
    precondition(app.status == .enabled)
    helper.fail = false
    try item.migrate(previouslyEnabled: true)
    precondition(app.status == .enabled && helper.status == .notRegistered)
    print("Login item migration, opt-out, approval, cleanup and toggle checks passed")
}
