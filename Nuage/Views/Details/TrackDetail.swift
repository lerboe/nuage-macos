//
//  TrackDetail.swift
//  Nuage
//
//  Created by Laurin Brandner on 18.11.20.
//  Copyright © 2020 Laurin Brandner. All rights reserved.
//

import SwiftUI
import SoundCloud

struct TrackDetail: View {
    
    var track: Track
    
    @Environment(\.onPlay) private var onPlay: () -> ()
    @Environment(StreamPlayer.self) private var player
    
    var body: some View {
        let duration = format(time: track.duration)
        let url = track.artworkURL ?? track.user.avatarURL
        let isCurrent = player.currentStream == track
        
        VStack(alignment: .leading) {
            Text(track.title)
                .font(.title)
                .lineLimit(2)
            
            Spacer()
                .frame(height: 2)
            
            HStack {
                DestinationLink(value: track.user) {
                    Text(track.user.username)
                        .foregroundColor(.secondary)
                        .font(.title2)
                }
                .buttonStyle(.plain)
                
                Group {
                    if let genre = track.genre, !genre.isEmpty {
                        Text("· \(genre)")
                    }
                    Text("· ") + Text(track.displayDate, format: .relative(presentation: .named))
                }
                .foregroundColor(.secondary)
                .font(.title2)
                
                if track.isHD {
                    Text("HD")
                        .font(.caption.bold())
                        .padding(.horizontal, 4)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 3))
                }
                
                Spacer()
                    .frame(width: 16)
                
                StatsStack(for: track)
                    .foregroundColor(.secondary)
            }
            
            HStack(alignment: .center, spacing: 10) {
                // The current track is paused and resumed instead of restarted
                Artwork(url: url, isPlaying: isCurrent && player.isPlaying,
                        onPlay: isCurrent ? player.togglePlayback : onPlay)
                    .frame(width: 100, height: 100)
                
                Group {
                    if isCurrent {
                        WaveformSlider(url: track.waveformURL, value: Bindable(player).progress, in: 0...TimeInterval(track.duration),
                                       minValueLabel: { _ in EmptyView() }, maxValueLabel: { _ in EmptyView() },
                                       waveformBackgroundColor: .secondary)
                    }
                    else {
                        WaveformView(url: track.waveformURL)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(height: 80)
            }
            
            FeedbackStack(for: track)
            
            Text(isCurrent ? "\(format(time: player.progress)) / \(duration)" : duration)
                .monospacedDigit()
                .foregroundColor(Color(NSColor.secondaryLabelColor))
            Spacer()
                .frame(height: 8)
            
            Divider()
            
            CommentList(for: { try await SoundCloud.shared.get(.comments(of: track)) })
                .header {
                    if let description = track.description {
                        Text(description.withAttributedLinks())
                    }
                    if !track.tags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(track.tags, id: \.self, content: TagLabel.init)
                            }
                        }
                    }
                    if track.commentCount > 0 {
                        Text("^[\(track.commentCount) comment](inflect: true)")
                            .font(.headline)
                            .padding(.top, 16)
                            .padding(.bottom, 8)
                        Divider()
                    }
                }
        }
        .toolbar {
            // Placed right after the search field
            ToolbarItem(placement: .secondaryAction) {
                DestinationLink(value: Station.track(track)) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                }
            }
            ProfileToolbarItem()
        }
        .padding(16)
        .navigationTitle(track.title)
        .presenting(track)
    }
    
}

struct TrackDetail_Previews: PreviewProvider {
    
    static var previews: some View {
        let player: StreamPlayer = {
            let player = StreamPlayer()
            player.enqueue(Preview.tracks)
            
            return player
        }()
        
        TrackDetail(track: Preview.tracks.first!)
            .environment(player)
            .environment(MenuCommands())
    }
    
}
