//
//  SonosClient.swift
//  Nuage
//
//  Created by Laurin Brandner on 12.11.26.
//

import Foundation

/// A group of Sonos speakers playing in sync, possibly consisting of a single speaker.
struct SonosGroup: Identifiable, Hashable, Sendable {

    /// The UUID of the group's coordinator, e.g. `RINCON_000E58...`.
    var id: String
    var name: String

    /// The base URL of the coordinator, which handles the transport of the whole group.
    var coordinatorURL: URL

}

enum SonosTransportState: String, Sendable {
    case playing = "PLAYING"
    case paused = "PAUSED_PLAYBACK"
    case stopped = "STOPPED"
    case transitioning = "TRANSITIONING"
    case noMedia = "NO_MEDIA_PRESENT"
}

struct SonosPositionInfo: Sendable {
    var position: TimeInterval
    /// 0 if the speaker doesn't know the duration, e.g. of a relayed stream.
    var duration: TimeInterval
    var trackURI: String
}

struct SonosError: Error, CustomStringConvertible {

    var action: String
    var statusCode: Int
    /// The UPnP error code, e.g. 701 (transition not available) or 714 (illegal MIME type).
    var upnpErrorCode: String?

    var description: String {
        return "Sonos \(action) failed with status \(statusCode), UPnP error \(upnpErrorCode ?? "unknown")"
    }

}

/// A minimal client for the local UPnP (SOAP) API of a Sonos speaker.
struct SonosClient: Sendable {

    var baseURL: URL

    private enum Service {
        case avTransport
        case groupRenderingControl
        case zoneGroupTopology
        case musicServices
        case contentDirectory

        var controlPath: String {
            switch self {
            case .avTransport: return "/MediaRenderer/AVTransport/Control"
            case .groupRenderingControl: return "/MediaRenderer/GroupRenderingControl/Control"
            case .zoneGroupTopology: return "/ZoneGroupTopology/Control"
            case .musicServices: return "/MusicServices/Control"
            case .contentDirectory: return "/MediaServer/ContentDirectory/Control"
            }
        }

        var urn: String {
            switch self {
            case .avTransport: return "urn:schemas-upnp-org:service:AVTransport:1"
            case .groupRenderingControl: return "urn:schemas-upnp-org:service:GroupRenderingControl:1"
            case .zoneGroupTopology: return "urn:schemas-upnp-org:service:ZoneGroupTopology:1"
            case .musicServices: return "urn:schemas-upnp-org:service:MusicServices:1"
            case .contentDirectory: return "urn:schemas-upnp-org:service:ContentDirectory:1"
            }
        }
    }

    // MARK: - Transport

    func setTransportURI(_ uri: URL, metadata: String) async throws {
        try await perform("SetAVTransportURI", on: .avTransport, arguments: [
            ("InstanceID", "0"),
            ("CurrentURI", uri.absoluteString),
            ("CurrentURIMetaData", metadata)
        ])
    }

    func play() async throws {
        try await perform("Play", on: .avTransport, arguments: [("InstanceID", "0"), ("Speed", "1")])
    }

    func pause() async throws {
        try await perform("Pause", on: .avTransport, arguments: [("InstanceID", "0")])
    }

    func stop() async throws {
        try await perform("Stop", on: .avTransport, arguments: [("InstanceID", "0")])
    }

    func seek(to position: TimeInterval) async throws {
        try await perform("Seek", on: .avTransport, arguments: [
            ("InstanceID", "0"),
            ("Unit", "REL_TIME"),
            ("Target", format(position: position))
        ])
    }

    /// Replaces the speaker's queue with a single track and makes the queue the source of playback.
    /// Music service tracks like the ones of SoundCloud can only be played from the queue.
    func replaceQueue(with uri: URL, metadata: String, coordinatorID: String) async throws {
        try await perform("RemoveAllTracksFromQueue", on: .avTransport, arguments: [("InstanceID", "0")])

        let response = try await perform("AddURIToQueue", on: .avTransport, arguments: [
            ("InstanceID", "0"),
            ("EnqueuedURI", uri.absoluteString),
            ("EnqueuedURIMetaData", metadata),
            ("DesiredFirstTrackNumberEnqueued", "0"),
            ("EnqueueAsNext", "0")
        ])
        let trackNumber = response["FirstTrackNumberEnqueued"].flatMap { Int($0) } ?? 1

        guard let queueURI = URL(string: "x-rincon-queue:\(coordinatorID)#0") else { return }
        try await setTransportURI(queueURI, metadata: "")
        try await perform("Seek", on: .avTransport, arguments: [
            ("InstanceID", "0"),
            ("Unit", "TRACK_NR"),
            ("Target", String(trackNumber))
        ])
    }

    func transportState() async throws -> SonosTransportState? {
        let response = try await perform("GetTransportInfo", on: .avTransport, arguments: [("InstanceID", "0")])
        return response["CurrentTransportState"].flatMap(SonosTransportState.init(rawValue:))
    }

    func positionInfo() async throws -> SonosPositionInfo {
        let response = try await perform("GetPositionInfo", on: .avTransport, arguments: [("InstanceID", "0")])
        return SonosPositionInfo(position: parse(position: response["RelTime"]),
                                 duration: parse(position: response["TrackDuration"]),
                                 trackURI: response["TrackURI"] ?? "")
    }

    // MARK: - Volume

    /// The volume of the whole group, between 0 and 100.
    func groupVolume() async throws -> Int {
        let response = try await perform("GetGroupVolume", on: .groupRenderingControl, arguments: [("InstanceID", "0")])
        return response["CurrentVolume"].flatMap { Int($0) } ?? 0
    }

    func setGroupVolume(_ volume: Int) async throws {
        try await perform("SetGroupVolume", on: .groupRenderingControl, arguments: [
            ("InstanceID", "0"),
            ("DesiredVolume", String(min(max(volume, 0), 100)))
        ])
    }

    // MARK: - Topology

    /// Returns all groups of the household this speaker belongs to.
    func zoneGroups() async throws -> [SonosGroup] {
        let response = try await perform("GetZoneGroupState", on: .zoneGroupTopology, arguments: [])
        // The state is an XML document itself, which has already been unescaped by the parser
        guard let state = response["ZoneGroupState"]?.data(using: .utf8) else { return [] }

        let delegate = ZoneGroupParser()
        let parser = XMLParser(data: state)
        parser.delegate = delegate
        parser.parse()

        return delegate.groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Music Services

    /// Returns the SoundCloud account linked in the Sonos app, nil if there is none.
    /// This relies on undocumented behavior: the service is looked up by name, and the account's
    /// serial number is taken from a SoundCloud favorite or the speaker's account status page.
    func soundCloudAccount() async throws -> SonosMusicServiceAccount? {
        let response = try await perform("ListAvailableServices", on: .musicServices, arguments: [])
        guard let descriptors = response["AvailableServiceDescriptorList"],
              let service = AttributesParser.attributes(of: "Service", in: descriptors).first(where: { $0["Name"] == "SoundCloud" }),
              let serviceID = service["Id"].flatMap({ Int($0) }) else {
            print("Sonos doesn't offer SoundCloud")
            return nil
        }

        var account = SonosMusicServiceAccount(serviceID: serviceID)

        // A favorite, a playing or a queued item reveals the exact format the speaker uses,
        // if the user saved or played a SoundCloud item in the Sonos app. The account belongs to
        // the household, so every group is checked.
        var items = (try? await browse("FV:2")) ?? []
        let coordinators = ((try? await zoneGroups()) ?? []).map { SonosClient(baseURL: $0.coordinatorURL) }
        for client in [self] + coordinators.filter({ $0.baseURL != baseURL }) {
            items += await client.currentItem().map { [$0] } ?? []
            items += (try? await client.browse("Q:0")) ?? []
        }

        // Items with metadata also reveal how the speaker describes a track
        items.sort { ($0.metadata != nil || $0.descriptor != nil) && $1.metadata == nil && $1.descriptor == nil }

        for favorite in items {
            guard let uri = favorite.uri, let query = uri.split(separator: "?", maxSplits: 1).last,
                  uri.hasPrefix("x-sonos"),
                  let uriTemplate = SonosMusicServiceAccount.template(replacingTrackIDIn: uri) else { continue }

            var parameters = [String: String]()
            for pair in query.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    parameters[parts[0]] = parts[1]
                }
            }
            guard parameters["sid"] == String(serviceID), let serialNumber = parameters["sn"] else { continue }

            // The item is used as a template, its track ID is replaced by the one to play
            account.serialNumber = serialNumber
            account.uriTemplate = uriTemplate
            account.descriptor = favorite.descriptor
            account.itemClass = favorite.itemClass
            if let metadata = favorite.metadata {
                account.descriptor = FavoritesParser.descriptor(inMetadata: metadata) ?? account.descriptor
                account.itemIDTemplate = FavoritesParser.value(of: "id", inElement: "item", inMetadata: metadata)
                    .flatMap(SonosMusicServiceAccount.template(replacingTrackIDIn:))
                account.itemClass = FavoritesParser.text(ofElement: "upnp:class", inMetadata: metadata) ?? account.itemClass
            }
            print("Found the Sonos SoundCloud account in a favorite or the queue: \(uri.prefix { $0 != "?" }), item \(account.itemIDTemplate ?? "derived"), descriptor \(account.descriptor ?? "guessed"), class \(account.itemClass ?? "guessed")")
            return account
        }

        // Older firmware lists the accounts on a status page
        var request = URLRequest(url: baseURL.appendingPathComponent("/status/accounts"), timeoutInterval: 5)
        request.httpMethod = "GET"
        let status = try? await URLSession.shared.data(for: request)
        print("Sonos account status page: \((status?.1 as? HTTPURLResponse)?.statusCode ?? 0)")
        if let (data, response) = status,
           (response as? HTTPURLResponse)?.statusCode == 200 {
            let accounts = AttributesParser.attributes(of: "Account", in: String(decoding: data, as: UTF8.self))
            if let serialNumber = accounts.first(where: { $0["Type"] == String(account.serviceType) && $0["Deleted"] != "1" })?["SerialNum"] {
                account.serialNumber = serialNumber
                print("Found the Sonos SoundCloud account on the status page")
                return account
            }
        }

        print("No SoundCloud account is linked in the Sonos app, or it can't be found without a SoundCloud favorite or queued track (checked \(items.count) items)")
        return nil
    }

    /// The item the speaker is playing, with the descriptor from its metadata.
    private func currentItem() async -> FavoritesParser.Favorite? {
        guard let response = try? await perform("GetPositionInfo", on: .avTransport, arguments: [("InstanceID", "0")]),
              let uri = response["TrackURI"], !uri.isEmpty else { return nil }

        let metadata = response["TrackMetaData"]
        return FavoritesParser.Favorite(uri: uri, metadata: (metadata?.isEmpty ?? true) ? nil : metadata)
    }

    /// Lists the items of a container, e.g. `FV:2` (the favorites) or `Q:0` (the queue).
    private func browse(_ objectID: String) async throws -> [FavoritesParser.Favorite] {
        let response = try await perform("Browse", on: .contentDirectory, arguments: [
            ("ObjectID", objectID),
            ("BrowseFlag", "BrowseDirectChildren"),
            ("Filter", "*"),
            ("StartingIndex", "0"),
            ("RequestedCount", "200"),
            ("SortCriteria", "")
        ])
        guard let result = response["Result"]?.data(using: .utf8) else { return [] }

        let delegate = FavoritesParser()
        let parser = XMLParser(data: result)
        parser.delegate = delegate
        parser.parse()

        return delegate.favorites
    }

    // MARK: - SOAP

    @discardableResult
    private func perform(_ action: String, on service: Service, arguments: [(String, String)]) async throws -> [String: String] {
        let body = arguments.map { "<\($0)>\($1.xmlEscaped)</\($0)>" }.joined()
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:\(action) xmlns:u="\(service.urn)">\(body)</u:\(action)></s:Body>\
        </s:Envelope>
        """

        var request = URLRequest(url: baseURL.appendingPathComponent(service.controlPath), timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service.urn)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(envelope.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let values = XMLValueParser.values(in: data)

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else {
            throw SonosError(action: action, statusCode: statusCode, upnpErrorCode: values["errorCode"])
        }

        return values
    }

    // MARK: - Metadata

    /// Returns the DIDL-Lite metadata that makes the speaker show the track's details.
    static func metadata(title: String, artist: String, artworkURL: URL?, duration: TimeInterval, uri: URL, mimeType: String) -> String {
        let artwork = artworkURL.map { "<upnp:albumArtURI>\($0.absoluteString.xmlEscaped)</upnp:albumArtURI>" } ?? ""

        return """
        <DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" \
        xmlns:r="urn:schemas-rinconnetworks-com:metadata-1-0/" \
        xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/">\
        <item id="-1" parentID="-1" restricted="true">\
        <res protocolInfo="http-get:*:\(mimeType):*" duration="\(format(position: duration))">\(uri.absoluteString.xmlEscaped)</res>\
        <dc:title>\(title.xmlEscaped)</dc:title>\
        <dc:creator>\(artist.xmlEscaped)</dc:creator>\
        \(artwork)\
        <upnp:class>object.item.audioItem.musicTrack</upnp:class>\
        </item></DIDL-Lite>
        """
    }

}

// MARK: - Helpers

/// Formats a position as `H:MM:SS`, which is what UPnP expects.
private func format(position: TimeInterval) -> String {
    let seconds = max(Int(position), 0)
    return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
}

/// Parses a position formatted as `H:MM:SS`. Returns 0 for values like `NOT_IMPLEMENTED`.
private func parse(position: String?) -> TimeInterval {
    guard let components = position?.split(separator: ":").map({ TimeInterval($0) }),
          components.count == 3,
          let hours = components[0], let minutes = components[1], let seconds = components[2] else { return 0 }

    return hours * 3600 + minutes * 60 + seconds
}

extension String {

    fileprivate var xmlEscaped: String {
        return self
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

}

/// Collects the text of the leaf elements of a SOAP response, keyed by their name.
private final class XMLValueParser: NSObject, XMLParserDelegate {

    private var values = [String: String]()
    private var text = ""

    static func values(in data: Data) -> [String: String] {
        let delegate = XMLValueParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()

        return delegate.values
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        // Strip namespace prefixes like `u:`
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if values[name] == nil {
            values[name] = text
        }
        text = ""
    }

}

/// Parses the groups out of the `ZoneGroupState` document.
private final class ZoneGroupParser: NSObject, XMLParserDelegate {

    private struct Member {
        var uuid: String
        var name: String
        var location: URL
        var isInvisible: Bool
    }

    private(set) var groups = [SonosGroup]()

    private var coordinator: String?
    private var members = [Member]()

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        switch elementName {
        case "ZoneGroup":
            coordinator = attributeDict["Coordinator"]
            members = []
        case "ZoneGroupMember":
            // Home theater satellites are nested `Satellite` elements and are skipped
            guard let uuid = attributeDict["UUID"],
                  let name = attributeDict["ZoneName"],
                  let location = attributeDict["Location"].flatMap(URL.init(string:)) else { return }

            members.append(Member(uuid: uuid, name: name, location: location, isInvisible: attributeDict["Invisible"] == "1"))
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard elementName == "ZoneGroup",
              let coordinator = members.first(where: { $0.uuid == coordinator }),
              var components = URLComponents(url: coordinator.location, resolvingAgainstBaseURL: false) else { return }

        // Invisible members are e.g. Boosts, Bridges or stereo pair partners
        var names = [coordinator.name]
        for member in members where !member.isInvisible && !names.contains(member.name) {
            names.append(member.name)
        }
        guard !coordinator.isInvisible || names.count > 1 else { return }

        components.path = ""
        components.query = nil
        guard let baseURL = components.url else { return }

        let name = names.count > 1 ? "\(names[0]) + \(names.count - 1)" : names[0]
        groups.append(SonosGroup(id: coordinator.uuid, name: name, coordinatorURL: baseURL))
    }

}

/// A music service account linked in the Sonos app, which the speakers stream from themselves.
struct SonosMusicServiceAccount: Sendable {

    var serviceID: Int
    var serialNumber = "0"
    var flags = "8224"
    var descriptor: String?

    /// The URI of a track the speaker played, with `{trackID}` in place of the track ID.
    var uriTemplate: String?
    /// The metadata item ID of a track the speaker played, with `{trackID}` in place of the track ID.
    var itemIDTemplate: String?
    var itemClass: String?

    private static let trackIDPlaceholder = "{trackID}"

    /// Replaces the SoundCloud track ID in e.g. `x-sonosapi-hls-static:track-%3esoundcloud%3atracks%3a123?sid=160&…`.
    static func template(replacingTrackIDIn string: String) -> String? {
        guard let range = string.range(of: #"tracks?(%3a|:)\d+"#, options: [.regularExpression, .caseInsensitive]),
              let digits = string[range].firstIndex(where: { $0.isNumber }) else { return nil }

        return string.replacingCharacters(in: digits..<range.upperBound, with: trackIDPlaceholder)
    }

    /// The type the speaker uses to identify the service in descriptors and account lists.
    var serviceType: Int {
        return serviceID * 256 + 7
    }

    init(serviceID: Int) {
        self.serviceID = serviceID
    }

    func trackURI(forTrackID trackID: String) -> URL? {
        if let template = uriTemplate {
            return URL(string: template.replacingOccurrences(of: SonosMusicServiceAccount.trackIDPlaceholder, with: trackID))
        }
        return URL(string: "x-sonos-http:track%3a\(trackID).mp3?sid=\(serviceID)&flags=\(flags)&sn=\(serialNumber)")
    }

    /// Sonos item IDs are usually a type prefix followed by the service's item ID, which is also the URI's path:
    /// `x-sonosapi-hls-static:track-%3esoundcloud%3atracks%3a123?…` becomes `10032020track-%3esoundcloud%3atracks%3a123`.
    private func derivedItemID(forTrackID trackID: String) -> String {
        guard let uri = trackURI(forTrackID: trackID)?.absoluteString,
              let colon = uri.firstIndex(of: ":") else { return "10032020track%3a\(trackID)" }

        let path = uri[uri.index(after: colon)...].prefix { $0 != "?" }
        return "10032020" + path
    }

    func metadata(forTrackID trackID: String, title: String, artist: String, artworkURL: URL?) -> String {
        let artwork = artworkURL.map { "<upnp:albumArtURI>\($0.absoluteString.xmlEscaped)</upnp:albumArtURI>" } ?? ""
        let descriptor = self.descriptor ?? "SA_RINCON\(serviceType)_X_#Svc\(serviceType)-0-Token"
        let itemID = itemIDTemplate?.replacingOccurrences(of: SonosMusicServiceAccount.trackIDPlaceholder, with: trackID)
            ?? derivedItemID(forTrackID: trackID)
        let itemClass = self.itemClass ?? "object.item.audioItem.musicTrack"

        return """
        <DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" \
        xmlns:r="urn:schemas-rinconnetworks-com:metadata-1-0/" \
        xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/">\
        <item id="\(itemID.xmlEscaped)" parentID="" restricted="true">\
        <dc:title>\(title.xmlEscaped)</dc:title>\
        <dc:creator>\(artist.xmlEscaped)</dc:creator>\
        \(artwork)\
        <upnp:class>\(itemClass.xmlEscaped)</upnp:class>\
        <desc id="cdudn" nameSpace="urn:schemas-rinconnetworks-com:metadata-1-0/">\(descriptor.xmlEscaped)</desc>\
        </item></DIDL-Lite>
        """
    }

}

/// Collects the attributes of all elements with a given name.
private final class AttributesParser: NSObject, XMLParserDelegate {

    private let elementName: String
    private var attributes = [[String: String]]()

    private init(elementName: String) {
        self.elementName = elementName
    }

    static func attributes(of elementName: String, in document: String) -> [[String: String]] {
        let delegate = AttributesParser(elementName: elementName)
        let parser = XMLParser(data: Data(document.utf8))
        parser.delegate = delegate
        parser.parse()

        return delegate.attributes
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        if elementName == self.elementName {
            attributes.append(attributeDict)
        }
    }

}

/// Parses the URIs and service descriptors of the Sonos favorites.
private final class FavoritesParser: NSObject, XMLParserDelegate {

    struct Favorite {
        var uri: String?
        /// The DIDL metadata the item is played with.
        var metadata: String?
        /// Queue items describe themselves instead of carrying metadata.
        var descriptor: String?
        var itemClass: String?
    }

    private(set) var favorites = [Favorite]()

    /// Returns the value of an attribute of the first `element` in a DIDL document.
    static func value(of attribute: String, inElement element: String, inMetadata metadata: String) -> String? {
        guard let start = metadata.range(of: "<\(element) "),
              let end = metadata[start.upperBound...].range(of: ">"),
              let attributeStart = metadata[start.upperBound..<end.lowerBound].range(of: " \(attribute)=\"") ?? metadata[start.upperBound..<end.lowerBound].range(of: "\(attribute)=\""),
              let attributeEnd = metadata[attributeStart.upperBound...].range(of: "\"") else { return nil }

        return String(metadata[attributeStart.upperBound..<attributeEnd.lowerBound])
    }

    /// Returns the text of the first `element` in a DIDL document.
    static func text(ofElement element: String, inMetadata metadata: String) -> String? {
        guard let start = metadata.range(of: "<\(element)>"),
              let end = metadata[start.upperBound...].range(of: "</\(element)>") else { return nil }

        return String(metadata[start.upperBound..<end.lowerBound])
    }

    /// Returns the service descriptor (`<desc id="cdudn">`) of a DIDL document.
    static func descriptor(inMetadata metadata: String) -> String? {
        guard let start = metadata.range(of: "id=\"cdudn\""),
              let open = metadata[start.upperBound...].range(of: ">"),
              let close = metadata[open.upperBound...].range(of: "</desc>") else { return nil }

        return String(metadata[open.upperBound..<close.lowerBound])
    }

    private var favorite: Favorite?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        if elementName == "item" {
            favorite = Favorite()
        }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "res":
            favorite?.uri = text
        case "desc":
            favorite?.descriptor = text
        case "upnp:class":
            favorite?.itemClass = text
        case "r:resMD":
            // The metadata the favorite is played with, an escaped DIDL document
            favorite?.metadata = text
        case "item":
            if let favorite = favorite {
                favorites.append(favorite)
            }
            favorite = nil
        default:
            break
        }
        text = ""
    }

}
