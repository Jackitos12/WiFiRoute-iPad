import Foundation
import Darwin

struct RouteFailure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

enum Address {
    static func literal(_ text: String) -> String? {
        guard !text.utf8.contains(0) else { return nil }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            guard inet_ntop(AF_INET, &v4, &buf, socklen_t(buf.count)) != nil else { return nil }
        } else if inet_pton(AF_INET6, text, &v6) == 1 {
            guard inet_ntop(AF_INET6, &v6, &buf, socklen_t(buf.count)) != nil else { return nil }
        } else { return nil }
        return String(cString: buf)
    }

    // Never expand a DNS answer into a bypass for a private, loopback or multicast network.
    static func allowed(_ text: String) -> Bool {
        guard let ip = literal(text) else { return false }
        if ip.contains(":") {
            var addr = in6_addr()
            guard inet_pton(AF_INET6, ip, &addr) == 1 else { return false }
            return withUnsafeBytes(of: &addr) { ($0[0] & 0xe0) == 0x20 }
        }
        let n = ip.split(separator: ".").compactMap { Int($0) }
        guard n.count == 4 else { return false }
        let a = n[0], b = n[1]
        return a != 0 && a != 10 && a != 127 && a < 224
            && !(a == 100 && (64...127).contains(b))
            && !(a == 169 && b == 254) && !(a == 172 && (16...31).contains(b))
            && !(a == 192 && b == 168) && !(a == 198 && (18...19).contains(b))
    }

    static func host(_ input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains("\\"), !s.contains(where: { $0.isWhitespace }),
              !s.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        if let ip = literal(s) { return allowed(ip) ? ip : nil }
        let full = s.hasPrefix("//") ? "https:" + s : (s.contains("://") ? s : "https://" + s)
        guard let c = URLComponents(string: full), ["http", "https"].contains(c.scheme?.lowercased() ?? ""),
              c.user == nil, c.password == nil, c.port.map({ (1...65535).contains($0) }) ?? true,
              var h = c.url?.host?.lowercased() else { return nil }
        if h.hasPrefix("[") && h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.hasSuffix(".") { h.removeLast() }
        if let ip = literal(h) { return allowed(ip) ? ip : nil }
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard h.utf8.count <= 253, labels.count > 1, labels.last?.contains(where: { $0.isLetter }) == true,
              labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        return h
    }

    static func resolve(_ host: String) throws -> [String] {
        guard Self.host(host) == host else { throw RouteFailure("Проверьте адрес") }
        if let ip = literal(host) { return [ip] }
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        var root: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &root) == 0, let head = root else {
            throw RouteFailure("Нет ответа DNS")
        }
        defer { freeaddrinfo(head) }
        var addresses = Set<String>()
        var cursor = root
        while let node = cursor?.pointee {
            cursor = node.ai_next
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(node.ai_addr, node.ai_addrlen, &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0, let ip = literal(String(cString: buffer)),
                  allowed(ip) else { throw RouteFailure("DNS вернул неподходящий IP") }
            addresses.insert(ip)
        }
        guard !addresses.isEmpty else { throw RouteFailure("Нет IP-адресов") }
        return addresses.sorted()
    }
}

struct Site: Identifiable, Codable, Equatable {
    let host: String
    var selected = true
    var id: String { host }
}

enum Rules {
    static let marker = "# WiFiRoute iPad"
    static func addresses(_ sites: [Site], _ answers: [String: [String]]) throws -> [String] {
        let selected = sites.filter(\.selected)
        guard !selected.isEmpty else { throw RouteFailure("Выберите хотя бы один сайт.") }
        var unique = Set<String>()
        for site in selected {
            guard let list = answers[site.host], !list.isEmpty else {
                throw RouteFailure("Не удалось проверить " + site.host + ". Обновите адреса или снимите отметку.")
            }
            for entry in list {
                guard let ip = Address.literal(entry), Address.allowed(ip) else {
                    throw RouteFailure("Проверьте IP для " + site.host)
                }
                unique.insert(ip)
            }
        }
        return unique.sorted()
    }

    static func lines(_ addresses: [String]) throws -> [String] {
        guard !addresses.isEmpty else { throw RouteFailure("Нет проверенных адресов.") }
        return try addresses.map { ip in
            guard Address.literal(ip) == ip && Address.allowed(ip) else { throw RouteFailure("Недопустимый адрес") }
            return ip.contains(":") ? "route-ipv6 \(ip)/128 net_gateway" : "route \(ip) 255.255.255.255 net_gateway"
        }
    }

    // Treat the imported configuration as opaque bytes. Add only numeric host routes.
    static func makeCopy(_ source: Data, ips: [String]) throws -> Data {
        guard source.count <= 2_097_152, !source.contains(0),
              let raw = String(data: source, encoding: .utf8), !raw.isEmpty else {
            throw RouteFailure("Нужен текстовый файл .ovpn в UTF-8 размером до 2 МБ.")
        }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard !text.contains("\r"), !text.contains(marker) else {
            throw RouteFailure("Выберите исходный профиль без правил WiFiRoute. Это предотвратит накопление старых IP.")
        }
        var remote = false, client = false, skipBlock: String?
        var routes = Set<String>()
        for row in text.split(separator: "\n") {
            let line = row.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{feff}")))
            if let end = skipBlock {
                if line == end { skipBlock = nil }
                continue
            }
            if line.hasPrefix("<") && line.hasSuffix(">") && !line.hasPrefix("</") && line != "<connection>" {
                skipBlock = "</" + String(line.dropFirst())
                continue
            }
            let words = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard let first = words.first else { continue }
            let command = first.hasPrefix("--") ? String(first.dropFirst(2)) : first
            switch command {
            case "remote": remote = remote || words.count > 1
            case "client", "tls-client": client = true
            case "route", "route-ipv6":
                if words.count > 1, let value = words[1].split(separator: "/").first,
                   let ip = Address.literal(String(value)) { routes.insert(ip) }
            case "route-noexec", "route-nopull", "config", "secret", "server", "server-ipv6":
                throw RouteFailure("Этот профиль использует особые правила подключения. Выберите обычный клиентский профиль.")
            case "ca", "cert", "key", "tls-auth", "tls-crypt", "tls-crypt-v2", "pkcs12", "auth-user-pass", "crl-verify":
                if words.count > 1 && words[1] != "[inline]" && !words[1].hasPrefix("#") && !words[1].hasPrefix(";") {
                    throw RouteFailure("Профиль ссылается на другие файлы. Нужен единый .ovpn со встроенными сертификатами.")
                }
            default: break
            }
            if command == "block-ipv6" && ips.contains(where: { $0.contains(":") }) {
                throw RouteFailure("В профиле заблокирован IPv6. Проверьте настройки у VPN-провайдера.")
            }
        }
        guard remote && client && skipBlock == nil else { throw RouteFailure("Не удалось распознать клиентский профиль OpenVPN.") }
        guard routes.isDisjoint(with: ips) else { throw RouteFailure("В файле уже есть маршрут к выбранному IP. Проверьте исходный профиль.") }
        let eol = raw.contains("\r\n") ? "\r\n" : "\n"
        let rules = try lines(ips)
        let suffix = (source.last == 10 ? "" : eol) + ([marker] + rules).joined(separator: eol) + eol
        return source + Data(suffix.utf8)
    }
}

enum ListFormat: String, CaseIterable, Identifiable {
    case hosts = "Адреса", ip = "IP", cidr = "CIDR"
    var id: String { rawValue }
    func entries(_ sites: [Site], answers: [String:[String]]) -> [String] {
        if self == .hosts { return sites.filter(\.selected).map(\.host) }
        guard let values = try? Rules.addresses(sites, answers) else { return [] }
        if self == .ip { return values }
        return values.map { $0 + ($0.contains(":") ? "/128" : "/32") }
    }
}
