//
//  SonosSession.swift
//  Nuage
//
//  Created by Laurin Brandner on 12.11.26.
//

import Foundation

/// Where a Sonos speaker gets the audio of a track from.
enum SonosSource: Sendable {

    /// The speaker streams the file itself.
    case file(URL)

    /// The speaker streams the track through the SoundCloud service linked in the Sonos app.
    case soundCloud(trackID: String)

}

struct SonosPlaybackError: Error, CustomStringConvertible {

    var description: String

    init(_ description: String) {
        self.description = description
    }

}

/// Controls playback on a Sonos group. The speakers stream the audio themselves,
/// the session sends them the tracks and polls their state.
@MainActor
final class SonosSession {

    enum Event {
        /// `position` is nil if the speaker isn't playing the current track.
        case status(isPlaying: Bool, position: TimeInterval?, volume: Float)
        case trackDidFinish
        /// The speaker became unreachable or started playing something else.
        case didDisconnect
    }

    let group: SonosGroup
    var onEvent: ((Event) -> ())?

    private let client: SonosClient
    private var pollTask: Task<Void, Never>?

    /// Commands are chained so that they reach the speaker in order.
    private var lastCommand: Task<Void, Never>?
    private var pendingCommands = 0
    private var commandGeneration = 0
    private var requestedVolume: Int?

    private(set) var currentTrackID: String?
    private var currentTrack: TrackInfo?
    private var currentSource: SonosSource?
    /// The URI the speaker plays the current track from.
    private(set) var currentURI: URL?
    /// Whether the speaker started playing the current track, so that a stop means it ended.
    private var didStartCurrentTrack = false

    /// Whether the user wants the speaker to play, as opposed to being paused.
    private var wantsPlayback = false
    /// The track restarts at this position once resumed, e.g. after the speaker lost its connection.
    private var pendingRestartPosition: TimeInterval?
    /// The last position the speaker reported for the current track.
    private var lastPosition: TimeInterval = 0
    /// The length of the audio the speaker plays, which can be shorter than the track (e.g. a preview).
    private var streamDuration: TimeInterval = 0

    /// The details the speaker shows for the current track.
    struct TrackInfo {
        var title: String
        var artist: String
        var artworkURL: URL?
        var duration: TimeInterval
    }

    init(group: SonosGroup) {
        self.group = group
        self.client = SonosClient(baseURL: group.coordinatorURL)
    }

    isolated deinit {
        pollTask?.cancel()
    }

    // MARK: - Commands

    /// Plays the track from `source` on the speakers, starting at `position`.
    func load(trackID: String, info: TrackInfo, source: SonosSource, at position: TimeInterval) {
        currentTrackID = trackID
        currentTrack = info
        currentSource = source
        wantsPlayback = true
        pendingRestartPosition = nil
        restart(at: position)
    }

    /// Takes over a track the speaker is already playing from `uri`, e.g. one sent to it before Nuage was relaunched.
    func adopt(trackID: String, info: TrackInfo, uri: URL) {
        currentTrackID = trackID
        currentTrack = info
        currentSource = (uri.scheme == "http" || uri.scheme == "https") ? .file(uri) : .soundCloud(trackID: trackID)
        currentURI = uri
        streamDuration = 0
        pendingRestartPosition = nil
        wantsPlayback = true
        didStartCurrentTrack = true
    }

    /// Hands the current track to the speaker again, starting at `position`.
    private func restart(at position: TimeInterval) {
        lastPosition = position
        streamDuration = 0

        guard let (uri, metadata) = currentSource.flatMap(transportURIAndMetadata(for:)) else { return }
        currentURI = uri
        didStartCurrentTrack = false

        perform("load") { client in
            try await client.setTransportURI(uri, metadata: metadata)
            try await client.play()
            if position >= 1 {
                try await client.seek(to: position)
            }
        }
    }

    /// The URI the speaker plays `source` from, and the metadata that makes it show the track's details.
    private func transportURIAndMetadata(for source: SonosSource) -> (URL, String)? {
        let uri: URL
        let protocolInfo: String
        switch source {
        case .file(let url):
            uri = url
            protocolInfo = "http-get:*:audio/mpeg:*"
        case .soundCloud(let trackID):
            guard let url = SonosClient.soundCloudURI(forTrackID: trackID) else { return nil }
            uri = url
            protocolInfo = SonosClient.soundCloudProtocolInfo
        }

        guard let info = currentTrack else { return (uri, "") }
        let metadata = SonosClient.metadata(title: info.title,
                                            artist: info.artist,
                                            artworkURL: info.artworkURL,
                                            duration: info.duration,
                                            uri: uri,
                                            protocolInfo: protocolInfo)
        return (uri, metadata)
    }

    // MARK: - SoundCloud

    /// Plays a track through the SoundCloud service linked in the Sonos app and waits until the speaker plays it.
    /// The speaker picks the linked account itself. Returns false if it can't play the track, e.g. because
    /// no SoundCloud account is linked. The track should then be played from another source.
    func loadFromSoundCloud(trackID: String, info: TrackInfo, at position: TimeInterval) async -> Bool {
        currentTrackID = trackID
        currentTrack = info
        currentSource = .soundCloud(trackID: trackID)
        wantsPlayback = true
        pendingRestartPosition = nil
        didStartCurrentTrack = false
        lastPosition = position
        streamDuration = 0

        guard let (uri, metadata) = transportURIAndMetadata(for: .soundCloud(trackID: trackID)) else { return false }
        currentURI = uri

        do {
            try await performAndWait("loadFromSoundCloud") { client in
                try await client.setTransportURI(uri, metadata: metadata)
                try await client.play()

                // The speaker only notices that it can't play the track while loading it
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(500))
                    switch try await client.transportState() {
                    case .playing?:
                        if position >= 1 {
                            try await client.seek(to: position)
                        }
                        return
                    case .stopped?, .noMedia?:
                        throw SonosPlaybackError("The speaker stopped while loading the track")
                    default:
                        continue
                    }
                }
                throw SonosPlaybackError("The speaker didn't start playing the track")
            }
            return true
        }
        catch {
            print("Sonos can't play the track through its SoundCloud service: \(error)")
            return false
        }
    }

    func play() {
        wantsPlayback = true
        if let position = pendingRestartPosition {
            pendingRestartPosition = nil
            restart(at: position)
            return
        }

        perform("play") { try await $0.play() }
    }

    func pause() {
        wantsPlayback = false
        perform("pause") { try await $0.pause() }
    }

    func stop() {
        currentTrackID = nil
        currentTrack = nil
        currentSource = nil
        currentURI = nil
        didStartCurrentTrack = false
        wantsPlayback = false
        pendingRestartPosition = nil
        perform("stop") { try await $0.stop() }
    }

    func seek(to position: TimeInterval) {
        lastPosition = position

        // A track that has to be restarted anyway just starts at the new position
        if pendingRestartPosition != nil {
            pendingRestartPosition = position
        }
        else {
            perform("seek") { try await $0.seek(to: position) }
        }
    }

    func setVolume(_ volume: Float) {
        let isQueued = requestedVolume != nil
        requestedVolume = Int((volume * 100).rounded())
        // A queued command picks up the latest value, which coalesces quick slider changes
        guard !isQueued else { return }

        perform("setVolume") { [weak self] client in
            guard let volume = self?.requestedVolume else { return }
            self?.requestedVolume = nil
            try await client.setGroupVolume(volume)
        }
    }

    /// Like `perform`, but returns once the command ran and throws its error.
    private func performAndWait(_ name: String, command: @escaping @MainActor (SonosClient) async throws -> ()) async throws {
        let previousCommand = lastCommand
        let client = client
        pendingCommands += 1
        commandGeneration += 1

        let task = Task {
            await previousCommand?.value
            try await command(client)
        }
        lastCommand = Task { [weak self] in
            _ = await task.result
            self?.pendingCommands -= 1
        }

        try await task.value
    }

    private func perform(_ name: String, command: @escaping @MainActor (SonosClient) async throws -> ()) {
        let previousCommand = lastCommand
        let client = client
        pendingCommands += 1
        commandGeneration += 1

        // The command doesn't retain the session so that e.g. a final pause still runs after invalidation
        lastCommand = Task { [weak self] in
            await previousCommand?.value
            do {
                try await command(client)
            }
            catch {
                print("Sonos command \(name) failed: \(error)")
            }
            self?.pendingCommands -= 1
        }
    }

    // MARK: - Polling

    func start() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let self = self else { return }

                do {
                    try await self.poll()
                    failures = 0
                }
                catch {
                    failures += 1
                    if failures >= 5 {
                        print("Lost connection to Sonos: \(error)")
                        self.onEvent?(.didDisconnect)
                        return
                    }
                }

                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Stops polling. Queued commands are still sent.
    func invalidate() {
        onEvent = nil
        pollTask?.cancel()
        pollTask = nil
    }

    private func poll() async throws {
        let generation = commandGeneration
        async let state = client.transportState()
        async let info = client.positionInfo()
        async let volume = client.groupVolume()
        let (currentState, currentInfo, currentVolume) = try await (state, info, volume)

        // The state is outdated if commands were sent in the meantime
        guard !Task.isCancelled, pendingCommands == 0, generation == commandGeneration else { return }

        // The speaker might report the URI in a slightly different form, so only the path is compared
        let isPlayingCurrentTrack = currentURI.map { isSameTrack(currentInfo.trackURI, as: $0) } ?? false

        if didStartCurrentTrack && !isPlayingCurrentTrack && !currentInfo.trackURI.isEmpty {
            // Another app took over the speakers
            onEvent?(.didDisconnect)
            return
        }

        if isPlayingCurrentTrack && currentState == .playing {
            didStartCurrentTrack = true
        }

        if didStartCurrentTrack && currentState == .stopped {
            didStartCurrentTrack = false
            wantsPlayback = false

            // Stopping well before the end means the speaker lost the stream.
            // The track is then paused where it stopped, instead of skipping to the next one.
            let duration = streamDuration
            if duration > 0 && lastPosition < duration - 10 {
                print("Sonos stopped at \(Int(lastPosition))s of \(Int(duration))s, resuming from there on play")
                pendingRestartPosition = lastPosition
                onEvent?(.status(isPlaying: false, position: lastPosition, volume: Float(currentVolume) / 100))
                return
            }

            onEvent?(.trackDidFinish)
            return
        }

        let isPlaying = isPlayingCurrentTrack && (currentState == .playing || currentState == .transitioning)
        let position = pendingRestartPosition ?? currentInfo.position
        // A stopped speaker reports 0, which isn't where the track was left off
        if isPlayingCurrentTrack && pendingRestartPosition == nil && currentState != .stopped {
            lastPosition = position
            // Files report their length, SoundCloud service tracks don't
            if currentInfo.duration > 0 {
                streamDuration = currentInfo.duration
            }
        }
        onEvent?(.status(isPlaying: isPlaying,
                         position: isPlayingCurrentTrack ? position : nil,
                         volume: Float(currentVolume) / 100))
    }

    /// The speaker might report the URI in a slightly different form, so only its path is compared.
    /// Music service URIs like `x-sonos-http:track%3a123.mp3?…` are compared in their encoded form.
    private func isSameTrack(_ trackURI: String, as uri: URL) -> Bool {
        if trackURI == uri.absoluteString {
            return true
        }

        let path = URLComponents(url: uri, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? uri.path
        return !path.isEmpty && trackURI.range(of: path, options: .caseInsensitive) != nil
    }

}
