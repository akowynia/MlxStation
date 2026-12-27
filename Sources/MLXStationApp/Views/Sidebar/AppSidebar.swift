import SwiftUI

public enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case explorer
    case downloads
    case models
    case chat
    case knowledge
    case training
    case benchmarks
    case inspector
    case logs
    case telemetry
    case settings

    public var id: String { rawValue }

    public static var visibleItems: [SidebarItem] {
        allCases
    }

    public var titleKey: String {
        switch self {
        case .explorer: return "sidebar.explorer"
        case .downloads: return "sidebar.downloads"
        case .models: return "sidebar.models"
        case .chat: return "sidebar.chat"
        case .knowledge: return "sidebar.knowledge"
        case .training: return "sidebar.training"
        case .benchmarks: return "sidebar.benchmarks"
        case .inspector: return "sidebar.inspector"
        case .logs: return "sidebar.logs"
        case .telemetry: return "sidebar.telemetry"
        case .settings: return "sidebar.settings"
        }
    }

    public var systemImage: String {
        switch self {
        case .explorer: return "sparkles.rectangle.stack"
        case .downloads: return "arrow.down.circle"
        case .models: return "cube.box"
        case .chat: return "bubble.left.and.bubble.right"
        case .knowledge: return "books.vertical"
        case .training: return "wand.and.stars"
        case .benchmarks: return "speedometer"
        case .inspector: return "waveform.path.ecg"
        case .logs: return "terminal"
        case .telemetry: return "chart.xyaxis.line"
        case .settings: return "gearshape"
        }
    }
}

public struct AppSidebar: View {
    @Binding var selection: SidebarItem?
    var activeDownloadsCount: Int
    var activeModel: String?
    var errorCount: Int

    public init(
        selection: Binding<SidebarItem?>,
        activeDownloadsCount: Int = 0,
        activeModel: String? = nil,
        errorCount: Int = 0
    ) {
        self._selection = selection
        self.activeDownloadsCount = activeDownloadsCount
        self.activeModel = activeModel
        self.errorCount = errorCount
    }

    public var body: some View {
        List(selection: $selection) {
            Section {
                ForEach(SidebarItem.visibleItems) { item in
                    NavigationLink(value: item) {
                        HStack {
                            Label(String(localized: String.LocalizationValue(item.titleKey)), systemImage: item.systemImage)
                            Spacer()
                            if (item == .downloads || item == .explorer) && activeDownloadsCount > 0 {
                                Text("\(activeDownloadsCount)")
                                    .font(.caption2)
                                    .fontWeight(.bold)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.blue, in: Capsule())
                                    .foregroundStyle(.white)
                            } else if item == .logs && errorCount > 0 {
                                Text("\(errorCount)")
                                    .font(.caption2)
                                    .fontWeight(.bold)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.red, in: Capsule())
                                    .foregroundStyle(.white)
                            } else if item == .chat && activeModel != nil {
                                Circle()
                                    .fill(.green)
                                    .frame(width: 8, height: 8)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 190)
    }
}
