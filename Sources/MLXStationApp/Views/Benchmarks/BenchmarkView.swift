import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MLXCore
import MLXInference

public enum BenchmarkSortField: String, CaseIterable, Identifiable {
    case date = "date"
    case decodeTps = "decode_tps"
    case ttft = "ttft"
    case prefillTps = "prefill_tps"
    case peakMemory = "peak_memory"

    public var id: String { rawValue }
}

public struct BenchmarkView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var selectedModelIds: Set<String> = []
    @UIState private var suiteType: BenchmarkSuiteType = .quickSpeed
    @UIState private var customPrompt: String = ""
    @UIState private var iterations: Int = 3
    @UIState private var maxTokens: Int = 128
    @UIState private var includeWarmup: Bool = true
    @UIState private var useModelProfiles: Bool = true
    @UIState private var profileLabel: String = "Default"
    @UIState private var seedText: String = "42"

    // Quick A/B override options
    @UIState private var showABOverrides: Bool = false
    @UIState private var overridePromptCache: Int = 0 // 0=profile, 1=on, 2=off
    @UIState private var overrideKVBits: Int = -1 // -1=profile, 0=off, 8=8bit, 4=4bit

    // Visualization & filtering
    @UIState private var selectedChartMetric: BenchmarkChartMetric = .decodeTps
    @UIState private var sortField: BenchmarkSortField = .date
    @UIState private var modelFilterText: String = ""
    @UIState private var showClearConfirmation: Bool = false
    @UIState private var exportStatusMessage: String? = nil

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    private var availableModels: [RegisteredModelRecord] {
        environment.registeredModels.filter { environment.isModelAvailable($0) }
    }

    private var filteredSortedResults: [BenchmarkResultRecord] {
        let filtered = environment.benchmarkResults.filter { res in
            modelFilterText.isEmpty || res.modelId.localizedCaseInsensitiveContains(modelFilterText) || res.profileLabel.localizedCaseInsensitiveContains(modelFilterText)
        }
        switch sortField {
        case .date:
            return filtered.sorted { $0.createdAt > $1.createdAt }
        case .decodeTps:
            return filtered.sorted { $0.generationTps > $1.generationTps }
        case .ttft:
            return filtered.sorted {
                let lhs = $0.ttftMs > 0 ? $0.ttftMs : .infinity
                let rhs = $1.ttftMs > 0 ? $1.ttftMs : .infinity
                return lhs < rhs
            }
        case .prefillTps:
            return filtered.sorted { $0.promptEvalTps > $1.promptEvalTps }
        case .peakMemory:
            return filtered.sorted { $0.peakMemoryBytes < $1.peakMemoryBytes }
        }
    }

    private var bestDecodeTps: Double? {
        environment.benchmarkResults.filter { $0.resultStatus == .completed && $0.generationTps > 0 }.map(\.generationTps).max()
    }

    private var bestTTFT: Double? {
        environment.benchmarkResults.filter { $0.resultStatus == .completed && $0.ttftMs > 0 }.map(\.ttftMs).min()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection
                runConfigurationPanel

                if environment.isRunningBenchmark, let prog = environment.benchmarkProgress {
                    liveProgressBanner(prog)
                }

                BenchmarkChartsView(
                    results: filteredSortedResults,
                    hardware: environment.hardwareProfile,
                    selectedMetric: $selectedChartMetric
                )

                resultsTableSection
            }
            .padding(20)
        }
        .task {
            await environment.refreshModels()
            await environment.refreshBenchmarks()
            if selectedModelIds.isEmpty, let first = availableModels.first {
                selectedModelIds.insert(first.id)
            }
        }
        .confirmationDialog(
            String(localized: "benchmark.clear_confirm.title"),
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button(String(localized: "benchmark.btn.clear"), role: .destructive) {
                Task { await environment.clearBenchmarkHistory() }
            }
            Button(String(localized: "general.cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "benchmark.clear_confirm.message"))
        }
    }

    // MARK: - Header
    private var headerSection: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "benchmark.title"))
                    .font(.largeTitle)
                    .fontWeight(.bold)
                Text(environment.hardwareProfile.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                Menu {
                    Button(String(localized: "benchmark.export.csv")) {
                        exportResults(asJSON: false)
                    }
                    Button(String(localized: "benchmark.export.json")) {
                        exportResults(asJSON: true)
                    }
                } label: {
                    Label(String(localized: "benchmark.btn.export"), systemImage: "square.and.arrow.up")
                }
                .disabled(environment.benchmarkResults.isEmpty)

                Button(role: .destructive) {
                    showClearConfirmation = true
                } label: {
                    Label(String(localized: "benchmark.btn.clear"), systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(environment.benchmarkResults.isEmpty || environment.isRunningBenchmark)
            }
        }
    }

    // MARK: - Run Configuration Panel
    private var runConfigurationPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(String(localized: "benchmark.config.title"))
                    .font(.headline)
                Spacer()
                Button(selectedModelIds.count == availableModels.count ? String(localized: "benchmark.btn.deselect_all") : String(localized: "benchmark.btn.select_all")) {
                    if selectedModelIds.count == availableModels.count {
                        selectedModelIds.removeAll()
                    } else {
                        selectedModelIds = Set(availableModels.map(\.id))
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            if environment.registeredModels.isEmpty {
                Text(String(localized: "benchmark.no_models"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 8) {
                    ForEach(environment.registeredModels) { model in
                        modelSelectionCard(model)
                    }
                }
            }

            Divider()

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "benchmark.suite.label"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $suiteType) {
                        Text(String(localized: "benchmark.suite.quick")).tag(BenchmarkSuiteType.quickSpeed)
                        Text(String(localized: "benchmark.suite.prefill")).tag(BenchmarkSuiteType.prefillStress)
                        Text(String(localized: "benchmark.suite.cache")).tag(BenchmarkSuiteType.multiTurnCache)
                        Text(String(localized: "benchmark.suite.coding")).tag(BenchmarkSuiteType.coding)
                        Text(String(localized: "benchmark.suite.sustained")).tag(BenchmarkSuiteType.sustained)
                        Text(String(localized: "benchmark.suite.custom")).tag(BenchmarkSuiteType.custom)
                    }
                    .frame(width: 210)
                    .onChange(of: suiteType) { _, newSuite in
                        let (_, _, _, defMax) = BenchmarkPromptScenario.messagesAndPrompt(for: newSuite, customPrompt: customPrompt)
                        maxTokens = defMax
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "benchmark.iterations.label"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Stepper("\(iterations)", value: $iterations, in: 1...5)
                        .frame(width: 110)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "chat.params.max_tokens"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $maxTokens) {
                        Text("64").tag(64)
                        Text("128").tag(128)
                        Text("256").tag(256)
                        Text("512").tag(512)
                        Text("1024").tag(1024)
                    }
                    .frame(width: 100)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "benchmark.profile_label"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Default", text: $profileLabel)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                }

                Spacer()
            }

            if suiteType == .custom {
                TextField(String(localized: "benchmark.custom_prompt.placeholder"), text: $customPrompt, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...5)
            }

            HStack(spacing: 16) {
                Toggle(String(localized: "benchmark.toggle.warmup"), isOn: $includeWarmup)
                    .toggleStyle(.switch)
                Toggle(String(localized: "benchmark.toggle.use_profiles"), isOn: $useModelProfiles)
                    .toggleStyle(.switch)
                Toggle(String(localized: "benchmark.toggle.ab_overrides"), isOn: $showABOverrides)
                    .toggleStyle(.switch)

                Spacer()

                if environment.isRunningBenchmark {
                    Button(role: .destructive) {
                        environment.cancelBenchmark()
                    } label: {
                        Label(String(localized: "benchmark.btn.cancel"), systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        launchBenchmark()
                    } label: {
                        Label(String(localized: "benchmark.btn.run"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedModelIds.isEmpty)
                }
            }

            if showABOverrides {
                HStack(spacing: 16) {
                    Picker(String(localized: "model_config.prompt_caching"), selection: $overridePromptCache) {
                        Text("Profile").tag(0)
                        Text("Force On").tag(1)
                        Text("Force Off").tag(2)
                    }
                    .frame(width: 210)

                    Picker(String(localized: "model_config.kv_bits"), selection: $overrideKVBits) {
                        Text("Profile").tag(-1)
                        Text("FP16").tag(0)
                        Text("8-bit").tag(8)
                        Text("4-bit").tag(4)
                    }
                    .frame(width: 210)

                    HStack {
                        Text("Seed")
                            .font(.caption)
                        TextField("42", text: $seedText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if let exportMsg = exportStatusMessage {
                Text(exportMsg)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(16)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    // MARK: - Live Progress Banner
    private func liveProgressBanner(_ prog: BenchmarkProgressUpdate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("\(prog.modelId) (\(prog.modelIndex + 1)/\(prog.totalModels)) — \(prog.message ?? prog.stage.rawValue)")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Spacer()
                if prog.liveTps > 0 {
                    Text(String(format: "%.1f tok/s", prog.liveTps))
                        .font(.subheadline.monospacedDigit())
                        .fontWeight(.bold)
                        .foregroundStyle(.green)
                }
                if let ttft = prog.liveTtftMs {
                    Text(String(format: "TTFT: %.0f ms", ttft))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(
                value: Double(prog.modelIndex * max(1, prog.totalIterations) + prog.iteration),
                total: Double(max(1, prog.totalModels * prog.totalIterations))
            )
            .progressViewStyle(.linear)
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
    }

    // MARK: - Comparison Table
    private var resultsTableSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "benchmark.table.title"))
                    .font(.headline)

                Spacer()

                TextField(String(localized: "benchmark.table.filter"), text: $modelFilterText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)

                Picker("", selection: $sortField) {
                    Text(String(localized: "benchmark.sort.date")).tag(BenchmarkSortField.date)
                    Text(String(localized: "benchmark.sort.decode_tps")).tag(BenchmarkSortField.decodeTps)
                    Text(String(localized: "benchmark.sort.ttft")).tag(BenchmarkSortField.ttft)
                    Text(String(localized: "benchmark.sort.prefill")).tag(BenchmarkSortField.prefillTps)
                    Text(String(localized: "benchmark.sort.ram")).tag(BenchmarkSortField.peakMemory)
                }
                .frame(width: 160)
            }

            if filteredSortedResults.isEmpty {
                Text(String(localized: "benchmark.table.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                VStack(spacing: 8) {
                    ForEach(filteredSortedResults) { res in
                        resultRow(res)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private func resultRow(_ res: BenchmarkResultRecord) -> some View {
        let isBestTPS = (res.resultStatus == .completed && bestDecodeTps != nil && abs(res.generationTps - (bestDecodeTps ?? -1)) < 0.05)
        let isBestTTFT = (res.resultStatus == .completed && bestTTFT != nil && res.ttftMs > 0 && abs(res.ttftMs - (bestTTFT ?? -1)) < 0.5)
        let ramGB = Double(res.peakMemoryBytes) / (1024.0 * 1024.0 * 1024.0)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(res.modelId.components(separatedBy: "/").last ?? res.modelId)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .lineLimit(1)

                    Text(res.profileLabel)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: Capsule())

                    Text(res.engineType == "python_mlx" ? "Python" : "Swift")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)

                    if res.cachedPromptTokens > 0 {
                        Text("Cache \(res.cachedPromptTokens)t")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.12), in: Capsule())
                            .foregroundStyle(.green)
                    }

                    if let accept = res.speculativeAcceptanceRate {
                        Text(String(format: "Draft %.0f%%", accept * 100))
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.12), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                }

                if res.resultStatus != .completed {
                    Text("\(res.status): \(res.errorMessage ?? "")")
                        .font(.caption2)
                        .foregroundStyle(res.resultStatus == .cancelled ? .orange : .red)
                } else {
                    HStack(spacing: 10) {
                        Text(res.createdAt, format: .dateTime.month().day().hour().minute())
                        Text("•")
                        Text("Load: \(String(format: "%.2fs", res.loadTimeMs / 1000.0))")
                        Text("•")
                        Text("ITL p95: \(String(format: "%.1f ms", res.interTokenLatencyP95Ms))")
                        if let est = res.llmfitEstimatedTps, est > 0 {
                            let delta = ((res.generationTps - est) / est) * 100.0
                            Text("•")
                            Text(String(format: "llmfit: %.0f tok/s (%+.0f%%)", est, delta))
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if res.resultStatus == .completed {
                metricCell(
                    title: "Decode",
                    value: String(format: "%.1f tok/s", res.generationTps),
                    sub: res.generationTpsStddev > 0 ? String(format: "±%.1f", res.generationTpsStddev) : nil,
                    highlight: isBestTPS
                )
                metricCell(
                    title: "TTFT",
                    value: String(format: "%.0f ms", res.ttftMs),
                    sub: nil,
                    highlight: isBestTTFT
                )
                metricCell(
                    title: "Prefill",
                    value: String(format: "%.0f tok/s", res.promptEvalTps),
                    sub: "\(res.promptTokens)t",
                    highlight: false
                )
                metricCell(
                    title: "Peak RAM",
                    value: String(format: "%.2f GB", ramGB),
                    sub: nil,
                    highlight: false
                )
                metricCell(
                    title: String(localized: "benchmark.col.power"),
                    value: res.avgPowerWatts.map { String(format: "%.1f W", $0) } ?? "N/A",
                    sub: nil,
                    highlight: false
                )
                metricCell(
                    title: String(localized: "benchmark.col.efficiency"),
                    value: res.tokensPerWatt.map { String(format: "%.2f", $0) } ?? "N/A",
                    sub: "tok/s/W",
                    highlight: false
                )
            }

            Button {
                Task { await environment.deleteBenchmarkResult(id: res.id) }
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    private func metricCell(title: String, value: String, sub: String?, highlight: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .fontWeight(highlight ? .bold : .semibold)
                .foregroundStyle(highlight ? Color.green : Color.primary)
            if let sub {
                Text(sub)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(minWidth: 76, alignment: .trailing)
    }

    private func modelSelectionCard(_ model: RegisteredModelRecord) -> some View {
        let isAvail = environment.isModelAvailable(model)
        let isSelected = selectedModelIds.contains(model.id)
        let est = environment.estimateLLMFit(for: model)
        let shortName = model.id.components(separatedBy: "/").last ?? model.id
        let subtitle = isAvail ? String(format: "~%.0f tok/s (llmfit)", est.estimatedTps) : String(localized: "models.status.disconnected")
        let bgColor = isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor)
        let borderColor = isSelected ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.15)

        return HStack(spacing: 8) {
            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(shortName)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(isAvail ? Color.secondary : Color.orange)
            }
            Spacer()
        }
        .padding(8)
        .background(bgColor, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(borderColor, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard isAvail else { return }
            if isSelected {
                selectedModelIds.remove(model.id)
            } else {
                selectedModelIds.insert(model.id)
            }
        }
        .opacity(isAvail ? 1.0 : 0.55)
    }

    // MARK: - Actions
    private func launchBenchmark() {
        let sortedIds = availableModels.map(\.id).filter { selectedModelIds.contains($0) }
        guard !sortedIds.isEmpty else { return }

        let parsedSeed = UInt64(seedText.filter { $0.isNumber })
        let cacheOverride: Bool? = overridePromptCache == 0 ? nil : (overridePromptCache == 1)
        let kvOverride: Int? = overrideKVBits == -1 ? nil : overrideKVBits

        let options = BenchmarkRunOptions(
            runName: "\(suiteType.rawValue) (\(sortedIds.count) models)",
            suiteType: suiteType,
            customPrompt: customPrompt,
            maxTokens: maxTokens,
            iterations: iterations,
            includeWarmup: includeWarmup,
            seed: parsedSeed,
            useModelProfiles: useModelProfiles,
            profileLabel: profileLabel,
            overridePromptCaching: showABOverrides ? cacheOverride : nil,
            overrideKVBits: showABOverrides ? kvOverride : nil
        )

        environment.startBenchmark(modelIds: sortedIds, options: options)
    }

    private func exportResults(asJSON: Bool) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [asJSON ? .json : .commaSeparatedText]
        panel.nameFieldStringValue = asJSON ? "mlx_benchmarks.json" : "mlx_benchmarks.csv"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if asJSON {
                let data = try BenchmarkExportFormatter.exportJSON(results: filteredSortedResults)
                try data.write(to: url, options: [.atomic])
            } else {
                let csv = BenchmarkExportFormatter.exportCSV(results: filteredSortedResults)
                try csv.write(to: url, atomically: true, encoding: .utf8)
            }
            exportStatusMessage = String(localized: "benchmark.export.success")
        } catch {
            exportStatusMessage = error.localizedDescription
        }
    }
}
