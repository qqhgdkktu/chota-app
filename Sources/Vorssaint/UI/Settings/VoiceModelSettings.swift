import SwiftUI
import UniformTypeIdentifiers

struct VoiceModelSettings: View {
    @ObservedObject var models: VoiceModels
    @ObservedObject private var l10n = L10n.shared
    @State private var query = ""
    @State private var installedOnly = false
    @State private var openingImport = false

    private var filtered: [VoiceModel] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return models.catalog.filter { model in
            if installedOnly && !models.isInstalled(model) { return false }
            guard !term.isEmpty else { return true }
            let languageNames = model.languages.map { code in
                Locale(identifier: l10n.language == .ru ? "ru" : "en").localizedString(forLanguageCode: code) ?? code
            }
            return ([model.name, model.filename, model.description] + model.languages + languageNames)
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }.sorted { lhs, rhs in
            let left = models.isInstalled(lhs)
            let right = models.isInstalled(rhs)
            if left != right { return left }
            if lhs.isRecommended != rhs.isRecommended { return lhs.isRecommended }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    var body: some View {
        SettingsCard {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(models.selected.name).font(.headline)
                    Text(VoiceCopy.text("Используется для диктовки и расшифровки встреч.", "Used for dictation and meeting transcripts."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(VoiceCopy.text("Импорт файла…", "Import file…")) { openingImport = true }
                    .disabled(models.transfer != nil || models.isLoading)
            }
            if let transfer = models.transfer {
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(transfer).font(.caption).lineLimit(1)
                        if let progress = models.progress, progress < 1 { ProgressView(value: progress) }
                        else { ProgressView().controlSize(.small) }
                    }
                    Spacer()
                    Button(VoiceCopy.text("Отменить", "Cancel")) { models.cancel() }
                }
            }
            if let message = models.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }

        HStack {
            TextField(VoiceCopy.text("Поиск по названию или языку", "Search by name or language"), text: $query)
                .textFieldStyle(.roundedBorder)
            Toggle(VoiceCopy.text("Только установленные", "Installed only"), isOn: $installedOnly)
                .toggleStyle(.checkbox)
        }

        let visibleModels = filtered
        if models.catalog.isEmpty && models.isLoading {
            ProgressView().frame(maxWidth: .infinity)
        } else if visibleModels.isEmpty {
            Text(query.isEmpty ? VoiceCopy.text("Модели не найдены.", "No models found.") : VoiceCopy.text("По этому запросу ничего не найдено.", "No models match your search."))
                .foregroundStyle(.secondary).frame(maxWidth: .infinity)
        } else {
            LazyVStack(spacing: 8) {
                ForEach(visibleModels) { model in modelRow(model) }
            }
        }
        // Keep the panel's presentation attached to a stable, always-visible view.
        Color.clear.frame(height: 0)
            .fileImporter(isPresented: $openingImport,
                          allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data,
                                                UTType(filenameExtension: "bin") ?? .data]) { result in
                switch result {
                case let .success(url): models.importModel(from: url)
                case let .failure(error): models.importFailed(error)
                }
            }
            .task { await models.refresh() }
    }

    private func modelRow(_ model: VoiceModel) -> some View {
        let installed = models.isInstalled(model)
        let active = models.selected.id == model.id
        return SettingsCard {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.name).fontWeight(.medium)
                    if !model.description.isEmpty {
                        Text(model.description).font(.caption).foregroundStyle(.secondary)
                    }
                    let languages = model.languages.count > 6 ? VoiceCopy.text("\(model.languages.count) языков", "\(model.languages.count) languages")
                        : model.languages.map { $0.uppercased() }.joined(separator: ", ")
                    let size = model.sizeMB > 0 ? VoiceCopy.text("\(model.sizeMB) МБ", "\(model.sizeMB) MB") : nil
                    let details = [model.isCustom ? VoiceCopy.text("Импорт", "Imported") : nil, size, languages.isEmpty ? nil : languages].compactMap { $0 }
                    if !details.isEmpty {
                        Text(details.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if active {
                    Label(VoiceCopy.text("Выбрана", "Selected"), systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.secondary)
                } else if installed {
                    Button(VoiceCopy.text("Выбрать", "Use model")) { models.choose(model.selection) }
                } else if model.downloadURL != nil {
                    Button(VoiceCopy.text("Скачать", "Download")) { models.download(model) }
                        .disabled(models.transfer != nil || models.isLoading)
                        .accessibilityLabel(VoiceCopy.text("Скачать \(model.name)", "Download \(model.name)"))
                }
            }
        }
    }
}
