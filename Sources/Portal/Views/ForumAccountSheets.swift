import SwiftUI

// Who is on the gateway, and how they get in: the people list with account
// creation, signing in with a username and a password, and changing a
// password. Presented by `ForumView` and, for signing in, by `ContentView`.

// MARK: - People

internal struct ForumMembersSheet: View {
    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var account = ForumNewAccount()
    @State private var created: ForumPerson?
    /// The person whose password is being reset.
    @State private var resetting: ForumPerson?
    @State private var newPassword = ""

    internal var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("People").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.members) { person in
                        row(person)
                    }
                }
            }
            .frame(minHeight: 80, maxHeight: 220)

            if store.me?.isManager == true {
                Divider().overlay(Theme.border)
                if let resetting {
                    resetForm(resetting)
                } else {
                    createForm
                }
            }
            if let failure = store.failure {
                Text(failure).font(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(minWidth: 420)
    }

    private func row(_ person: ForumPerson) -> some View {
        HStack(spacing: 8) {
            Text(person.name).foregroundStyle(Theme.primary)
            if let username = person.username {
                Text("@\(username)").font(.caption).foregroundStyle(Theme.secondary)
            }
            Text(person.role.rawValue).font(.caption).foregroundStyle(Theme.tertiary)
            Spacer()
            if store.me?.isManager == true, person.role != .owner, person.id != store.me?.id {
                if person.username != nil {
                    Button("Reset password") {
                        newPassword = ""
                        resetting = person
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
                }
                Button("Remove", role: .destructive) {
                    Task { await store.revoke(person.id) }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(Theme.warning)
            }
        }
    }

    @ViewBuilder
    private var createForm: some View {
        Text("Add someone").font(.subheadline.weight(.semibold))
        ForumAccountFields(account: $account)
        HStack {
            Text(account.role == .admin
                 ? "An admin can use everything on this gateway."
                 : "A member can use the forum and what you have shared.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
            Spacer()
            Button("Create account") {
                Task {
                    if let member = await store.createAccount(account) {
                        created = member
                        account = ForumNewAccount()
                    }
                }
            }
            .disabled(account.problem != nil)
            .accessibilityIdentifier("forumCreateAccount")
        }
        if let created {
            Text("Created \(created.name). Tell them the gateway address, their username "
                 + "(\(created.username ?? "")) and the password you chose; they can change it once signed in.")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func resetForm(_ person: ForumPerson) -> some View {
        Text("New password for \(person.name)").font(.subheadline.weight(.semibold))
        SecureField("New password", text: $newPassword)
            .textFieldStyle(.roundedBorder)
        HStack {
            Text("This signs them out everywhere.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
            Spacer()
            Button("Cancel") { resetting = nil }
            Button("Reset") {
                Task {
                    if await store.resetPassword(memberID: person.id, password: newPassword) { resetting = nil }
                }
            }
            .disabled(newPassword.count < ForumSignIn.minimumPasswordLength)
        }
    }
}

/// The fields of a new account, shared by the People sheet and the owner's
/// own admin account.
internal struct ForumAccountFields: View {
    @Binding internal var account: ForumNewAccount
    internal var showsRole = true

    internal var body: some View {
        HStack {
            TextField("Username", text: $account.username)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("forumAccountUsername")
            #if os(iOS)
                .textInputAutocapitalization(.never)
            #endif
            TextField("Name shown to others", text: $account.name)
                .textFieldStyle(.roundedBorder)
        }
        HStack {
            SecureField("Password (at least \(ForumSignIn.minimumPasswordLength) characters)", text: $account.password)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("forumAccountPassword")
            if showsRole {
                Picker("Role", selection: $account.role) {
                    Text("Member").tag(ForumPerson.Role.member)
                    Text("Admin").tag(ForumPerson.Role.admin)
                }
                .labelsHidden()
                .frame(width: 110)
            }
        }
    }
}

// MARK: - The owner's own account

/// Shown to whoever is connected with the gateway's key: make yourself a
/// named admin account, then carry on signed in as it. The key stays valid as
/// the way back in.
internal struct ForumAdminSetupSheet: View {
    internal let gatewayAddress: String
    internal let onSignedIn: (ForumSignIn.Session) -> Void

    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var account = ForumNewAccount(role: .admin)
    @State private var isWorking = false
    @State private var problem: String?

    internal var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create your admin account").font(.headline)
            Text("You are connected with the gateway's key, so nothing here carries your name. An admin "
                 + "account can do everything the key can. Portal will sign in with it from now on; keep the "
                 + "key somewhere safe as the way back in if you lose the password.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            ForumAccountFields(account: $account, showsRole: false)
            HStack {
                Spacer()
                Button("Not now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create and sign in") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || account.problem != nil)
            }
            if let text = problem ?? account.problem ?? store.failure {
                Text(text).font(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(minWidth: 440)
    }

    private func create() {
        isWorking = true
        Task {
            defer { isWorking = false }
            guard await store.createAccount(account) != nil else { return }
            switch await ForumSignIn.signIn(
                gateway: gatewayAddress, username: account.username, password: account.password) {
            case .success(let session):
                onSignedIn(session)
                dismiss()
            case .failure(let failure):
                problem = "The account was created, but signing in with it failed: "
                    + (failure.errorDescription ?? "unknown error")
            }
        }
    }
}

// MARK: - Sign in

/// Sign in to a gateway with a username and a password. On success the
/// caller saves the gateway with the returned token and switches to it.
internal struct ForumSignInSheet: View {
    internal let onSignedIn: (String, ForumSignIn.Session) -> Void

    @Environment(\.dismiss) private var dismiss
    @State internal var gateway = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var problem: String?

    internal var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in").font(.headline)
            TextField("Gateway address, e.g. wss://harness.example.com/v1/ws", text: $gateway)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("forumSignInGateway")
            TextField("Username", text: $username)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("forumSignInUsername")
            #if os(iOS)
                .textInputAutocapitalization(.never)
            #endif
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("forumSignInPassword")
                .onSubmit(signIn)
            if ForumSignIn.isUnencrypted(gateway) {
                Label("This address is not encrypted, so your password would cross the network in the clear. "
                      + "Fine on a private network; otherwise use a wss:// address.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Sign in", action: signIn)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || gateway.isEmpty || username.isEmpty || password.isEmpty)
                    .accessibilityIdentifier("forumSignInButton")
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(minWidth: 420)
    }

    private func signIn() {
        guard !isWorking else { return }
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            switch await ForumSignIn.signIn(gateway: gateway, username: username, password: password) {
            case .success(let session):
                onSignedIn(gateway, session)
                dismiss()
            case .failure(let failure):
                problem = failure.errorDescription
            }
        }
    }
}

// MARK: - Change password

internal struct ForumPasswordSheet: View {
    /// The token this device is signed in with, so it stays signed in.
    internal let token: String

    @EnvironmentObject private var store: ForumStore
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""

    internal var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Change password").font(.headline)
            SecureField("Current password", text: $current)
                .textFieldStyle(.roundedBorder)
            SecureField("New password (at least \(ForumSignIn.minimumPasswordLength) characters)", text: $new)
                .textFieldStyle(.roundedBorder)
            Text("Your other devices will be signed out.")
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Change") {
                    Task {
                        if await store.changePassword(current: current, new: new, token: token) { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(current.isEmpty || new.count < ForumSignIn.minimumPasswordLength)
            }
            if let failure = store.failure {
                Text(failure).font(.caption).foregroundStyle(Theme.warning)
            }
        }
        .padding(20)
        .frame(minWidth: 360)
    }
}
