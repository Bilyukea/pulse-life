import SwiftUI

/// Настройки подключения к серверу чеков Pulse Receipts (Biedronka и Lidl).
struct ReceiptsSettingsView: View {
    @ObservedObject private var service = ReceiptsService.shared
    @State private var url = ReceiptsService.shared.baseURL
    @State private var tokenDraft = ""
    @State private var hasToken = !ReceiptsService.shared.token.isEmpty

    var body: some View {
        Form {
            Section {
                TextField("Адрес", text: $url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { service.baseURL = url }
                if hasToken {
                    LabeledContent("Токен", value: "сохранён")
                    Button("Заменить токен", role: .destructive) {
                        service.token = ""
                        hasToken = false
                    }
                } else {
                    SecureField("API_TOKEN", text: $tokenDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Сохранить и проверить") {
                        service.baseURL = url
                        service.token = tokenDraft
                        tokenDraft = ""
                        hasToken = true
                        Task {
                            await service.refreshStatus()
                            await service.sync()
                        }
                    }
                    .disabled(tokenDraft.trimmingCharacters(in: .whitespaces).count < 24)
                }
            } header: {
                Text("Сервер чеков")
            } footer: {
                Text("Токен хранится в связке ключей iPhone и в iCloud не уходит. Взять его можно у того, кто разворачивал сервер (переменная API_TOKEN).")
            }

            if hasToken {
                Section {
                    if let status = service.status {
                        ForEach(["biedronka", "lidl"], id: \.self) { chain in
                            if let source = status.sources[chain] {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(ReceiptsService.chainTitle(chain))
                                        Spacer()
                                        Text(source.connected ? "\(source.receipts) чек." : "не подключено")
                                            .foregroundStyle(source.connected ? Color.secondary : Color.orange)
                                    }
                                    if let error = source.last_error, !error.isEmpty {
                                        Text(error).font(.caption).foregroundStyle(.orange)
                                    } else if let ok = source.last_ok {
                                        Text("Сервер забирал чеки: \(Self.short(ok))").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } else if service.lastError == nil {
                        ProgressView()
                    }
                    if let last = service.lastSync {
                        LabeledContent("В приложении обновлено", value: last.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let result = service.lastResult {
                        Text(result).foregroundStyle(.secondary)
                    }
                    if let error = service.lastError {
                        Text(error).foregroundStyle(.red)
                    }
                } header: {
                    Text("Состояние")
                } footer: {
                    Text("Сервер сам забирает чеки из магазинов каждые 4 часа. Приложение подтягивает их при открытии (не чаще раза в 2 часа) и по жесту «потянуть вниз» в списке покупок. Подключать магазины — на странице /setup сервера.")
                }

                Section {
                    Button {
                        Task { await service.syncWithServerFetch() }
                    } label: {
                        HStack {
                            Label("Забрать новые чеки сейчас", systemImage: "arrow.down.circle")
                            if service.isSyncing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(service.isSyncing)
                    Button("Загрузить все чеки заново") {
                        Task { await service.resyncAll() }
                    }
                    .disabled(service.isSyncing)
                    if let setup = URL(string: service.baseURL + "/setup") {
                        Link(destination: setup) {
                            Label("Открыть /setup (подключение магазинов)", systemImage: "safari")
                        }
                    }
                } footer: {
                    Text("«Заново» не создаёт дублей: чеки сверяются по номеру. Нужно, если что-то удалили вручную или сервер пересчитал разбор.")
                }
            }
        }
        .navigationTitle("Чеки Biedronka и Lidl")
        .navigationBarTitleDisplayMode(.inline)
        .task { await service.refreshStatus() }
        .onDisappear { service.baseURL = url }
    }

    private static func short(_ iso: String) -> String {
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: iso) else { return iso }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
