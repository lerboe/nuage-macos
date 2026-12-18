//
//  AppDelegate.swift
//  Nuage
//

import AppKit
import SoundCloud

/// Provides the Dock menu, which SwiftUI has no API for.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    var player: StreamPlayer?
    /// Most recent first. Loaded ahead of time, because the Dock menu has to open right away.
    var recentTracks = [Track]()

    static let recentTracksCount = 5

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let player else { return nil }

        let menu = NSMenu()
        menu.autoenablesItems = false

        let canResume = player.isPlaying || !player.queue.isEmpty
        menu.addItem(item(player.isPlaying ? "Pause" : "Play", action: #selector(togglePlayback),
                          isEnabled: canResume || !recentTracks.isEmpty))

        menu.addItem(.separator())
        menu.addItem(item("Next", action: #selector(advanceForward), isEnabled: player.currentStream != nil))
        menu.addItem(item("Previous", action: #selector(advanceBackward), isEnabled: player.currentStream != nil))

        if !recentTracks.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Recently Played"))
            for (idx, track) in recentTracks.enumerated() {
                let item = item(track.title, action: #selector(playRecentTrack(_:)), isEnabled: true)
                item.tag = idx
                item.indentationLevel = 1
                menu.addItem(item)
            }
        }

        return menu
    }

    /// Adds `track` to the top of `recentTracks`, so that the menu is up to date without reloading the history.
    func didPlay(_ track: Track) {
        recentTracks = Array(([track] + recentTracks.filter { $0 != track }).prefix(Self.recentTracksCount))
    }

    private func item(_ title: String, action: Selector, isEnabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = isEnabled
        return item
    }

    @objc private func togglePlayback() {
        guard let player else { return }

        if player.isPlaying || !player.queue.isEmpty {
            player.togglePlayback()
        }
        else if !recentTracks.isEmpty {
            // Nothing queued after a relaunch, so continue with the last played track
            player.play(recentTracks, from: 0)
        }
    }

    @objc private func advanceForward() {
        player?.advanceForward()
    }

    @objc private func advanceBackward() {
        player?.advanceBackward()
    }

    @objc private func playRecentTrack(_ sender: NSMenuItem) {
        player?.play(recentTracks, from: sender.tag)
    }

}
