import SwiftUI

internal struct PrivateChatSearchView: View {
    internal let threads: PrivateChatThreads
    internal let cachedMessages: (PrivateChatThreads.Root) -> [ChatMessage]
    internal let open: (PrivateChatThreads.Root.ID) -> Void
    internal let close: () -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    internal var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Search Chat").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("portalChatSearchDone")
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Keyword or phrase", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityIdentifier("portalChatSearchField")
                if !query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") {
                        query = ""
                        close()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .help("Clear search and return to Chat")
                    .accessibilityIdentifier("portalChatSearchClear")
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Text("Searches first messages and replies already loaded on this device.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if PrivateChatThreads.searchTerm(query).isEmpty {
                emptyState("Enter a keyword to find a thread.")
            } else {
                results(for: threads.search(query, cachedMessages: cachedMessages))
            }
        }
        .padding(16)
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 370)
        #endif
        .defaultFocus($searchFocused, true)
    }

    @ViewBuilder
    private func results(for matches: [PrivateChatThreads.SearchResult]) -> some View {
        if matches.isEmpty {
            emptyState("No matching threads")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(matches) { match in
                        resultRow(match)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func emptyState(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultRow(_ match: PrivateChatThreads.SearchResult) -> some View {
        Button { open(match.id) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: match.root.text)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if let snippet = match.snippet {
                        Text(verbatim: snippet)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("portalChatSearchResult")
        .accessibilityHint("Opens the thread")
    }
}
