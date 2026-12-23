import SwiftUI

@MainActor
struct SignInView: View {
    @EnvironmentObject private var model: AppModel
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Apple ID", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                    if model.needsCode {
                        TextField("6-digit code", text: $code)
                            .textContentType(.oneTimeCode)
                            .keyboardType(.numberPad)
                            .focused($codeFocused)
                    }
                } footer: {
                    Text("Your Apple ID is sent only to Apple.")
                }

                Section {
                    Toggle("Remember password", isOn: $model.rememberPassword)
                } footer: {
                    Text(model.rememberPassword
                         ? "Kept encrypted on this device so PancakeRestore can sign you back in when Apple asks."
                         : "Never stored. You'll need to sign in again each time Apple ends your session.")
                }

                if let error = model.loginError {
                    Section {
                        Text(error).foregroundStyle(model.needsCode ? Color.primary : Color.red)
                    }
                }

                if model.signingIn {
                    Section {
                        LiveProgressCard(live: model.signInLive)
                    } footer: {
                        LivePhaseNote(
                            live: model.signInLive,
                            phase: "downloadingComponents",
                            text: "Only the first sign-in downloads these, straight from Apple. Keep PancakeRestore open."
                        )
                        LivePhaseNote(
                            live: model.signInLive,
                            phase: "unpackingComponents",
                            text: "This can take a few minutes. Keep PancakeRestore open, or it may have to download them again."
                        )
                    }
                }

                Section {
                    Button {
                        hideKeyboard()
                        Task { await model.signIn(email: email, password: password, code: code) }
                    } label: {
                        Text(model.needsCode ? "Verify" : "Sign In")
                    }
                    .disabled(email.isEmpty || password.isEmpty || model.signingIn || (model.needsCode && code.count < 6))
                    if model.needsCode {
                        Button("Send a New Code") {
                            code = ""
                            hideKeyboard()
                            Task { await model.signIn(email: email, password: password, code: "") }
                        }
                        .disabled(email.isEmpty || password.isEmpty || model.signingIn)
                    }
                }

                if !model.savedAccounts.isEmpty {
                    Section {
                        ForEach(model.savedAccounts) { saved in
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
                                    Text("Use").foregroundStyle(.tint)
                                }
                            }
                            .foregroundStyle(.primary)
                            .disabled(model.signingIn)
                        }
                    } header: {
                        Text("Saved Apple IDs")
                    } footer: {
                        Text("Or sign in with another Apple ID above.")
                    }
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .readableWidth()
            .navigationTitle("Sign In")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { hideKeyboard() }
                }
            }
            .onChange(of: model.needsCode) { needed in codeFocused = needed }
        }
    }
}
