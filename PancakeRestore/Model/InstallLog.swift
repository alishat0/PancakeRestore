import Foundation

struct InstallRecord: Codable, Identifiable, Equatable {
    var appId: Int64
    var bundleId: String
    var name: String
    var displayVersion: String
    var versionId: String

    var id: String { bundleId }
    var title: String { name.isEmpty ? bundleId : name }

    init(_ package: DownloadedPackage) {
        appId = package.appId ?? 0
        bundleId = package.bundleId
        name = package.name
        displayVersion = package.displayVersion
        versionId = package.versionId ?? ""
    }

    func matches(_ package: DownloadedPackage) -> Bool {
        guard package.bundleId == bundleId else { return false }
        if let other = package.versionId, !other.isEmpty, !versionId.isEmpty { return other == versionId }
        return package.displayVersion == displayVersion
    }
}

@MainActor
final class InstallLog: ObservableObject {
    static let shared = InstallLog()

    private static let key = "installedApps"

    @Published private(set) var records: [InstallRecord] {
        didSet {
            if let data = try? JSONEncoder().encode(records) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        records = data.flatMap { try? JSONDecoder().decode([InstallRecord].self, from: $0) } ?? []
    }

    func add(_ record: InstallRecord) {
        records = [record] + records.filter { $0.bundleId != record.bundleId }
    }

    func remove(at offsets: IndexSet) {
        records = records.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
    }
}
