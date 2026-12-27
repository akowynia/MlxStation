import SwiftUI
import MLXHub
import MLXCore

public struct HFModelExplorerView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var searchText: String = ""
    @UIState private var selectedCategory: HFModelCategory = .all
    @UIState private var selectedQuantization: QuantizationFilter = .all
    @UIState private var selectedSort: ModelSortOption = .downloads
    @UIState private var selectedFamily: HFModelFamily = .all
    @UIState private var selectedParameterRange: HFParameterRange = .all
    @UIState private var selectedRAMFit: RAMFitFilter = .all
    @UIState private var selectedAuthorPreset: AuthorPreset = .all
    @UIState private var customAuthor: String = ""
    @UIState private var hideInstalled: Bool = false
    @UIState private var hideGated: Bool = false
    @UIState private var viewMode: ExplorerViewMode = .cards
    @UIState private var pageSize: PageSizeOption = .hundred
    @UIState private var showAdvancedFilters: Bool = false

    @UIState private var models: [HFModelCard] = []
    @UIState private var nextPageURL: URL?
    @UIState private var isLoading: Bool = false
    @UIState private var isLoadingMore: Bool = false
    @UIState private var errorMessage: String?
    @UIState private var alertMessage: String?
    @UIState private var showAlert: Bool = false
    @UIState private var selectedCardForDetails: HFModelCard?

    @UIState private var searchTask: Task<Void, Never>?
    @UIState private var activeRequestId: UUID = UUID()

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    private var effectiveAuthor: String? {
        let custom = customAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        let preset = selectedAuthorPreset.rawValue
        return preset.isEmpty ? nil : preset
    }

    private var activeFilterCount: Int {
        var count = 0
        if selectedQuantization != .all { count += 1 }
        if selectedFamily != .all { count += 1 }
        if selectedParameterRange != .all { count += 1 }
        if selectedRAMFit != .all { count += 1 }
        if effectiveAuthor != nil { count += 1 }
        if hideInstalled { count += 1 }
        if hideGated { count += 1 }
        return count
    }

    private var availableVolumes: [StorageVolume] {
        environment.storageState.volumes.filter { environment.storageState.isVolumeAvailable(id: $0.id) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            ModelFilterBar(
                searchText: $searchText,
                selectedCategory: $selectedCategory,
                selectedQuantization: $selectedQuantization,
                selectedSort: $selectedSort,
                selectedFamily: $selectedFamily,
                selectedParameterRange: $selectedParameterRange,
                selectedRAMFit: $selectedRAMFit,
                selectedAuthorPreset: $selectedAuthorPreset,
                customAuthor: $customAuthor,
                hideInstalled: $hideInstalled,
                hideGated: $hideGated,
                viewMode: $viewMode,
                pageSize: $pageSize,
                showAdvancedFilters: $showAdvancedFilters,
                activeFilterCount: activeFilterCount,
                onSubmit: {
                    scheduleFetch(debounceMilliseconds: 0)
                },
                onResetFilters: {
                    resetAllFilters()
                }
            )
            .padding(16)

            // Status bar
            HStack(spacing: 10) {
                Text(String(format: String(localized: "explorer.status.showing"), filteredModels.count, models.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if selectedCategory != .all {
                    Text("• \(String(localized: String.LocalizationValue(selectedCategory.titleKey)))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tint)
                }

                if let err = errorMessage, !models.isEmpty {
                    Text("• \(err)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }

                Spacer()

                if activeFilterCount > 0 || selectedCategory != .all || !searchText.isEmpty {
                    Button(String(localized: "explorer.filter.reset")) {
                        resetAllFilters()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                Button {
                    scheduleFetch(debounceMilliseconds: 0)
                } label: {
                    Label(String(localized: "explorer.status.refresh"), systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(isLoading)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            Divider()

            if isLoading && models.isEmpty {
                Spacer()
                ProgressView(String(localized: "explorer.status.loading"))
                Spacer()
            } else if let error = errorMessage, models.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "wifi.slash")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(String(localized: "explorer.error.title"))
                        .font(.headline)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(String(localized: "explorer.error.retry")) {
                        scheduleFetch(debounceMilliseconds: 0)
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
            } else if filteredModels.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(String(localized: "explorer.empty.title"))
                        .font(.headline)
                    Text(String(localized: "explorer.empty.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(String(localized: "explorer.filter.reset")) {
                        resetAllFilters()
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        switch viewMode {
                        case .cards:
                            LazyVStack(spacing: 12) {
                                ForEach(filteredModels) { card in
                                    modelRow(card: card)
                                }
                            }
                        case .grid:
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], spacing: 12) {
                                ForEach(filteredModels) { card in
                                    modelRow(card: card)
                                }
                            }
                        case .compact:
                            LazyVStack(spacing: 6) {
                                ForEach(filteredModels) { card in
                                    modelRow(card: card)
                                }
                            }
                        }

                        if nextPageURL != nil {
                            HStack {
                                Spacer()
                                Button {
                                    Task { await loadNextPage() }
                                } label: {
                                    if isLoadingMore {
                                        HStack(spacing: 8) {
                                            ProgressView().controlSize(.small)
                                            Text(String(localized: "explorer.pagination.loading"))
                                        }
                                    } else {
                                        Label(String(localized: "explorer.pagination.load_more"), systemImage: "plus.circle")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(isLoadingMore)
                                Spacer()
                            }
                            .padding(.top, 4)
                            .padding(.bottom, 12)
                        }
                    }
                    .padding(16)
                }
                .overlay(alignment: .top) {
                    if isLoading {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }
            }
        }
        .task {
            if models.isEmpty {
                await fetchModels(requestId: activeRequestId)
            }
        }
        .onChange(of: searchText) { _, _ in
            scheduleFetch(debounceMilliseconds: 400)
        }
        .onChange(of: selectedCategory) { _, _ in
            scheduleFetch(debounceMilliseconds: 0)
        }
        .onChange(of: selectedSort) { _, newValue in
            if newValue.triggersRemoteFetch {
                scheduleFetch(debounceMilliseconds: 0)
            }
        }
        .onChange(of: selectedAuthorPreset) { _, _ in
            customAuthor = ""
            scheduleFetch(debounceMilliseconds: 0)
        }
        .onChange(of: pageSize) { _, _ in
            scheduleFetch(debounceMilliseconds: 0)
        }
        .sheet(item: $selectedCardForDetails) { card in
            ModelDetailSheetView(
                card: card,
                environment: environment,
                isInstalled: isModelInstalled(card.id),
                volumes: availableVolumes,
                onDownload: { targetCard, targetPoolId in
                    initiateDownload(card: targetCard, targetPoolId: targetPoolId)
                }
            )
        }
        .alert(String(localized: "explorer.alert.title"), isPresented: $showAlert) {
            Button(String(localized: "common.ok"), role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    @ViewBuilder
    private func modelRow(card: HFModelCard) -> some View {
        ModelCardView(
            card: card,
            isInstalled: isModelInstalled(card.id),
            downloadProgress: environment.downloadState.progress(for: card.id),
            volumes: availableVolumes,
            llmFitEstimate: environment.estimateLLMFit(for: card),
            viewMode: viewMode,
            onDownload: { targetPoolId in
                initiateDownload(card: card, targetPoolId: targetPoolId)
            },
            onShowDetails: {
                selectedCardForDetails = card
            }
        )
    }

    private var filteredModels: [HFModelCard] {
        var result = models

        if selectedCategory != .all {
            result = result.filter { $0.categories.contains(selectedCategory) }
        }

        if selectedQuantization != .all {
            result = result.filter { selectedQuantization.matches(card: $0) }
        }

        if selectedFamily != .all {
            result = result.filter { $0.modelFamily == selectedFamily }
        }

        if selectedParameterRange != .all {
            result = result.filter { selectedParameterRange.matches(billions: $0.estimatedParameterCountBillions) }
        }

        if hideInstalled {
            result = result.filter { !isModelInstalled($0.id) }
        }

        if hideGated {
            result = result.filter { !$0.isGated }
        }

        if selectedRAMFit != .all {
            result = result.filter { card in
                let tier = environment.estimateLLMFit(for: card).fitTier
                switch selectedRAMFit {
                case .all:
                    return true
                case .fitsRAM:
                    return tier == .perfect || tier == .good
                case .perfectOnly:
                    return tier == .perfect
                }
            }
        }

        switch selectedSort {
        case .downloads:
            result.sort { $0.downloads > $1.downloads }
        case .trending:
            result.sort {
                let lhs = $0.trendingScore ?? Double($0.likes)
                let rhs = $1.trendingScore ?? Double($1.likes)
                return lhs > rhs
            }
        case .likes:
            result.sort { $0.likes > $1.likes }
        case .newest:
            result.sort { ($0.lastModifiedDate ?? .distantPast) > ($1.lastModifiedDate ?? .distantPast) }
        case .sizeAsc:
            result.sort {
                let l = $0.estimatedSizeBytes > 0 ? $0.estimatedSizeBytes : Int64.max
                let r = $1.estimatedSizeBytes > 0 ? $1.estimatedSizeBytes : Int64.max
                return l < r
            }
        case .sizeDesc:
            result.sort { $0.estimatedSizeBytes > $1.estimatedSizeBytes }
        case .bestFit:
            result.sort { lhs, rhs in
                let lEst = environment.estimateLLMFit(for: lhs)
                let rEst = environment.estimateLLMFit(for: rhs)
                let lRank = fitRank(lEst.fitTier)
                let rRank = fitRank(rEst.fitTier)
                if lRank != rRank { return lRank > rRank }
                return lEst.estimatedTps > rEst.estimatedTps
            }
        }

        return result
    }

    private func fitRank(_ tier: LLMFitFitTier) -> Int {
        switch tier {
        case .perfect: return 4
        case .good: return 3
        case .marginal: return 2
        case .tooTight: return 1
        }
    }

    private func isModelInstalled(_ id: String) -> Bool {
        environment.registeredModels.contains(where: { $0.id == id })
    }

    private func buildQueryParameters() -> HFQueryParameters {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSearch: String?
        if !trimmedQuery.isEmpty {
            effectiveSearch = trimmedQuery
        } else {
            effectiveSearch = selectedCategory.defaultSearchHint
        }

        return HFQueryParameters(
            filter: "mlx",
            pipelineTag: selectedCategory.hfPipelineTag,
            search: effectiveSearch,
            author: effectiveAuthor,
            sort: selectedSort.hfSortKey,
            direction: -1,
            limit: pageSize.rawValue
        )
    }

    private func scheduleFetch(debounceMilliseconds: Int) {
        searchTask?.cancel()
        let requestId = UUID()
        activeRequestId = requestId
        searchTask = Task {
            if debounceMilliseconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(debounceMilliseconds) * 1_000_000)
                if Task.isCancelled { return }
            }
            await fetchModels(requestId: requestId)
        }
    }

    private func fetchModels(requestId: UUID) async {
        isLoading = true
        errorMessage = nil
        do {
            let params = buildQueryParameters()
            let page = try await environment.hubClient.searchModelsPage(parameters: params)
            guard activeRequestId == requestId, !Task.isCancelled else { return }
            self.models = deduplicate(page.models)
            self.nextPageURL = page.nextPageURL
        } catch {
            guard activeRequestId == requestId, !Task.isCancelled else { return }
            self.errorMessage = error.localizedDescription
            self.nextPageURL = nil
            if self.models.isEmpty {
                self.models = defaultPopularModels()
            }
        }
        if activeRequestId == requestId {
            isLoading = false
        }
    }

    private func loadNextPage() async {
        guard let url = nextPageURL, !isLoadingMore else { return }
        let requestId = activeRequestId
        isLoadingMore = true
        do {
            let page = try await environment.hubClient.fetchNextPage(nextURL: url)
            guard activeRequestId == requestId else {
                isLoadingMore = false
                return
            }
            self.models = deduplicate(self.models + page.models)
            self.nextPageURL = page.nextPageURL
        } catch {
            guard activeRequestId == requestId else {
                isLoadingMore = false
                return
            }
            self.errorMessage = error.localizedDescription
        }
        isLoadingMore = false
    }

    private func deduplicate(_ list: [HFModelCard]) -> [HFModelCard] {
        var seen = Set<String>()
        var output: [HFModelCard] = []
        output.reserveCapacity(list.count)
        for item in list {
            if seen.insert(item.id).inserted {
                output.append(item)
            }
        }
        return output
    }

    private func resetAllFilters() {
        searchText = ""
        selectedCategory = .all
        selectedQuantization = .all
        selectedFamily = .all
        selectedParameterRange = .all
        selectedRAMFit = .all
        selectedAuthorPreset = .all
        customAuthor = ""
        hideInstalled = false
        hideGated = false
        selectedSort = .downloads
        scheduleFetch(debounceMilliseconds: 0)
    }

    private func initiateDownload(card: HFModelCard, targetPoolId: UUID?) {
        Task {
            do {
                let requiredBytes = card.totalSizeBytes > 0 ? card.totalSizeBytes : card.estimatedSizeBytes
                let (canFit, targetPool) = try await environment.storageManager.canFitModel(
                    sizeBytes: requiredBytes,
                    targetPoolId: targetPoolId
                )
                if !canFit {
                    await MainActor.run {
                        self.alertMessage = String(
                            format: String(localized: "explorer.card.error.nospace_format"),
                            targetPool.alias,
                            requiredBytes / (1024 * 1024),
                            targetPool.freeSpaceBytes / (1024 * 1024)
                        )
                        self.showAlert = true
                    }
                    return
                }

                await MainActor.run {
                    environment.startDownload(modelId: card.id, targetPoolId: targetPool.id)
                }
            } catch {
                await MainActor.run {
                    self.alertMessage = error.localizedDescription
                    self.showAlert = true
                }
            }
        }
    }

    private func defaultPopularModels() -> [HFModelCard] {
        [
            HFModelCard(id: "mlx-community/Qwen2.5-Coder-32B-Instruct-4bit", author: "mlx-community", downloads: 42000, likes: 580, tags: ["mlx", "4bit", "code", "qwen2.5"], pipelineTag: "text-generation"),
            HFModelCard(id: "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit", author: "mlx-community", downloads: 88000, likes: 1120, tags: ["mlx", "4bit", "code", "qwen2.5"], pipelineTag: "text-generation"),
            HFModelCard(id: "mlx-community/Qwen2.5-VL-7B-Instruct-4bit", author: "mlx-community", downloads: 31000, likes: 640, tags: ["mlx", "4bit", "vision", "mlx-vlm"], pipelineTag: "image-text-to-text"),
            HFModelCard(id: "mlx-community/DeepSeek-R1-Distill-Qwen-14B-4bit", author: "mlx-community", downloads: 67000, likes: 920, tags: ["mlx", "4bit", "reasoning"], pipelineTag: "text-generation"),
            HFModelCard(id: "mlx-community/gemma-2-9b-it-4bit", author: "mlx-community", downloads: 35000, likes: 450, tags: ["mlx", "4bit", "gemma2"], pipelineTag: "text-generation"),
            HFModelCard(id: "mlx-community/Llama-3.3-70B-Instruct-4bit", author: "mlx-community", downloads: 95000, likes: 1850, tags: ["mlx", "4bit", "llama3"], pipelineTag: "text-generation"),
            HFModelCard(id: "mlx-community/Llama-3.2-3B-Instruct-4bit", author: "mlx-community", downloads: 74000, likes: 710, tags: ["mlx", "4bit", "llama3"], pipelineTag: "text-generation"),
            HFModelCard(id: "mlx-community/bge-large-en-v1.5-4bit", author: "mlx-community", downloads: 19000, likes: 260, tags: ["mlx", "4bit", "embeddings"], pipelineTag: "feature-extraction"),
            HFModelCard(id: "mlx-community/whisper-large-v3-turbo", author: "mlx-community", downloads: 52000, likes: 810, tags: ["mlx", "audio", "speech"], pipelineTag: "automatic-speech-recognition")
        ]
    }
}
