//
//  TrackRow.swift
//  Nuage
//
//  Created by Laurin Brandner on 25.12.20.
//

import SwiftUI
import SoundCloud

struct TrackRow: View {
    
    var track: Track
    
    @Environment(\.onPlay) private var onPlay: () -> ()
    @Environment(StreamPlayer.self) private var player
    
    var body: some View {
        let duration = format(time: track.duration)
        let isCurrent = player.currentStream == track
        
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading) {
                // The current track is paused and resumed instead of restarted
                Artwork(url: track.artworkURL ?? track.user.avatarURL, isPlaying: isCurrent && player.isPlaying,
                        onPlay: isCurrent ? player.togglePlayback : onPlay)
                    .frame(width: 100, height: 100)
                FeedbackStack(for: track)
            }
            .padding(.bottom, 8)
            
            VStack(alignment: .leading) {
                PlaybackNavigationLink(value: track) {
                    Text(track.title)
                        .font(.title3)
                        .bold()
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                DestinationLink(track.user.username, value: track.user)
                    .buttonStyle(.plain)
                
                StatsStack(for: track)
                    .foregroundColor(.secondary)
                Text(duration)
                    .foregroundColor(.secondary)
                
                Spacer()
                    .frame(height: 8)

                if let description = track.description {
                    let text = description
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: "\n", with: " ")
                        .withAttributedLinks()
                        
                    Text(text)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            
            // Like on SoundCloud, lists only show the genre, the tags are on the detail page
            VStack(alignment: .trailing) {
                Text(track.displayDate, format: .relative(presentation: .named))
                    .foregroundColor(.secondary)
                if let genre = track.genre, !genre.isEmpty {
                    TagLabel(genre)
                }
            }
        }
    }

}
