//
//  PlayerView.swift
//  Nuage
//
//  Created by Laurin Brandner on 26.12.19.
//  Copyright © 2019 Laurin Brandner. All rights reserved.
//

import SwiftUI
import AVKit
import SoundCloud

/// User defaults keys of the View > Speakers menu.
let showSonosSpeakersKey = "showSonosSpeakers"
let showAirPlaySpeakersKey = "showAirPlaySpeakers"

struct PlayerView: View {
    
    var onTrackDetailTap: () -> ()
    
    @State private var showingVolumeControls = false
    @State private var showingQueue = false
    @State private var showingSonosSpeakers = false
    @AppStorage(showSonosSpeakersKey) private var showSonosSpeakers = false
    @AppStorage(showAirPlaySpeakersKey) private var showAirPlaySpeakers = true
    
    @Environment(StreamPlayer.self) private var player
    
    private let height: CGFloat = 60
    
    var body: some View {
        ZStack {
            let url = player.currentStream?.artworkURL ?? player.currentStream?.user.avatarURL
            RemoteImage(url: url, cornerRadius: 0)
            
            HStack {
                Button(action: onTrackDetailTap) {
                    artwork()
                        .aspectRatio(1.0, contentMode: .fit)
                        .padding(.vertical, 8)

                    trackDetails()
                }
                .frame(width: 150, alignment: .leading)
                .buttonStyle(.plain)
                
                FeedbackStack(for: player.currentStream, horizontal: false)
                
                Spacer()
                    .frame(width: 8)
                
                progressSlider()
                    .padding(.vertical)
                
                Spacer()
                    .frame(width: 8)
                
                playbackControls()
                
                Spacer()
                    .frame(width: 8)
            }
            .padding(.horizontal, 8)
            .background(.thinMaterial)
        }
        .frame(height: height)
    }
    
    @ViewBuilder private func artwork() -> some View {
        if let track = player.currentStream {
            RemoteImage(url: track.artworkURL ?? track.user.avatarURL, cornerRadius: 3)
        }
        else {
            RemoteImage(url: nil, cornerRadius: 3)
        }
    }
    
    @ViewBuilder private func trackDetails() -> some View {
        if let track = player.currentStream {
            VStack(alignment: .leading, spacing: 4) {
                MarqueeText(track.user.username)
                    .bold()
                MarqueeText(track.title)
                    .foregroundColor(.secondary)
            }
        }
        else {
            Spacer()
        }
    }
    
    @ViewBuilder private func progressSlider() -> some View {
        let duration = TimeInterval(player.currentStream?.duration ?? 0)
        let font = Font.system(size: 14).monospacedDigit()
        
        WaveformSlider(url: player.currentStream?.waveformURL, value: Bindable(player).progress, in: 0...duration, minValueLabel: { progress in
            Text(format(time: progress))
                .font(font)
                .frame(width: 70, alignment: .trailing)
        }, maxValueLabel: { _ in
            Text(format(time: duration))
                .font(font)
                .frame(width: 70, alignment: .leading)
        }, knobHeight: height/2)
        .id(player.currentStream?.waveformURL)
    }
    
    @ViewBuilder private func playbackControls() -> some View {
        HStack(spacing: 16) {
            Button(action: player.advanceBackward) {
                resizableImage(name: "backward.fill")
            }
            .buttonStyle(.borderless)
            
            Button(action: player.togglePlayback) {
                let playStateImageName = player.isPlaying ? "pause.fill" : "play.fill"
                resizableImage(name: playStateImageName)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.space, modifiers: [])
            
            Button(action: player.advanceForward) {
                resizableImage(name: "forward.fill")
            }
            .buttonStyle(.borderless)
            
            Button(action: {
                showingVolumeControls = true
            }) {
                resizableImage(name: "speaker.wave.2.fill")
            }
            .buttonStyle(.borderless)
            .if(showingVolumeControls) { $0.foregroundColor(.primary) }
            .popover(isPresented: $showingVolumeControls, content: volumeControls)
            
            if showAirPlaySpeakers {
                RoutePicker(player: player.player)
                    .frame(width: 20, height: 20)
                    .help("Output Device")
            }

            if showSonosSpeakers {
                Button(action: { showingSonosSpeakers = true }) {
                    resizableImage(name: "hifispeaker.2.fill")
                }
                .buttonStyle(.borderless)
                .if(showingSonosSpeakers) { $0.foregroundColor(.primary) }
                .if(player.sonosGroup != nil) { $0.foregroundColor(.accentColor) }
                .help(player.sonosGroup.map { "Playing on \($0.name)" } ?? "Sonos")
                .popover(isPresented: $showingSonosSpeakers) { SonosSpeakerList() }
            }
            
            Button(action: { self.showingQueue.toggle() }) {
                resizableImage(name: "text.line.first.and.arrowtriangle.forward")
            }
            .buttonStyle(.borderless)
            .if(showingQueue) { $0.foregroundColor(.primary) }
            .popover(isPresented: $showingQueue, content: queue)
        }
    }
    
    @ViewBuilder private func volumeControls() -> some View {
        HStack(spacing: 6) {
            Button(action: {
                player.volume = 0
            }, label: {
                resizableImage(name: "speaker.fill", height: 13, width: nil)
            })
            .focusable(false)
            .buttonStyle(.borderless)
            
            PlayerSlider(value: Bindable(player).volume, in: 0...1, updateStrategy: .incremental(0.05))
                .frame(width: 100)
            
            Button(action: {
                player.volume = 1
            }, label: {
                resizableImage(name: "speaker.wave.3.fill", height: 13, width: nil)
            })
            .focusable(false)
            .buttonStyle(.borderless)
        }.padding()
    }
    
    @ViewBuilder private func queue() -> some View {
        // Indices refer to the playback order, which differs from `player.queue` when shuffling
        let queue = Array(player.orderedQueue.enumerated())
        let currentStreamIndex = min(player.currentStreamIndex ?? 0, queue.count)
        
        ScrollViewReader { proxy in
            List {
                if currentStreamIndex > 0 {
                    Section(header: Text("Previous")) {
                        queueRows(for: queue[..<currentStreamIndex])
                    }
                }
                
                if currentStreamIndex < queue.count {
                    Section(header: Text("Now Playing")) {
                        queueRows(for: queue[currentStreamIndex...currentStreamIndex])
                    }
                }
                
                if currentStreamIndex + 1 < queue.count {
                    Section(header: Text("Up Next")) {
                        queueRows(for: queue[(currentStreamIndex+1)...])
                    }
                }
            }
            .onAppear {
                proxy.scrollTo(currentStreamIndex, anchor: .top)
            }
        }
    }
    
    @ViewBuilder private func queueRows(for entries: ArraySlice<(offset: Int, element: Track)>) -> some View {
        // Identify rows by their position since the same track can be enqueued multiple times
        ForEach(entries, id: \.offset) { idx, track in
            HStack {
                Artwork(url: track.artworkURL ?? track.user.avatarURL, onPlay: {
                    player.resume(from: idx)
                })
                .frame(width: 60, height: 60)
                VStack(alignment: .leading) {
                    Text(track.user.username)
                        .bold()
                    Text(track.title)
                        .foregroundColor(.secondary)
                }
            }
            Divider()
        }
    }
    
    @ViewBuilder private func resizableImage(name: String, height: CGFloat? = 15, width: CGFloat? = 15) -> some View {
        Image(systemName: name)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: width, height: height)
    }
    
}

/// A single line of text that, if it doesn't fit, slowly scrolls back and forth
/// and fades out at the edges where it's cut off.
private struct MarqueeText: View {
    
    var text: String
    
    init(_ text: String) {
        self.text = text
    }
    
    var body: some View {
        // A new identity per string discards any in-flight animation and starts over at the leading edge.
        MarqueeContent(text: text)
            .id(text)
    }
    
}

private struct MarqueeContent: View {
    
    var text: String
    
    private let speed: CGFloat = 10 // points per second
    private let repetitions = 3
    private let pause: Duration = .seconds(2)
    private let fadeWidth: CGFloat = 12
    
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var fadesLeadingEdge = false
    @State private var fadesTrailingEdge = false
    
    private var overflow: CGFloat { max(textWidth - containerWidth, 0) }
    
    var body: some View {
        // The hidden, truncating text determines the layout exactly like a regular label would.
        // The scrolling text lives in an overlay so its full width never affects the layout.
        Text(text)
            .lineLimit(1)
            .hidden()
            .overlay(alignment: .leading) {
                Text(text)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    .offset(x: offset)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
            .modifier(EdgeFadeModifier(isEnabled: overflow > 0, mask: edgeFadeMask))
            .task(id: overflow) {
                await scroll()
            }
    }
    
    private var edgeFadeMask: some View {
        HStack(spacing: 0) {
            edgeFade(startPoint: .trailing, endPoint: .leading, isVisible: fadesLeadingEdge)
            Rectangle()
            edgeFade(startPoint: .leading, endPoint: .trailing, isVisible: fadesTrailingEdge)
        }
    }
    
    private func edgeFade(startPoint: UnitPoint, endPoint: UnitPoint, isVisible: Bool) -> some View {
        ZStack {
            LinearGradient(colors: [.black, .clear], startPoint: startPoint, endPoint: endPoint)
            Rectangle()
                .opacity(isVisible ? 0 : 1)
        }
        .frame(width: fadeWidth)
    }
    
    /// Scrolls the text back and forth a few times, then rests at the leading edge.
    /// Starts over when the task gets cancelled because the label's size changed.
    private func scroll() async {
        offset = 0
        fadesLeadingEdge = false
        fadesTrailingEdge = overflow > 0
        guard overflow > 0 else { return }
        
        let distance = overflow
        let duration = Double(distance / speed)
        let fadeAnimation = Animation.easeInOut(duration: 0.3)
        
        do {
            for _ in 0..<repetitions {
                try await Task.sleep(for: pause)
                withAnimation(.easeInOut(duration: duration)) { offset = -distance }
                withAnimation(fadeAnimation) { fadesLeadingEdge = true }
                try await Task.sleep(for: .seconds(duration))
                withAnimation(fadeAnimation) { fadesTrailingEdge = false }
                
                try await Task.sleep(for: pause)
                withAnimation(.easeInOut(duration: duration)) { offset = 0 }
                withAnimation(fadeAnimation) { fadesTrailingEdge = true }
                try await Task.sleep(for: .seconds(duration))
                withAnimation(fadeAnimation) { fadesLeadingEdge = false }
            }
        }
        catch {
            // Cancelled
        }
    }
    
    /// Only masks when necessary since masking renders the text offscreen, which drops the material's vibrancy.
    private struct EdgeFadeModifier<Mask: View>: ViewModifier {
        
        var isEnabled: Bool
        var mask: Mask
        
        func body(content: Content) -> some View {
            if isEnabled {
                content.mask(mask)
            }
            else {
                content.clipped()
            }
        }
        
    }
    
}

/// Routes only Nuage's audio to an AirPlay device, leaving the system output untouched.
private struct RoutePicker: NSViewRepresentable {
    
    var player: AVPlayer
    
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        // Match the borderless SwiftUI buttons next to it, which draw in the
        // secondary label color. The active (AirPlaying) states keep the default tint.
        view.setRoutePickerButtonColor(.secondaryLabelColor, for: .normal)
        view.setRoutePickerButtonColor(.labelColor, for: .normalHighlighted)
        view.player = player
        return view
    }
    
    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        view.player = player
    }
    
}

struct PlayerView_Previews: PreviewProvider {
    
    static var previews: some View {
        let player = StreamPlayer()
        player.enqueue(Preview.tracks)
        
        return PlayerView(onTrackDetailTap: {}).environment(player)
    }
    
}
