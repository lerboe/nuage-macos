//
//  PlayerView.swift
//  Nuage
//
//  Created by Laurin Brandner on 26.12.19.
//  Copyright © 2019 Laurin Brandner. All rights reserved.
//

import SwiftUI
import AVKit
import ImageIO
import SoundCloud
import DominantColors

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
    @State private var artworkColors: ArtworkColors?
    
    @Environment(StreamPlayer.self) private var player
    
    private let height: CGFloat = 60
    
    private var artworkURL: URL? {
        player.currentStream?.artworkURL ?? player.currentStream?.user.avatarURL
    }
    
    /// The color of the controls, or `nil` to use the system colors until the artwork's colors are known.
    private var controlColor: Color? { artworkColors?.secondary }
    
    var body: some View {
        ZStack {
            if artworkColors == nil {
                RemoteImage(url: artworkURL, cornerRadius: 0)
            }
            
            HStack {
                Button(action: onTrackDetailTap) {
                    artwork()
                        .aspectRatio(1.0, contentMode: .fit)
                        .padding(.vertical, 8)

                    trackDetails()
                }
                .frame(width: 150, alignment: .leading)
                .buttonStyle(.plain)
                .focusable(false)
                
                FeedbackStack(for: player.currentStream, horizontal: false, focusable: false)
                    .controlTint(controlColor)
                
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
            .background(artworkColors.map { AnyShapeStyle($0.primary) } ?? AnyShapeStyle(.thinMaterial))
        }
        .frame(height: height)
        .task(id: artworkURL) {
            let colors = if let artworkURL { await ArtworkColors.load(from: artworkURL) } else { ArtworkColors?.none }
            guard !Task.isCancelled else { return }
            withAnimation {
                artworkColors = colors
            }
        }
    }
    
    @ViewBuilder private func artwork() -> some View {
        RemoteImage(url: artworkURL, cornerRadius: 3)
    }
    
    @ViewBuilder private func trackDetails() -> some View {
        if let track = player.currentStream {
            VStack(alignment: .leading, spacing: 4) {
                MarqueeText(track.user.username)
                    .bold()
                MarqueeText(track.title)
                    .foregroundStyle(.secondary)
            }
            .controlTint(controlColor, isActive: true)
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
        }, knobHeight: height/2, waveformForegroundColor: controlColor, waveformBackgroundColor: controlColor?.opacity(0.2))
        // The time labels and the knob derive their colors from the foreground style
        .controlTint(controlColor, isActive: true)
        .id(player.currentStream?.waveformURL)
    }
    
    @ViewBuilder private func playbackControls() -> some View {
        HStack(spacing: 16) {
            Button(action: player.advanceBackward) {
                resizableImage(name: "backward.fill")
            }
            .buttonStyle(.borderless)
            .focusable(false)
            .controlTint(controlColor)
            
            Button(action: player.togglePlayback) {
                let playStateImageName = player.isPlaying ? "pause.fill" : "play.fill"
                resizableImage(name: playStateImageName)
            }
            .buttonStyle(.borderless)
            .focusable(false)
            .controlTint(controlColor)
            .keyboardShortcut(.space, modifiers: [])
            
            Button(action: player.advanceForward) {
                resizableImage(name: "forward.fill")
            }
            .buttonStyle(.borderless)
            .focusable(false)
            .controlTint(controlColor)
            
            Button(action: {
                showingVolumeControls = true
            }) {
                resizableImage(name: "speaker.wave.2.fill")
            }
            .buttonStyle(.borderless)
            .focusable(false)
            .controlTint(controlColor, isActive: showingVolumeControls)
            .popover(isPresented: $showingVolumeControls, content: volumeControls)
            
            if showAirPlaySpeakers {
                RoutePicker(player: player.player, tint: controlColor.map(NSColor.init))
                    .frame(width: 20, height: 20)
                    .help("Output Device")
            }

            if showSonosSpeakers {
                Button(action: { showingSonosSpeakers = true }) {
                    resizableImage(name: "hifispeaker.2.fill")
                }
                .buttonStyle(.borderless)
                .focusable(false)
                // The accent color takes precedence to indicate that the playback is on a Sonos speaker
                .controlTint(player.sonosGroup == nil ? controlColor : nil, isActive: showingSonosSpeakers)
                .if(player.sonosGroup != nil) { $0.foregroundColor(.accentColor) }
                .help(player.sonosGroup.map { "Playing on \($0.name)" } ?? "Sonos")
                .popover(isPresented: $showingSonosSpeakers) { SonosSpeakerList() }
            }
            
            Button(action: { self.showingQueue.toggle() }) {
                resizableImage(name: "text.line.first.and.arrowtriangle.forward")
            }
            .buttonStyle(.borderless)
            .focusable(false)
            .controlTint(controlColor, isActive: showingQueue)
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
    var tint: NSColor?
    
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        updateNSView(view, context: context)
        return view
    }
    
    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        // Match the borderless SwiftUI buttons next to it, which draw in the secondary label color,
        // or in the tint when there is one. The active (AirPlaying) states keep the default tint.
        view.setRoutePickerButtonColor(tint?.withAlphaComponent(inactiveControlOpacity) ?? .secondaryLabelColor, for: .normal)
        view.setRoutePickerButtonColor(tint ?? .labelColor, for: .normalHighlighted)
        view.player = player
        // Keeps the picker's button out of the key view loop, like the other controls of the player
        for case let control as NSControl in view.subviews {
            control.refusesFirstResponder = true
        }
    }
    
}

/// The opacity of controls tinted with the artwork's color while they're inactive,
/// mimicking the secondary label color of borderless buttons.
private let inactiveControlOpacity: CGFloat = 0.6

private extension View {
    
    /// Tints a control with the given color and highlights it in full color while it's active,
    /// like the borderless buttons do with the system colors.
    /// Applied per control rather than to the whole player since popovers inherit the foreground style.
    @ViewBuilder func controlTint(_ color: Color?, isActive: Bool = false) -> some View {
        if let color {
            foregroundStyle(isActive ? color : color.opacity(inactiveControlOpacity))
        }
        else if isActive {
            foregroundColor(.primary)
        }
        else {
            self
        }
    }
    
}

/// The colors of the player derived from a track's artwork.
private struct ArtworkColors {
    
    /// The most dominant color, used as the player's background.
    var primary: Color
    /// The color contrasting the most with the background, used for the controls.
    var secondary: Color
    
    /// The number of dominant colors to pick the controls' color from.
    private static let candidateCount = 8
    /// The minimum contrast ratio of active controls, as recommended by WCAG for text.
    private static let minimumContrastRatio: CGFloat = 4.5
    /// The minimum contrast ratio of inactive controls, as recommended by WCAG for UI components.
    private static let minimumInactiveContrastRatio: CGFloat = 3
    
    /// Returns `nil` if the artwork can't be loaded.
    static func load(from url: URL) async -> ArtworkColors? {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        
        return await Task.detached(priority: .utility) {
            // Sorted by the number of pixels, so the first color is the most dominant one
            let colors = (try? DominantColors.dominantColors(image: image, maxCount: candidateCount))?.compactMap(SRGBColor.init) ?? []
            guard let background = colors.first else {
                return nil
            }
            
            let foreground = controlColor(on: background, candidates: Array(colors.dropFirst()))
            return ArtworkColors(primary: background.color, secondary: foreground.color)
        }.value
    }
    
    /// Picks the candidate with the highest contrast to the background.
    /// If it's still hard to read, it's lightened or darkened until it's legible.
    private static func controlColor(on background: SRGBColor, candidates: [SRGBColor]) -> SRGBColor {
        func isLegible(_ color: SRGBColor) -> Bool {
            // Inactive controls are drawn translucently on top of the background
            let inactiveColor = background.mixed(with: color, by: inactiveControlOpacity)
            return color.contrastRatio(to: background) >= minimumContrastRatio
                && inactiveColor.contrastRatio(to: background) >= minimumInactiveContrastRatio
        }
        
        let best = candidates.max { $0.contrastRatio(to: background) < $1.contrastRatio(to: background) } ?? background
        guard !isLegible(best) else {
            return best
        }
        
        // Either white or black reaches the contrast needed for text with any background
        let extreme = SRGBColor.white.contrastRatio(to: background) > SRGBColor.black.contrastRatio(to: background) ? SRGBColor.white : .black
        let steps = 20
        for step in 1..<steps {
            let adjusted = best.mixed(with: extreme, by: CGFloat(step)/CGFloat(steps))
            if isLegible(adjusted) {
                return adjusted
            }
        }
        
        return extreme
    }
    
}

/// A color's sRGB components, used to compute contrast ratios as defined by WCAG.
private struct SRGBColor {
    
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat
    
    static let white = SRGBColor(red: 1, green: 1, blue: 1)
    static let black = SRGBColor(red: 0, green: 0, blue: 0)
    
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    
    /// The relative luminance, ranging from 0 for black to 1 for white.
    var luminance: CGFloat {
        func linearized(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component/12.92 : pow((component + 0.055)/1.055, 2.4)
        }
        return 0.2126 * linearized(red) + 0.7152 * linearized(green) + 0.0722 * linearized(blue)
    }
    
    init(red: CGFloat, green: CGFloat, blue: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
    }
    
    init?(_ color: CGColor) {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let components = color.converted(to: colorSpace, intent: .defaultIntent, options: nil)?.components,
              components.count >= 3 else {
            return nil
        }
        self.init(red: components[0], green: components[1], blue: components[2])
    }
    
    /// Ranges from 1 for identical luminances to 21 for black on white.
    func contrastRatio(to other: SRGBColor) -> CGFloat {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05)/(darker + 0.05)
    }
    
    /// Interpolates towards `other`, where a `fraction` of 0 returns this color and 1 returns `other`.
    func mixed(with other: SRGBColor, by fraction: CGFloat) -> SRGBColor {
        SRGBColor(red: red + (other.red - red) * fraction,
                  green: green + (other.green - green) * fraction,
                  blue: blue + (other.blue - blue) * fraction)
    }
    
}

struct PlayerView_Previews: PreviewProvider {
    
    static var previews: some View {
        let player = StreamPlayer()
        player.enqueue(Preview.tracks)
        
        return PlayerView(onTrackDetailTap: {}).environment(player)
    }
    
}
