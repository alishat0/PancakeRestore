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
    @Published var installError: String?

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
    @Published var versionOrigin: VersionMode?
    @Published var versionMode = VersionMode(rawValue: UserDefaults.standard.string(forKey: "versionMode") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(versionMode.rawValue, forKey: "versionMode") }
    }
    @Published var purchased: [PurchasedApp] = []
    @Published var purchasedError: String?
    @Published var loadingPurchased = false
    @Published private var purchasedListings: [Int64: AppSummary] = [:]
    @Published private var removedApps: Set<Int64> = []
    @Published private var artwork: [Int64: URL] = [:]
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
    private var openTask: Task<Void, Never>?
    private var openToken = UUID()
    private var askingApple = false
    private var openMode: VersionMode?
    private var listingsRegion = ""
    private var purchasedSaved = Date()
    private var visiblePurchases: Set<Int64> = []
    private var artworkTried: Set<Int64> = []
    private var artworkTask: Task<Void, Never>?
    private var artworkFailures = 0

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
        if !rememberPassword {
            _ = try? await core.call("forgetPassword", as: Empty.self)
        }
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
            clearPurchased()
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
            clearPurchased()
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
            clearPurchased()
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
        guard !isDownloading else { return }
        _ = try? await core.call("logout", as: Empty.self)
        account = nil
        closeApp()
        clearPurchased()
        PurchasedCache.remove()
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

        if selected != nil {
            let ready = lastDownload
            closeApp()
            lastDownload = ready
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

    func choose(_ summary: AppSummary, mode: VersionMode? = nil) {
        stopArtwork()
        openMode = mode
        openTask?.cancel()
        openTask = Task { await loadVersions(of: summary, refreshing: false) }
    }

    var canAskApple: Bool {
        selected != nil && (openMode ?? versionMode) == .server
    }

    func retry() {
        if let selected {
            choose(selected, mode: openMode)
        } else {
            Task { await submitQuery() }
        }
    }

    func askAppleForVersions() {
        guard let selected else { return }
        choose(selected, mode: .apple)
    }

    func refreshVersions() async {
        guard let selected else { return }
        openTask?.cancel()
        let task = Task { await loadVersions(of: selected, refreshing: true) }
        openTask = task
        await task.value
    }

    private func loadVersions(of summary: AppSummary, refreshing: Bool) async {
        stopDetails()
        let token = UUID()
        openToken = token
        let mode = openMode ?? versionMode
        selected = summary
        recents = AppLibrary.addingRecent(summary, to: recents)
        searchError = nil
        checkedDetails = []
        askingApple = mode != .server
        versionOrigin = nil
        if !refreshing {
            app = nil
            versionIDs = []
            latestVersionID = ""
            details = [:]
            loadingVersions = true
        }

        if mode == .server {
            await showServerVersions(of: summary, token: token)
            guard openToken == token else { return }
            loadingVersions = false
            if versionIDs.isEmpty {
                searchError = "The version server has no versions for \(summary.title). Choose Automatic under Settings › Versions to ask Apple."
            }
            return
        }

        async let server: Void = showServerVersionsIfWanted(of: summary, mode: mode, token: token)
        let answer = await askApple(for: summary)
        guard openToken == token else { return }

        switch answer {
        case .success(let list):
            app = list.app
            latestVersionID = list.latest
            versionIDs = list.versions.reversed()
            versionOrigin = .apple
            fillDetails(versionCache.load(appID: list.app.id))
            loadingVersions = false
            askingApple = false
            ConsoleLog.shared.add("\(summary.title): \(versionIDs.count) versions from Apple")
            pumpDetails()
            await server
            if mode == .automatic, summary.id == 0 {
                await showServerVersions(of: AppSummary(
                    id: list.app.id, bundleId: list.app.bundleId, name: list.app.name,
                    developer: "", artworkURL: nil, price: ""), token: token)
            }
        case .failure(let error):
            await server
            guard openToken == token else { return }
            loadingVersions = false
            askingApple = false
            let kind = (error as? CoreError)?.kind ?? ""
            if versionIDs.isEmpty || ["licenseRequired", "passwordTokenExpired", "notSignedIn"].contains(kind) {
                searchError = error.localizedDescription
            } else {
                ConsoleLog.shared.add(.warn, "\(summary.title): Apple didn't list versions, showing the version server's: \(error.localizedDescription)")
            }
        }
    }

    private func askApple(for summary: AppSummary) async -> Result<VersionList, Error> {
        do {
            let request = AppQuery(appId: summary.id, bundleId: summary.bundleId, platform: platform)
            return .success(try await fetchVersions(request))
        } catch {
            return .failure(error)
        }
    }

    private func showServerVersionsIfWanted(of summary: AppSummary, mode: VersionMode, token: UUID) async {
        guard mode == .automatic, summary.id != 0 else { return }
        await showServerVersions(of: summary, token: token)
    }

    private func showServerVersions(of summary: AppSummary, token: UUID) async {
        do {
            let entries = try await QuickHistory.fetch(appID: summary.id)
            guard openToken == token, !entries.isEmpty else { return }
            let found = Dictionary(entries.map { ($0.versionId, $0) }, uniquingKeysWith: { first, _ in first })

            if versionOrigin != .apple {
                app = StoreApp(id: summary.id, bundleId: summary.bundleId, name: summary.name, version: "", price: 0)
                versionIDs = found.keys.sorted { (Int64($0) ?? 0) > (Int64($1) ?? 0) }
                latestVersionID = versionIDs.first ?? ""
                versionOrigin = .server
                loadingVersions = false
                fillDetails(versionCache.load(appID: summary.id))
            }

            let known = Set(versionIDs)
            fillDetails(found.filter { known.contains($0.key) })
            versionCache.store(details, appID: summary.id)
            ConsoleLog.shared.add("\(summary.title): the version server knows \(found.count) versions")
        } catch {
            guard openToken == token else { return }
            ConsoleLog.shared.add(.warn, "Version server unavailable: \(error.localizedDescription)")
        }
    }

    private func fillDetails(_ extra: [String: VersionDetails]) {
        details = details.merging(extra) { current, new in
            current.releaseDate == nil && new.releaseDate != nil ? new : current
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
        openTask?.cancel()
        openToken = UUID()
        loadingVersions = false
        askingApple = false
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
        openTask?.cancel()
        openTask = nil
        openToken = UUID()
        loadingVersions = false
        askingApple = false
        versionOrigin = nil
        searchError = nil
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
        favourites.contains { $0.key == summary.key }
    }

    func toggleFavourite(_ summary: AppSummary) {
        if isFavourite(summary) {
            favourites.removeAll { $0.key == summary.key }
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
        guard detailsWorker == nil, !isDownloading, !askingApple, (openMode ?? versionMode) != .server, let app else { return }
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

    func loadPurchased(force: Bool = false) async {
        guard !loadingPurchased, let owner = account?.email else { return }
        if purchased.isEmpty, let cache = PurchasedCache.load(owner: owner) {
            purchased = cache.apps
            purchasedListings = Dictionary(cache.listings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            removedApps = Set(cache.removed)
            artwork = cache.artwork
            listingsRegion = cache.region
            purchasedSaved = cache.saved
        }
        if !force, !purchased.isEmpty, Date().timeIntervalSince(purchasedSaved) < 86_400 {
            if listingsRegion != region { await loadPurchasedListings(owner: owner) }
            pumpArtwork()
            return
        }
        loadingPurchased = true
        purchasedError = nil
        if force {
            artworkTried = []
            artworkFailures = 0
        }
        let task = Task { await fetchPurchased(owner: owner) }
        await task.value
    }

    private func fetchPurchased(owner: String) async {
        do {
            let apps = try await core.call("purchasedApps", ["platform": platform], as: [PurchasedApp].self)
            loadingPurchased = false
            guard account?.email == owner else { return }
            purchased = apps
            purchasedSaved = Date()
            await loadPurchasedListings(owner: owner)
        } catch {
            loadingPurchased = false
            guard account?.email == owner else { return }
            purchasedError = error.localizedDescription
        }
        pumpArtwork()
    }

    private func loadPurchasedListings(owner: String) async {
        let region = region
        listingsRegion = region
        let ids = purchased.map(\.id)
        var listings: [Int64: AppSummary] = [:]
        var removed: Set<Int64> = []
        for start in stride(from: 0, to: ids.count, by: 100) {
            let batch = Array(ids[start..<min(start + 100, ids.count)])
            do {
                let found = try await AppDirectory.lookup(ids: batch, region: region)
                for app in found { listings[app.id] = app }
                removed.formUnion(Set(batch).subtracting(found.map(\.id)))
            } catch {
                ConsoleLog.shared.add(.warn, "Purchased: couldn't load icons for \(batch.count) apps: \(error.localizedDescription)")
            }
        }
        guard account?.email == owner, listingsRegion == region else { return }
        purchasedListings = listings
        removedApps = removed
        ConsoleLog.shared.add("Purchased: \(listings.count) of \(ids.count) apps are in the \(region) App Store")
        savePurchased(owner: owner)
        await findArtworkElsewhere(owner: owner)
    }

    private func findArtworkElsewhere(owner: String) async {
        var missing = removedApps.filter { artwork[$0] == nil }
        for store in ["US", "IE", "CA", "AU", "DE"] where store != listingsRegion && !missing.isEmpty {
            let ids = Array(missing)
            for start in stride(from: 0, to: ids.count, by: 100) {
                let batch = Array(ids[start..<min(start + 100, ids.count)])
                guard let found = try? await AppDirectory.lookup(ids: batch, region: store) else { continue }
                guard account?.email == owner else { return }
                for app in found {
                    if let url = app.artworkURL { artwork[app.id] = url }
                    missing.remove(app.id)
                }
            }
        }
        savePurchased(owner: owner)
    }

    private func savePurchased(owner: String) {
        PurchasedCache(
            owner: owner,
            region: listingsRegion,
            saved: purchasedSaved,
            apps: purchased,
            listings: Array(purchasedListings.values),
            removed: Array(removedApps),
            artwork: artwork
        ).store()
    }

    private func clearPurchased() {
        stopArtwork()
        purchased = []
        purchasedError = nil
        purchasedListings = [:]
        removedApps = []
        artwork = [:]
        artworkTried = []
        artworkFailures = 0
    }

    func purchaseAppeared(_ app: PurchasedApp) {
        visiblePurchases.insert(app.id)
        pumpArtwork()
    }

    func purchaseDisappeared(_ app: PurchasedApp) {
        visiblePurchases.remove(app.id)
    }

    func stopArtwork() {
        artworkTask?.cancel()
        artworkTask = nil
        visiblePurchases = []
    }

    private func nextWantedArtwork() -> PurchasedApp? {
        purchased.first {
            visiblePurchases.contains($0.id) && removedApps.contains($0.id)
                && artwork[$0.id] == nil && !artworkTried.contains($0.id)
        }
    }

    private func pumpArtwork() {
        guard artworkTask == nil, artworkFailures < 3, !isDownloading, !loadingPurchased, let owner = account?.email, nextWantedArtwork() != nil else { return }
        let platform = platform
        artworkTask = Task {
            while !Task.isCancelled, !self.isDownloading, self.artworkFailures < 3, let app = self.nextWantedArtwork() {
                self.artworkTried.insert(app.id)
                do {
                    let query = AppQuery(appId: app.id, bundleId: app.bundleId, platform: platform)
                    let answer = try await core.call("appArtwork", query, as: AppArtwork.self)
                    if Task.isCancelled { return }
                    guard self.account?.email == owner else { return }
                    let secure = answer.url.replacingOccurrences(of: "http://", with: "https://")
                    if let url = URL(string: secure) {
                        self.artworkFailures = 0
                        self.artwork[app.id] = url
                        self.savePurchased(owner: owner)
                    } else {
                        ConsoleLog.shared.add("Purchased: Apple sent no icon for \(app.name)")
                    }
                } catch {
                    if Task.isCancelled { return }
                    self.artworkFailures += 1
                    ConsoleLog.shared.add(.warn, "Purchased: no icon for \(app.name): \(error.localizedDescription)")
                }
            }
            if !Task.isCancelled { self.artworkTask = nil }
        }
    }

    func isRemoved(_ app: PurchasedApp) -> Bool {
        removedApps.contains(app.id)
    }

    func summary(of app: PurchasedApp) -> AppSummary {
        if var listed = purchasedListings[app.id] {
            listed.price = ""
            return listed
        }
        return AppSummary(id: app.id, bundleId: app.bundleId, name: app.name, developer: "", artworkURL: artwork[app.id], price: "")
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
        enqueue(QueuedDownload(
            appId: app.id,
            bundleId: app.bundleId,
            name: app.name.isEmpty ? (selected?.name ?? "") : app.name,
            versionId: versionID,
            displayVersion: details[versionID]?.displayVersion
        ))
    }

    private func enqueue(_ item: QueuedDownload) {
        if let index = queue.firstIndex(where: { $0.appId == item.appId && $0.versionId == item.versionId }) {
            if queue[index].state != .running {
                queue[index].state = .waiting
                queue[index].resumeWhenActive = false
            }
            if item.installWhenDone == true { queue[index].installWhenDone = true }
        } else {
            queue.append(item)
        }
        startQueue()
    }

    func install(_ package: DownloadedPackage) {
        Task {
            do {
                try await InstallServer.shared.install(
                    ipa: URL(fileURLWithPath: package.path),
                    bundleID: package.bundleId,
                    version: package.displayVersion,
                    title: package.name.isEmpty ? package.bundleId : package.name,
                    record: InstallRecord(package)
                )
            } catch {
                installError = error.localizedDescription
            }
        }
    }

    func reinstall(_ record: InstallRecord) async {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.downloadsDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension.lowercased() == "ipa" {
            guard let package = try? await core.call(
                "packageInfo", ["path": file.path(percentEncoded: false)], as: DownloadedPackage.self) else { continue }
            if record.matches(package) {
                install(package)
                return
            }
        }

        guard record.appId != 0, !record.versionId.isEmpty else {
            installError = "The IPA is gone and its version ID isn't known. Find \(record.title) on the Downgrade screen instead."
            return
        }
        guard account != nil else {
            installError = "Sign in on the Downgrade screen first, then tap Reinstall again."
            return
        }
        var item = QueuedDownload(
            appId: record.appId,
            bundleId: record.bundleId,
            name: record.name,
            versionId: record.versionId,
            displayVersion: record.displayVersion
        )
        item.installWhenDone = true
        ConsoleLog.shared.add("\(record.title) \(record.displayVersion) isn't in Downloads; getting it from Apple again")
        enqueue(item)
        tab = .downgrade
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
            let installNow = queue.first { $0.id == id }?.installWhenDone == true
            queue.removeAll { $0.id == id }
            downloadsRevision += 1
            if installNow, UIApplication.shared.applicationState == .active {
                install(package)
            }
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
