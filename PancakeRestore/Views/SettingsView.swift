import SwiftUI

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmSignOut = false
    @State private var storageTotal = ""
    @ObservedObject private var server = InstallServer.shared
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let account = model.account {
                        LabeledContent("Apple ID", value: account.email)
                        if !account.name.isEmpty { LabeledContent("Name", value: account.name) }
                    } else {
                        Text("Not signed in").foregroundStyle(.secondary)
                    }
                    ForEach(model.otherAccounts) { saved in
                        Button {
                            Task { await model.switchAccount(to: saved.email) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(saved.email)
                                    if !saved.name.isEmpty {
                                        Text(saved.name)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text("Switch").foregroundStyle(.tint)
                            }
                        }
                        .foregroundStyle(.primary)
                        .disabled(model.isDownloading)
                    }
                    if model.account != nil {
                        Button("Add Another Apple ID") { Task { await model.addAccount() } }
                            .disabled(model.isDownloading)
                        Button("Sign Out", role: .destructive) { confirmSignOut = true }
                            .disabled(model.isDownloading)
                    }
                } header: {
                    Text("Account")
                } footer: {
                    if model.isDownloading {
                        Text("Pause or finish downloads before signing out or switching Apple IDs.")
                    } else if !model.otherAccounts.isEmpty {
                        Text("Every Apple ID here stays signed in on this device. Sign Out removes only the current one.")
                    }
                }

                Section {
                    Toggle("Remember password", isOn: $model.rememberPassword)
                } header: {
                    Text("Security")
                } footer: {
                    Text(model.rememberPassword
                         ? "Your password is kept encrypted on this device so PancakeRestore can sign you back in when Apple asks."
                         : "Your password is never stored. You'll need to sign in again each time Apple ends your session, which can be every few days.")
                }

                Section {
                    Picker("Load versions from", selection: $model.versionMode) {
                        ForEach(VersionMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } header: {
                    Text("Versions")
                } footer: {
                    Text(model.versionMode.explanation)
                }

                Section {
                    TextField("Manifest service", text: $server.manifestService)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Reset to default") { server.manifestService = InstallServer.defaultManifestService }
                } header: {
                    Text("Install")
                } footer: {
                    Text("iOS only installs from an HTTPS manifest. This service receives the bundle ID, version and a 127.0.0.1 address; the IPA itself stays on this device.")
                }

                Section {
                    NavigationLink {
                        StorageView()
                    } label: {
                        LabeledContent("Storage", value: storageTotal)
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: "\(UpdateChecker.currentVersion) (\(UpdateChecker.currentBuild))")
                    if let release = updates.available {
                        Link("Get PancakeRestore \(release.version)", destination: release.htmlURL)
                    }
                    Button {
                        Task { await updates.check() }
                    } label: {
                        HStack {
                            Text(updates.checking ? "Checking…" : "Check for Updates")
                            Spacer()
                            if !updates.checking {
                                if updates.failed {
                                    Text("Couldn't check").foregroundStyle(.secondary)
                                } else if updates.latest != nil && updates.available == nil {
                                    Text("Up to date").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .disabled(updates.checking)
                    Text("PancakeRestore uses ipatool's App Store code, running Apple's signing components in the Unicorn interpreter. No jailbreak or JIT needed.")
                        .font(.footnote)
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .readableWidth()
            .navigationTitle("Settings")
            .onAppear { storageTotal = StorageSizes.format(StorageSizes.measure().total) }
            .alert("Couldn't switch Apple ID", isPresented: Binding(get: { model.accountError != nil }, set: { if !$0 { model.accountError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.accountError ?? "")
            }
            .confirmationDialog("Sign out of \(model.account?.email ?? "")?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
            } message: {
                if !model.otherAccounts.isEmpty {
                    Text("Your other saved Apple IDs stay on this device.")
                }
            }
        }
    }
}
