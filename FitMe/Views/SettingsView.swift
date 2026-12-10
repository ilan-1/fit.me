import SwiftUI

/// Settings: the ChatGPT connection the coach runs on and the model it uses.
struct SettingsView: View {
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if account.isSignedIn {
                        LabeledContent("Signed in as", value: account.credentials?.email ?? account.credentials?.name ?? "ChatGPT account")
                        if !account.hasPlanUsage {
                            Text("This sign-in didn't grant use of your ChatGPT plan, so the coach can't answer. Sign out and sign in again, and allow plan usage.")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(Theme.Palette.danger)
                        }
                        Button("Sign out", role: .destructive) { Task { await account.signOut() } }
                    } else {
                        Button {
                            Task { await account.signIn() }
                        } label: {
                            HStack {
                                Text(account.state == .signingIn ? "Signing in…" : "Continue with ChatGPT")
                                Spacer()
                                if account.state == .signingIn { ProgressView() }
                            }
                        }
                        .disabled(account.state == .signingIn)
                    }
                    if let error = account.lastError {
                        Text(error).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.danger)
                    }
                } header: {
                    Text("Coach")
                } footer: {
                    Text("The coach runs on your ChatGPT plan. Sign-in opens OpenAI in the browser; Fit.me never sees your password and keeps the connection in the iPhone Keychain. Each coach request sends today's workout, recent history, your goal, your About you profile and Apple Health summaries. Your name is never sent.")
                }

                if account.isSignedIn {
                    Section {
                        if account.models.isEmpty {
                            HStack {
                                Text("Model")
                                Spacer()
                                Text(account.activeModel).foregroundStyle(Theme.Palette.mute)
                            }
                            Button("Load available models") { Task { await account.loadModels() } }
                        } else {
                            Picker("Model", selection: Binding(
                                get: { account.activeModel },
                                set: { account.selectedModel = $0 }
                            )) {
                                ForEach(account.models) { model in
                                    Text(model.displayName).tag(model.slug)
                                }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                    } header: {
                        Text("Model")
                    } footer: {
                        Text("Models your ChatGPT account can use. Faster models answer sooner between sets.")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                if account.isSignedIn && account.models.isEmpty { await account.loadModels() }
            }
        }
    }
}
