import SwiftUI
import MLXCore

public struct ModelConfigurationSheet: View {
    @Bindable var environment: AppEnvironment
    public let model: RegisteredModelRecord
    @Environment(\.dismiss) private var dismiss

    @UIState private var profile: ModelProfileRecord
    @UIState private var selectedTab: Int = 0
    @UIState private var stopSequenceDraft: String = ""
    @UIState private var seedText: String = ""
    @UIState private var statusBanner: String? = nil
    @UIState private var isSaving: Bool = false

    private let contextOptions: [(label: String, tokens: Int?)] = [
        ("Global", nil),
        ("4k", 4096),
        ("8k", 8192),
        ("16k", 16384),
        ("32k", 32768),
        ("64k", 65536),
        ("128k", 131072),
        ("256k", 262144)
    ]

    public init(environment: AppEnvironment, model: RegisteredModelRecord) {
        self.environment = environment
        self.model = model
        let existing = environment.profileForModel(model.id)
        self._profile = UIState(initialValue: existing)
        self._seedText = UIState(initialValue: existing.seed.map { String($0) } ?? "")
    }

    private var availableDraftCandidates: [RegisteredModelRecord] {
        environment.registeredModels.filter { candidate in
            candidate.id != model.id && environment.isModelAvailable(candidate)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "model_config.title"))
                        .font(.title3)
                        .fontWeight(.bold)
                    Text(model.id)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                LLMFitBadgeView(estimate: previewLLMFitEstimate, compact: false)
            }
            .padding(16)

            Divider()

            Picker("", selection: $selectedTab) {
                Text(String(localized: "model_config.tab.sampling")).tag(0)
                Text(String(localized: "model_config.tab.engine")).tag(1)
                Text(String(localized: "model_config.tab.prompt")).tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if selectedTab == 0 {
                        samplingAndPenaltiesTab
                    } else if selectedTab == 1 {
                        engineAndPerformanceTab
                    } else {
                        systemPromptAndPresetsTab
                    }
                }
                .padding(16)
            }

            if let banner = statusBanner {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(banner)
                        .font(.caption)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.1))
            }

            Divider()

            // Footer actions
            HStack {
                Button(String(localized: "model_config.btn.reset")) {
                    resetToDefaults()
                }
                .buttonStyle(.bordered)

                Button(String(localized: "model_config.btn.import_config")) {
                    importFromModelConfig()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button(String(localized: "general.cancel")) {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button(String(localized: "model_config.btn.save")) {
                    saveChanges()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)
            }
            .padding(16)
        }
        .frame(width: 660, height: 590)
    }

    private var previewLLMFitEstimate: LLMFitEstimate {
        environment.llmFitEstimator.estimate(
            modelId: model.id,
            sizeBytes: model.sizeBytes,
            quantization: model.quantization,
            contextLength: profile.contextLength ?? environment.selectedContextLength,
            kvBits: profile.kvBits,
            hardware: environment.hardwareProfile,
            calibrationMultiplier: environment.llmFitCalibrationFactor
        )
    }

    // MARK: - Tab 1: Sampling & Penalties
    private var samplingAndPenaltiesTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionCard(title: String(localized: "model_config.section.sampling")) {
                sliderRow(
                    label: String(localized: "chat.params.temperature"),
                    valueText: String(format: "%.2f", profile.temperature),
                    value: $profile.temperature,
                    range: 0.0...2.0,
                    step: 0.05
                )

                sliderRow(
                    label: String(localized: "chat.params.top_p"),
                    valueText: String(format: "%.2f", profile.topP),
                    value: $profile.topP,
                    range: 0.05...1.0,
                    step: 0.05
                )

                intSliderRow(
                    label: String(localized: "model_config.top_k"),
                    valueText: profile.topK == 0 ? "Off" : "\(profile.topK)",
                    value: $profile.topK,
                    range: 0...200,
                    step: 5
                )

                sliderRow(
                    label: String(localized: "model_config.min_p"),
                    valueText: String(format: "%.2f", profile.minP),
                    value: $profile.minP,
                    range: 0.0...0.5,
                    step: 0.01
                )

                sliderRow(
                    label: String(localized: "model_config.xtc_prob"),
                    valueText: String(format: "%.2f", profile.xtcProbability),
                    value: $profile.xtcProbability,
                    range: 0.0...1.0,
                    step: 0.05
                )

                if profile.xtcProbability > 0 {
                    sliderRow(
                        label: String(localized: "model_config.xtc_threshold"),
                        valueText: String(format: "%.2f", profile.xtcThreshold),
                        value: $profile.xtcThreshold,
                        range: 0.0...0.5,
                        step: 0.02
                    )
                }

                intSliderRow(
                    label: String(localized: "chat.params.max_tokens"),
                    valueText: "\(profile.maxTokens)",
                    value: $profile.maxTokens,
                    range: 256...16384,
                    step: 256
                )
            }

            sectionCard(title: String(localized: "model_config.section.penalties")) {
                sliderRow(
                    label: String(localized: "model_config.repetition_penalty"),
                    valueText: String(format: "%.2f", profile.repetitionPenalty),
                    value: $profile.repetitionPenalty,
                    range: 0.8...1.6,
                    step: 0.02
                )

                sliderRow(
                    label: String(localized: "model_config.presence_penalty"),
                    valueText: String(format: "%.2f", profile.presencePenalty),
                    value: $profile.presencePenalty,
                    range: -1.0...2.0,
                    step: 0.05
                )

                sliderRow(
                    label: String(localized: "model_config.frequency_penalty"),
                    valueText: String(format: "%.2f", profile.frequencyPenalty),
                    value: $profile.frequencyPenalty,
                    range: -1.0...2.0,
                    step: 0.05
                )

                intSliderRow(
                    label: String(localized: "model_config.penalty_window"),
                    valueText: "\(profile.repetitionContextSize) tok",
                    value: Binding(
                        get: { profile.repetitionContextSize },
                        set: { val in
                            profile.repetitionContextSize = val
                            profile.presenceContextSize = val
                            profile.frequencyContextSize = val
                        }
                    ),
                    range: 8...256,
                    step: 8
                )
            }

            sectionCard(title: String(localized: "model_config.section.seed_stops")) {
                HStack {
                    Text(String(localized: "model_config.seed"))
                        .font(.subheadline)
                    Spacer()
                    TextField("Random", text: $seedText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 140)
                        .onChange(of: seedText) { _, newValue in
                            let filtered = newValue.filter { $0.isNumber }
                            if filtered != newValue {
                                seedText = filtered
                            }
                            profile.seed = Int64(filtered)
                        }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "model_config.stop_sequences"))
                        .font(.subheadline)
                    HStack {
                        TextField("<|eot_id|>", text: $stopSequenceDraft)
                            .textFieldStyle(.roundedBorder)
                        Button(String(localized: "model_config.add_stop")) {
                            let trimmed = stopSequenceDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                var list = profile.stopSequences
                                if !list.contains(trimmed) {
                                    list.append(trimmed)
                                    profile.stopSequences = list
                                }
                                stopSequenceDraft = ""
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    if !profile.stopSequences.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(profile.stopSequences, id: \.self) { seq in
                                    HStack(spacing: 4) {
                                        Text(seq)
                                            .font(.caption.monospaced())
                                        Button {
                                            profile.stopSequences = profile.stopSequences.filter { $0 != seq }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: Engine, Memory & Performance
    private var engineAndPerformanceTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionCard(title: String(localized: "model_config.section.engine")) {
                HStack {
                    Text(String(localized: "model_config.preferred_engine"))
                        .font(.subheadline)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { profile.preferredEngineOption },
                        set: { profile.preferredEngineOption = $0 }
                    )) {
                        Text("Auto").tag(PreferredEngineOption.auto)
                        Text("Native Swift MLX").tag(PreferredEngineOption.nativeSwift)
                        Text("Python MLX-LM").tag(PreferredEngineOption.pythonMLX)
                    }
                    .frame(width: 200)
                }

                HStack {
                    Text(String(localized: "model_config.context_override"))
                        .font(.subheadline)
                    Spacer()
                    Picker("", selection: $profile.contextLength) {
                        ForEach(contextOptions, id: \.label) { opt in
                            Text(opt.label).tag(opt.tokens)
                        }
                    }
                    .frame(width: 140)
                }

                Toggle(String(localized: "model_config.prompt_caching"), isOn: $profile.promptCachingEnabled)
                    .toggleStyle(.switch)
                Toggle(String(localized: "model_config.wired_limit"), isOn: $profile.wiredMemoryLimitEnabled)
                    .toggleStyle(.switch)
                Toggle(String(localized: "model_config.warmup_on_load"), isOn: $profile.warmupOnLoad)
                    .toggleStyle(.switch)

                HStack {
                    Text(String(localized: "model_config.thinking_mode"))
                        .font(.subheadline)
                    Spacer()
                    Picker("", selection: $profile.enableThinking) {
                        Text("Auto").tag(nil as Bool?)
                        Text("Enabled").tag(Optional(true))
                        Text("Disabled").tag(Optional(false))
                    }
                    .frame(width: 140)
                }

                HStack {
                    Text(String(localized: "model_config.structured_decoding_mode"))
                        .font(.subheadline)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { profile.structuredDecodingModeOption },
                        set: { profile.structuredDecodingModeOption = $0 }
                    )) {
                        Text(String(localized: "model_config.structured.auto")).tag(StructuredDecodingMode.auto)
                        Text(String(localized: "model_config.structured.strict")).tag(StructuredDecodingMode.strictGrammar)
                        Text(String(localized: "model_config.structured.repair")).tag(StructuredDecodingMode.repairOnly)
                    }
                    .frame(width: 170)
                }

                Toggle(String(localized: "model_config.pin_in_memory"), isOn: $profile.pinInMemory)
                    .toggleStyle(.switch)
            }

            sectionCard(title: String(localized: "model_config.section.kv_cache")) {
                HStack {
                    Text(String(localized: "model_config.kv_bits"))
                        .font(.subheadline)
                    Spacer()
                    Picker("", selection: $profile.kvBits) {
                        Text("FP16 / BF16 (Off)").tag(nil as Int?)
                        Text("8-bit").tag(Optional(8))
                        Text("4-bit").tag(Optional(4))
                    }
                    .frame(width: 170)
                }

                if profile.kvBits != nil {
                    HStack {
                        Text(String(localized: "model_config.kv_group_size"))
                            .font(.subheadline)
                        Spacer()
                        Picker("", selection: $profile.kvGroupSize) {
                            Text("32").tag(32)
                            Text("64").tag(64)
                            Text("128").tag(128)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                    }

                    intSliderRow(
                        label: String(localized: "model_config.quantized_kv_start"),
                        valueText: "\(profile.quantizedKVStart)",
                        value: $profile.quantizedKVStart,
                        range: 0...8192,
                        step: 256
                    )
                }

                intSliderRow(
                    label: String(localized: "model_config.prefill_step_size"),
                    valueText: "\(profile.prefillStepSize)",
                    value: $profile.prefillStepSize,
                    range: 512...4096,
                    step: 512
                )
            }

            sectionCard(title: String(localized: "model_config.section.speculative")) {
                Text(String(localized: "model_config.speculative_desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Text(String(localized: "model_config.draft_model"))
                        .font(.subheadline)
                    Spacer()
                    Picker("", selection: $profile.draftModelId) {
                        Text("None").tag(nil as String?)
                        ForEach(availableDraftCandidates) { candidate in
                            Text(candidate.id).tag(Optional(candidate.id))
                        }
                    }
                    .frame(width: 280)
                }

                if profile.draftModelId != nil {
                    intSliderRow(
                        label: String(localized: "model_config.num_draft_tokens"),
                        valueText: "\(profile.numDraftTokens)",
                        value: $profile.numDraftTokens,
                        range: 1...8,
                        step: 1
                    )
                }
            }

            sectionCard(title: String(localized: "model_config.section.lora")) {
                Text(String(localized: "model_config.lora.desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    TextField(
                        String(localized: "model_config.lora.placeholder"),
                        text: Binding(
                            get: { profile.adapterPath ?? "" },
                            set: { newValue in
                                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                profile.adapterPath = trimmed.isEmpty ? nil : trimmed
                            }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())

                    Button(String(localized: "settings.python.browse")) {
                        chooseLoRAAdapterFolder()
                    }
                    .controlSize(.small)

                    if profile.adapterPath != nil {
                        Button(String(localized: "model_config.lora.clear")) {
                            profile.adapterPath = nil
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: System Prompt & Presets
    private var systemPromptAndPresetsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionCard(title: String(localized: "model_config.section.presets")) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                    presetButton(.balanced, title: String(localized: "model_config.preset.balanced"), icon: "scalemass")
                    presetButton(.maxSpeed, title: String(localized: "model_config.preset.max_speed"), icon: "hare")
                    presetButton(.coding, title: String(localized: "model_config.preset.coding"), icon: "chevron.left.forwardslash.chevron.right")
                    presetButton(.creative, title: String(localized: "model_config.preset.creative"), icon: "paintbrush")
                    presetButton(.longContextLowRAM, title: String(localized: "model_config.preset.low_ram"), icon: "memorychip")
                }
            }

            sectionCard(title: String(localized: "model_config.section.system_prompt")) {
                Text(String(localized: "model_config.system_prompt_desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $profile.systemPrompt)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 160)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                    )
            }
        }
    }

    // MARK: - Helpers
    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private func sliderRow(label: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.subheadline)
                Spacer()
                Text(valueText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    private func intSliderRow(label: String, valueText: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.subheadline)
                Spacer()
                Text(valueText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { value.wrappedValue = Int($0.rounded()) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: Double(step)
            )
        }
    }

    private func presetButton(_ preset: ModelProfilePreset, title: String, icon: String) -> some View {
        Button {
            profile.applyPreset(preset)
            statusBanner = title
        } label: {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }

    private func saveChanges() {
        isSaving = true
        Task {
            try? await environment.saveModelProfile(profile)
            await MainActor.run {
                isSaving = false
                dismiss()
            }
        }
    }

    private func resetToDefaults() {
        profile = ModelProfileRecord.defaultProfile(forModelId: model.id)
        seedText = ""
        Task {
            try? await environment.resetModelProfile(modelId: model.id)
        }
        statusBanner = String(localized: "model_config.status.reset")
    }

    private func chooseLoRAAdapterFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "common.choose")
        if panel.runModal() == .OK, let url = panel.url {
            profile.adapterPath = url.path
        }
    }

    private func importFromModelConfig() {
        Task {
            if let imported = await environment.importModelDefaultsFromDisk(modelId: model.id) {
                await MainActor.run {
                    profile.temperature = imported.temperature
                    profile.topP = imported.topP
                    profile.topK = imported.topK
                    profile.minP = imported.minP
                    profile.repetitionPenalty = imported.repetitionPenalty
                    statusBanner = String(localized: "model_config.status.imported")
                }
            } else {
                await MainActor.run {
                    statusBanner = String(localized: "model_config.status.no_config_found")
                }
            }
        }
    }
}
