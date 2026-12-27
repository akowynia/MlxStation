import SwiftUI
import AppKit
import Charts
import MLXCore
import MLXInference

public struct LoRATrainingView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var selectedModelId: String = ""
    @UIState private var datasetDirectoryPath: String = ""
    @UIState private var validationResult: LoRADatasetValidationResult? = nil
    @UIState private var adapterName: String = "custom-lora"
    @UIState private var loraRank: Int = 8
    @UIState private var numLayers: Int = 16
    @UIState private var learningRateText: String = "1e-5"
    @UIState private var batchSize: Int = 2
    @UIState private var iterations: Int = 200
    @UIState private var useQLoRA: Bool = false

    @UIState private var jobs: [LoRAJobRecord] = []
    @UIState private var selectedJobId: String? = nil
    @UIState private var fusedOutputModelId: String = ""
    @UIState private var statusMessage: String? = nil
    @UIState private var errorMessage: String? = nil
    @UIState private var isFusing: Bool = false
    @UIState private var pollTask: Task<Void, Never>? = nil

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    private var selectedJob: LoRAJobRecord? {
        jobs.first(where: { $0.id == selectedJobId }) ?? jobs.first
    }

    public var body: some View {
        HSplitView {
            configurationPane
                .frame(minWidth: 320, idealWidth: 360, maxWidth: 440)

            monitoringPane
                .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task {
            await environment.refreshModels()
            if selectedModelId.isEmpty {
                selectedModelId = environment.registeredModels.first?.id ?? ""
            }
            await refreshJobs()
            startPolling()
        }
        .onDisappear {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private var configurationPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(String(localized: "lora.title"))
                    .font(.title2)
                    .fontWeight(.semibold)

                GroupBox(String(localized: "lora.section.model_dataset")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker(String(localized: "lora.field.base_model"), selection: $selectedModelId) {
                            ForEach(environment.registeredModels, id: \.id) { model in
                                Text(model.id).tag(model.id)
                            }
                        }

                        HStack {
                            TextField(String(localized: "lora.field.dataset_dir"), text: $datasetDirectoryPath)
                                .textFieldStyle(.roundedBorder)
                            Button(String(localized: "lora.btn.browse")) {
                                chooseDatasetDirectory()
                            }
                            .buttonStyle(.bordered)
                        }

                        if let val = validationResult {
                            HStack(spacing: 6) {
                                Image(systemName: val.isValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(val.isValid ? .green : .red)
                                if val.isValid {
                                    Text(String(format: String(localized: "lora.dataset.valid"), val.format.rawValue, val.trainLineCount, val.validLineCount))
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                } else {
                                    Text(val.errors.first ?? String(localized: "lora.dataset.invalid"))
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                            }
                        }

                        TextField(String(localized: "lora.field.adapter_name"), text: $adapterName)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(6)
                }

                GroupBox(String(localized: "lora.section.hyperparams")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Stepper(String(format: String(localized: "lora.field.rank"), loraRank), value: $loraRank, in: 2...128, step: 2)
                        Stepper(String(format: String(localized: "lora.field.layers"), numLayers), value: $numLayers, in: 1...128)
                        Stepper(String(format: String(localized: "lora.field.batch_size"), batchSize), value: $batchSize, in: 1...32)
                        Stepper(String(format: String(localized: "lora.field.iterations"), iterations), value: $iterations, in: 10...20000, step: 50)

                        HStack {
                            Text(String(localized: "lora.field.learning_rate"))
                            Spacer()
                            TextField("1e-5", text: $learningRateText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 110)
                        }

                        Toggle(String(localized: "lora.field.qlora"), isOn: $useQLoRA)
                            .toggleStyle(.switch)
                    }
                    .padding(6)
                }

                HStack(spacing: 10) {
                    Button {
                        startTraining()
                    } label: {
                        Label(String(localized: "lora.btn.start"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedModelId.isEmpty || datasetDirectoryPath.isEmpty || !(validationResult?.isValid ?? false))

                    if let job = selectedJob, job.state == .running {
                        Button(role: .destructive) {
                            cancelJob(job.id)
                        } label: {
                            Label(String(localized: "lora.btn.stop"), systemImage: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if let msg = statusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if let err = errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(16)
        }
    }

    private var monitoringPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let job = selectedJob {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(job.adapterName) · \(job.modelId)")
                            .font(.headline)
                        Text(String(format: String(localized: "lora.job.status"), job.state.rawValue.uppercased()))
                            .font(.caption)
                            .foregroundStyle(job.state == .completed ? .green : (job.state == .failed ? .red : .secondary))
                    }
                    Spacer()
                    if job.state == .completed {
                        Button {
                            attachAdapterToProfile(job)
                        } label: {
                            Label(String(localized: "lora.btn.attach_profile"), systemImage: "link.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                // Live loss chart using Swift Charts
                GroupBox(String(localized: "lora.chart.loss_title")) {
                    if job.metrics.isEmpty {
                        Text(String(localized: "lora.chart.empty"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        Chart {
                            ForEach(job.metrics, id: \.iteration) { point in
                                if let train = point.trainLoss {
                                    LineMark(
                                        x: .value("Iter", point.iteration),
                                        y: .value("Loss", train)
                                    )
                                    .foregroundStyle(by: .value("Series", "Train Loss"))
                                }
                                if let val = point.valLoss {
                                    PointMark(
                                        x: .value("Iter", point.iteration),
                                        y: .value("Loss", val)
                                    )
                                    .foregroundStyle(by: .value("Series", "Val Loss"))
                                }
                            }
                        }
                        .frame(minHeight: 180, maxHeight: 240)
                        .padding(.top, 6)
                    }
                }

                // Latest metrics summary
                if let latest = job.metrics.last {
                    HStack(spacing: 16) {
                        metricBadge(title: "Iter", value: "\(latest.iteration)")
                        if let tl = latest.trainLoss {
                            metricBadge(title: "Train Loss", value: String(format: "%.4f", tl))
                        }
                        if let vl = latest.valLoss {
                            metricBadge(title: "Val Loss", value: String(format: "%.4f", vl))
                        }
                        if let tps = latest.tokensPerSec {
                            metricBadge(title: "tok/s", value: String(format: "%.1f", tps))
                        }
                        if let mem = latest.peakMemoryGB {
                            metricBadge(title: "Peak Mem", value: String(format: "%.2f GB", mem))
                        }
                    }
                }

                // Fuse action for completed adapters
                if job.state == .completed {
                    GroupBox(String(localized: "lora.section.fuse")) {
                        HStack {
                            TextField(String(localized: "lora.field.fused_model_id"), text: $fusedOutputModelId)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                fuseAdapter(job)
                            } label: {
                                Label(String(localized: "lora.btn.fuse"), systemImage: "square.stack.3d.up")
                            }
                            .buttonStyle(.bordered)
                            .disabled(isFusing || fusedOutputModelId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .padding(4)
                    }
                }

                // Recent redacted logs
                GroupBox(String(localized: "lora.section.logs")) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(job.recentLogs.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 120)
                }
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "lora.jobs.empty"))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
    }

    private func metricBadge(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.monospacedDigit().weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func chooseDatasetDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            datasetDirectoryPath = url.path
            validationResult = LoRADatasetValidator.validateDatasetDirectory(url)
        }
    }

    private func startTraining() {
        errorMessage = nil
        statusMessage = nil
        guard let lr = Double(learningRateText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            errorMessage = String(localized: "lora.error.invalid_lr")
            return
        }
        let config = LoRATrainingConfig(
            modelId: selectedModelId,
            datasetDirectoryPath: datasetDirectoryPath,
            adapterName: adapterName.trimmingCharacters(in: .whitespacesAndNewlines),
            loraRank: loraRank,
            numLayers: numLayers,
            learningRate: lr,
            batchSize: batchSize,
            iterations: iterations,
            useQLoRA: useQLoRA
        )

        Task {
            do {
                let modelURL = try await environment.storageManager.resolveModelPath(modelId: selectedModelId)
                let customPython = environment.customPythonPath.isEmpty ? nil : URL(fileURLWithPath: environment.customPythonPath)
                let job = try await environment.loraTrainingService.startTraining(
                    config: config,
                    modelPath: modelURL.path,
                    storagePoolManager: environment.storageManager,
                    customPythonURL: customPython
                )
                await refreshJobs()
                await MainActor.run {
                    self.selectedJobId = job.id
                    self.statusMessage = String(localized: "lora.status.started")
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 320)
                }
            }
        }
    }

    private func cancelJob(_ id: String) {
        Task {
            _ = await environment.loraTrainingService.cancelJob(id: id)
            await refreshJobs()
        }
    }

    private func attachAdapterToProfile(_ job: LoRAJobRecord) {
        Task {
            do {
                try await environment.attachLoRAAdapter(modelId: job.modelId, adapterPath: job.adapterOutputPath)
                await MainActor.run {
                    self.statusMessage = String(format: String(localized: "lora.status.attached"), job.modelId)
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 300)
                }
            }
        }
    }

    private func fuseAdapter(_ job: LoRAJobRecord) {
        let outId = fusedOutputModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !outId.isEmpty else { return }
        isFusing = true
        errorMessage = nil
        statusMessage = nil

        Task {
            do {
                let modelURL = try await environment.storageManager.resolveModelPath(modelId: job.modelId)
                let customPython = environment.customPythonPath.isEmpty ? nil : URL(fileURLWithPath: environment.customPythonPath)
                _ = try await environment.loraTrainingService.fuseAdapter(
                    modelPath: modelURL.path,
                    adapterPath: job.adapterOutputPath,
                    outputModelId: outId,
                    targetPoolId: nil,
                    storagePoolManager: environment.storageManager,
                    customPythonURL: customPython
                )
                await MainActor.run {
                    self.statusMessage = String(format: String(localized: "lora.status.fused"), outId)
                    self.isFusing = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = SecretRedactor.redact(error.localizedDescription, maxLength: 320)
                    self.isFusing = false
                }
            }
        }
    }

    private func refreshJobs() async {
        let list = await environment.loraTrainingService.listJobs()
        await MainActor.run {
            self.jobs = list
            if self.selectedJobId == nil {
                self.selectedJobId = list.first?.id
            }
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                await refreshJobs()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }
}
