import SwiftUI

@MainActor
struct DownloadsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var files: [URL] = []
    @State private var packages: [URL: DownloadedPackage] = [:]
    @State private var confirmDeleteAll = false
    @ObservedObject private var server = InstallServer.shared
    @ObservedObject private var log = InstallLog.shared

    var body: some View {
        NavigationStack {
            List {
                if files.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("No downloads")
                            .font(.title3.weight(.semibold))
                        Text("IPAs you download appear here and in the Files app under PancakeRestore › IPAs.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .listRowBackground(Color.clear)
                }
                Section {
                    ForEach(files, id: \.self) { file in
                        row(file)
                            .task(id: file) { await loadPackage(file) }
                    }
                    .onDelete { offsets in
                        for index in offsets { try? FileManager.default.removeItem(at: files[index]) }
                        reload()
                    }
                } footer: {
                    if !files.isEmpty {
                        Text("After installing, turn off Settings › App Store › App Updates, or iOS may update the app back. You can also share an IPA from Files or AirDrop to PancakeRestore to add it here; only App Store IPAs with their licence will install.")
                    }
                }

                if let serving = server.serving {
                    Section {
                        Text("Serving \(serving.lastPathComponent) to the installer: \(ByteCountFormatter.string(fromByteCount: server.bytesSent, countStyle: .file)) sent.")
                        Button("Stop", role: .destructive) { server.stop() }
                    } footer: {
                        Text("Keep PancakeRestore open until iOS has the app. The server stops on its own a few seconds after the IPA is sent.")
                    }
                }

                if !log.records.isEmpty {
                    Section {
                        ForEach(log.records) { record in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.title).lineLimit(1)
                                    Text("Version \(record.displayVersion)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Reinstall") { Task { await model.reinstall(record) } }
                                    .buttonStyle(.borderless)
                            }
                        }
                        .onDelete { log.remove(at: $0) }
                    } header: {
                        Text("Installed with PancakeRestore")
                    } footer: {
                        Text("Reinstall puts the same version back, downloading it again if the IPA is gone. iOS doesn't say which apps are still installed, so swipe to remove the ones you don't need.")
                    }
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
            }
            .readableWidth()
            .navigationTitle("Downloads")
            .toolbar {
                if !files.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Delete All", role: .destructive) { confirmDeleteAll = true }
                    }
                }
            }
            .onAppear(perform: reload)
            .onChange(of: model.downloadsRevision) { _ in reload() }
            .refreshable { reload() }
            .alert("Delete all downloads?", isPresented: $confirmDeleteAll) {
                Button("Delete All", role: .destructive) { deleteAll() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes \(files.count) IPA \(files.count == 1 ? "file" : "files") from this device.")
            }
            .alert("Couldn't add IPA", isPresented: Binding(get: { model.importError != nil }, set: { if !$0 { model.importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.importError ?? "")
            }
        }
    }

    private func row(_ file: URL) -> some View {
        let package = packages[file]
        return VStack(alignment: .leading, spacing: 8) {
            Text(title(of: file, package))
            Text(details(of: file, package))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button { install(file) } label: { Label("Install", systemImage: "arrow.down.app") }
                Spacer()
                ShareLink(item: file) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private func title(of file: URL, _ package: DownloadedPackage?) -> String {
        guard let package else { return file.deletingPathExtension().lastPathComponent }
        return package.name.isEmpty ? package.bundleId : package.name
    }

    private func details(of file: URL, _ package: DownloadedPackage?) -> String {
        var parts: [String] = []
        if let package, !package.displayVersion.isEmpty {
            var version = "Version \(package.displayVersion)"
            if let build = package.build, !build.isEmpty, build != package.displayVersion {
                version += " (\(build))"
            }
            parts.append(version)
        }
        parts.append(size(of: file))
        return parts.joined(separator: " · ")
    }

    private func reload() {
        let directory = AppModel.downloadsDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        files = items
            .filter { $0.pathExtension == "ipa" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
        packages = packages.filter { files.contains($0.key) }
    }

    private func deleteAll() {
        for file in files { try? FileManager.default.removeItem(at: file) }
        ConsoleLog.shared.add("Deleted \(files.count) downloaded IPAs")
        reload()
    }

    private func loadPackage(_ file: URL) async {
        guard packages[file] == nil else { return }
        if let package = try? await StoreCore.shared.call(
            "packageInfo", ["path": file.path(percentEncoded: false)], as: DownloadedPackage.self) {
            packages[file] = package
        }
    }

    private func size(of file: URL) -> String {
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func install(_ file: URL) {
        Task {
            do {
                let package: DownloadedPackage
                if let known = packages[file] {
                    package = known
                } else {
                    package = try await StoreCore.shared.call(
                        "packageInfo", ["path": file.path(percentEncoded: false)], as: DownloadedPackage.self)
                }
                model.install(package)
            } catch {
                model.installError = error.localizedDescription
            }
        }
    }
}
