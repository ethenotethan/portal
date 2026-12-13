import SwiftUI

internal struct PortalChatProfile: View {
    internal let persona: Persona
    internal let status: String
    internal let onSettings: () -> Void
    internal let onReconnect: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    internal var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Profile").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 14) {
                persona.bubbleAvatar(size: 52)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(persona.name).font(.title2.bold())
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Your assistant in Portal")
                .font(.headline)
            Text("Start a thread from Chat, then reply in the thread. Open History when you want to revisit another conversation, or Autopilot to check on commitments.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            if let onReconnect {
                Button("Reconnect", systemImage: "arrow.clockwise", action: onReconnect)
            }
            Button("Settings & Harnesses", systemImage: "gearshape") {
                dismiss()
                onSettings()
            }
        }
        .padding(24)
        .frame(idealWidth: 380)
    }
}

internal struct PortalOwnChatProfile: View {
    @Environment(\.dismiss) private var dismiss

    internal var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Your profile in Portal").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Label("You", systemImage: "person.crop.circle.fill").font(.title2.bold())
            Text("This is how your messages appear in private chat.")
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(idealWidth: 360)
        #if os(iOS)
        .presentationDetents([.medium])
        #endif
    }
}
