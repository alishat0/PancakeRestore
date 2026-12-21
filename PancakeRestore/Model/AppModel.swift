import Foundation
import UIKit

enum AppTab: Hashable {
    case downgrade, downloads, console, settings
}

@MainActor
final class AppModel: ObservableObject {
    @Published var tab = AppTab.downgrade
    @Published var downloadsRevision = 0
    @Published var importError: String?

    @Published var account: Account?
    @Published var checkedAccount = false
    @Published var signingIn = false
    @Published var needsCode = false
    @Published var loginError: String?
    let signInLive = LiveProgress()

    @Published var query = ""
    @Published var searchResults: [AppSummary] = []
    @Published var searching = false
    @Published var selected: AppSummary?
    @Published var pendingApp: AppSummary?
    @Published var manualApp: AppSummary?
    @Published var favourites = AppLibrary.loadFavourites()
    @Published var recents = AppLibrary.loadRecents()
    @Published var region = UserDefaults.standard.string(forKey: "storeRegion") ?? StoreRegion.deviceDefault {
        didSet { UserDefaults.standard.set(region, forKey: "storeRegion") }
    }
    @Published var app: StoreApp?
    @Published var versionIDs: [String] = []
    @Published var latestVersionID = ""
    @Published var details: [String: VersionDetails] = [:]
    @Published var loadingVersions = false
    @Published var searchError: String?

    @Published var queue = DownloadQueueStore.load() {
        didSet { DownloadQueueStore.save(queue) }
    }
    let downloadLive = LiveProgress()
    @Published var lastDownload: DownloadedPackage?
    @Published var savedAccounts: [SavedAccount] = []
    @Published var accountError: String?
    @Published var rememberPassword = UserDefaults.standard.object(forKey: "rememberPassword") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(rememberPassword, forKey: "rememberPassword")
            if !rememberPassword {
                Task { [core] in _ = try? await core.call("forgetPassword", as: Empty.self) }
            }
        }
    }
    @Published var acquireLicense = UserDefaults.standard.bool(forKey: "acquireLicense") {
        didSet { UserDefaults.standard.set(acquireLicense, forKey: "acquireLicense") }
    }

    private let core = StoreCore.shared
    private var detailsWorker: Task<Void, Never>?
    private var detailsToken = UUID()
    private var visibleRows: Set<String> = []
    private var checkedDetails: Set<String> = []
    private let versionCache = VersionCache()
    private var downloadOperation: StoreCore.Operation?
    private var queueTask: Task<Void, Never>?
    private var pauseRequested = false

    static var downloadsDirectory: URL {
        URL.documentsDirectory.appending(path: "IPAs", directoryHint: .isDirectory)
    }

    var platform: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    var active: QueuedDownload? {
        queue.first { $0.state == .running }
    }

    var isDownloading: Bool { active != nil }

    var otherAccounts: [SavedAccount] {
        savedAccounts.filter { !$0.current }
    }

    func refreshAccount() async {
        account = try? await core.call("accountInfo", as: Account.self)
        checkedAccount = true
        await refreshSavedAccounts()
        startQueue()
    }

    func refreshSavedAccounts() async {
        savedAccounts = (try? await core.call("accounts", as: [SavedAccount].self)) ?? []
    }

    func switchAccount(to email: String) async {
        guard !isDownloading else { return }
        do {
            _ = try await core.call("switchAccount", ["email": email], as: Empty.self)
            closeApp()
            needsCode = false
            loginError = nil
            await refreshAccount()
            ConsoleLog.shared.add("Switched Apple ID")
            startQueue()
        } catch {
            accountError = error.localizedDescription
            loginError = error.localizedDescription
        }
    }

    func addAccount() async {
        guard !isDownloading else { return }
        do {
            _ = try await core.call("addAccount", as: Empty.self)
            closeApp()
            account = nil
            needsCode = false
            loginError = nil
            await refreshSavedAccounts()
            tab = .downgrade
        } catch {
            accountError = error.localizedDescription
        }
    }

    func signIn(email: String, password: String, code: String) async {
        signingIn = true
        loginError = nil
        signInLive.reset("preparing")
        let operation = StoreCore.Operation()
        let poller = ProgressPoller()
        poller.start(operation) { progress, speed in
            self.signInLive.update(progress, speed)
        }
        defer {
            poller.stop()
            signingIn = false
        }
        do {
            account = try await core.call(
                "login", LoginRequest(email: email, password: password, code: code, rememberPassword: rememberPassword),
                as: Account.self, operation: operation)
            needsCode = false
            await refreshSavedAccounts()
            startQueue()
        } catch let error as CoreError where error.kind == "invalidAuthCode" {
            needsCode = true
            loginError = "That code or password didn't work. Check your password, then get a new code from Settings › [your name] › Sign-In & Security."
        } catch let error as CoreError where error.kind == "authCodeRequired" {
            needsCode = true
            loginError = code.isEmpty
                ? "Enter the 6-digit code Apple sent to your devices. No code? Apple doesn't send one if the password is wrong. Check your password, or get a code from Settings › [your name] › Sign-In & Security."
                : "That code or password didn't work. Check your password, then get a new code from Settings › [your name] › Sign-In & Security."
        } catch {
            loginError = error.localizedDescription
        }
    }

    func signOut() async {
        _ = try? await core.call("logout", as: Empty.self)
        account = nil
        closeApp()
        await refreshSavedAccounts()
    }

    func submitQuery() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searchError = nil

        if let direct = AppQuery(text, platform: platform) {
            searching = true
            defer { searching = false }
            let found = await AppDirectory.lookup(appID: direct.appId, bundleID: direct.bundleId, region: region)
            choose(found ?? AppSummary(id: direct.appId, bundleId: direct.bundleId, name: "", developer: "", artworkURL: nil, price: ""))
            return
        }

        searching = true
        defer { searching = false }
        do {
            searchResults = try await AppDirectory.search(text, region: region, platform: platform)
            if searchResults.isEmpty {
                searchError = "No apps found for \"\(text)\" in the \(StoreRegion.name(for: region)) App Store."
            }
        } catch {
            searchError = error.localizedDescription
        }
    }

    func choose(_ summary: AppSummary) {
        pendingApp = summary
    }

    func open(_ summary: AppSummary, source: VersionSource) async {
        pendingApp = nil
        if source == .manual {
            try? await Task.sleep(for: .milliseconds(400))
            manualApp = summary
            return
        }
        stopDetails()
        selected = summary
        recents = AppLibrary.addingRecent(summary, to: recents)
        loadingVersions = true
        searchError = nil
        app = nil
        versionIDs = []
        details = [:]
        checkedDetails = []
        defer { loadingVersions = false }

        do {
            let request = AppQuery(appId: summary.id, bundleId: summary.bundleId, platform: platform)
            let list = try await fetchVersions(request)
            app = list.app
            latestVersionID = list.latest
            versionIDs = list.versions.reversed()
            details = versionCache.load(appID: list.app.id)
            let cached = versionIDs.filter { details[$0] != nil }.count
            ConsoleLog.shared.add("\(summary.title): \(versionIDs.count) versions, \(cached) already known on this device")
            if source == .server { await loadQuickHistory(appID: list.app.id) }
            pumpDetails()
        } catch {
            searchError = error.localizedDescription
        }
    }

    private func fetchVersions(_ request: AppQuery) async throws -> VersionList {
        do {
            return try await core.call("listVersions", request, as: VersionList.self)
        } catch let error as CoreError where error.kind == "licenseRequired" && acquireLicense {
            ConsoleLog.shared.add("Getting a licence for this free app so its versions can load")
            _ = try await core.call("getLicence", request, as: Empty.self)
            return try await core.call("listVersions", request, as: VersionList.self)
        }
    }

    func downloadManually(_ summary: AppSummary, versionID: String) async {
        manualApp = nil
        let id = versionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else {
            searchError = "A version ID is a number, like 863208447."
            return
        }
        stopDetails()
        selected = summary
        recents = AppLibrary.addingRecent(summary, to: recents)
        if app?.id != summary.id {
            app = StoreApp(id: summary.id, bundleId: summary.bundleId, name: summary.name, version: "", price: 0)
            versionIDs = []
            details = [:]
        }
        ConsoleLog.shared.add("\(summary.title): downloading version ID \(id) entered by hand")
        enqueue(versionID: id)
    }

    func closeApp() {
        stopDetails()
        selected = nil
        app = nil
        versionIDs = []
        details = [:]
        checkedDetails = []
        latestVersionID = ""
        lastDownload = nil
    }

    func clearSearch() {
        query = ""
        searchResults = []
        searchError = nil
    }

    func isFavourite(_ summary: AppSummary) -> Bool {
        favourites.contains { $0.id == summary.id }
    }

    func toggleFavourite(_ summary: AppSummary) {
        if isFavourite(summary) {
            favourites.removeAll { $0.id == summary.id }
        } else {
            favourites.insert(summary, at: 0)
        }
        AppLibrary.saveFavourites(favourites)
    }

    func clearRecents() {
        recents = []
        AppLibrary.clearRecents()
    }

    func rowAppeared(_ id: String) {
        visibleRows.insert(id)
        pumpDetails()
    }

    func rowDisappeared(_ id: String) {
        visibleRows.remove(id)
    }

    private func pumpDetails() {
        guard detailsWorker == nil, !isDownloading, let app else { return }
        let platform = platform
        let token = UUID()
        detailsToken = token
        detailsWorker = Task { [core, versionCache] in
            while !Task.isCancelled, let id = self.nextWantedDetail() {
                self.checkedDetails.insert(id)
                let query = VersionQuery(appId: app.id, bundleId: app.bundleId, platform: platform, versionId: id)
                do {
                    var info = try await core.call("versionMetadata", query, as: VersionDetails.self)
                    guard self.app?.id == app.id else { break }
                    if info.displayVersion.isEmpty, let known = self.details[id]?.displayVersion {
                        info.displayVersion = known
                    }
                    self.details[id] = info
                    versionCache.store(self.details, appID: app.id)
                } catch {
                    continue
                }
            }
            if self.detailsToken == token { self.detailsWorker = nil }
        }
    }

    private func nextWantedDetail() -> String? {
        versionIDs.first { visibleRows.contains($0) && details[$0]?.date == nil && !checkedDetails.contains($0) }
    }

    private func stopDetails() {
        detailsWorker?.cancel()
        detailsWorker = nil
        detailsToken = UUID()
    }

    private func loadQuickHistory(appID: Int64) async {
        do {
            let entries = try await QuickHistory.fetch(appID: appID)
            var added = 0
            for entry in entries where details[entry.versionId] == nil && versionIDs.contains(entry.versionId) {
                details[entry.versionId] = entry
                added += 1
            }
            versionCache.store(details, appID: appID)
            ConsoleLog.shared.add("Version server: filled in \(added) versions")
        } catch {
            ConsoleLog.shared.add(.warn, "Version server unavailable, loading from Apple instead: \(error.localizedDescription)")
        }
    }

    var knownYears: [Int] {
        let calendar = Calendar.current
        return Set(details.values.compactMap { $0.date.map { calendar.component(.year, from: $0) } }).sorted(by: >)
    }

    func firstVersion(in year: Int) -> String? {
        let calendar = Calendar.current
        return versionIDs.first { id in
            details[id]?.date.map { calendar.component(.year, from: $0) == year } ?? false
        }
    }

    func isActive(appID: Int64, versionID: String) -> Bool {
        guard let active else { return false }
        return active.appId == appID && active.versionId == versionID
    }

    func isQueued(appID: Int64, versionID: String) -> Bool {
        queue.contains { $0.appId == appID && $0.versionId == versionID && $0.state == .waiting }
    }

    func enqueue(versionID: String) {
        guard let app else { return }
        if let index = queue.firstIndex(where: { $0.appId == app.id && $0.versionId == versionID }) {
            if queue[index].state != .running {
                queue[index].state = .waiting
                queue[index].resumeWhenActive = false
            }
        } else {
            let name = app.name.isEmpty ? (selected?.name ?? "") : app.name
            queue.append(QueuedDownload(
                appId: app.id,
                bundleId: app.bundleId,
                name: name,
                versionId: versionID,
                displayVersion: details[versionID]?.displayVersion
            ))
        }
        startQueue()
    }

    func resume(_ item: QueuedDownload) {
        update(item.id) {
            $0.state = .waiting
            $0.resumeWhenActive = false
        }
        startQueue()
    }

    func removeFromQueue(_ item: QueuedDownload) {
        guard item.state != .running else { return }
        queue.removeAll { $0.id == item.id }
    }

    func pauseDownload() {
        pauseRequested = true
        downloadOperation?.cancel()
    }

    func resumeInterruptedDownloads() {
        var resumed = 0
        for index in queue.indices where queue[index].resumeWhenActive {
            queue[index].resumeWhenActive = false
            queue[index].state = .waiting
            resumed += 1
        }
        if resumed > 0 {
            ConsoleLog.shared.add("Resuming \(resumed) download(s) that stopped in the background")
            startQueue()
        }
    }

    func startQueue() {
        guard queueTask == nil else { return }
        queueTask = Task {
            while self.account != nil, let next = self.queue.first(where: { $0.state == .waiting }) {
                await self.run(next.id)
            }
            self.queueTask = nil
            self.pumpDetails()
        }
    }

    private func update(_ id: UUID, _ change: (inout QueuedDownload) -> Void) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        change(&queue[index])
    }

    private func run(_ id: UUID) async {
        guard let item = queue.first(where: { $0.id == id }) else { return }
        stopDetails()
        update(id) { $0.state = .running }
        downloadLive.reset("preparing")
        pauseRequested = false

        let operation = StoreCore.Operation()
        downloadOperation = operation
        let poller = ProgressPoller()
        poller.start(operation) { progress, speed in
            self.downloadLive.update(progress, speed)
        }

        let request = DownloadRequest(
            appId: item.appId,
            bundleId: item.bundleId,
            platform: platform,
            versionId: item.versionId,
            outputDirectory: Self.downloadsDirectory.path(percentEncoded: false),
            acquireLicense: acquireLicense
        )

        let interrupted = InterruptFlag()
        let background = UIApplication.shared.beginBackgroundTask(withName: "PancakeRestore download") {
            interrupted.value = true
            operation.cancel()
        }

        do {
            let package = try await core.call("download", request, as: DownloadedPackage.self, operation: operation)
            lastDownload = package
            queue.removeAll { $0.id == id }
            downloadsRevision += 1
        } catch _ where pauseRequested || interrupted.value {
            update(id) {
                $0.state = .paused
                $0.resumeWhenActive = interrupted.value
            }
            ConsoleLog.shared.add(interrupted.value
                ? "\(item.title) paused because PancakeRestore went to the background; it will continue when you come back"
                : "\(item.title) paused")
        } catch let error as CoreError where error.kind == "passwordTokenExpired" {
            update(id) { $0.state = .failed("Apple ended your session. Sign in again, then tap Resume.") }
            account = nil
        } catch {
            update(id) { $0.state = .failed(error.localizedDescription) }
        }

        UIApplication.shared.endBackgroundTask(background)
        poller.stop()
        downloadOperation = nil
    }

    func importIPA(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa" else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let directory = Self.downloadsDirectory
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            if url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path {
                tab = .downloads
                return
            }
            let name = url.deletingPathExtension().lastPathComponent
            var target = directory.appending(path: "\(name).ipa")
            var counter = 2
            while manager.fileExists(atPath: target.path(percentEncoded: false)) {
                target = directory.appending(path: "\(name) \(counter).ipa")
                counter += 1
            }
            if url.path(percentEncoded: false).contains("/Documents/Inbox/") {
                try manager.moveItem(at: url, to: target)
            } else {
                try manager.copyItem(at: url, to: target)
            }
            ConsoleLog.shared.add("Added \(target.lastPathComponent) to Downloads")
            downloadsRevision += 1
            tab = .downloads
        } catch {
            importError = "Couldn't add that IPA: \(error.localizedDescription)"
            tab = .downloads
        }
    }
}

private final class InterruptFlag: @unchecked Sendable {
    var value = false
}
