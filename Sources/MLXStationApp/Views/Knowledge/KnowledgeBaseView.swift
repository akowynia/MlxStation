import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MLXCore

public struct KnowledgeBaseView: View {
    @Bindable var environment: AppEnvironment

    @UIState private var selectedCollectionId: String? = nil
    @UIState private var documents: [KnowledgeDocumentSummary] = []
    @UIState private var newCollectionName: String = ""
    @UIState private var newCollectionDescription: String = ""
    @UIState private var showCreateSheet: Bool = false
    @UIState private var queryText: String = ""
    @UIState private var searchResults: [KnowledgeSearchHit] = []
    @UIState private var isSearching: Bool = false
    @UIState private var isIndexing: Bool = false
    @UIState private var statusMessage: String? = nil
    @UIState private var errorMessage: String? = nil

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    private var selectedCollection: KnowledgeCollectionSummary? {
        environment.knowledgeCollections.first(where: { $0.id == selectedCollectionId })
    }

    public var body: some View {
        HSplitView {
            collectionsSidebar
                .frame(minWidth: 220, idealWidth: 250, maxWidth: 320)

            collectionDetailPane
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task {
            await environment.refreshKnowledgeCollections()
            if selectedCollectionId == nil {
                selectedCollectionId = environment.knowledgeCollections.first?.id
            }
            await reloadDocuments()
        }
        .onChange(of: selectedCollectionId) { _, _ in
            searchResults = []
            statusMessage = nil
            errorMessage = nil
            Task {
                await reloadDocuments()
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            createCollectionSheet
        }
    }

    private var collectionsSidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(localized: "kb.title"))
                    .font(.headline)
                Spacer()
                Button {
                    newCollectionName = ""
                    newCollectionDescription = ""
                    showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.bordered)
                .help(String(localized: "kb.collection.create"))
            }
            .padding(12)

            Divider()

            if environment.knowledgeCollections.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "books.vertical")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "kb.collections.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .padding()
            } else {
                List(environment.knowledgeCollections, selection: $selectedCollectionId) { col in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(col.name)
                            .fontWeight(.medium)
                        Text(String(format: String(localized: "kb.collection.meta"), col.documentCount, col.chunkCount))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .tag(col.id)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var collectionDetailPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let col = selectedCollection {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(col.name)
                            .font(.title2)
                            .fontWeight(.semibold)
                        if !col.description.isEmpty {
                            Text(col.description)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        pickAndIndexFiles(collectionId: col.id)
                    } label: {
                        Label(String(localized: "kb.documents.add"), systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isIndexing)

                    Button(role: .destructive) {
                        deleteSelectedCollection(col.id)
                    } label: {
                        Label(String(localized: "kb.collection.delete"), systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                }

                if isIndexing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(String(localized: "kb.status.indexing"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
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

                Divider()

                // Documents list
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "kb.documents.title"))
                        .font(.headline)

                    if documents.isEmpty {
                        Text(String(localized: "kb.documents.empty"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        List(documents) { doc in
                            HStack {
                                Image(systemName: doc.filename.lowercased().hasSuffix(".pdf") ? "doc.richtext" : "doc.text")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(doc.filename)
                                        .fontWeight(.medium)
                                    Text(String(format: String(localized: "kb.document.meta"), ByteCountFormatter.string(fromByteCount: doc.fileSizeBytes, countStyle: .file), doc.chunkCount))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    removeDocument(doc.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .frame(minHeight: 140, maxHeight: 240)
                    }
                }

                Divider()

                // Hybrid search tester
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "kb.search.title"))
                        .font(.headline)
                    HStack {
                        TextField(String(localized: "kb.search.placeholder"), text: $queryText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                runQuery(collectionId: col.id)
                            }
                        Button {
                            runQuery(collectionId: col.id)
                        } label: {
                            Label(String(localized: "kb.search.btn"), systemImage: "magnifyingglass")
                        }
                        .buttonStyle(.bordered)
                        .disabled(queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
                    }

                    if !searchResults.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(searchResults) { hit in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(hit.filename)
                                                .font(.caption)
                                                .fontWeight(.semibold)
                                            if let heading = hit.heading, !heading.isEmpty {
                                                Text("· \(heading)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Text(String(format: "RRF %.4f", hit.rrfScore))
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.tertiary)
                                        }
                                        Text(hit.snippet)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                    }
                }

                Spacer(minLength: 0)
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "books.vertical")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(String(localized: "kb.select_or_create"))
                        .foregroundStyle(.secondary)
                    Button {
                        showCreateSheet = true
                    } label: {
                        Label(String(localized: "kb.collection.create"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
    }

    private var createCollectionSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "kb.collection.create"))
                .font(.headline)

            TextField(String(localized: "kb.collection.name_placeholder"), text: $newCollectionName)
                .textFieldStyle(.roundedBorder)

            TextField(String(localized: "kb.collection.desc_placeholder"), text: $newCollectionDescription)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button(String(localized: "common.cancel")) {
                    showCreateSheet = false
                }
                Button(String(localized: "kb.collection.create_confirm")) {
                    let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let desc = newCollectionDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    Task {
                        do {
                            let created = try await environment.createKnowledgeCollection(name: name, description: desc)
                            await MainActor.run {
                                selectedCollectionId = created.id
                                showCreateSheet = false
                                errorMessage = nil
                            }
                        } catch {
                            await MainActor.run {
                                errorMessage = error.localizedDescription
                                showCreateSheet = false
                            }
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func reloadDocuments() async {
        guard let cid = selectedCollectionId else {
            await MainActor.run { self.documents = [] }
            return
        }
        let docs = (try? await environment.daemon.knowledgeBaseService.listDocuments(collectionId: cid)) ?? []
        await MainActor.run {
            self.documents = docs
        }
    }

    private func pickAndIndexFiles(collectionId: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [
            .pdf,
            .plainText,
            .sourceCode,
            .json,
            .yaml,
            .xml,
            .html
        ]
        if panel.runModal() == .OK {
            let urls = panel.urls
            isIndexing = true
            statusMessage = nil
            errorMessage = nil
            Task {
                var addedCount = 0
                var lastError: String? = nil
                for url in urls {
                    do {
                        _ = try await environment.addFileToKnowledgeCollection(collectionId: collectionId, fileURL: url)
                        addedCount += 1
                    } catch {
                        lastError = error.localizedDescription
                    }
                }
                await reloadDocuments()
                await MainActor.run {
                    self.isIndexing = false
                    if addedCount > 0 {
                        self.statusMessage = String(format: String(localized: "kb.status.indexed_count"), addedCount)
                    }
                    self.errorMessage = lastError
                }
            }
        }
    }

    private func removeDocument(_ documentId: String) {
        Task {
            _ = try? await environment.daemon.knowledgeBaseService.removeDocument(documentId: documentId)
            await environment.refreshKnowledgeCollections()
            await reloadDocuments()
        }
    }

    private func deleteSelectedCollection(_ id: String) {
        Task {
            try? await environment.deleteKnowledgeCollection(idOrName: id)
            await MainActor.run {
                selectedCollectionId = environment.knowledgeCollections.first?.id
                searchResults = []
            }
            await reloadDocuments()
        }
    }

    private func runQuery(collectionId: String) {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        errorMessage = nil
        Task {
            do {
                let hits = try await environment.queryKnowledgeCollection(collectionId: collectionId, query: trimmed, topK: 6)
                await MainActor.run {
                    self.searchResults = hits
                    self.isSearching = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isSearching = false
                }
            }
        }
    }
}
