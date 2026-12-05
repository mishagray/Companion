#if os(macOS)
    import SwiftUI

    /// Lists MCP servers found in other AI clients' configs
    /// and adds the ones the user checks.
    struct ImportServersSheet: View {
        let onImport: ([DiscoveredServer]) -> Void
        let onCancel: () -> Void

        @Environment(ServerStore.self) private var store
        @State private var model = ImportServersModel()
        @State private var showsIssues = false
        @State private var pendingResolution: PendingResolution?
        @State private var resolveTask: Task<Void, Never>?

        /// Helper failures waiting for the user to choose Add Anyway or Cancel.
        private struct PendingResolution {
            var servers: [DiscoveredServer]
            var failures: [ImportServersModel.HelperFailure]
        }

        var body: some View {
            VStack(spacing: 0) {
                ServerFormHeader(
                    icon: "mcp.fill",
                    title: "Import Servers",
                    subtitle: "Add MCP servers that are already set up in AI clients on this Mac"
                )

                Divider()

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                ServerFormButtons(
                    cancelAction: cancel,
                    saveAction: addSelected,
                    saveTitle: addTitle,
                    isValid: !model.selectedIDs.isEmpty && !model.isResolving
                        && resolveTask == nil
                )
            }
            .frame(width: 600, height: 560)
            .background(.background)
            .onDisappear { resolveTask?.cancel() }
            .task {
                await model.scan(isAlreadyAdded: { store.isAlreadyAdded($0) })
            }
            .alert(
                "Couldn't Run headersHelper",
                isPresented: Binding(
                    get: { pendingResolution != nil },
                    set: { if !$0 { pendingResolution = nil } }
                ),
                presenting: pendingResolution
            ) { pending in
                Button("Add Anyway") { onImport(pending.servers) }
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                Text(failureMessage(pending.failures))
            }
        }

        private func addSelected() {
            guard resolveTask == nil else { return }
            resolveTask = Task {
                let result = await model.resolveSelectedServers()
                guard !Task.isCancelled else { return }
                resolveTask = nil
                if result.failures.isEmpty {
                    onImport(result.servers)
                } else {
                    pendingResolution = PendingResolution(
                        servers: result.servers, failures: result.failures)
                }
            }
        }

        private func cancel() {
            resolveTask?.cancel()
            resolveTask = nil
            onCancel()
        }

        private func failureMessage(_ failures: [ImportServersModel.HelperFailure]) -> String {
            failures.map { "\($0.serverName): \($0.message)" }.joined(separator: "\n")
                + "\n\nAdd Anyway keeps the static headers from the config file."
        }

        private var addTitle: String {
            let count = model.selectedIDs.count
            return count == 1 ? "Add 1 Server" : "Add \(count) Servers"
        }

        @ViewBuilder
        private var content: some View {
            if !model.hasScanned || model.isScanning {
                ProgressView("Scanning for MCP servers…")
            } else if model.isResolving {
                ProgressView("Running headers helpers…")
            } else {
                VStack(spacing: 0) {
                    if !model.groups.isEmpty {
                        HStack {
                            Text(summary)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Select All") { model.selectAll() }
                                .disabled(model.selectableRows.isEmpty)
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }

                    List {
                        if model.groups.isEmpty {
                            Section {
                                ContentUnavailableView(
                                    "No MCP Servers Found",
                                    systemImage: "magnifyingglass",
                                    description: Text("Companion looked in these locations.")
                                )
                            }
                            Section("Checked Locations") {
                                ForEach(model.checkedLocations, id: \.self) { location in
                                    Text(location)
                                        .font(.callout.monospaced())
                                        .textSelection(.enabled)
                                }
                            }
                        }

                        ForEach(model.groups) { group in
                            Section(group.title) {
                                ForEach(group.rows) { row in
                                    ImportServerRow(
                                        row: row,
                                        isSelected: model.selectedIDs.contains(row.id),
                                        toggle: { model.toggle(row) }
                                    )
                                }
                            }
                        }

                        if !model.issues.isEmpty {
                            Section {
                                DisclosureGroup(
                                    "Issues (\(model.issues.count))", isExpanded: $showsIssues
                                ) {
                                    ForEach(model.issues, id: \.self) { issue in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(issue.location)
                                                .font(.caption.monospaced())
                                            Text(issue.message)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        private var summary: String {
            let count = model.rows.count
            return count == 1 ? "Found 1 server" : "Found \(count) servers"
        }
    }

    private struct ImportServerRow: View {
        let row: ImportServersModel.Row
        let isSelected: Bool
        let toggle: () -> Void

        var body: some View {
            Toggle(
                isOn: Binding(
                    get: { isSelected || row.isAlreadyAdded },
                    set: { _ in toggle() }
                )
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(row.server.name)
                            .font(.headline)
                        if row.isAlreadyAdded {
                            badge("Already added", color: .secondary)
                        }
                        ForEach(row.server.warnings, id: \.self) { warning in
                            badge(warning.message(client: row.server.client), color: .orange)
                        }
                    }
                    Text(row.server.configuration.displayValue)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(row.server.configuration.displayValue)
                    if let helper = row.server.headersHelper {
                        Text("headersHelper: \(helper.command)")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(helper.command)
                    }
                    if row.server.origins.count > 1 {
                        Text(
                            "Also in: "
                                + row.server.origins.dropFirst().map(\.displayName)
                                .joined(separator: ", ")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.checkbox)
            .disabled(row.isAlreadyAdded)
        }

        private func badge(_ text: String, color: Color) -> some View {
            Text(text)
                .font(.caption)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.15), in: Capsule())
                .foregroundStyle(color)
        }
    }
#endif
