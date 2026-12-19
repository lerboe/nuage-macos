//
//  TagLabel.swift
//  Nuage
//

import SwiftUI

/// A genre or tag of a track, prefixed with `#` like on SoundCloud.
struct TagLabel: View {
    
    var tag: String
    
    var body: some View {
        Text("# \(tag)")
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }
    
    init(_ tag: String) {
        self.tag = tag
    }
    
}
