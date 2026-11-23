//
//  SonosDiscovery.swift
//  Nuage
//
//  Created by Laurin Brandner on 12.11.26.
//

import Foundation
import Darwin
import Network

enum SonosDiscovery {

    /// Searches the local network for Sonos speakers and returns the groups of their household.
    static func groups(timeout: TimeInterval = 2) async throws -> [SonosGroup] {
        var triedURLs = Set<URL>()
        var lastError: Error?

        // Every speaker knows the topology of the whole household
        func zoneGroups(from baseURLs: Set<URL>) async -> [SonosGroup]? {
            for baseURL in baseURLs.subtracting(triedURLs) {
                triedURLs.insert(baseURL)
                do {
                    return try await SonosClient(baseURL: baseURL).zoneGroups()
                }
                catch {
                    lastError = error
                }
            }
            return nil
        }

        // Bonjour leaves the choice of interfaces to the system, so it also works e.g. with a VPN
        if let groups = await zoneGroups(from: browseSpeakers(timeout: timeout)) {
            return groups
        }

        // Older speakers might not advertise the Bonjour service
        let baseURLs = try await Task.detached {
            try searchSpeakers(timeout: timeout)
        }.value
        if let groups = await zoneGroups(from: baseURLs) {
            return groups
        }

        if let lastError = lastError {
            throw lastError
        }
        return []
    }

    /// Browses for the `_sonos._tcp` Bonjour service and collects the base URLs from the `location` in the
    /// TXT records. It returns as soon as speakers are found, because any of them can provide the whole household.
    /// Without access to the local network, the browser keeps waiting until the timeout.
    private static func browseSpeakers(timeout: TimeInterval) async -> Set<URL> {
        /// Only accessed on `queue`
        final class Results: @unchecked Sendable {
            var baseURLs = Set<URL>()
        }

        let queue = DispatchQueue(label: "ch.laurinbrandner.nuage.sonos-discovery")
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_sonos._tcp", domain: nil), using: .tcp)
        let results = Results()

        return await withCheckedContinuation { continuation in
            // Every path ends by cancelling the browser, which reports `.cancelled` exactly once
            browser.stateUpdateHandler = { state in
                switch state {
                case .failed(let error):
                    print("Failed to browse for Sonos speakers: \(error)")
                    browser.cancel()
                case .cancelled:
                    continuation.resume(returning: results.baseURLs)
                default:
                    break
                }
            }
            browser.browseResultsChangedHandler = { browseResults, _ in
                for result in browseResults {
                    guard case .bonjour(let record) = result.metadata,
                          let location = record["location"],
                          let baseURL = baseURL(fromLocation: location) else { continue }
                    results.baseURLs.insert(baseURL)
                }

                if !results.baseURLs.isEmpty {
                    browser.cancel()
                }
            }

            queue.asyncAfter(deadline: .now() + timeout) {
                browser.cancel()
            }
            browser.start(queue: queue)
        }
    }

    /// Sends an SSDP search and collects the base URLs (e.g. `http://192.168.1.10:1400`) of the speakers that respond.
    private static func searchSpeakers(timeout: TimeInterval) throws -> Set<URL> {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }

        // Wake up regularly so the deadline is respected
        var receiveTimeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(1900).bigEndian
        address.sin_addr.s_addr = inet_addr("239.255.255.250")

        let message = [
            "M-SEARCH * HTTP/1.1",
            "HOST: 239.255.255.250:1900",
            "MAN: \"ssdp:discover\"",
            "MX: 1",
            "ST: urn:schemas-upnp-org:device:ZonePlayer:1",
            "",
            ""
        ].joined(separator: "\r\n")

        // Without an explicit interface, the routing table picks one for the multicast address. A VPN
        // usually routes 224.0.0.0/4 into its tunnel, so the search is sent on every LAN interface instead.
        // `nil` falls back to the routing table if no suitable interface was found.
        let interfaceAddresses: [in_addr?] = {
            let addresses = multicastInterfaceAddresses()
            return addresses.isEmpty ? [nil] : addresses
        }()

        var sendError: Int32?
        var didSend = false
        for interfaceAddress in interfaceAddresses {
            if var interfaceAddress = interfaceAddress {
                let result = setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &interfaceAddress, socklen_t(MemoryLayout<in_addr>.size))
                guard result == 0 else {
                    sendError = errno
                    continue
                }
            }

            // UDP is unreliable, so the search is sent twice
            for _ in 0..<2 {
                let sent = message.withCString { pointer in
                    withUnsafePointer(to: &address) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, pointer, strlen(pointer), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                if sent < 0 {
                    sendError = errno
                }
                else {
                    didSend = true
                }
            }
        }
        // This happens e.g. if the user denied access to the local network
        if !didSend, let sendError = sendError {
            throw POSIXError(POSIXErrorCode(rawValue: sendError) ?? .EIO)
        }

        var baseURLs = Set<URL>()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { continue }

            let response = String(decoding: buffer[..<count], as: UTF8.self)
            guard response.contains("ZonePlayer"),
                  let location = header("LOCATION", in: response),
                  let baseURL = baseURL(fromLocation: location) else { continue }

            baseURLs.insert(baseURL)
        }

        return baseURLs
    }

    /// The IPv4 addresses of the interfaces that are up and support multicast, excluding loopback and
    /// point-to-point interfaces like VPN tunnels (`utun`).
    private static func multicastInterfaceAddresses() -> [in_addr] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return [] }
        defer { freeifaddrs(interfaces) }

        let required = UInt32(IFF_UP | IFF_RUNNING | IFF_MULTICAST)
        let excluded = UInt32(IFF_LOOPBACK | IFF_POINTOPOINT)

        var addresses = [in_addr]()
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard interface.ifa_flags & required == required,
                  interface.ifa_flags & excluded == 0,
                  let address = interface.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { continue }

            let ipv4Address = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            addresses.append(ipv4Address)
        }

        return addresses
    }

    /// Turns the location of the device description (e.g. `http://192.168.1.10:1400/xml/device_description.xml`)
    /// into the base URL of the speaker.
    private static func baseURL(fromLocation location: String) -> URL? {
        guard var components = URLComponents(string: location) else { return nil }

        components.path = ""
        components.query = nil
        return components.url
    }

    private static func header(_ name: String, in response: String) -> String? {
        let prefix = name.lowercased() + ":"
        for line in response.components(separatedBy: "\r\n") where line.lowercased().hasPrefix(prefix) {
            return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        }

        return nil
    }

}
