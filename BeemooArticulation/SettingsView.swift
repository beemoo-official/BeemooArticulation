import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(APIClient.self) private var apiClient
    @Environment(RunnerSettings.self) private var settings
    @Environment(ProfileStore.self) private var profileStore
    @Environment(AppSync.self) private var appSync
    #if DEBUG
    @AppStorage(AppSync.treatAsSubscribedKey) private var treatAsSubscribed = false
    @State private var serverChanged = false
    #endif
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteError: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header

                VStack(spacing: 20) {
                    childSection
                    activitySection
                    audioSection
                    accountSection
                    #if DEBUG
                    testingSection
                    #endif
                }
                .padding(.horizontal, BM.sectionPadH)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
        }
        .background(Color.bmCream)
        .toolbar(.hidden)
    }

    private var header: some View {
        HStack {
            BackButton { dismiss() }
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(.baloo2(21))
                    .foregroundStyle(Color.bmNavy)
            }
            Spacer()
        }
        .padding(.horizontal, BM.sectionPadH)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    // MARK: - Child

    /// The child's name for the delete wording ("Leo's"), or "your child's".
    private var childPossessive: String {
        if let name = profileStore.profile?.name, !name.isEmpty { return "\(name)'s" }
        return "your child's"
    }

    private var childSection: some View {
        settingsGroup("Child") {
            settingsRow("Name", value: apiClient.childName)

            Divider()
                .padding(.vertical, 10)

            // Apple requires a way to delete data from inside the app.
            Button {
                confirmDelete = true
            } label: {
                HStack {
                    Text(deleting ? "Deleting…" : "Delete my child's data")
                        .font(.nunito(12, weight: .bold))
                        .foregroundStyle(Color(hex: "C62828"))
                    Spacer()
                    if deleting { ProgressView().controlSize(.small) }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(deleting)
        }
        .alert("Delete \(childPossessive) data?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { deleteChildData() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes \(childPossessive) profile, levels and practice history from this iPhone and from Beemoo's server. It can't be undone.\n\nYour account and subscription stay as they are. Setup starts again afterwards.")
        }
        .alert("Nothing was deleted", isPresented: Binding(get: { deleteError != nil },
                                                          set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    private func deleteChildData() {
        deleting = true
        Task {
            let result = await appSync.deleteChildData()
            deleting = false
            // On success the profile is gone and the app returns to setup by itself.
            if case .failed(let why) = result { deleteError = why }
        }
    }

    // MARK: - Activity (these drive RunnerSettings)

    private static let wrongAnswerChoices: [(label: String, value: RunnerSettings.WrongAnswerResponse)] = [
        ("Retry same screen", .retrySameScreen),
        ("Advance anyway", .advanceAnyway),
        ("Re-teach then retry", .reTeachThenRetry),
    ]

    private var activitySection: some View {
        @Bindable var s = settings
        return settingsGroup("Activity") {
            VStack(spacing: 0) {
                Text("Wrong-answer response")
                    .font(.nunito(12, weight: .bold))
                    .foregroundStyle(Color.bmNavy)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)

                // A list, not a segmented control: three long choices don't fit side by side
                // on an upright phone.
                VStack(spacing: 0) {
                    ForEach(Self.wrongAnswerChoices, id: \.label) { choice in
                        Button {
                            s.wrongAnswerResponse = choice.value
                        } label: {
                            HStack {
                                Text(choice.label)
                                    .font(.nunito(14, weight: .bold))
                                    .foregroundStyle(Color.bmNavy)
                                Spacer()
                                if s.wrongAnswerResponse == choice.value {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(Color.bmBlue)
                                }
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(s.wrongAnswerResponse == choice.value ? .isSelected : [])
                        if choice.value != Self.wrongAnswerChoices.last?.value {
                            Divider()
                        }
                    }
                }
                .padding(.bottom, 14)

                Text("Advance gating")
                    .font(.nunito(12, weight: .bold))
                    .foregroundStyle(Color.bmNavy)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)

                Picker("Advance", selection: $s.advanceGating) {
                    Text("Adult taps").tag(RunnerSettings.AdvanceGating.adultTaps)
                    Text("Auto-advance").tag(RunnerSettings.AdvanceGating.autoAdvance)
                }
                .pickerStyle(.segmented)
            }
        }
    }

    // MARK: - Audio

    private var audioSection: some View {
        @Bindable var s = settings
        return settingsGroup("Audio") {
            Toggle("Narration", isOn: $s.narrationEnabled)
                .font(.nunito(12, weight: .bold))
                .foregroundStyle(Color.bmNavy)
                .tint(Color.bmBlue)

            Divider()
                .padding(.vertical, 10)

            Toggle("Background music", isOn: $s.musicEnabled)
                .font(.nunito(12, weight: .bold))
                .foregroundStyle(Color.bmNavy)
                .tint(Color.bmBlue)
        }
    }

    // MARK: - Account

    private var accountSection: some View {
        settingsGroup("Account") {
            settingsRow("Subscription", value: "Free")
            settingsRow("Sign out", value: "")
        }
    }

    #if DEBUG
    // MARK: - Testing (debug builds only)

    /// Clears the child profile so the app returns to onboarding. Progress is not touched.
    private var testingSection: some View {
        settingsGroup("Testing") {
            Button {
                profileStore.reset()
            } label: {
                settingsRow("Restart onboarding", value: "")
            }
            .buttonStyle(.plain)

            // Which backend: the Mac (Docker) or AWS. A sign-in on one isn't valid on the other,
            // so switching signs this device out of the server; it applies at the next launch.
            Picker(selection: Binding(
                get: { APIClient.chosenServer },
                set: { server in
                    UserDefaults.standard.set(server.rawValue, forKey: APIClient.serverKey)
                    appSync.session.forget()
                    appSync.service.resetUploadedCount()
                    serverChanged = true
                }
            )) {
                ForEach(APIClient.Server.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Server")
                    .font(.nunito(12, weight: .bold))
                    .foregroundStyle(Color.bmNavy)
            }
            .padding(.vertical, 4)
            if serverChanged {
                Text("Close and reopen Beemoo to use the new server.")
                    .font(.nunito(11, weight: .bold))
                    .foregroundStyle(Color(hex: "C62828"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Server sync, before real subscriptions exist (see TODO.md).
            Toggle(isOn: $treatAsSubscribed) {
                Text("Treat as subscribed")
                    .font(.nunito(12, weight: .bold))
                    .foregroundStyle(Color.bmNavy)
            }
            .padding(.vertical, 4)
            Text(appSync.status)
                .font(.nunito(11))
                .foregroundStyle(Color.bmNavy62)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            Text(appSync.subscriptionStatus)
                .font(.nunito(11))
                .foregroundStyle(Color.bmNavy62)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            Button {
                Task {
                    if !appSync.session.isSignedIn { await appSync.onLaunch() } else { await appSync.syncNow() }
                }
            } label: {
                settingsRow("Sync now", value: appSync.session.isSignedIn ? "Signed in" : "")
            }
            .buttonStyle(.plain)
            Button {
                Task { await appSync.signOut() }
            } label: {
                settingsRow("Sign out of server", value: "")
            }
            .buttonStyle(.plain)
        }
    }
    #endif

    // MARK: - Helpers

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.nunito(10, weight: .extraBold))
                .tracking(0.4)
                .foregroundStyle(Color.bmNavy50)

            VStack(spacing: 0) {
                content()
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: BM.cardRadius)
                    .fill(.white)
                    .overlay {
                        RoundedRectangle(cornerRadius: BM.cardRadius)
                            .stroke(Color.bmNavy09, lineWidth: BM.cardBorderWidth)
                    }
                    .bmCardShadow()
            }
        }
    }

    private func settingsRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.nunito(12, weight: .bold))
                .foregroundStyle(Color.bmNavy)
            Spacer()
            Text(value)
                .font(.nunito(12))
                .foregroundStyle(Color.bmNavy62)
        }
        .padding(.vertical, 4)
    }
}
