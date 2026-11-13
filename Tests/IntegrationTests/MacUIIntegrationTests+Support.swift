import AppKit
import AVFoundation
import Foundation
import Testing
import XcdevTestSupport
@testable import XcdevKit

/// The steps' helpers: refused and awaited steps, and reading screenshots and recordings.
extension MacUIIntegrationTests {
    // MARK: The desk (`desk(_:)`, `untouched(_:_:)`, and `step(_:_:)` are in IntegrationSupport.swift)

    /// A step that must be refused with `platform_unsupported`; returns the error.
    @discardableResult
    func refused(_ name: String, _ body: () async throws -> Void) async throws -> XcdError? {
        try await step(name) {
            let error = await #expect(throws: XcdError.self, "\(name) was not refused") { try await body() }
            #expect(error?.code == .platformUnsupported, "\(name): \(String(describing: error))")
            return error
        }
    }

    func label(_ text: String, _ ctx: inout WorktreeContext, _ svc: Services) async throws {
        _ = try await step("xcd ui wait 'label:\(text)'") {
            try await svc.ui.wait("label:\(text)", gone: false, options, in: &ctx)
        }
    }

    // MARK: Reading what came out

    /// The numbers of the list's rows in the default tree, which leaves out what is off screen.
    func rows(_ tree: TreeResult) -> [Int] {
        tree.elements.compactMap { $0.identifier.hasPrefix("row-") ? Int($0.identifier.dropFirst(4)) : nil }.sorted()
    }

    func frame(_ identifier: String, _ tree: TreeResult) -> ScreenRect? {
        tree.elements.first { $0.identifier == identifier }?.frame
    }

    /// How many different colours a 20 by 20 grid of the image's pixels has: a blank capture has one.
    func distinctColors(in path: String) throws -> Int {
        let image = try #require(NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path))),
                                 "\(path) is not an image")
        var colors = Set<String>()
        for x in stride(from: 0, to: image.pixelsWide, by: max(1, image.pixelsWide / 20)) {
            for y in stride(from: 0, to: image.pixelsHigh, by: max(1, image.pixelsHigh / 20)) {
                colors.insert(image.colorAt(x: x, y: y)?.description ?? "none")
            }
        }
        return colors.count
    }

    /// What AVFoundation reads from a recording.
    struct Clip: CustomStringConvertible {
        let frames: Int
        let seconds: Double
        let width: Int
        let height: Int
        let playable: Bool
        var description: String {
            "\(frames) frames, \(String(format: "%.2f", seconds)) s, \(width)x\(height), playable: \(playable)"
        }
    }

    func clip(at path: String) async throws -> Clip {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first, "\(path) has no video track")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading(), "\(path) cannot be read: \(String(describing: reader.error))")
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) > 0 ? 1 : 0 }
        let size = try await track.load(.naturalSize)
        return Clip(frames: frames, seconds: try await asset.load(.duration).seconds, width: Int(size.width.rounded()),
                    height: Int(size.height.rounded()), playable: try await asset.load(.isPlayable))
    }
}
