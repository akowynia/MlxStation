import SwiftUI
import MLXCore
import MLXInference

public struct ModelsManagementView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var searchText: String = ""
    @UIState private var selectedVolumeId: UUID? = nil
    @UIState private var isScanningOllama: Bool = false
    @UIState private var ollamaModels: [OllamaDetectedModel] = []
    @UIState private var showOllamaScanner: Bool = false

    // Action dialog states
    @UIState private var modelToConfigure: RegisteredModelRecord?
    @UIState private var modelToMove: RegisteredModelRecord?
    @UIState private var modelToCopy: RegisteredModelRecord?
    @UIState private var modelToDelete: RegisteredModelRecord?
    @UIState private var targetVolumeId: UUID?
    @UIState private var isProcessingAction: Bool = false
    @UIState private var actionErrorMessage: String?
    @UIState private var showActionError: Bool = false

    // Convert / quantize dialog states
    @UIState private var showConvertSheet: Bool = false
    @UIState private var convertSourceModel: String = ""
    @UIState private var convertTargetModelId: String = ""
    @UIState private var convertBits: Int = 4
    @UIState private var convertGroupSize: Int = 64
    @UIState private var convertPoolId: UUID? = nil
    @UIState private var isConverting: Bool = false
    @UIState private var convertLogs: [String] = []
    @UIState private var convertError: String? = nil
    @UIState private var conversionService = ModelConversionService()
    @UIState private var conversionTask: Task<Void, Never>? = nil

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(localized: "models.title"))
                            .font(.largeTitle)
                            .fontWeight(.bold)
                        Text(String(localized: "models.subtitle"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        convertSourceModel = ""
                        convertTargetModelId = ""
                        convertLogs = []
                        convertError = nil
                        convertPoolId = environment.storageState.defaultVolume?.id ?? environment.storageState.volumes.first(where: { $0.isAvailable })?.id
                        showConvertSheet = true
                    } label: {
                        Label(String(localized: "models.convert.open_btn"), systemImage: "cpu")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        scanOllama()
                    } label: {
                        Label(String(localized: "models.ollama.scan_btn"), systemImage: "sparkle.magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                }

                // Ollama Scanner section if active
                if showOllamaScanner {
                    ollamaScannerSection
                }

                // Filter & Search bar
                HStack(spacing: 12) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(String(localized: "models.search.placeholder"), text: $searchText)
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
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    Picker(String(localized: "models.filter.volume"), selection: $selectedVolumeId) {
                        Text(String(localized: "models.filter.all_volumes")).tag(nil as UUID?)
                        ForEach(environment.storageState.volumes) { vol in
                            Text(vol.alias).tag(vol.id as UUID?)
                        }
                    }
                    .frame(width: 200)
                }

                // Models list
                if filteredModels.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "cube.box")
                            .font(.system(size: 40))
                            .foregroundStyle(.tertiary)
                        Text(String(localized: "models.empty"))
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text(String(localized: "models.empty.desc"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(filteredModels) { model in
                            modelCard(model)
                        }
                    }
                }
            }
            .padding(20)
        }
        .sheet(item: $modelToConfigure) { model in
            ModelConfigurationSheet(environment: environment, model: model)
        }
        .sheet(item: $modelToMove) { model in
            moveSheet(model)
        }
        .sheet(item: $modelToCopy) { model in
            copySheet(model)
        }
        .sheet(isPresented: $showConvertSheet) {
            convertSheet
        }
        .confirmationDialog(
            String(localized: "models.delete.confirm"),
            isPresented: Binding(get: { modelToDelete != nil }, set: { if !$0 { modelToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button(String(localized: "models.delete.btn"), role: .destructive) {
                if let m = modelToDelete {
                    executeDelete(m)
                }
            }
            Button(String(localized: "general.cancel"), role: .cancel) {
                modelToDelete = nil
            }
        } message: {
            Text(String(localized: "models.delete.warning") + " '\(modelToDelete?.id ?? "")'")
        }
        .alert(String(localized: "general.error"), isPresented: $showActionError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionErrorMessage ?? "")
        }
    }

    private var filteredModels: [RegisteredModelRecord] {
        environment.registeredModels.filter { model in
            let matchesSearch = searchText.isEmpty || model.id.localizedCaseInsensitiveContains(searchText)
            let matchesVolume = selectedVolumeId == nil || model.storagePoolId == selectedVolumeId
            return matchesSearch && matchesVolume
        }
    }

    @ViewBuilder
    private var ollamaScannerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(String(localized: "models.ollama.title"), systemImage: "bolt.horizontal.circle")
                    .font(.headline)
                Spacer()
                Button {
                    withAnimation { showOllamaScanner = false }
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }

            if isScanningOllama {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "models.ollama.scanning"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 8) {
                    TextField(String(localized: "models.ollama.custom_path_placeholder"), text: $environment.customOllamaPath)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)

                    Button(String(localized: "settings.python.browse")) {
                        chooseCustomOllamaFolder()
                    }
                    .controlSize(.small)

                    Button(String(localized: "models.ollama.rescan")) {
                        scanOllama()
                    }
                    .controlSize(.small)
                }

                if ollamaModels.isEmpty {
                    Text(String(localized: "models.ollama.not_found"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    Text(String(localized: "models.ollama.found_desc"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(ollamaModels) { detected in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(detected.name)
                                    .font(.subheadline)
                                    .fontWeight(.bold)
                                Text("MLX: \(detected.recommendedMLXModel)")
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                            }
                            Spacer()
                            if environment.registeredModels.contains(where: { $0.id == detected.recommendedMLXModel }) {
                                Label(String(localized: "models.ollama.already_imported"), systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            } else if environment.downloadState.isDownloading(modelId: detected.recommendedMLXModel) {
                                ProgressView().controlSize(.small)
                            } else {
                                Button(String(localized: "models.ollama.import_btn")) {
                                    environment.startDownload(modelId: detected.recommendedMLXModel)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(16)
        .background(Color.blue.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.blue.opacity(0.2), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func modelCard(_ model: RegisteredModelRecord) -> some View {
        let isLoaded = environment.activeModel == model.id
        let volumeAlias = environment.storageState.volumes.first(where: { $0.id == model.storagePoolId })?.alias ?? "Unknown"
        let sizeMB = Double(model.sizeBytes) / (1024.0 * 1024.0)
        let compatibility = environment.compatibilityForModel(model)
        let llmFitEstimate = environment.estimateLLMFit(for: model)
        let profile = environment.profileForModel(model.id)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(model.id)
                            .font(.headline)
                            .fontWeight(.semibold)
                        if isLoaded {
                            HStack(spacing: 4) {
                                Circle().fill(.green).frame(width: 8, height: 8)
                                let engineTag = environment.loadedEngineType == .pythonMLX ? "Python" : "Swift"
                                Text("\(String(localized: "models.status.loaded")) (\(engineTag))")
                                    .font(.caption2)
                                    .fontWeight(.bold)
                                    .foregroundStyle(.green)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.12), in: Capsule())
                        }
                    }

                    HStack(spacing: 8) {
                        Label(volumeAlias, systemImage: "internaldrive")
                        if let q = model.quantization {
                            Text("•")
                            Text(q)
                        }
                        Text("•")
                        Text(String(format: "%.1f GB", sizeMB / 1024.0))
                        if let ctx = model.contextLength {
                            Text("•")
                            Text("\(ctx / 1024)k ctx")
                        }
                        Text("•")
                        HStack(spacing: 3) {
                            Image(systemName: compatibility.isNativeSwiftSupported ? "bolt.fill" : "shippingbox.fill")
                            Text(compatibility.isNativeSwiftSupported ? String(localized: "models.badge.native_swift") : String(localized: "models.badge.python_mlx"))
                        }
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(compatibility.isNativeSwiftSupported ? Color.purple.opacity(0.12) : Color.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(compatibility.isNativeSwiftSupported ? Color.purple : Color.orange)

                        LLMFitBadgeView(estimate: llmFitEstimate, compact: true)

                        if let kv = profile.kvBits {
                            Text("KV \(kv)bit")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.teal.opacity(0.12), in: Capsule())
                                .foregroundStyle(.teal)
                        }
                        if profile.draftModelId != nil {
                            Text("Draft")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.12), in: Capsule())
                                .foregroundStyle(.indigo)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                // Load/Unload button
                if isLoaded {
                    Button(role: .destructive) {
                        Task {
                            do {
                                try await environment.unloadModel()
                            } catch {
                                await MainActor.run {
                                    self.actionErrorMessage = error.localizedDescription
                                    self.showActionError = true
                                }
                            }
                        }
                    } label: {
                        Label(String(localized: "models.btn.unload"), systemImage: "eject.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        Task {
                            do {
                                try await environment.loadModel(modelId: model.id)
                            } catch {
                                await MainActor.run {
                                    self.actionErrorMessage = error.localizedDescription
                                    self.showActionError = true
                                }
                            }
                        }
                    } label: {
                        Label(String(localized: "models.btn.load"), systemImage: "bolt.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            Divider()

            // Card footer with management actions
            HStack(spacing: 12) {
                Button {
                    modelToConfigure = model
                } label: {
                    Label(String(localized: "models.btn.configure"), systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)

                Button {
                    modelToMove = model
                    targetVolumeId = environment.storageState.volumes.first(where: { $0.id != model.storagePoolId })?.id
                } label: {
                    Label(String(localized: "models.btn.move"), systemImage: "arrow.right.doc.on.clipboard")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)

                Button {
                    modelToCopy = model
                    targetVolumeId = environment.storageState.volumes.first(where: { $0.id != model.storagePoolId })?.id
                } label: {
                    Label(String(localized: "models.btn.copy"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)

                Spacer()

                Button(role: .destructive) {
                    modelToDelete = model
                } label: {
                    Label(String(localized: "models.btn.delete"), systemImage: "trash")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isLoaded ? Color.green.opacity(0.4) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func moveSheet(_ model: RegisteredModelRecord) -> some View {
        VStack(spacing: 16) {
            Text(String(localized: "models.move.title"))
                .font(.headline)
            Text(String(localized: "models.move.desc") + " '\(model.id)'")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker(String(localized: "models.target_volume"), selection: $targetVolumeId) {
                ForEach(environment.storageState.volumes.filter { $0.id != model.storagePoolId }) { vol in
                    Text("\(vol.alias) (\(vol.freeSpaceBytes / (1024*1024*1024)) GB free)").tag(vol.id as UUID?)
                }
            }

            HStack {
                Button(String(localized: "general.cancel")) {
                    modelToMove = nil
                }
                .buttonStyle(.bordered)

                Button(String(localized: "models.btn.move")) {
                    if let target = targetVolumeId {
                        executeMove(model: model, to: target)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(targetVolumeId == nil || isProcessingAction)
            }
        }
        .padding(24)
        .frame(minWidth: 380)
    }

    @ViewBuilder
    private func copySheet(_ model: RegisteredModelRecord) -> some View {
        VStack(spacing: 16) {
            Text(String(localized: "models.copy.title"))
                .font(.headline)
            Text(String(localized: "models.copy.desc") + " '\(model.id)'")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker(String(localized: "models.target_volume"), selection: $targetVolumeId) {
                ForEach(environment.storageState.volumes.filter { $0.id != model.storagePoolId }) { vol in
                    Text("\(vol.alias) (\(vol.freeSpaceBytes / (1024*1024*1024)) GB free)").tag(vol.id as UUID?)
                }
            }

            HStack {
                Button(String(localized: "general.cancel")) {
                    modelToCopy = nil
                }
                .buttonStyle(.bordered)

                Button(String(localized: "models.btn.copy")) {
                    if let target = targetVolumeId {
                        executeCopy(model: model, to: target)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(targetVolumeId == nil || isProcessingAction)
            }
        }
        .padding(24)
        .frame(minWidth: 380)
    }

    private func scanOllama() {
        showOllamaScanner = true
        isScanningOllama = true
        let customPath = environment.customOllamaPath
        Task {
            let installedIds = Set(environment.registeredModels.map { $0.id })
            let found = environment.ollamaScanner.scanModels(installedMLXModelIds: installedIds, customPath: customPath)
            await MainActor.run {
                self.ollamaModels = found
                self.isScanningOllama = false
                environment.logger.info("Ollama scan finished. Found \(found.count) models.", subsystem: "Ollama")
            }
        }
    }

    private func chooseCustomOllamaFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "common.choose")
        if panel.runModal() == .OK, let url = panel.url {
            environment.customOllamaPath = url.path
            scanOllama()
        }
    }

    private func executeDelete(_ model: RegisteredModelRecord) {
        Task {
            do {
                try await environment.deleteModel(modelId: model.id)
                await MainActor.run {
                    self.modelToDelete = nil
                }
            } catch {
                await MainActor.run {
                    self.actionErrorMessage = error.localizedDescription
                    self.showActionError = true
                    self.modelToDelete = nil
                }
            }
        }
    }

    private func executeMove(model: RegisteredModelRecord, to target: UUID) {
        isProcessingAction = true
        Task {
            do {
                try await environment.moveModel(modelId: model.id, to: target)
                await MainActor.run {
                    self.isProcessingAction = false
                    self.modelToMove = nil
                }
            } catch {
                await MainActor.run {
                    self.isProcessingAction = false
                    self.actionErrorMessage = error.localizedDescription
                    self.showActionError = true
                    self.modelToMove = nil
                }
            }
        }
    }

    private func executeCopy(model: RegisteredModelRecord, to target: UUID) {
        isProcessingAction = true
        Task {
            do {
                try await environment.copyModel(modelId: model.id, to: target)
                await MainActor.run {
                    self.isProcessingAction = false
                    self.modelToCopy = nil
                }
            } catch {
                await MainActor.run {
                    self.isProcessingAction = false
                    self.actionErrorMessage = error.localizedDescription
                    self.showActionError = true
                    self.modelToCopy = nil
                }
            }
        }
    }

    @ViewBuilder
    private var convertSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(String(localized: "models.convert.title"))
                    .font(.title3)
                    .fontWeight(.bold)
                Spacer()
                Button {
                    if !isConverting {
                        showConvertSheet = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(isConverting)
            }

            Text(String(localized: "models.convert.desc"))
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "models.convert.source_label"))
                    .font(.subheadline)
                HStack(spacing: 8) {
                    TextField("meta-llama/Llama-3.2-1B-Instruct", text: $convertSourceModel)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isConverting)
                    Button(String(localized: "settings.python.browse")) {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            convertSourceModel = url.path
                        }
                    }
                    .disabled(isConverting)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "models.convert.target_id_label"))
                    .font(.subheadline)
                TextField("local-mlx/custom-4bit", text: $convertTargetModelId)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isConverting)
            }

            HStack(spacing: 16) {
                Picker(String(localized: "models.convert.bits"), selection: $convertBits) {
                    Text("4-bit").tag(4)
                    Text("6-bit").tag(6)
                    Text("8-bit").tag(8)
                }
                .disabled(isConverting)

                Picker(String(localized: "models.convert.group_size"), selection: $convertGroupSize) {
                    Text("32").tag(32)
                    Text("64").tag(64)
                    Text("128").tag(128)
                }
                .disabled(isConverting)
            }

            Picker(String(localized: "models.target_volume"), selection: $convertPoolId) {
                ForEach(environment.storageState.volumes.filter(\.isAvailable)) { vol in
                    Text("\(vol.alias) (\(vol.freeSpaceBytes / (1024 * 1024 * 1024)) GB free)")
                        .tag(vol.id as UUID?)
                }
            }
            .disabled(isConverting)

            if !convertLogs.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(convertLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(height: 140)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            if let err = convertError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                if isConverting {
                    Button(role: .destructive) {
                        conversionTask?.cancel()
                        Task { await conversionService.cancel() }
                    } label: {
                        Text(String(localized: "general.cancel"))
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button(String(localized: "general.cancel")) {
                        showConvertSheet = false
                    }
                    .buttonStyle(.bordered)

                    Button(String(localized: "models.convert.start_btn")) {
                        startConversion()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        convertSourceModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || convertTargetModelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || convertPoolId == nil
                    )
                }
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private func startConversion() {
        guard let poolId = convertPoolId else { return }
        let trimmedSource = convertSourceModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = convertTargetModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        let req = ModelConversionRequest(
            sourceModel: trimmedSource,
            targetModelId: trimmedTarget,
            bits: convertBits,
            groupSize: convertGroupSize,
            targetPoolId: poolId
        )

        isConverting = true
        convertError = nil
        convertLogs = []

        let customPython = environment.customPythonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let customPythonURL = customPython.isEmpty ? nil : URL(fileURLWithPath: customPython)

        conversionTask = Task {
            let hfToken = try? await environment.secretStore.get(.huggingFaceToken)
            do {
                let stream = conversionService.convertModel(
                    request: req,
                    storagePoolManager: environment.storageManager,
                    customPythonURL: customPythonURL,
                    hfToken: hfToken
                )
                for try await line in stream {
                    await MainActor.run {
                        convertLogs.append(line)
                        if convertLogs.count > 400 {
                            convertLogs.removeFirst(convertLogs.count - 400)
                        }
                    }
                }
                await environment.refreshModels()
                await environment.refreshVolumes()
                await MainActor.run {
                    isConverting = false
                }
            } catch {
                await MainActor.run {
                    isConverting = false
                    convertError = error.localizedDescription
                }
            }
        }
    }
}
