import SwiftUI
import AppKit

public struct LogsView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var searchText: String = ""
    @UIState private var selectedLevel: LogLevel? = nil
    @UIState private var selectedSubsystem: String? = nil
    @UIState private var autoScroll: Bool = true
    @UIState private var copyBannerText: String? = nil

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header & Action Bar
            VStack(spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "logs.title"))
                            .font(.largeTitle)
                            .fontWeight(.bold)
                        Text(String(localized: "logs.subtitle"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    // Action buttons
                    HStack(spacing: 8) {
                        Button {
                            copyLogsToClipboard()
                        } label: {
                            Label(String(localized: "logs.copy_btn"), systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) {
                            environment.logger.clear()
                        } label: {
                            Label(String(localized: "logs.clear_btn"), systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                    }
                }

                // Filter & Search bar
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(String(localized: "logs.search.placeholder"), text: $searchText)
                            .textFieldStyle(.plain)
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(6)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                    Picker(String(localized: "logs.filter.level"), selection: $selectedLevel) {
                        Text(String(localized: "logs.level.all")).tag(nil as LogLevel?)
                        ForEach(LogLevel.allCases) { level in
                            Text(level.rawValue).tag(level as LogLevel?)
                        }
                    }
                    .frame(width: 130)

                    Picker(String(localized: "logs.filter.subsystem"), selection: $selectedSubsystem) {
                        Text(String(localized: "logs.subsystem.all")).tag(nil as String?)
                        ForEach(availableSubsystems, id: \.self) { sub in
                            Text(sub).tag(sub as String?)
                        }
                    }
                    .frame(width: 140)

                    Toggle(String(localized: "logs.autoscroll"), isOn: $autoScroll)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
            .padding(16)

            Divider()

            // Notification banner if copied
            if let banner = copyBannerText {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(banner)
                        .font(.caption)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.12))
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Log Console
            ScrollViewReader { proxy in
                ScrollView {
                    if filteredEntries.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "terminal")
                                .font(.system(size: 32))
                                .foregroundStyle(.tertiary)
                            Text(String(localized: "logs.empty"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 80)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(filteredEntries) { entry in
                                logRow(entry)
                                    .id(entry.id)
                            }
                        }
                        .padding(12)
                    }
                }
                .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
                .onChange(of: environment.logger.entries.count) { _, _ in
                    if autoScroll, let last = filteredEntries.last {
                        withAnimation {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    private var availableSubsystems: [String] {
        Array(Set(environment.logger.entries.map { $0.subsystem })).sorted()
    }

    private var filteredEntries: [LogEntry] {
        environment.logger.entries.filter { entry in
            let matchesSearch = searchText.isEmpty ||
                entry.message.localizedCaseInsensitiveContains(searchText) ||
                entry.subsystem.localizedCaseInsensitiveContains(searchText)

            let matchesLevel: Bool
            if let selected = selectedLevel {
                matchesLevel = entry.level == selected
            } else {
                matchesLevel = true
            }

            let matchesSubsystem: Bool
            if let sub = selectedSubsystem {
                matchesSubsystem = entry.subsystem == sub
            } else {
                matchesSubsystem = true
            }

            return matchesSearch && matchesLevel && matchesSubsystem
        }
    }

    @ViewBuilder
    private func logRow(_ entry: LogEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(entry.timestamp, style: .time)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 70, alignment: .leading)

            levelBadge(entry.level)
                .frame(width: 52, alignment: .leading)

            Text("[\(entry.subsystem)]")
                .font(.system(.caption2, design: .monospaced))
                .fontWeight(.bold)
                .foregroundStyle(.purple)
                .frame(width: 95, alignment: .leading)

            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(textColor(entry.level))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func levelBadge(_ level: LogLevel) -> some View {
        Text(level.rawValue)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(levelColor(level).opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(levelColor(level))
    }

    private func levelColor(_ level: LogLevel) -> Color {
        switch level {
        case .debug: return .secondary
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func textColor(_ level: LogLevel) -> Color {
        switch level {
        case .debug: return .secondary
        case .info: return .primary
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func copyLogsToClipboard() {
        let text = environment.logger.exportText()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        withAnimation {
            copyBannerText = String(localized: "logs.copied")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation {
                copyBannerText = nil
            }
        }
    }
}
