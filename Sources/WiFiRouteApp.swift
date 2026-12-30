import Combine
import SwiftUI
import UniformTypeIdentifiers

@main struct WiFiRouteApp: App {
    @StateObject private var model = SiteModel()
    @AppStorage("appearance") private var appearance: Appearance = .system

    var body: some Scene {
        WindowGroup {
            Dashboard(appearance: $appearance)
                .environmentObject(model)
                .preferredColorScheme(appearance.scheme)
        }
    }
}

private enum Appearance: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: String {
        switch self {
        case .system: "Как в системе"
        case .light: "Светлая"
        case .dark: "Тёмная"
        }
    }

    var icon: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }
}

private struct Dashboard: View {
    @Binding var appearance: Appearance
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject var model: SiteModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var format: ListFormat = .hosts
    @State private var entry = ""
    @State private var info = false
    @State private var warn = false
    @State private var picking = false
    @State private var removing: Site?
    @FocusState private var focused: Bool
    private let timer = Timer.publish(every:60, on:.main, in:.common).autoconnect()
    private var host: String? { Address.host(entry) }
    private var canAdd: Bool { host.map { !model.contains($0) } ?? false }
    private var filename: String {
        "WiFiRoute-" + Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds:false))
            .replacingOccurrences(of:":",with:"-")
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let wide = geometry.size.width >= 960 && !typeSize.isAccessibilitySize
                let columns = wide ? AnyLayout(HStackLayout(alignment:.top,spacing:22)) :
                    AnyLayout(VStackLayout(alignment:.leading,spacing:18))
                ScrollView {
                    VStack(alignment:.leading, spacing:22) {
                        summary
                        columns {
                            VStack(spacing:18) {
                                addresses
                                manual
                            }.frame(maxWidth:.infinity,alignment:.topLeading)
                            VStack(spacing:18) {
                                export
                                instructions
                            }.frame(width:wide ? 345 : nil)
                        }
                    }
                    .frame(maxWidth:1150).padding(.horizontal, geometry.size.width > 680 ? 28 : 16)
                    .padding(.vertical,20).frame(maxWidth:.infinity)
                }.scrollDismissesKeyboard(.interactively)
            }
            .background {
                ZStack {
                    Color(uiColor:.systemGroupedBackground)
                    LinearGradient(colors: scheme == .dark
                                   ? [.indigo.opacity(0.20), .blue.opacity(0.045), .cyan.opacity(0.08)]
                                   : [.indigo.opacity(0.08), .clear, .cyan.opacity(0.05)],
                                   startPoint:.topLeading, endPoint:.bottomTrailing)
                }.ignoresSafeArea()
            }
            .navigationTitle("WiFiRoute").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    Button { info = true } label: {
                        Label("Инструкция", systemImage: "book")
                            .labelStyle(.titleAndIcon)
                    }
                    .accessibilityIdentifier("openGuide")
                }
                ToolbarItemGroup(placement:.topBarTrailing) {
                    Menu {
                        Picker("Оформление", selection: $appearance) {
                            ForEach(Appearance.allCases, id: \.self) { mode in
                                Label(mode.title, systemImage: mode.icon).tag(mode)
                            }
                        }.pickerStyle(.inline)
                    } label: {
                        Label("Оформление · \(appearance.title)", systemImage: appearance.icon)
                    }
                    .accessibilityIdentifier("themeMenu")
                    .help("Оформление")
                    Button { model.refresh() } label: {
                        if model.checking { ProgressView() }
                        else { Label("Обновить IP", systemImage:"arrow.clockwise") }
                    }.disabled(model.preparing || model.checking || model.sites.isEmpty)
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("Готово") { focused = false }
                }
            }
            .sheet(isPresented:$info) {
                GuideView().preferredColorScheme(appearance.scheme)
            }
            .fileImporter(isPresented:$picking,allowedContentTypes:[.data]) { result in
                switch result {
                case .success(let url): model.makeCopy(url)
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { model.notice = "Не удалось открыть файл." }
                }
            }
            .fileExporter(isPresented:$model.exporting, document:model.file, contentType:Profile.type,
                          defaultFilename:filename, onCompletion:model.finished)
            .alert("Создать копию профиля?",isPresented:$warn) {
                Button("Выбрать .ovpn") { picking = true }
                Button("Отмена",role:.cancel) {}
            } message: {
                Text("Используйте исходный файл от своего VPN-провайдера. Копия может содержать секретные ключи. Сохраните её под другим именем в разделе «На iPad» и никому не пересылайте. Все приложения на выбранных IP смогут выходить вне VPN, в том числе через сотовую сеть.")
            }
            .alert("WiFiRoute", isPresented:Binding(get:{ model.notice != nil },set:{ if !$0 { model.notice = nil }})) {
                Button("Понятно") { model.notice = nil }
            } message: { Text(model.notice ?? "") }
            .alert("Удалить адрес?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil }}),
                   presenting:removing) { site in
                Button("Удалить",role:.destructive) { model.remove(site.host) }
                Button("Отмена",role:.cancel) {}
            } message: { site in
                Text(site.host + " исчезнет из списка. Уже импортированные профили не изменятся.")
            }
        }
        .onReceive(timer) { _ in
            if phase == .active && !model.checking && !picking && !model.exporting { model.refresh() }
        }
        .onChange(of:phase) { _,state in
            if state == .active && !picking && !model.exporting { model.refresh() }
        }
    }

    private var summary: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:14) {
                Image(systemName:"wifi").font(.system(size:25,weight:.bold))
                    .frame(width:52,height:52).background(.white.opacity(0.17),in:RoundedRectangle(cornerRadius:16))
                VStack(alignment:.leading,spacing:4) {
                    Text("Исключения VPN").font(.title2.bold())
                    Text("Списки адресов и профили OpenVPN").font(.subheadline).opacity(0.85)
                }
            }
            Divider().overlay(.white.opacity(0.4))
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:12)) :
                AnyLayout(HStackLayout(alignment:.top,spacing:10))
            layout {
                metric("Wi-Fi", model.wifi.map { $0 ? "Доступен" : "Нет сети" } ?? "Проверка")
                metric("Выбрано", "\(model.selected) из \(model.sites.count)")
                metric("IP-адреса", model.checking || model.hasErrors ? "—" : "\(model.ips.count)")
            }
        }
        .padding(22).foregroundStyle(.white)
        .background(LinearGradient(colors: scheme == .dark
            ? [Color(red:0.08,green:0.19,blue:0.48), Color(red:0.17,green:0.12,blue:0.43), Color(red:0.31,green:0.10,blue:0.51)]
            : [Color(red:0.13,green:0.26,blue:0.71), Color(red:0.24,green:0.16,blue:0.62), Color(red:0.39,green:0.15,blue:0.70)],
            startPoint:.topLeading,endPoint:.bottomTrailing),in: RoundedRectangle(cornerRadius:26))
    }

    private func metric(_ title:String, _ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.subheadline).opacity(0.8)
            Text(value).font(.headline).monospacedDigit().minimumScaleFactor(0.8)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private var addresses: some View {
        VStack(alignment:.leading, spacing:16) {
            let header = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            header {
                Label("Сайты", systemImage: "globe").font(.title3.bold())
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button(model.allSitesSelected ? "Снять все" : "Выбрать все") {
                    model.toggleAllSites()
                }
                .frame(minHeight: 44)
                .disabled(model.sites.isEmpty)
                .accessibilityIdentifier("toggleAllSites")
            }
            HStack {
                TextField("Домен, ссылка или IP",text:$entry)
                    .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.URL).submitLabel(.done).onSubmit(add)
                    .accessibilityIdentifier("siteEntry")
                if !entry.isEmpty {
                    Button { entry = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("Очистить адрес")
                }
                Button(action:add) { Image(systemName:"plus").font(.headline).frame(width:26,height:30) }
                    .accessibilityLabel("Добавить сайт").accessibilityIdentifier("addSite")
                    .buttonStyle(.borderedProminent).buttonBorderShape(.circle).disabled(!canAdd)
            }.padding(.leading,14).padding(.trailing,6).padding(.vertical,5)
                .background(Color(uiColor:.tertiarySystemFill),in:RoundedRectangle(cornerRadius:18))
            if !entry.isEmpty {
                Text(host.map { model.contains($0) ? $0 + " уже в списке" : "Будет добавлен " + $0 }
                     ?? "Укажите домен или публичный IP без имени пользователя и пароля.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("Если сайт использует поддомены для входа или загрузки данных, добавьте их отдельно.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if model.sites.isEmpty {
                VStack(spacing:10) {
                    Image(systemName:"rectangle.stack.badge.plus").font(.system(size:32)).foregroundStyle(.indigo)
                    Text("Добавьте первый сайт").font(.headline)
                    Text("Вставьте ссылку на любую страницу. В списке сохранится только адрес сайта.")
                        .foregroundStyle(.secondary).font(.subheadline).multilineTextAlignment(.center)
                        .frame(maxWidth:340)
                }.padding(.vertical,26).frame(maxWidth:.infinity)
            } else {
                ForEach(model.sites) { site in
                    Divider()
                    HStack(alignment:.center,spacing:10) {
                        Button { model.toggle(site.host) } label: {
                            Image(systemName:site.selected ? "checkmark.circle.fill" : "circle")
                                .font(.title2).foregroundStyle(site.selected ? Color.accentColor : .secondary)
                                .frame(width:40,height:44)
                        }.accessibilityLabel((site.selected ? "Снять отметку " : "Выбрать ") + site.host)
                        VStack(alignment:.leading,spacing:5) {
                            Text(site.host).font(.headline).textSelection(.enabled)
                            if let error = model.errors[site.host] {
                                Label(error, systemImage:"exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                            } else if let list = model.answers[site.host] {
                                ForEach(list, id:\.self) { ip in
                                    Text(ip).font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            } else { Text("Проверка DNS…").font(.footnote).foregroundStyle(.secondary) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        Button { removing = site } label: {
                            Image(systemName:"trash").foregroundStyle(.secondary).frame(width:40,height:44)
                        }.accessibilityLabel("Удалить " + site.host)
                    }
                }
                if let time = model.lastCheck {
                    Divider()
                    Text("Проверка DNS в " + time.formatted(date:.omitted,time:.standard))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }.disabled(model.preparing).panel()
    }

    private var manual: some View {
        let entries = format.entries(model.sites,answers:model.answers)
        let waiting = format != .hosts && model.checking
        return VStack(alignment:.leading,spacing:14) {
            Label("Список для VPN-клиента",systemImage:"list.bullet.rectangle").font(.title3.bold())
            Text("Если в вашем VPN есть раздел «Исключения», скопируйте список в нужном формате и вставьте его туда.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Picker("Формат",selection:$format) {
                ForEach(ListFormat.allCases) { item in Text(item.rawValue).tag(item) }
            }.pickerStyle(.segmented)
            if !entries.isEmpty && !waiting {
                ScrollView {
                    Text(entries.joined(separator:"\n")).font(.footnote.monospaced())
                        .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:min(140, CGFloat(entries.count) * 21 + 8))
            } else if format != .hosts && model.hasErrors {
                Text("Для полного списка IP исправьте ошибки DNS.").font(.footnote).foregroundStyle(.orange)
            }
            Button {
                UIPasteboard.general.setItems([[UTType.plainText.identifier:entries.joined(separator:"\n")]],
                                              options:[.localOnly:true])
                model.notice = "Список скопирован. Добавьте его в исключения VPN-клиента, если он поддерживает этот формат."
            } label: {
                Label("Скопировать список",systemImage:"doc.on.clipboard").frame(maxWidth:.infinity)
            }.buttonStyle(.bordered).controlSize(.large).disabled(entries.isEmpty || waiting)
            if format != .hosts {
                Text("Если IP изменятся, обновите список в VPN-клиенте. Правила CIDR /32 и /128 относятся к отдельным адресам.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.panel()
    }
    private var export: some View {
        VStack(alignment:.leading,spacing:14) {
            Label("Профиль .ovpn",systemImage:"doc.on.doc").font(.title3.bold())
            Text("Для OpenVPN Connect можно создать копию профиля провайдера с исключениями для выбранных IP.")
                .font(.subheadline).foregroundStyle(.secondary)
            if model.hasErrors {
                warning("Проверьте адреса с ошибкой DNS или снимите отметки.")
            } else if model.needsUpdate {
                warning(model.selected == 0 ? "Для возврата выберите исходный профиль в OpenVPN Connect." :
                        "Список IP изменился. Создайте копию заново и повторно импортируйте её.")
            } else if model.lastExport != nil && !model.checking {
                Label("Копия сохранена. Подключение проверяйте в VPN-клиенте.",systemImage:"doc.badge.clock")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if model.ready {
                HStack {
                    Text("IPv4 · \(model.count4)")
                    Spacer()
                    Text("IPv6 · \(model.ips.count - model.count4)")
                }.font(.subheadline.bold()).monospacedDigit()
            }
            Button { focused = false; warn = true } label: {
                Label(model.preparing ? "Проверка…" : "Создать копию",systemImage:"square.and.arrow.up")
                    .frame(maxWidth:.infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.ready)
            Text("Изменения вступят в силу только после импорта и подключения нового профиля.")
                .font(.footnote).foregroundStyle(.secondary)
        }.panel()
    }
    private func warning(_ text:String) -> some View {
        Label(text,systemImage:"exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
    }
    private var instructions: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Подключение OpenVPN").font(.headline)
            step(1,"Сохраните копию в «Файлы» на iPad.")
            step(2,"Откройте её в OpenVPN Connect и подключите новый профиль.")
            step(3,"Для отмены вернитесь к исходному профилю в VPN-клиенте.")
            Divider()
            Text("Исключение действует на весь IP. Вне Wi-Fi трафик может пойти через сотовую сеть.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.panel()
    }
    private func step(_ n:Int, _ text:String) -> some View {
        HStack(alignment:.top,spacing:10) {
            Text("\(n)").font(.footnote.bold()).foregroundStyle(Color.accentColor)
                .frame(width:23,height:23).background(Color.accentColor.opacity(0.12),in:Circle())
            Text(text).font(.subheadline).fixedSize(horizontal:false,vertical:true)
        }
    }
    private func add() {
        guard let host, canAdd else { return }
        model.add(host); entry = ""; focused = false
    }
}

private extension View {
    func panel() -> some View {
        self.padding(20).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:24))
    }
}

private struct GuideView: View {
    @Environment(\.dismiss) private var dismiss
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    var body: some View {
        NavigationStack {
            List {
                Section("WiFiRoute \(version) · сборка \(build)") {
                    NavigationLink {
                        launchGuide
                    } label: {
                        Label("Первый запуск и подпись", systemImage: "ipad")
                    }
                    NavigationLink {
                        vpnGuide
                    } label: {
                        Label("Как включить обход", systemImage: "arrow.triangle.branch")
                    }
                    Text("WiFiRoute готовит правила. Включайте их в своём VPN-клиенте. Галочки показывают выбор для экспорта, а значок Wi-Fi — доступность сети.")
                }
                Section("Оформление") {
                    Text("Нажмите значок темы рядом с кнопкой обновления. Выберите «Как в системе», «Светлая» или «Тёмная». Выбор сохраняется только для WiFiRoute.")
                }
                Section("Как работают исключения") {
                    Text("Для example.org, login.example.org и api.example.org нужны отдельные записи, если эти адреса должны идти в обход VPN.")
                    Text("Приложение запрашивает IP при смене сети, при возврате в окно, каждую минуту в открытом окне и перед созданием профиля. Кэш DNS, браузер и VPN могут возвращать разные IPv4 и IPv6.")
                    Text("Исключения применяются ко всем программам на этих IP. При смене адреса импортируйте новую копию, созданную из оригинала.")
                }
                Section("Конфиденциальность") {
                    Text("Список сайтов и IP из последнего экспорта хранятся на iPad. Профиль может содержать приватные ключи. Выберите папку «На iPad» и не публикуйте его.")
                }
                Section("Обратная связь") {
                    Link("jackito@ya.ru",destination:URL(string:"mailto:jackito@ya.ru")!)
                }
            }
            .navigationTitle("Инструкция").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
        }
    }

    private var launchGuide: some View {
        List {
            Section("Первый запуск") {
                Text("Нажмите значок WiFiRoute на iPad. Если виден экран «Исключения VPN», всё готово. Код активации не нужен.")
            }
            Section("Если iPad просит проверить приложение") {
                Text("1. Подключитесь к интернету. Откройте «Настройки» → «Основные» → «VPN и управление устройством».")
                Text("2. Выберите учётную запись Apple, которой вы подписали WiFiRoute. Найдите приложение в списке. Если iPad ещё не доверяет вашему разработчику, нажмите «Доверять» и следуйте подсказкам системы.")
                Text("3. Если у WiFiRoute стоит «Не проверено», нажмите синюю кнопку «Проверить приложение» и подтвердите. Это может потребоваться даже при доверии к разработчику.")
                Text("4. Дождитесь отметки «Проверено» и откройте WiFiRoute.")
                Label("Не нажимайте «Удалить приложения». Эта кнопка может удалить и другие приложения того же разработчика.", systemImage: "exclamationmark.triangle")
            }
            Section("Если остаётся «Не проверено»") {
                Text("Если VPN включён, он может мешать проверке Apple. Подключитесь к доверенной сети Wi-Fi. Пока VPN отключён, другие приложения тоже могут передавать данные напрямую.")
                Text("1. Временно отключите VPN на iPad.")
                Text("2. Вернитесь на страницу разработчика, нажмите «Проверить приложение» и подтвердите проверку.")
                Text("3. Сразу после попытки включите VPN обратно, даже если проверка не удалась. Убедитесь, что VPN подключён.").fontWeight(.medium)
            }
            Section("Если требуется режим разработчика") {
                Text("Для тестовой установки через Xcode откройте «Настройки» → «Конфиденциальность и безопасность» → «Режим разработчика». После перезагрузки подтвердите включение на iPad.")
            }
            Section("Если срок подписи истёк") {
                Text("Бесплатный профиль Xcode действует 7 дней с момента выдачи. На Mac заново соберите приложение с действующим профилем под той же учётной записью и установите поверх прежней версии. Не удаляйте приложение, чтобы не потерять список сайтов.")
                Link("О бесплатной подписи Apple", destination: URL(string: "https://developer.apple.com/help/account/basics/about-your-developer-account/")!)
            }
        }
        .navigationTitle("Первый запуск и подпись")
    }

    private var vpnGuide: some View {
        List {
            Section("Выберите сайты") {
                Text("Вставьте адрес, нажмите «+» и отметьте сайт. Кнопка «Выбрать все» отмечает весь список и меняется на «Снять все». Добавьте отдельно поддомены для входа и загрузки данных. Затем выберите один из двух способов.")
            }
            Section("Если VPN принимает список исключений") {
                Text("В разделе «Список для VPN-клиента» выберите подходящий формат и нажмите «Скопировать список». Вставьте его в исключения VPN-клиента, выберите обход для этих адресов и примените настройки.")
            }
            Section("Через OpenVPN Connect, например с hidemy.name") {
                Text("1. Установите OpenVPN Connect. Получите у провайдера исходный файл .ovpn и сохраните его в «Файлах». Если доступен только прямой импорт, запросите файл у провайдера.")
                Link("Инструкция hidemy.name для iPad", destination: URL(string: "https://hide-my-name.me/faq/vpn/vpn-installation-and-configuration/third-party-applications/openvpn-for-ios/")!)
                Text("2. В WiFiRoute нажмите «Создать копию» → «Выбрать .ovpn». Выберите оригинал и сохраните копию под новым именем в разделе «На iPad». Не пересылайте файлы профиля.")
                Text("3. Импортируйте копию в OpenVPN Connect и подключите новый профиль. Само приложение hidemy.name эти правила не получит.")
            }
            Section("Проверка и отмена") {
                Text("Проверьте подключение в VPN-клиенте и откройте сайт. WiFiRoute не видит фактический маршрут браузера. Вне Wi-Fi трафик может идти по сотовой сети.")
                Text("Чтобы отменить обход, удалите добавленные правила в VPN-клиенте или вернитесь к исходному профилю. Снятие галочки в WiFiRoute не меняет уже применённые правила.")
            }
        }
        .navigationTitle("Как включить обход")
    }
}
