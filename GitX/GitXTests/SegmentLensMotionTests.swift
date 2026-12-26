import SwiftUI
import Testing
@testable import GitX

struct SegmentLensMotionTests {
    private let branches = CGRect(x: 0, y: 0, width: 89, height: 28)
    private let stashes = CGRect(x: 93, y: 0, width: 70, height: 28)
    private let remotes = CGRect(x: 338, y: 0, width: 70, height: 28)

    @Test(arguments: [60.0, 120.0])
    func releasedSegmentsFitBeforeLandingAndDoNotBounce(hz: Double) {
        for (start, target) in [(branches, stashes), (stashes, branches), (branches, remotes)] {
            var lens = LensMotion(rect: start)
            lens.beginSegment(to: target)
            var peak: CGFloat = 0
            var arrived = false
            var settled = false
            for _ in 0..<Int(hz) {
                let last = lens.bounds
                let running = lens.step(to: target, held: false, scrubbing: false, dt: 1 / hz)
                peak = max(peak, lens.opticalStrength)
                if abs(lens.rect.midX - target.midX) <= target.width * 0.06 { arrived = true }
                if arrived {
                    #expect(abs(lens.bounds.width - target.width) < 0.5)
                    #expect(lens.bounds.height >= target.height)
                    #expect(lens.bounds.height <= min(last.height, target.height + 0.25))
                    #expect(lens.opticalStrength < 0.05)
                }
                if !running { settled = true; break }
            }
            #expect(peak > 0.65 && arrived && settled)
            #expect(lens.bounds == target)
            #expect(lens.opticalStrength == 0)
        }
    }

    @Test func changingCountsDoesNotRestartTheLift() {
        var lens = LensMotion(rect: branches)
        lens.beginSegment(to: stashes)
        for _ in 0..<12 {
            _ = lens.step(to: stashes, held: false, scrubbing: false, dt: 1 / 60)
        }
        var wider = stashes.offsetBy(dx: 14, dy: 0)
        wider.size.width += 24
        for _ in 0..<60 {
            let previous = lens.bounds.height
            let running = lens.step(to: wider, held: false, scrubbing: false, dt: 1 / 60)
            #expect(lens.bounds.height <= previous)
            #expect(lens.bounds.width <= wider.width + 0.01)
            if !running { break }
        }
        #expect(lens.bounds == wider)
    }

    @Test(arguments: [60.0, 120.0])
    func retargetingAJumpCannotCarryTheLensPastANearerChoice(hz: Double) {
        for tick in 1...6 {
            var lens = LensMotion(rect: branches)
            lens.beginSegment(to: remotes)
            for _ in 0..<tick {
                _ = lens.step(to: remotes, held: false, scrubbing: false, dt: 1 / hz)
            }
            lens.beginSegment(to: stashes)
            for _ in 0..<Int(hz) {
                let start = lens.rect.midX
                let running = lens.step(to: stashes, held: false, scrubbing: false, dt: 1 / hz)
                #expect(lens.rect.midX >= min(start, stashes.midX) - 0.001)
                #expect(lens.rect.midX <= max(start, stashes.midX) + 0.001)
                if !running { break }
            }
            #expect(lens.bounds == stashes)
        }
    }

    @Test func releaseBeforeButtonCommitDoesNotReverseOrLiftAgain() {
        var lens = LensMotion(rect: branches)
        lens.beginSegment(to: stashes, pressing: true)
        for _ in 0..<5 {
            _ = lens.step(to: stashes, held: true, scrubbing: false, dt: 1 / 60)
        }
        let beforeReset = lens.bounds
        _ = lens.step(to: branches, held: false, scrubbing: false, dt: 1 / 60)
        #expect(lens.bounds == beforeReset)
        lens.beginSegment(to: stashes)
        for _ in 0..<60 {
            let previous = lens.bounds
            let running = lens.step(to: stashes, held: false, scrubbing: false, dt: 1 / 60)
            #expect(lens.bounds.midX >= previous.midX - 0.001)
            #expect(lens.bounds.height <= previous.height)
            if !running { break }
        }
        #expect(lens.bounds == stashes)
    }

    @Test func aHeldLensStaysRaisedAndScrubCancellationReturnsImmediately() {
        var lens = LensMotion(rect: branches)
        lens.beginSegment(to: stashes, pressing: true)
        for _ in 0..<60 {
            if !lens.step(to: stashes, held: true, scrubbing: false, dt: 1 / 60) { break }
        }
        #expect(lens.lift == 1 && lens.rect == stashes)
        let pointer = stashes.offsetBy(dx: 44, dy: 0)
        _ = lens.step(to: pointer, held: true, scrubbing: true, dt: 1 / 60)
        #expect(lens.rect == pointer)
        _ = lens.step(to: branches, held: false, scrubbing: false, dt: 1 / 60)
        #expect(lens.rect.midX < pointer.midX && lens.lift < 1)
        for _ in 0..<60 {
            if !lens.step(to: branches, held: false, scrubbing: false, dt: 1 / 60) { break }
        }
        #expect(lens.bounds == branches)
    }
}
