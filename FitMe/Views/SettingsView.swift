import SwiftData
import SwiftUI

/// Settings: the ChatGPT connection the coach runs on and the model it uses, the
/// About you profile, and onboarding.
struct SettingsView: View {
    @Environment(ChatGPTAccount.self) private var account
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var profiles: [Profile]
    @AppStorage(AppFlags.exploringSample) private var exploringSample = false
    @State private var confirmRedo = false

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

                Section {
                    if let profile = profiles.first {
                        NavigationLink {
                            AboutYouEditor(profile: profile)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("About you")
                                Text(profile.aboutYou).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute)
                                    .lineLimit(2)
                            }
                        }
                    }
                    if exploringSample {
                        Button("Start onboarding") {
                            exploringSample = false
                            dismiss()
                        }
                    } else {
                        Button("Redo onboarding", role: .destructive) { confirmRedo = true }
                    }
                } header: {
                    Text("You")
                } footer: {
                    Text(exploringSample
                         ? "You're looking around with a sample user. Onboarding replaces it with your own plan."
                         : "About you is what the coach remembers about you, and it goes with every coach request.")
                }
            }
            .confirmationDialog("Redo onboarding?", isPresented: $confirmRedo, titleVisibility: .visible) {
                Button("Redo onboarding", role: .destructive) { redoOnboarding() }
            } message: {
                Text("When you accept the new plan, it replaces your goal, schedule, About you and workout history. Apple Health activities are kept.")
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

    private func redoOnboarding() {
        for record in (try? context.fetch(FetchDescriptor<OnboardingRecord>())) ?? [] { context.delete(record) }
        try? context.save()
        dismiss()
    }
}

/// Edit the About you profile. Each save is a change record.
struct AboutYouEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let profile: Profile
    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextField("About you", text: $text, axis: .vertical)
                    .lineLimit(5...20)
            } footer: {
                Text("Written by the coach in onboarding. Correct anything, or tell the coach and it will offer an update.")
            }
        }
        .navigationTitle("About you")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Journal(context: context).updateAboutYou(text)
                    try? context.save()
                    dismiss()
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { text = profile.aboutYou }
    }
}
