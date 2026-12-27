import SwiftUI
import MLXServer
import MLXInference

public struct TrafficInspectorView: View {
    @Bindable var environment: AppEnvironment

    private enum DetailTab: String, CaseIterable, Identifiable {
        case summary
        case prompt
        case reasoning
        case diff

        var id: String { rawValue }

        var titleKey: String {
            switch self {
            case .summary: return "inspector.tab.summary"
            case .prompt: return "inspector.tab.prompt"
            case .reasoning: return "inspector.tab.reasoning"
            case .diff: return "inspector.tab.diff"
            }
        }
    }

    @UIState private var traces: [TrafficTraceRecord] = []
    @UIState private var selectedTraceId: UUID? = nil
    @UIState private var endpointFilter: String = ""
    @UIState private var errorsOnly: Bool = false
    @UIState private var repairedOnly: Bool = false
    @UIState private var selectedDetailTab: DetailTab = .summary

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    private var selectedTrace: TrafficTraceRecord? {
        if let id = selectedTraceId, let match = traces.first(where: { $0.id == id }) {
            return match
        }
        return traces.first
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            filterBar
            Divider()

            if traces.isEmpty {
                emptyState
            } else {
                HSplitView {
                    traceListPane
                        .frame(minWidth: 280, idealWidth: 340)
                    traceDetailPane
                        .frame(minWidth: 360)
                }
            }
        }
        .task {
            await reloadTraces()
        }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "inspector.title"))
                    .font(.title2)
                    .fontWeight(.bold)
                Text(String(localized: "inspector.subtitle"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await reloadTraces() }
            } label: {
                Label(String(localized: "inspector.action.refresh"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(role: .destructive) {
                Task {
                    await environment.trafficInspectorStore.clear()
                    await reloadTraces()
                }
            } label: {
                Label(String(localized: "inspector.action.clear"), systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(traces.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            TextField(String(localized: "inspector.filter.endpoint"), text: $endpointFilter)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
                .onChange(of: endpointFilter) { _, _ in
                    Task { await reloadTraces() }
                }

            Toggle(String(localized: "inspector.filter.errors_only"), isOn: $errorsOnly)
                .toggleStyle(.checkbox)
                .onChange(of: errorsOnly) { _, _ in
                    Task { await reloadTraces() }
                }

            Toggle(String(localized: "inspector.filter.repairs_only"), isOn: $repairedOnly)
                .toggleStyle(.checkbox)
                .onChange(of: repairedOnly) { _, _ in
                    Task { await reloadTraces() }
                }

            Spacer()

            Text(String(format: String(localized: "inspector.count_format"), traces.count))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(String(localized: "inspector.empty.title"))
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(String(localized: "inspector.empty.desc"))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var traceListPane: some View {
        List(traces, selection: $selectedTraceId) { trace in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    statusBadge(trace.statusCode)
                    Text(trace.method)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(trace.endpoint)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                    Spacer()
                    Text(String(format: "%.0f ms", trace.timings.totalMs))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    Text(trace.resolvedModel ?? trace.model ?? "-")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let alias = trace.routingAlias {
                        badge(text: alias, color: .blue)
                    }
                    if trace.usedFallbackModel {
                        badge(text: String(localized: "inspector.badge.fallback"), color: .orange)
                    }
                    if trace.toolBridge?.hadJSONRepair == true {
                        badge(text: String(localized: "inspector.badge.repaired"), color: .purple)
                    }
                    if trace.privacyRedacted {
                        badge(text: String(localized: "inspector.badge.private"), color: .gray)
                    }
                }

                HStack(spacing: 8) {
                    Text(trace.timestamp, format: .dateTime.hour().minute().second())
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if trace.timings.ttftMs > 0 {
                        Text(String(format: "TTFT %.0f ms", trace.timings.ttftMs))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if let dialect = trace.toolBridge?.detectedDialect {
                        Text(dialect)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 4)
            .tag(trace.id)
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private var traceDetailPane: some View {
        if let trace = selectedTrace {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            statusBadge(trace.statusCode)
                            Text("\(trace.method) \(trace.endpoint)")
                                .font(.system(.headline, design: .monospaced))
                        }
                        Text(trace.resolvedModel ?? trace.model ?? "-")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(14)

                if trace.privacyRedacted {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield")
                            .foregroundStyle(.orange)
                        Text(String(localized: "inspector.privacy_banner"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.1))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }

                timingCards(trace.timings)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                Picker("", selection: $selectedDetailTab) {
                    ForEach(DetailTab.allCases) { tab in
                        Text(String(localized: String.LocalizationValue(tab.titleKey))).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch selectedDetailTab {
                        case .summary:
                            summaryContent(trace)
                        case .prompt:
                            promptContent(trace)
                        case .reasoning:
                            reasoningContent(trace)
                        case .diff:
                            repairDiffContent(trace)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func timingCards(_ timings: TrafficTimings) -> some View {
        HStack(spacing: 8) {
            metricTile(title: "Queue", value: String(format: "%.1f ms", timings.queueMs))
            metricTile(title: "Prefill", value: String(format: "%.1f ms", timings.prefillMs))
            metricTile(title: "Decode", value: String(format: "%.1f ms", timings.decodeMs))
            metricTile(title: "TTFT", value: String(format: "%.1f ms", timings.ttftMs))
            metricTile(title: "Cache Hit", value: String(format: "%.0f%%", timings.cacheHitRatio * 100.0))
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private func summaryContent(_ trace: TrafficTraceRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            keyValueRow(String(localized: "inspector.field.client"), trace.clientApp)
            keyValueRow(String(localized: "inspector.field.streaming"), trace.isStreaming ? "Yes" : "No")
            keyValueRow(String(localized: "inspector.field.tokens"), "\(trace.timings.promptTokens) in / \(trace.timings.completionTokens) out")
            if let alias = trace.routingAlias {
                keyValueRow(String(localized: "inspector.field.alias"), alias)
            }
            if let bridge = trace.toolBridge {
                keyValueRow(String(localized: "inspector.field.dialect"), bridge.detectedDialect)
                keyValueRow(String(localized: "inspector.field.native_template"), bridge.supportsNativeTemplate ? "Yes" : "No")
                keyValueRow(String(localized: "inspector.field.prompt_bridge"), bridge.usedPromptBridge ? "Yes" : "No")
                if !bridge.detectedTagKinds.isEmpty {
                    keyValueRow(String(localized: "inspector.field.tags"), bridge.detectedTagKinds.joined(separator: ", "))
                }
            }
            if let err = trace.errorMessage, !err.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "general.error"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private func promptContent(_ trace: TrafficTraceRecord) -> some View {
        Group {
            if let compiled = trace.toolBridge?.compiledPrompt, !compiled.isEmpty {
                Text(compiled)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Text(String(localized: "inspector.no_payload"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func reasoningContent(_ trace: TrafficTraceRecord) -> some View {
        Group {
            if let reasoning = trace.toolBridge?.reasoningBlock, !reasoning.isEmpty {
                Text(reasoning)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Text(String(localized: "inspector.no_reasoning"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func repairDiffContent(_ trace: TrafficTraceRecord) -> some View {
        let repairs = trace.toolBridge?.repairs ?? []
        return Group {
            if repairs.isEmpty {
                Text(String(localized: "inspector.no_repairs"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(repairs.enumerated()), id: \.offset) { idx, repair in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("#\(idx + 1) \(repair.toolName ?? "json")")
                                .font(.caption.weight(.semibold))
                            badge(
                                text: repair.wasRepaired ? String(localized: "inspector.badge.repaired") : "Valid",
                                color: repair.wasRepaired ? .purple : .green
                            )
                            Spacer()
                        }

                        if !repair.appliedRules.isEmpty {
                            HStack(spacing: 4) {
                                ForEach(repair.appliedRules, id: \.self) { rule in
                                    badge(text: rule, color: .blue)
                                }
                            }
                        }

                        if !repair.rawPayload.isEmpty || !repair.repairedJSON.isEmpty {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(String(localized: "inspector.diff.raw"))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.red)
                                    Text(repair.rawPayload)
                                        .font(.system(.caption2, design: .monospaced))
                                        .textSelection(.enabled)
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(String(localized: "inspector.diff.repaired"))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                    Text(repair.repairedJSON)
                                        .font(.system(.caption2, design: .monospaced))
                                        .textSelection(.enabled)
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private func keyValueRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 150, alignment: .leading)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
            Spacer()
        }
    }

    private func statusBadge(_ code: Int) -> some View {
        let color: Color = code >= 500 ? .red : (code >= 400 ? .orange : .green)
        return Text("\(code)")
            .font(.system(.caption2, design: .monospaced).weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(color)
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func reloadTraces() async {
        let filter = endpointFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let fetched = await environment.trafficInspectorStore.recentTraces(
            limit: 200,
            endpoint: filter.isEmpty ? nil : filter,
            errorsOnly: errorsOnly,
            repairedOnly: repairedOnly
        )
        await MainActor.run {
            self.traces = fetched
            if let sel = self.selectedTraceId, !fetched.contains(where: { $0.id == sel }) {
                self.selectedTraceId = fetched.first?.id
            } else if self.selectedTraceId == nil {
                self.selectedTraceId = fetched.first?.id
            }
        }
    }
}
