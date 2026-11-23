//
//  SonosSession.swift
//  Nuage
//
//  Created by Laurin Brandner on 12.11.26.
//

import Foundation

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

    /// A relayed stream starts at this position, the speaker reports its position relative to it.
    private var positionOffset: TimeInterval = 0
    /// Whether the user wants the speaker to play, as opposed to being paused.
    private var wantsPlayback = false
    /// The track restarts at this position once resumed, e.g. after a relayed stream was seeked
    /// while paused or the speaker lost its connection.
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
        // Only HTTP URIs can be handed to the speaker again, others (like the ones of the Sonos
        // SoundCloud service) need metadata that only the Sonos app knows
        currentSource = (uri.scheme == "http" || uri.scheme == "https") ? .file(uri) : nil
        currentURI = uri
        positionOffset = 0
        streamDuration = 0
        pendingRestartPosition = nil
        wantsPlayback = true
        didStartCurrentTrack = true
    }

    /// Hands the current track to the speaker again, starting at `position`.
    /// Relayed streams can't be seeked, they're requested from `position` instead.
    private func restart(at position: TimeInterval) {
        lastPosition = position
        streamDuration = 0

        switch currentSource {
        case .file(let url)?:
            positionOffset = 0
            start(url, metadata: metadata(for: url, mimeType: "audio/mpeg"), seekingTo: position)
        case let .relay(mimeType, duration, url)?:
            positionOffset = position
            streamDuration = duration
            let uri = url(position)
            start(uri, metadata: metadata(for: uri, mimeType: mimeType), seekingTo: nil)
        case let .musicService(uri, metadata)?:
            positionOffset = 0
            startFromQueue(uri, metadata: metadata, seekingTo: position)
        case nil:
            break
        }
    }

    private func metadata(for uri: URL, mimeType: String) -> String {
        guard let info = currentTrack else { return "" }

        return SonosClient.metadata(title: info.title,
                                    artist: info.artist,
                                    artworkURL: info.artworkURL,
                                    duration: info.duration,
                                    uri: uri,
                                    mimeType: mimeType)
    }

    private func start(_ url: URL, metadata: String, seekingTo position: TimeInterval?) {
        currentURI = url
        didStartCurrentTrack = false

        perform("load") { client in
            try await client.setTransportURI(url, metadata: metadata)
            try await client.play()
            if let position = position, position >= 1 {
                try await client.seek(to: position)
            }
        }
    }

    private func startFromQueue(_ uri: URL, metadata: String, seekingTo position: TimeInterval) {
        currentURI = uri
        didStartCurrentTrack = false

        let coordinatorID = group.id
        perform("loadFromQueue") { client in
            try await client.replaceQueue(with: uri, metadata: metadata, coordinatorID: coordinatorID)
            try await client.play()
            if position >= 1 {
                try await client.seek(to: position)
            }
        }
    }

    // MARK: - Music Services

    /// The SoundCloud account linked in the Sonos app, looked up once per session.
    private var soundCloudAccountTask: Task<SonosMusicServiceAccount?, Never>?
    /// The direct playback is given up after repeated failures, e.g. if the account was guessed wrong.
    private var musicServiceFailures = 0

    func soundCloudAccount() async -> SonosMusicServiceAccount? {
        guard musicServiceFailures < 2 else { return nil }

        if soundCloudAccountTask == nil {
            let client = client
            soundCloudAccountTask = Task {
                do {
                    return try await client.soundCloudAccount()
                }
                catch {
                    print("Failed to look up the Sonos SoundCloud account: \(error)")
                    return nil
                }
            }
        }

        return await soundCloudAccountTask?.value
    }

    /// Plays a track through a music service linked in the Sonos app and waits until the speaker plays it.
    /// Returns false if the speaker can't play it, the track should then be played from another source.
    func loadFromMusicService(trackID: String, info: TrackInfo, uri: URL, metadata: String, at position: TimeInterval) async -> Bool {
        currentTrackID = trackID
        currentTrack = info
        currentSource = .musicService(uri: uri, metadata: metadata)
        currentURI = uri
        wantsPlayback = true
        pendingRestartPosition = nil
        didStartCurrentTrack = false
        lastPosition = position
        positionOffset = 0
        streamDuration = 0

        let coordinatorID = group.id
        do {
            try await performAndWait("loadFromMusicService") { client in
                try await client.replaceQueue(with: uri, metadata: metadata, coordinatorID: coordinatorID)
                try await client.play()

                // The speaker might only notice that it can't play the track while loading it
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(500))
                    switch try await client.transportState() {
                    case .playing?:
                        if position >= 1 {
                            try await client.seek(to: position)
                        }
                        return
                    case .stopped?, .noMedia?:
                        throw HLSError("The speaker stopped while loading the track")
                    default:
                        continue
                    }
                }
                throw HLSError("The speaker didn't start playing the track")
            }

            musicServiceFailures = 0
            print("Playing through the Sonos SoundCloud service")
            return true
        }
        catch {
            musicServiceFailures += 1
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
        if pendingRestartPosition != nil || (isRelayed && !wantsPlayback) {
            pendingRestartPosition = position
        }
        else if isRelayed {
            restart(at: position)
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

            // Stopping well before the end means the speaker lost the stream, e.g. its connection to the relay.
            // The track is then paused where it stopped, instead of skipping to the next one.
            let duration = streamDuration
            if duration > 0 && lastPosition < duration - 10 {
                print("Sonos stopped at \(Int(lastPosition))s of \(Int(duration))s, resuming from there on play")
                pendingRestartPosition = lastPosition
                onEvent?(.status(isPlaying: false, position: lastPosition, volume: Float(currentVolume) / 100))
                return
            }

            // Playing a finished relayed stream again has to request it from the start
            if case .relay? = currentSource {
                pendingRestartPosition = 0
            }
            onEvent?(.trackDidFinish)
            return
        }

        let isPlaying = isPlayingCurrentTrack && (currentState == .playing || currentState == .transitioning)
        let position = pendingRestartPosition ?? (currentInfo.position + positionOffset)
        // A stopped speaker reports 0, which isn't where the track was left off
        if isPlayingCurrentTrack && pendingRestartPosition == nil && currentState != .stopped {
            lastPosition = position
            // Files report their length, relayed streams know it from their playlist
            if currentInfo.duration > 0, !isRelayed {
                streamDuration = currentInfo.duration
            }
            if case .relay? = currentSource, let uri = currentURI {
                // Lets the relay continue from here if the speaker requests the stream again
                Task { await SonosRelay.shared.setPlaybackPosition(position, forStreamAt: uri) }
            }
        }
        onEvent?(.status(isPlaying: isPlaying,
                         position: isPlayingCurrentTrack ? position : nil,
                         volume: Float(currentVolume) / 100))
    }


    private var isRelayed: Bool {
        if case .relay? = currentSource {
            return true
        }
        return false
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
