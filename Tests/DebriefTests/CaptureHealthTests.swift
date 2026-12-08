import AVFoundation
import Foundation
import Testing

@testable import Debrief

/// Deterministic tests for the pure per-track health reducer. Time is plain
/// integers on the session clock; no audio devices, TCC, or real-time sleeps.
@Suite final class CaptureHealthTests {
    /// Short thresholds so scenarios read in round numbers.
    private let policy: CapturePolicy = {
        var p = CapturePolicy()
        p.startupGraceMs = 5000
        p.staleThresholdMs = 3000
        p.routeDebounceMs = 750
        p.retryDelaysMs = [0, 500, 2000]
        p.stabilityWindowMs = 5000
        p.finalTailToleranceMs = 3000
        p.silenceWarningMs = 15000
        return p
    }()

    private func machine(startMs: Int = 0) -> TrackHealthMachine {
        TrackHealthMachine(kind: .mic, policy: policy, startMs: startMs)
    }

    private func writing(first: Int, last: Int) -> TelemetrySnapshot {
        var t = TelemetrySnapshot()
        t.firstWriteMs = first
        t.lastWriteMs = last
        t.lastBufferEndMs = last
        t.framesWritten = Int64(last - first) * 48
        return t
    }

    // MARK: startup

    @Test func testStartupGraceKeepsStartingWithoutBuffers() {
        var m = machine()
        #expect(m.tick(nowMs: 4000, telemetry: TelemetrySnapshot()) == nil)
        #expect(m.state == .starting)
    }

    @Test func testFirstBufferMovesStartingToHealthy() {
        var m = machine()
        #expect(m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900)) == nil)
        #expect(m.state == .healthy)
    }

    @Test func testStartupGraceExpiryTriggersRecovery() {
        var m = machine()
        let cmd = m.tick(nowMs: 6000, telemetry: TelemetrySnapshot())
        #expect(cmd == .restart(attempt: 1, delayMs: 0))
        #expect(m.state == .recovering)
    }

    // MARK: healthy progress and stalls

    @Test func testRecentBufferKeepsHealthy() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        #expect(m.tick(nowMs: 3000, telemetry: writing(first: 500, last: 2900)) == nil)
        #expect(m.state == .healthy)
    }

    @Test func testStalledCallbackOpensEpisodeExactlyOnce() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        let stalled = writing(first: 500, last: 1000)
        let cmd = m.tick(nowMs: 5000, telemetry: stalled)
        #expect(cmd == .restart(attempt: 1, delayMs: 0))
        #expect(m.interruptions.count == 1)
        #expect(m.interruptions[0].reason == "callback_stalled")
        #expect(m.interruptions[0].detected_offset_ms == 5000)
        // Further ticks while the restart is in flight issue nothing.
        #expect(m.tick(nowMs: 6000, telemetry: stalled) == nil)
        #expect(m.interruptions.count == 1)
    }

    // MARK: route events

    @Test func testRouteEventAloneDoesNotRotateHealthyTrack() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        m.routeEvent(atMs: 2000)
        #expect(m.state == .suspect)
        // Callbacks continue through the debounce window.
        #expect(m.tick(nowMs: 2900, telemetry: writing(first: 500, last: 2800)) == nil)
        #expect(m.state == .healthy)
        #expect(m.interruptions.isEmpty)
    }

    @Test func testRouteEventWithStaleCallbacksRecoversAfterDebounce() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        m.routeEvent(atMs: 2000)
        let stalled = writing(first: 500, last: 1000)
        // Inside the debounce window: no action yet.
        #expect(m.tick(nowMs: 2500, telemetry: stalled) == nil)
        let cmd = m.tick(nowMs: 5000, telemetry: stalled)
        #expect(cmd == .restart(attempt: 1, delayMs: 0))
        #expect(m.interruptions[0].reason == "route_change")
    }

    @Test func testRouteEventBurstCoalesces() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        m.routeEvent(atMs: 2000)
        m.routeEvent(atMs: 2400)
        m.routeEvent(atMs: 2600)
        let stalled = writing(first: 500, last: 1000)
        // Debounce measured from the burst's last event.
        #expect(m.tick(nowMs: 3000, telemetry: stalled) == nil)
        #expect(m.tick(nowMs: 4100, telemetry: stalled) != nil)
        #expect(m.interruptions.count == 1)
    }

    // MARK: recovery

    @Test func testSuccessfulRecoveryNeedsStabilityWindow() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        _ = m.tick(nowMs: 5000, telemetry: writing(first: 500, last: 1000))
        m.restartSucceeded(atMs: 5100)
        // New segment writing, but stability window not yet elapsed.
        #expect(m.tick(nowMs: 8000, telemetry: writing(first: 5300, last: 7900)) == nil)
        #expect(m.state == .recovering)
        #expect(m.tick(nowMs: 10400, telemetry: writing(first: 5300, last: 10300)) == nil)
        #expect(m.state == .healthy)
        #expect(m.didRecover)
        #expect(m.interruptions[0].recovered_offset_ms == 5300)
        #expect(m.interruptions[0].attempts == 1)
    }

    @Test func testFailedRestartsFollowRetryScheduleThenDegrade() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        _ = m.tick(nowMs: 5000, telemetry: writing(first: 500, last: 1000))

        var cmd = m.restartFailed(atMs: 5100, error: "no device")
        #expect(cmd == .restart(attempt: 2, delayMs: 500))
        cmd = m.restartFailed(atMs: 5700, error: "no device")
        #expect(cmd == .restart(attempt: 3, delayMs: 2000))
        cmd = m.restartFailed(atMs: 7800, error: "no device")
        #expect(cmd == .declareDegraded)
        #expect(m.state == .degraded)
        #expect(m.interruptions[0].attempts == 3)
        #expect(m.interruptions[0].error == "no device")
        // Degraded is quiet: repeated ticks issue no further commands.
        #expect(m.tick(nowMs: 9000, telemetry: TelemetrySnapshot()) == nil)
        #expect(m.tick(nowMs: 10000, telemetry: TelemetrySnapshot()) == nil)
    }

    @Test func testStallDuringStabilizationConsumesAnotherAttempt() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        _ = m.tick(nowMs: 5000, telemetry: writing(first: 500, last: 1000))
        m.restartSucceeded(atMs: 5100)
        // Replacement segment wrote briefly, then stalled.
        let cmd = m.tick(nowMs: 10000, telemetry: writing(first: 5300, last: 6000))
        #expect(cmd == .restart(attempt: 2, delayMs: 500))
    }

    @Test func testRepeatedIncidentsGetFreshRetryBudget() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        _ = m.tick(nowMs: 5000, telemetry: writing(first: 500, last: 1000))
        m.restartSucceeded(atMs: 5100)
        _ = m.tick(nowMs: 10400, telemetry: writing(first: 5300, last: 10300))
        #expect(m.state == .healthy)

        // Second incident starts at attempt 1 again.
        let cmd = m.tick(nowMs: 15000, telemetry: writing(first: 5300, last: 11000))
        #expect(cmd == .restart(attempt: 1, delayMs: 0))
        #expect(m.interruptions.count == 2)
    }

    // MARK: stop and final status

    @Test func testStopPreventsFurtherCommands() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        m.stopped()
        #expect(m.tick(nowMs: 20000, telemetry: TelemetrySnapshot()) == nil)
    }

    @Test func testFinalStatusCompleteWithinTailTolerance() {
        var m = machine()
        let t = writing(first: 500, last: 9000)
        _ = m.tick(nowMs: 1000, telemetry: t)
        let status = m.finalize(stopMs: 10000, telemetry: t, sessionLastBufferEndMs: 9000)
        #expect(status == .complete)
    }

    @Test func testFinalStatusIncompleteOnLongTail() {
        var m = machine()
        let t = writing(first: 500, last: 5000)
        _ = m.tick(nowMs: 1000, telemetry: t)
        let status = m.finalize(stopMs: 10000, telemetry: t, sessionLastBufferEndMs: 5000)
        #expect(status == .incomplete)
    }

    @Test func testFinalStatusRecoveredKeepsInterruptionEvidence() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        _ = m.tick(nowMs: 5000, telemetry: writing(first: 500, last: 1000))
        m.restartSucceeded(atMs: 5100)
        let t = writing(first: 5300, last: 11900)
        _ = m.tick(nowMs: 10400, telemetry: t)
        let status = m.finalize(stopMs: 12000, telemetry: t, sessionLastBufferEndMs: 11900)
        #expect(status == .recovered)
        #expect(m.interruptions[0].recovered_offset_ms == 5300)
    }

    @Test func testStopDuringUnstabilizedRecoveryCountsAsRecoveredIfWriting() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        _ = m.tick(nowMs: 5000, telemetry: writing(first: 500, last: 1000))
        m.restartSucceeded(atMs: 5100)
        let t = writing(first: 5300, last: 6900)
        let status = m.finalize(stopMs: 7000, telemetry: t, sessionLastBufferEndMs: 6900)
        #expect(status == .recovered)
    }

    @Test func testDegradedFinalizesIncomplete() {
        var m = machine()
        _ = m.tick(nowMs: 1000, telemetry: writing(first: 500, last: 900))
        _ = m.tick(nowMs: 5000, telemetry: writing(first: 500, last: 1000))
        _ = m.restartFailed(atMs: 5100, error: "x")
        _ = m.restartFailed(atMs: 5700, error: "x")
        _ = m.restartFailed(atMs: 7800, error: "x")
        let status = m.finalize(
            stopMs: 9000,
            telemetry: TelemetrySnapshot(),
            sessionLastBufferEndMs: 1000
        )
        #expect(status == .incomplete)
    }

    // MARK: silence diagnostic

    @Test func testExactSilenceWarnsWithoutChangingTransportState() {
        var m = machine()
        var t = writing(first: 500, last: 900)
        _ = m.tick(nowMs: 1000, telemetry: t)
        t.lastWriteMs = 15900
        t.lastBufferEndMs = 15900
        t.zeroRunMs = 15500
        #expect(m.tick(nowMs: 16000, telemetry: t) == nil)
        #expect(m.state == .healthy)
        #expect(m.signalWarningActive)
        #expect(m.warnings.count == 1)

        // Signal returns: the warning clears but stays in the record.
        t.zeroRunMs = 0
        t.lastWriteMs = 16900
        #expect(m.tick(nowMs: 17000, telemetry: t) == nil)
        #expect(!(m.signalWarningActive))
        #expect(m.warnings.count == 1)
    }
}

/// Muted mic buffers are deliberate silence: written to disk, but never
/// counted toward the exact-silence diagnostic.
@Suite struct MutedSegmentTests {
    private func makeSegment() throws -> (SegmentFile, AVAudioFormat, URL) {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("debrief-muted-\(UUID().uuidString).caf")
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let segment = SegmentFile(
            file: file, fileName: url.lastPathComponent, sampleRateHz: 48000, channels: 1,
            clock: .started())
        return (segment, format, url)
    }

    private func silentBuffer(_ format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
        buffer.frameLength = 4800
        buffer.floatChannelData![0].update(repeating: 0, count: 4800)
        return buffer
    }

    @Test func testMutedSilenceDoesNotCountAsDigitalSilence() throws {
        let (segment, format, url) = try makeSegment()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(segment.write(silentBuffer(format), hostTime: nil, muted: true) == nil)
        #expect(segment.telemetry.snapshot().zeroRunMs == 0)
        #expect(segment.telemetry.snapshot().framesWritten == 4800)

        #expect(segment.write(silentBuffer(format), hostTime: nil) == nil)
        #expect(segment.telemetry.snapshot().zeroRunMs == 100)
        _ = segment.finish()
    }
}
