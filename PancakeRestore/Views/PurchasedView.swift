import SwiftUI

@MainActor
struct PurchasedView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var removedOnly = false

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $removedOnly) {
                    Text("All").tag(false)
                    Text("Removed").tag(true)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Apps this Apple ID already has, including apps removed from the App Store. A removed app can be downloaded for as long as Apple keeps its files.")
            }

            if model.loadingPurchased {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(model.isDownloading ? "Waiting for the download to finish…" : "Loading your purchases…")
                    }
                }
            }

            if let error = model.purchasedError {
                Section {
                    Text(error).foregroundStyle(.red)
                    Button("Try Again") { Task { await model.loadPurchased(force: true) } }
                }
            }

            if !shown.isEmpty {
                Section {
                    ForEach(shown) { app in
                        row(app)
                    }
                } header: {
                    Text("\(shown.count) apps")
                }
            } else if !model.loadingPurchased && model.purchasedError == nil {
                Section { Text(emptyText).foregroundStyle(.secondary) }
            }
        }
        .readableWidth()
        .scrollDismissesKeyboard(.interactively)
        .searchable(text: $search, prompt: "App name or bundle ID")
        .navigationTitle("Purchased")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadPurchased() }
        .refreshable { await model.loadPurchased(force: true) }
        .onDisappear { model.stopArtwork() }
    }

    private var emptyText: String {
        if !search.isEmpty { return "No matches." }
        return removedOnly ? "No removed apps found." : "No purchases found."
    }

    private var shown: [PurchasedApp] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return model.purchased.filter { app in
            if removedOnly && !model.isRemoved(app) { return false }
            guard !needle.isEmpty else { return true }
            return app.name.localizedCaseInsensitiveContains(needle) || app.bundleId.localizedCaseInsensitiveContains(needle)
        }
    }

    private func row(_ app: PurchasedApp) -> some View {
        let summary = model.summary(of: app)
        return Button {
            model.choose(summary)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                AppRow(app: summary)
                if model.isRemoved(app) {
                    Text("Not in the \(StoreRegion.name(for: model.region)) App Store")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .foregroundStyle(.primary)
        .appMenu(summary)
        .onAppear { model.purchaseAppeared(app) }
        .onDisappear { model.purchaseDisappeared(app) }
    }
}
