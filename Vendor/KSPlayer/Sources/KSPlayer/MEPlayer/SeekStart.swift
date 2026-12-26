//
//  SeekStart.swift
//  KSPlayer
//
//  Vesper: decides where sound and picture start after a jump.
//

import Foundation

/// The demuxer can only jump to a key frame before the wanted time. This holds
/// the packets back until it is known whether the wanted time itself can be
/// reached quickly. If so, everything before it is decoded without being shown;
/// if the data comes in slowly, playback starts at the key frame. Sound and
/// picture get the same start either way.
struct SeekStart {
    /// How long to wait for the wanted time after the key frame was read.
    static let patience: TimeInterval = 0.4

    let target: TimeInterval
    /// Where playback was, to never let a jump forward go back.
    let position: TimeInterval
    private(set) var packets = [Packet]()
    private var keyFrame: (time: TimeInterval, readAt: TimeInterval)?

    init(target: TimeInterval, position: TimeInterval) {
        self.target = target
        self.position = position
    }

    /// Returns the start time once it is decided.
    mutating func add(_ packet: Packet, now: TimeInterval) -> TimeInterval? {
        packets.append(packet)
        return decide(isVideo: packet.assetTrack.mediaType == .video, isKeyFrame: packet.isKeyFrame,
                      time: packet.seconds, now: now)
    }

    mutating func decide(isVideo: Bool, isKeyFrame: Bool, time: TimeInterval, now: TimeInterval) -> TimeInterval? {
        if isVideo {
            if keyFrame == nil, isKeyFrame {
                keyFrame = (time, now)
            }
            if keyFrame != nil, time >= target {
                return max(target, keyFrame?.time ?? target)
            }
        }
        guard let keyFrame, now - keyFrame.readAt >= Self.patience else { return nil }
        let wouldGoBack = target > position && keyFrame.time <= position
        return wouldGoBack ? nil : keyFrame.time
    }
}
