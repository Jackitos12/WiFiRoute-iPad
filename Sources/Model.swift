import Combine
import SwiftUI
import Network
import UniformTypeIdentifiers

struct Profile: FileDocument {
    static var type: UTType { UTType(filenameExtension: "ovpn", conformingTo: .data) ?? .data }
    static var readableContentTypes: [UTType] { [type] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw RouteFailure("Не удалось открыть файл.") }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct Answer: Sendable {
    var ips: [String] = []
    var error: String?
}

private func resolveAll(_ names: [String]) async -> [String:Answer] {
    var pending = names.makeIterator()
    var result = [String:Answer]()
    await withTaskGroup(of: (String,Answer).self) { group in
        func enqueue(_ name: String) {
            group.addTask {
                if Task.isCancelled { return (name, Answer()) }
                do { return (name, try Answer(ips: Address.resolve(name))) }
                catch { return (name, Answer(error: error.localizedDescription)) }
            }
        }
        for _ in 0..<4 { if let name = pending.next() { enqueue(name) } }
        while let (name, value) = await group.next() {
            result[name] = value
            if !Task.isCancelled, let name = pending.next() { enqueue(name) }
        }
    }
    return result
}

@MainActor
final class SiteModel: ObservableObject {
    @Published private(set) var sites: [Site] = []
    @Published private(set) var answers: [String:[String]] = [:]
    @Published private(set) var errors: [String:String] = [:]
    @Published private(set) var wifi: Bool?
    @Published private(set) var lastCheck: Date?
    @Published private(set) var checking = false
    @Published private(set) var lastExport: [String]?
    @Published var notice: String?
    @Published var file: Profile?
    @Published var exporting = false
    @Published var preparing = false
    private var exportSnapshot: [String] = []
    private var lookup: Task<Void,Never>?
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let storage = UserDefaults.standard

    var selected: Int { sites.filter(\.selected).count }
    var ips: [String] { (try? Rules.addresses(sites, answers)) ?? [] }
    var count4: Int { ips.filter { !$0.contains(":") }.count }
    var needsUpdate: Bool { lastExport != nil && lastExport != ips && !checking && !hasErrors }
    var hasErrors: Bool { sites.contains { $0.selected && errors[$0.host] != nil } }
    var ready: Bool { !checking && !preparing && !ips.isEmpty && !hasErrors }

    init() {
        if let data = storage.data(forKey:"sites"), let saved = try? JSONDecoder().decode([Site].self, from:data) {
            sites = saved
        }
        lastExport = storage.stringArray(forKey: "lastExport")
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.wifi = available
                self?.refresh()
            }
        }
        monitor.start(queue: DispatchQueue(label:"WiFiRoute.WiFi"))
    }
    deinit { monitor.cancel(); lookup?.cancel() }

    func contains(_ host: String) -> Bool { sites.contains { $0.host == host } }
    func add(_ host: String) {
        guard !preparing, Address.host(host) == host, !contains(host) else { return }
        sites.append(Site(host: host))
        save()
        refresh()
    }
    var allSitesSelected: Bool { !sites.isEmpty && sites.allSatisfy(\.selected) }

    func toggleAllSites() {
        guard !sites.isEmpty, !preparing else { return }
        let select = !allSitesSelected
        sites = sites.map { site in
            var updated = site
            updated.selected = select
            return updated
        }
        save()
    }

    func toggle(_ host: String) {
        guard !preparing, let i = sites.firstIndex(where: { $0.host == host }) else { return }
        sites[i].selected.toggle()
        save()
    }
    func remove(_ host: String) {
        guard !preparing else { return }
        sites.removeAll { $0.host == host }
        save()
        refresh()
    }
    private func save() {
        storage.set(try? JSONEncoder().encode(sites), forKey:"sites")
    }
    private func apply(_ values: [String:Answer]) {
        answers = values.mapValues(\.ips)
        errors = values.compactMapValues(\.error)
        lastCheck = Date()
    }
    func refresh() {
        guard !preparing else { return }
        lookup?.cancel()
        let names = sites.map(\.host)
        guard !names.isEmpty else {
            checking = false; lastCheck = nil; answers = [:]; errors = [:]
            return
        }
        checking = true
        lookup = Task { [weak self] in
            let values = await resolveAll(names)
            guard !Task.isCancelled else { return }
            self?.apply(values)
            self?.checking = false
        }
    }

    func makeCopy(_ url: URL) {
        guard ready else { notice = "Дождитесь проверки адресов и повторите выбор файла."; return }
        guard url.pathExtension.lowercased() == "ovpn" else {
            notice = "Выберите исходный файл OpenVPN с расширением .ovpn."
            return
        }
        preparing = true
        let before = ips
        let names = sites.map(\.host)
        Task {
            defer { preparing = false }
            let values = await resolveAll(names)
            apply(values)
            guard !hasErrors && ips == before else {
                notice = "Результат DNS изменился. Проверьте новый список IP и выберите профиль повторно."
                return
            }
            do {
                let result = try await Task.detached(priority:.userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let meta = try url.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey])
                    guard meta.isRegularFile == true, let n = meta.fileSize, n <= 2_097_152 else {
                        throw RouteFailure("Выберите один файл .ovpn размером до 2 МБ.")
                    }
                    let source = try Data(contentsOf: url)
                    return try Rules.makeCopy(source, ips: before)
                }.value
                exportSnapshot = before
                file = Profile(result)
                exporting = true
            } catch let e as RouteFailure { notice = e.reason }
              catch { notice = "Не удалось прочитать файл. Убедитесь, что он доступен на iPad." }
        }
    }
    func finished(_ result: Result<URL,Error>) {
        defer { file = nil; exportSnapshot = [] }
        switch result {
        case .success:
            lastExport = exportSnapshot
            storage.set(exportSnapshot,forKey:"lastExport")
            notice = "Копия сохранена. Импортируйте её в OpenVPN Connect под новым именем и подключитесь. Для возврата выберите исходный профиль."
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError { notice = "Не удалось сохранить копию профиля." }
        }
    }
}
