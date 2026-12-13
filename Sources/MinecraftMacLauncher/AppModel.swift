import SwiftUI
import AppKit
import LauncherCore

@MainActor
final class AppModel: ObservableObject {
    @Published var testedUpdate: TestedReleaseUpdate?
    private var offeredTestedUpdates: Set<String> = []
    @Published var database = LibraryDatabase()
    @Published var crossOver = CrossOver.detect()
    @Published var progress: OperationProgress?
    @Published var error: LauncherError?
    @Published var runningGames: Set<GameDefinition> = []
    @Published var quittingGame: GameDefinition?
    private var requestedQuit: GameDefinition?
    @Published var running = false
    @Published var busy = false
    @Published var message = ""
    @Published var staging: [String] = []
    @Published var developerMode = UserDefaults.standard.bool(forKey: "developerMode") {
        didSet { UserDefaults.standard.set(developerMode, forKey: "developerMode") }
    }
    @Published var discordEnabled = UserDefaults.standard.bool(forKey: DiscordPresence.enabledKey) {
        didSet { UserDefaults.standard.set(discordEnabled, forKey: DiscordPresence.enabledKey); updateDiscordPresence() }
    }
    private var discordTask: Task<Void, Never>?
    private var gameLaunchID: UUID?
    private var gameSession: (game: GameDefinition, started: Date)?
    @Published var selectedBottle = ""
    @Published var selectedGame: GameDefinition = .dungeons2
    @Published private(set) var microsoftSession: AccountStatus?
    @Published private(set) var microsoftAccountError: String?
    @Published var versionChecks: [GameDefinition: AccountStatus] = [:]
    @Published var versionCheckedAt: [GameDefinition: Date] = [:]
    typealias AccountRequest = (NativeAccount.Command, GameDefinition) async throws -> AccountStatus
    private let requestAccount: AccountRequest
    let processes = GameProcess()
    var store: LibraryStore?
    var diagnostics: Diagnostics?
    var current: Installation? { database.current(for: selectedGame) }
    func current(for game: GameDefinition) -> Installation? { database.current(for: game) }
    var bottles: [String] { crossOver?.bottles() ?? [] }
    /// Supports previews and hosted UI checks without opening the user's library.
    init(store: LibraryStore?, diagnostics: Diagnostics?, requestAccount: @escaping AccountRequest = NativeAccount().request(_:game:)) {
        self.store = store
        self.diagnostics = diagnostics
        self.requestAccount = requestAccount
    }
    init() {
        requestAccount = NativeAccount().request(_:game:)
        do {
            store = try LibraryStore(); diagnostics = Diagnostics(root: LibraryStore.defaultRoot)
        } catch { self.error = error as? LauncherError ?? LauncherError("STARTUP_FAILED", "Launcher storage is unavailable.") }
        selectedBottle = bottles.contains("Dungeons2Xbox") ? "Dungeons2Xbox" : (bottles.first ?? "")
    }
    func load() async {
        await refresh()
        await restoreMicrosoftSession()
        guard !database.installations.contains(where: { $0.gameId == "dungeons2" }), let store else { return }
        let legacy = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Games/MinecraftDungeons2-FullyDecrypted")
        if FileManager.default.fileExists(atPath: legacy.appendingPathComponent("MicrosoftGame.config").path), !selectedBottle.isEmpty {
            await perform {
                _ = try await store.registerExternal(legacy, bottle: self.selectedBottle, progress: self.progressHandler())
                self.message = "Existing installation registered. Original files remain in their location."
            }
        }
    }
    func refresh() async {
        if let store { database = await store.snapshot(); staging = await store.staleStaging() }
        crossOver = CrossOver.detect(); running = CrossOver.gameRunning()
        runningGames = GameTermination.runningGames(installations: database.installations, crossOver: crossOver)
        offerTestedUpdate()
    }
    func offerTestedUpdate() {
        guard !busy, !running, error == nil, testedUpdate == nil,
              let update = TestedReleaseUpdate(game: selectedGame, installations: database.installations, selected: current),
              !offeredTestedUpdates.contains(update.id) else { return }
        offeredTestedUpdates.insert(update.id)
        testedUpdate = update
    }
    func acceptTestedUpdate(_ update: TestedReleaseUpdate) async {
        testedUpdate = nil
        if let id = update.installedID, let install = database.installations.first(where: { $0.id == id }) {
            await select(install)
        } else {
            await installAndPlay(game: update.game, launch: false)
        }
    }
    func progressHandler() -> @Sendable (OperationProgress) -> Void {
        { [weak self] update in Task { @MainActor in if let self, self.busy { self.progress = update } } }
    }
    func perform(_ operation: @MainActor () async throws -> Void) async {
        guard !busy, !running else { return }
        busy = true; error = nil; message = ""; defer { busy = false; progress = nil }
        do { try await operation() } catch {
            self.error = error as? LauncherError ?? LauncherError("OPERATION_FAILED", "The operation could not finish safely.", recovery: "Your original installation is preserved. Review Diagnostics and retry.")
            try? await diagnostics?.record(.operationFailed)
        }
        await refresh()
    }
    func chooseInstallation() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.message = "Select the folder containing MicrosoftGame.config."
        guard panel.runModal() == .OK, let path = panel.url, let store else { return }
        Task { await perform { _ = try await store.registerExternal(path, bottle: self.selectedBottle, progress: self.progressHandler()) } }
    }
    func play(game: GameDefinition? = nil) async {
        let game = game ?? selectedGame
        let current = database.current(for: game)
        crossOver = CrossOver.detect()
        guard let current, let store, let crossOver, !running, !busy else { return }
        error = nil
        await perform {
            if current.isOfficialManaged {
                try await self.authorizeGame(game)
                let profile = try CompatibilityProfile.forInstallation(current)
                if profile.hashes.contains(where: { current.hashes[$0.key] != $0.value }) {
                    // A launcher update supplies a new verified runtime; repair only owned files.
                    try await store.repairManaged(current.id, progress: self.progressHandler())
                } else { _ = try await store.reverify(current.id, progress: self.progressHandler()) }
            } else { _ = try await store.reverify(current.id, progress: self.progressHandler()) }
            try await self.diagnostics?.record(.installationVerified)
        }
        guard error == nil, database.installations.first(where: { $0.id == current.id })?.state == .ready else { return }
        requestedQuit = nil
        running = true; runningGames.insert(game)
        let launchID = UUID()
        gameLaunchID = launchID
        defer {
            gameLaunchID = nil
            gameSession = nil
            updateDiscordPresence()
            running = CrossOver.gameRunning()
            runningGames = GameTermination.runningGames(installations: database.installations, crossOver: crossOver)
        offerTestedUpdate()
            if requestedQuit == game { requestedQuit = nil }
        }
        do {
            try await diagnostics?.record(.launchStarted)
            let exit = try await processes.launch(current, crossOver: crossOver) { [weak self] in
                let started = Date()
                Task { @MainActor [weak self] in
                    guard let self, self.gameLaunchID == launchID else { return }
                    self.gameSession = (game, started)
                    self.updateDiscordPresence()
                }
            }
            try await diagnostics?.record(.launchExited, exitCode: exit)
            message = requestedQuit == game ? "Game stopped." : "CrossOver launch process exited with status \(exit)."
            if exit != 0 && requestedQuit != game { error = LauncherError("GAME_EXITED", "The CrossOver launch process exited with status \(exit).", recovery: "Review Diagnostics and check the game in CrossOver.") }
        } catch { self.error = error as? LauncherError ?? LauncherError("LAUNCH_FAILED", "The game could not start.") }
    }

    private func updateDiscordPresence() {
        let previous = discordTask
        previous?.cancel()
        guard discordEnabled, let gameSession else { return }
        let presence = DiscordPresence(game: gameSession.game, started: gameSession.started)
        discordTask = Task.detached(priority: .utility) {
            await previous?.value
            await presence.run()
        }
    }
    func quitGame(_ game: GameDefinition) async {
        guard quittingGame == nil, let crossOver else { return }
        quittingGame = game; requestedQuit = game
        defer { quittingGame = nil }
        let installations = database.installations
        do {
            try await Task.detached {
                try GameTermination.forceQuit(game: game, installations: installations, crossOver: crossOver)
            }.value
            // Allow Wine's child exit and the launcher's account-service cleanup to finish.
            for _ in 0..<20 {
                await refresh()
                if !runningGames.contains(game) { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if runningGames.contains(game) {
                error = LauncherError("GAME_QUIT_INCOMPLETE", "The game is still exiting.", recovery: "Refresh and retry if it remains unresponsive.")
            } else { message = "Game stopped." }
        } catch {
            requestedQuit = nil
            self.error = error as? LauncherError ?? LauncherError("GAME_QUIT_FAILED", "The game could not be stopped.")
            await refresh()
        }
    }

    func installAndPlay(game: GameDefinition? = nil, launch: Bool = true, untestedVersion: String? = nil, selectForPlay: Bool = true) async {
        let game = game ?? selectedGame
        crossOver = CrossOver.detect()
        guard let store, !busy, !running else { return }
        error = nil
        await perform {
            if self.crossOver == nil { throw LauncherError("CROSSOVER_MISSING", "Install and license CrossOver first. Open Settings for the official download.") }
            self.progress = .init("Checking Microsoft sign-in")
            if untestedVersion != nil {
                try await self.fetchAvailableVersion(for: game)
            } else {
                try await self.requireMicrosoftSession()
            }
            // The native installer authorizes the exact package before downloading.
            // A tested download must not depend on a successful latest-package lookup.
            let version = untestedVersion ?? game.baseline
            try game.validateInstallVersion(version, allowUntested: untestedVersion != nil)
            if let untestedVersion, self.versionChecks[game]?.availableVersion != untestedVersion {
                throw LauncherError("PACKAGE_VERSION_CHANGED", "The available version changed. Check for updates again.")
            }
            _ = try await store.install(game: game, version: version, experimental: untestedVersion != nil, selectForPlay: selectForPlay, progress: self.progressHandler())
            self.message = untestedVersion != nil ? "Untested version installed in a separate environment. Choose it under Installed when you want to try it." : selectForPlay ? "Latest tested version installed and selected for Play." : "Tested version installed. Choose Select for Play under Installed when you are ready."
        }
        if error == nil && launch && selectForPlay && untestedVersion == nil { await play(game: game) }
    }
    func checkUpdates(game requestedGame: GameDefinition? = nil) async {
        let game = requestedGame ?? selectedGame
        guard !busy, !running else { return }
        await perform {
            self.progress = .init("Checking for game updates")
            try await self.fetchAvailableVersion(for: game)
            if let available = self.versionChecks[game]?.availableVersion {
                self.message = "Microsoft version information refreshed: \(available)."
            }
        }
    }
    func versionAvailability(for game: GameDefinition) -> VersionAvailability {
        VersionAvailability(game: game, availableVersion: versionChecks[game]?.availableVersion,
                            revision: versionChecks[game]?.availableRevision, installations: database.installations,
                            selected: current(for: game))
    }
    func clone(_ install: Installation) async {
        guard let store else { return }
        await perform {
            _ = try await store.clone(install.id, progress: self.progressHandler())
            self.message = "Managed snapshot created. Select it in Versions to use it."
            try await self.diagnostics?.record(.snapshotCreated)
        }
    }
    func verify(_ install: Installation) async {
        guard let store else { return }
        await perform { _ = try await store.reverify(install.id, progress: self.progressHandler()); self.message = "File and CrossOver readiness checks passed." }
    }
    func repair(_ install: Installation) async {
        let game = install.game
        guard let store else { return }
        if install.isOfficialManaged {
            await perform {
                try await self.authorizeGame(game)
                try await store.repairManaged(install.id, progress: self.progressHandler())
                self.message = "Compatibility repaired and verified. Game data and saved games are preserved."
            }
            return
        }
        guard let reference = database.installations.first(where: { $0.id != install.id && $0.gameId == install.gameId && $0.state == .ready }) else {
            error = LauncherError("REPAIR_SOURCE_REQUIRED", "Register a separate verified installation to repair this snapshot."); return
        }
        await perform { try await store.repairCompatibility(install.id, referenceID: reference.id, progress: self.progressHandler()); self.message = "Compatibility files verified and repaired." }
    }
    func select(_ install: Installation) async {
        guard let store else { return }; await perform { try await store.select(install.id) }
    }
    func remove(_ install: Installation, removeEnvironment: Bool = false) async {
        guard let store else { return }
        await perform { try await store.remove(install.id, removeEnvironment: removeEnvironment); try await self.diagnostics?.record(.versionRemoved) }
    }
    func changeMicrosoftSession(signIn: Bool) async {
        guard !busy, !running else { return }
        await perform {
            self.progress = .init(signIn ? "Waiting for Microsoft sign-in" : "Signing out")
            self.microsoftAccountError = nil
            do {
                self.microsoftSession = try await self.requestAccount(signIn ? .login : .logout, .dungeons2)
                self.versionChecks.removeAll()
                self.versionCheckedAt.removeAll()
            } catch let accountError as LauncherError where accountError.code == "LOGIN_CANCELLED" {
                return
            } catch {
                await self.restoreMicrosoftSession()
                self.microsoftAccountError = error.localizedDescription
            }
        }
    }

    func restoreMicrosoftSession() async {
        do {
            _ = try await readMicrosoftSession()
            microsoftAccountError = nil
        } catch {
            microsoftAccountError = error.localizedDescription
        }
    }

    private func readMicrosoftSession() async throws -> Bool {
        let persisted = try await requestAccount(.status, .dungeons2)
        if persisted.signedIn != microsoftSession?.signedIn || !persisted.signedIn {
            microsoftSession = persisted
            if !persisted.signedIn {
                versionChecks.removeAll()
                versionCheckedAt.removeAll()
            }
        }
        return persisted.signedIn
    }

    private func requireMicrosoftSession() async throws {
        guard try await readMicrosoftSession() else {
            throw LauncherError("SIGN_IN_REQUIRED", "Sign in under Settings → Microsoft Account.")
        }
    }

    private func authorizeGame(_ game: GameDefinition) async throws {
        try await requireMicrosoftSession()
        let authorization = try await requestAccount(.authorize, game)
        guard authorization.entitlement == "verified" else {
            throw LauncherError("ENTITLEMENT_NOT_CONFIRMED", "Microsoft did not confirm a content license for \(game.name).")
        }
    }

    private func clearVersionCheck(for game: GameDefinition) {
        versionChecks[game] = nil
        versionCheckedAt[game] = nil
    }

    private func fetchAvailableVersion(for game: GameDefinition) async throws {
        clearVersionCheck(for: game)
        try await requireMicrosoftSession()
        let result = try await requestAccount(.check, game)
        guard result.entitlement == "verified", result.availableVersion != nil else {
            throw LauncherError("PACKAGE_METADATA_UNAVAILABLE", "Xbox returned no usable package information for \(game.name).")
        }
        versionChecks[game] = result
        versionCheckedAt[game] = Date()
    }
    func exportDiagnostics() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "MinecraftMac-diagnostics.json"
        guard panel.runModal() == .OK, let url = panel.url, let diagnostics else { return }
        Task { await perform { try await diagnostics.report().write(to: url, options: .atomic); self.message = "Diagnostic report exported. Contains only fixed event codes, dates and exit status." } }
    }
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
}
