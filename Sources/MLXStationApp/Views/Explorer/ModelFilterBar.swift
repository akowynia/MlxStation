import SwiftUI
import MLXHub

public enum QuantizationFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case lowBit
    case fourBit
    case sixBit
    case eightBit
    case sixteenBit

    public var id: String { rawValue }

    public var titleKey: String {
        switch self {
        case .all: return "explorer.filter.all"
        case .lowBit: return "explorer.filter.lowbit"
        case .fourBit: return "explorer.filter.4bit"
        case .sixBit: return "explorer.filter.6bit"
        case .eightBit: return "explorer.filter.8bit"
        case .sixteenBit: return "explorer.filter.16bit"
        }
    }

    public func matches(card: HFModelCard) -> Bool {
        guard self != .all else { return true }
        let quant = card.quantization?.lowercased() ?? ""
        let lowerId = card.id.lowercased()
        let lowerTags = card.tags.map { $0.lowercased() }

        switch self {
        case .all:
            return true
        case .lowBit:
            return quant == "2bit" || quant == "3bit" ||
                lowerId.contains("2bit") || lowerId.contains("3bit") ||
                lowerTags.contains("2bit") || lowerTags.contains("3bit")
        case .fourBit:
            return quant == "4bit" || quant == "mxfp4" ||
                lowerId.contains("4bit") || lowerId.contains("4-bit") || lowerId.contains("mxfp4") ||
                lowerTags.contains("4bit") || lowerTags.contains("4-bit") || lowerTags.contains("mxfp4")
        case .sixBit:
            return quant == "5bit" || quant == "6bit" ||
                lowerId.contains("5bit") || lowerId.contains("6bit") ||
                lowerTags.contains("5bit") || lowerTags.contains("6bit")
        case .eightBit:
            return quant == "8bit" || quant == "fp8" ||
                lowerId.contains("8bit") || lowerId.contains("8-bit") || lowerId.contains("fp8") ||
                lowerTags.contains("8bit") || lowerTags.contains("8-bit")
        case .sixteenBit:
            return quant == "fp16" || quant == "bf16" ||
                lowerId.contains("fp16") || lowerId.contains("bf16") ||
                lowerTags.contains("16bit") || lowerTags.contains("fp16") || lowerTags.contains("bf16")
        }
    }
}

public enum ModelSortOption: String, CaseIterable, Identifiable, Sendable {
    case downloads
    case trending
    case likes
    case newest
    case sizeAsc
    case sizeDesc
    case bestFit

    public var id: String { rawValue }

    public var titleKey: String {
        switch self {
        case .downloads: return "explorer.sort.downloads"
        case .trending: return "explorer.sort.trending"
        case .likes: return "explorer.sort.likes"
        case .newest: return "explorer.sort.newest"
        case .sizeAsc: return "explorer.sort.size_asc"
        case .sizeDesc: return "explorer.sort.size_desc"
        case .bestFit: return "explorer.sort.best_fit"
        }
    }

    public var hfSortKey: String {
        switch self {
        case .downloads, .sizeAsc, .sizeDesc, .bestFit:
            return "downloads"
        case .trending:
            return "trendingScore"
        case .likes:
            return "likes"
        case .newest:
            return "lastModified"
        }
    }

    public var triggersRemoteFetch: Bool {
        switch self {
        case .downloads, .trending, .likes, .newest:
            return true
        case .sizeAsc, .sizeDesc, .bestFit:
            return false
        }
    }
}

public enum ExplorerViewMode: String, CaseIterable, Identifiable, Sendable {
    case cards
    case grid
    case compact

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .cards: return "list.bullet.rectangle"
        case .grid: return "square.grid.2x2"
        case .compact: return "tablecells"
        }
    }

    public var titleKey: String {
        "explorer.view.\(rawValue)"
    }
}

public enum RAMFitFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case fitsRAM
    case perfectOnly

    public var id: String { rawValue }

    public var titleKey: String {
        "explorer.ramfit.\(rawValue)"
    }
}

public enum AuthorPreset: String, CaseIterable, Identifiable, Sendable {
    case all = ""
    case mlxCommunity = "mlx-community"
    case lmstudioCommunity = "lmstudio-community"
    case qwen = "Qwen"
    case google = "google"
    case mistralai = "mistralai"
    case deepseekAI = "deepseek-ai"
    case metaLlama = "meta-llama"
    case apple = "apple"

    public var id: String { rawValue.isEmpty ? "all" : rawValue }

    public var displayName: String {
        if self == .all {
            return String(localized: "explorer.author.all")
        }
        return rawValue
    }
}

public enum PageSizeOption: Int, CaseIterable, Identifiable, Sendable {
    case fifty = 50
    case hundred = 100
    case twoHundred = 200
    case fiveHundred = 500

    public var id: Int { rawValue }
}

public struct ModelFilterBar: View {
    @Binding var searchText: String
    @Binding var selectedCategory: HFModelCategory
    @Binding var selectedQuantization: QuantizationFilter
    @Binding var selectedSort: ModelSortOption
    @Binding var selectedFamily: HFModelFamily
    @Binding var selectedParameterRange: HFParameterRange
    @Binding var selectedRAMFit: RAMFitFilter
    @Binding var selectedAuthorPreset: AuthorPreset
    @Binding var customAuthor: String
    @Binding var hideInstalled: Bool
    @Binding var hideGated: Bool
    @Binding var viewMode: ExplorerViewMode
    @Binding var pageSize: PageSizeOption
    @Binding var showAdvancedFilters: Bool
    let activeFilterCount: Int
    let onSubmit: () -> Void
    let onResetFilters: () -> Void

    public init(
        searchText: Binding<String>,
        selectedCategory: Binding<HFModelCategory>,
        selectedQuantization: Binding<QuantizationFilter>,
        selectedSort: Binding<ModelSortOption>,
        selectedFamily: Binding<HFModelFamily>,
        selectedParameterRange: Binding<HFParameterRange>,
        selectedRAMFit: Binding<RAMFitFilter>,
        selectedAuthorPreset: Binding<AuthorPreset>,
        customAuthor: Binding<String>,
        hideInstalled: Binding<Bool>,
        hideGated: Binding<Bool>,
        viewMode: Binding<ExplorerViewMode>,
        pageSize: Binding<PageSizeOption>,
        showAdvancedFilters: Binding<Bool>,
        activeFilterCount: Int,
        onSubmit: @escaping () -> Void,
        onResetFilters: @escaping () -> Void
    ) {
        self._searchText = searchText
        self._selectedCategory = selectedCategory
        self._selectedQuantization = selectedQuantization
        self._selectedSort = selectedSort
        self._selectedFamily = selectedFamily
        self._selectedParameterRange = selectedParameterRange
        self._selectedRAMFit = selectedRAMFit
        self._selectedAuthorPreset = selectedAuthorPreset
        self._customAuthor = customAuthor
        self._hideInstalled = hideInstalled
        self._hideGated = hideGated
        self._viewMode = viewMode
        self._pageSize = pageSize
        self._showAdvancedFilters = showAdvancedFilters
        self.activeFilterCount = activeFilterCount
        self.onSubmit = onSubmit
        self.onResetFilters = onResetFilters
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Row 1: Search bar + primary controls
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(String(localized: "explorer.search.placeholder"), text: $searchText)
                        .textFieldStyle(.plain)
                        .onSubmit(onSubmit)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                            onSubmit()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

                Button(String(localized: "explorer.search.button")) {
                    onSubmit()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Picker(String(localized: "explorer.sort.label"), selection: $selectedSort) {
                    ForEach(ModelSortOption.allCases) { option in
                        Text(String(localized: String.LocalizationValue(option.titleKey))).tag(option)
                    }
                }
                .labelsHidden()
                .frame(width: 155)

                Picker(String(localized: "explorer.limit.label"), selection: $pageSize) {
                    ForEach(PageSizeOption.allCases) { size in
                        Text("\(size.rawValue)").tag(size)
                    }
                }
                .labelsHidden()
                .frame(width: 72)
                .help(String(localized: "explorer.limit.help"))

                Picker("", selection: $viewMode) {
                    ForEach(ExplorerViewMode.allCases) { mode in
                        Image(systemName: mode.systemImage)
                            .help(String(localized: String.LocalizationValue(mode.titleKey)))
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 108)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showAdvancedFilters.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                        if activeFilterCount > 0 {
                            Text("\(activeFilterCount)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.tint, in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                }
                .buttonStyle(.bordered)
                .help(String(localized: "explorer.filter.toggle"))
            }

            // Row 2: Horizontal category chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(HFModelCategory.allCases) { category in
                        let isSelected = selectedCategory == category
                        Button {
                            selectedCategory = category
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: category.systemImage)
                                    .font(.caption)
                                Text(String(localized: String.LocalizationValue(category.titleKey)))
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Color.accentColor : Color(nsColor: .controlBackgroundColor),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            // Row 3: Collapsible advanced filters
            if showAdvancedFilters {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [
                        GridItem(.flexible(minimum: 150), spacing: 12),
                        GridItem(.flexible(minimum: 150), spacing: 12),
                        GridItem(.flexible(minimum: 150), spacing: 12),
                        GridItem(.flexible(minimum: 150), spacing: 12)
                    ], spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(localized: "explorer.filter.quantization"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $selectedQuantization) {
                                ForEach(QuantizationFilter.allCases) { filter in
                                    Text(String(localized: String.LocalizationValue(filter.titleKey))).tag(filter)
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(localized: "explorer.filter.family"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $selectedFamily) {
                                ForEach(HFModelFamily.allCases) { family in
                                    Text(String(localized: String.LocalizationValue(family.titleKey))).tag(family)
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(localized: "explorer.filter.params"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $selectedParameterRange) {
                                ForEach(HFParameterRange.allCases) { range in
                                    Text(String(localized: String.LocalizationValue(range.titleKey))).tag(range)
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(localized: "explorer.filter.ramfit"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $selectedRAMFit) {
                                ForEach(RAMFitFilter.allCases) { fit in
                                    Text(String(localized: String.LocalizationValue(fit.titleKey))).tag(fit)
                                }
                            }
                            .labelsHidden()
                        }
                    }

                    HStack(spacing: 14) {
                        HStack(spacing: 6) {
                            Text(String(localized: "explorer.filter.author"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $selectedAuthorPreset) {
                                ForEach(AuthorPreset.allCases) { preset in
                                    Text(preset.displayName).tag(preset)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 155)

                            TextField(String(localized: "explorer.author.custom_placeholder"), text: $customAuthor)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .frame(width: 150)
                                .onSubmit(onSubmit)
                        }

                        Toggle(String(localized: "explorer.filter.hide_installed"), isOn: $hideInstalled)
                            .font(.caption)
                            .toggleStyle(.checkbox)

                        Toggle(String(localized: "explorer.filter.hide_gated"), isOn: $hideGated)
                            .font(.caption)
                            .toggleStyle(.checkbox)

                        Spacer()

                        Button(String(localized: "explorer.filter.reset")) {
                            onResetFilters()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                )
            }
        }
    }
}
