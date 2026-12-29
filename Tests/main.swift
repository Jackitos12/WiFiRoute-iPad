import Foundation
func check(_ value: Bool, _ description: String) {
    guard value else { fatalError(description) }
}
func rejected(_ block: () throws -> Void) {
    do { try block(); fatalError("Expected rejection") } catch {}
}
check(Address.host(" https://API.Example.org:443/a?q=b#view ") == "api.example.org", "URL")
check(Address.host("https://[2606:4700:4700::1111]/") == "2606:4700:4700::1111", "IPv6")
check(Address.host("example.org.") == "example.org", "absolute DNS")
for invalid in ["bad", "https://login:pwd@example.org/", "*.*.org", "127.0.0.1", "10.10.0.1", "::1", "fe80::1", "0.0.0.0", "ftp://example.org", "a..b", "a.org\nroute"] {
    check(Address.host(invalid) == nil, invalid)
}
let sites = [Site(host:"example.org"), Site(host:"api.example.org"), Site(host:"other.example.org",selected:false)]
let answers = ["example.org":["192.0.2.7","2001:db8::1"], "api.example.org":["192.0.2.7","203.0.113.40"]]
let ips = try Rules.addresses(sites, answers)
check(ips.count == 3, "deduplicate shared addresses")
rejected { _ = try Rules.addresses(sites, ["example.org":["192.0.2.7"]]) }
rejected { _ = try Rules.lines(["1.1.1.1\nremote other"]) }
let base = "client\nremote vpn.example.org 1194 udp\n<ca>\nEXAMPLE\n</ca>"
for end in ["\r\n","\n"] {
    let input = Data(base.replacingOccurrences(of: "\n", with: end).utf8)
    let exported = try Rules.makeCopy(input, ips:ips)
    let copy = String(decoding:exported,as:UTF8.self)
    check(exported.starts(with:input), "source preservation")
    check(copy.contains("route 192.0.2.7 255.255.255.255 net_gateway"+end), "IPv4")
    check(copy.contains("route-ipv6 2001:db8::1/128 net_gateway"+end), "IPv6")
    check(copy.contains("route 203.0.113.40 255.255.255.255 net_gateway"+end), "subdomain")
    check(!copy.contains("example.org/") && !copy.contains("api.example.org"), "no names or paths")
    rejected { _ = try Rules.makeCopy(exported, ips:ips) }
    let changed = try Rules.makeCopy(input, ips:["203.0.113.19"])
    check(!String(decoding:changed,as:UTF8.self).contains("192.0.2.7"), "stale rule")
}
for s in ["", "not a vpn profile",base+"\nkey key.pem",base+"\nroute 192.0.2.7",base+"\nblock-ipv6",base+"\nroute-nopull",base+"\n<cert>\n..."] {
    rejected { _ = try Rules.makeCopy(Data(s.utf8), ips:ips) }
}
print("OK · URL, IPv4, IPv6, subdomains, DNS errors, shared IPs, changes, OpenVPN copy, source bytes, conflicts")
check(ListFormat.hosts.entries(sites,answers:[:]) == ["example.org","api.example.org"], "exact names, offline")
check(ListFormat.ip.entries(sites,answers:answers) == ips, "plain IP")
check(ListFormat.cidr.entries(sites,answers:answers) == ["192.0.2.7/32","2001:db8::1/128","203.0.113.40/32"], "exact CIDR")
check(ListFormat.ip.entries(sites,answers:[:]).isEmpty, "reject partial DNS")
print("OK · selected hosts, IP, CIDR")
