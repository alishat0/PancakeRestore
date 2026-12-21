import SwiftUI

@MainActor
struct StorageSizes {
    var components: Int64 = 0
    var downloads: Int64 = 0
    var downloadCount = 0
    var unfinished: Int64 = 0
    var versionInfo: Int64 = 0

    var total: Int64 { components + downloads + unfinished + versionInfo }

    static var componentsDirectory: URL { URL.cachesDirectory }

    static var versionInfoDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "version-cache", directoryHint: .isDirectory)
    }

    static func measure() -> StorageSizes {
        var sizes = StorageSizes()
        sizes.components = size(of: componentsDirectory)
        sizes.versionInfo = size(of: versionInfoDirectory)
        for item in downloadItems() {
            if item.pathExtension.lowercased() == "ipa" {
                sizes.downloads += size(of: item)
                sizes.downloadCount += 1
            } else if isUnfinished(item) {
                sizes.unfinished += size(of: item)
            }
        }
        return sizes
    }

    static func downloadItems() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: AppModel.downloadsDirectory, includingPropertiesForKeys: nil)) ?? []
    }

    static func isUnfinished(_ url: URL) -> Bool {
        url.lastPathComponent.hasSuffix(".tmp") || url.lastPathComponent.hasSuffix(".ipatool-parts")
    }

    static func size(of url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else { return 0 }
        guard isDirectory.boolValue else {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let file as URL in enumerator {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }

    static func removeContents(of directory: URL) {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for item in items { try? FileManager.default.removeItem(at: item) }
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

@MainActor
struct StorageView: View {
    @EnvironmentObject private var model: AppModel
    @State private var sizes = StorageSizes()
    @State private var confirm: Item?

    enum Item: String, Identifiable {
        case components, downloads, unfinished, versionInfo

        var id: String { rawValue }

        var title: String {
            switch self {
            case .components: "Clear Apple components?"
            case .downloads: "Delete all downloaded IPAs?"
            case .unfinished: "Delete unfinished downloads?"
            case .versionInfo: "Clear saved version info?"
            }
        }

        var done: String {
            switch self {
            case .components: "Cleared Apple components"
            case .downloads: "Deleted all downloaded IPAs"
            case .unfinished: "Deleted unfinished downloads"
            case .versionInfo: "Cleared saved version info"
            }
        }

        var message: String {
            switch self {
            case .components: "The next sign-in downloads about 242 MB from Apple again."
            case .downloads: "Installed apps aren't affected."
            case .unfinished: "Paused downloads will start again from the beginning."
            case .versionInfo: "Version numbers and dates load again the next time you open an app."
            }
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Apple components", value: StorageSizes.format(sizes.components))
                Button("Clear", role: .destructive) { confirm = .components }
                    .disabled(sizes.components == 0 || model.isDownloading)
            } footer: {
                Text("Apple's signing components, downloaded on first sign-in. Clearing them means the next sign-in downloads them again.")
            }

            Section {
                LabeledContent("Downloaded IPAs", value: "\(sizes.downloadCount) · \(StorageSizes.format(sizes.downloads))")
                Button("Delete All", role: .destructive) { confirm = .downloads }
                    .disabled(sizes.downloadCount == 0)
            }

            Section {
                LabeledContent("Unfinished downloads", value: StorageSizes.format(sizes.unfinished))
                Button("Delete", role: .destructive) { confirm = .unfinished }
                    .disabled(sizes.unfinished == 0 || model.isDownloading)
            } footer: {
                Text("Downloads that stopped part-way. Resume them from the Downgrade screen, or delete them to free space.")
            }

            Section {
                LabeledContent("Saved version info", value: StorageSizes.format(sizes.versionInfo))
                Button("Clear", role: .destructive) { confirm = .versionInfo }
                    .disabled(sizes.versionInfo == 0)
            } footer: {
                Text("Version numbers and dates kept on this device so version lists load faster.")
            }

            Section {
                LabeledContent("Total", value: StorageSizes.format(sizes.total))
            }
        }
        .readableWidth()
        .navigationTitle("Storage")
        .onAppear { sizes = StorageSizes.measure() }
        .refreshable { sizes = StorageSizes.measure() }
        .alert(
            confirm?.title ?? "",
            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
            presenting: confirm
        ) { item in
            Button("Delete", role: .destructive) { clear(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.message)
        }
    }

    private func clear(_ item: Item) {
        switch item {
        case .components:
            StorageSizes.removeContents(of: StorageSizes.componentsDirectory)
        case .downloads:
            for file in StorageSizes.downloadItems() where file.pathExtension.lowercased() == "ipa" {
                try? FileManager.default.removeItem(at: file)
            }
            model.lastDownload = nil
            model.downloadsRevision += 1
        case .unfinished:
            for file in StorageSizes.downloadItems() where StorageSizes.isUnfinished(file) {
                try? FileManager.default.removeItem(at: file)
            }
        case .versionInfo:
            try? FileManager.default.removeItem(at: StorageSizes.versionInfoDirectory)
        }
        ConsoleLog.shared.add(item.done)
        sizes = StorageSizes.measure()
    }
}
