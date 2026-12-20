//
//  PlaylistRow.swift
//  Nuage
//
//  Created by Laurin Brandner on 25.12.20.
//

import SwiftUI
import SoundCloud

struct PlaylistRow<T: Playlist>: View {
    
    var playlist: T
    @Environment(\.onPlay) private var onPlay: () -> ()
    @Environment(StreamPlayer.self) private var player
    
    /// All tracks, loaded when the user asks for more than the ones sent along with the playlist.
    @State private var allTracks: [Track]?
    @State private var showsAllTracks = false
    
    private static var collapsedTrackCount: Int { 5 }
    
    var body: some View {
        let artworkURL = playlist.artworkURL ?? playlist.tracks?.first?.artworkURL
        let isCurrent = player.currentStream.map { (playlist.trackIDs ?? []).contains($0.id) } ?? false
        
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading) {
                // While one of its tracks plays, the playlist is paused and resumed instead of restarted
                Artwork(url: artworkURL, isPlaying: isCurrent && player.isPlaying,
                        onPlay: isCurrent ? player.togglePlayback : onPlay)
                    .frame(width: 100, height: 100)
                FeedbackStack(for: playlist)
            }
            .padding(.bottom, 16)
            
            VStack(alignment: .leading) {
                DestinationLink(value: playlist.eraseToAnyPlaylist()) {
                    Text(playlist.title)
                        .font(.title3)
                        .bold()
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                DestinationLink(playlist.user.username, value: playlist.user)
                    .buttonStyle(.plain)
                Spacer()
                    .frame(height: 8)

                if let description = playlist.description {
                    let text = description
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: "\n", with: " ")
                        .withAttributedLinks()
                    
                    Text(text).lineLimit(3)
                }
                
                trackList()
                
                Spacer()
                    .frame(height: 8)
            }
        }
    }
    
    @ViewBuilder private func trackList() -> some View {
        let shownTracks = showsAllTracks ? (allTracks ?? []) : Array((playlist.tracks ?? []).prefix(Self.collapsedTrackCount))
        let trackCount = playlist.trackIDs?.count ?? playlist.tracks?.count ?? 0
        
        if !shownTracks.isEmpty {
            let rows = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(shownTracks.enumerated()), id: \.element.id) { idx, track in
                    PlaylistTrackRow(number: idx + 1, track: track)
                        .playbackStart(at: track)
                }
            }
            .playbackContext(shownTracks)
            
            if showsAllTracks {
                ScrollView { rows }
                    .frame(maxHeight: 400)
            }
            else {
                rows
            }
        }
        
        if trackCount > Self.collapsedTrackCount {
            Button(showsAllTracks ? "Show fewer tracks" : "Show \(trackCount) tracks") {
                Task { await toggleAllTracks() }
            }
            .buttonStyle(.link)
            .padding(.top, 8)
        }
    }
    
    private func toggleAllTracks() async {
        if showsAllTracks {
            showsAllTracks = false
            return
        }
        
        if allTracks == nil {
            let ids = playlist.trackIDs ?? []
            let known = Dictionary((playlist.tracks ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let missingIDs = ids.filter { known[$0] == nil }
            do {
                var loaded = known
                // The API returns at most 50 tracks per request
                for start in stride(from: 0, to: missingIDs.count, by: 50) {
                    let batch = Array(missingIDs[start..<min(start + 50, missingIDs.count)])
                    for track in try await SoundCloud.shared.get(.tracks(batch)) {
                        loaded[track.id] = track
                    }
                }
                // The response isn't in the playlist's order
                allTracks = ids.compactMap { loaded[$0] }
            }
            catch {
                print("Failed to load the playlist's tracks: \(error)")
                return
            }
        }
        showsAllTracks = true
    }

}

private struct PlaylistTrackRow: View {
    
    var number: Int
    var track: Track
    
    @Environment(\.onPlay) private var onPlay: () -> ()
    @Environment(StreamPlayer.self) private var player
    
    var body: some View {
        let isCurrent = player.currentStream == track
        
        HStack(spacing: 10) {
            // The current track is paused and resumed instead of restarted
            Artwork(url: track.artworkURL ?? track.user.avatarURL, isPlaying: isCurrent && player.isPlaying,
                    playButtonSize: 24, onPlay: isCurrent ? player.togglePlayback : onPlay)
                .frame(width: 32, height: 32)
            
            Text("\(number)")
                .monospacedDigit()
                .foregroundColor(.secondary)
            
            PlaybackNavigationLink(value: track) {
                Text(track.title)
                    .fontWeight(isCurrent ? .bold : nil)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            
            Spacer()
            
            StatsStack(for: track)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
    
}
