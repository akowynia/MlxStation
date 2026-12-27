import SwiftUI

public struct MainWindowView: View {
    @Bindable var environment: AppEnvironment
    @UIState private var selectedSidebarItem: SidebarItem? = .explorer

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public var body: some View {
        NavigationSplitView {
            AppSidebar(
                selection: $selectedSidebarItem,
                activeDownloadsCount: environment.downloadQueue.count,
                activeModel: environment.activeModel,
                errorCount: environment.logger.errorCount
            )
        } detail: {
            Group {
                switch selectedSidebarItem ?? .explorer {
                case .explorer:
                    HFModelExplorerView(environment: environment)
                case .downloads:
                    DownloadsView(environment: environment)
                case .models:
                    ModelsManagementView(environment: environment)
                case .chat:
                    ChatInterfaceView(environment: environment)
                case .knowledge:
                    KnowledgeBaseView(environment: environment)
                case .training:
                    LoRATrainingView(environment: environment)
                case .benchmarks:
                    BenchmarkView(environment: environment)
                case .inspector:
                    TrafficInspectorView(environment: environment)
                case .logs:
                    LogsView(environment: environment)
                case .telemetry:
                    DashboardAnalyticsView(environment: environment)
                case .settings:
                    SettingsView(environment: environment)
                }
            }
            .frame(minWidth: 600, minHeight: 480)
        }
        .navigationTitle("MLX Station")
        .environment(\.locale, environment.currentLocale)
    }
}
