import AVFoundation
import BitChordCore

// Pure gate so CI can test alignment independently of an audio device.
struct LosslessHandoffGate {
    private var previous: TimeInterval?
    private var stable = 0

    mutating func ready(incoming: TimeInterval, outgoing: TimeInterval, cue: TimeInterval, playing: Bool) -> Bool {
        defer { previous = incoming }
        guard playing, incoming > cue, abs(incoming - outgoing) <= 0.012,
              let previous, incoming > previous else {
            stable = 0
            return false
        }
        stable += 1
        return stable >= 3
    }
}

extension AudioPlayerEngine {
    /// How far ahead of the playhead a copy being swapped in is cued: 2.5 s gives remote Hi-Res
    /// FLAC enough runway to seek, preroll, and buffer on the first cue without thrashing seeks.
    static let swapLead: TimeInterval = 2.5
    /// The longest a swap holds the standby deck waiting for `.readyToPlay` before gracefully
    /// fading down and cutting over at the preserved playhead (instead of silently abandoning).
    static let swapDeadline: Duration = .seconds(8)
    /// Minimum continuous audio (in seconds) that must be buffered past the pre-seek cue before
    /// executing a lossless hot-swap (paired with `isPlaybackLikelyToKeepUp` and 4 s forward buffer).
    static let swapMinBuffer: TimeInterval = 1.0
    /// Pre-seek / switch lead time (~150 ms) compensating for start latency when aligning the
    /// incoming lossless item to the current playhead.
    static let swapPreSeekLead: TimeInterval = 0.15
    /// Micro-crossfade duration (150 ms) between the outgoing AAC and incoming FLAC decks so
    /// sample-rate or codec transitions sound seamless with no pop or click.
    static let swapFade: TimeInterval = 0.15
    /// Number of equal-power volume ramp steps across ``swapFade`` (~10 ms per step).
    static let swapFadeSteps = 15
    /// Brief fade-out duration (120 ms) applied to the outgoing deck if a swap falls back to a cut.
    static let swapCutFade: TimeInterval = 0.12
    /// How late past its cue the copy may still start: the two then sound this far apart for the
    /// crossover, where any more would be heard as a repeat.
    static let swapSlack: TimeInterval = 0.05
    /// How far ahead of the cue the handover begins at least, so its synchronized start has time to
    /// be scheduled.
    static let swapSyncLead: TimeInterval = 0.25
    /// The least time ahead a synchronized start is scheduled in; with less, the copy starts plainly.
    static let swapSyncMargin: TimeInterval = 0.1

    /// Moves the current track onto `item`, another copy of the same recording on the same
    /// timeline (a quality upgrade, a revert to YouTube's own), with no gap in the audio.
    ///
    /// ``load(_:startingAt:playWhenReady:)`` cuts first: it empties the session deck, then opens
    /// the copy and buffers at the playhead in silence, which for a remote lossless copy was a
    /// second or two. Here the copy opens on the standby deck, cued ``swapLead`` ahead of
    /// the playhead, pre-buffered for at least ``swapMinBuffer`` seconds past the cue, and
    /// prerolled while the current copy plays on. When the playhead reaches the cue the standby
    /// starts, the two cross over in a smooth ``swapFade`` equal-power volume ramp, and the session
    /// moves onto it. Transitions are held meanwhile (``transitionsSuspended``), so a crossfade
    /// can't take the standby deck from under it.
    ///
    /// Paused, or mid-transition, it reopens as `load` does: there is nothing to hear, or the
    /// standby deck is the blend's. A copy that isn't ready within ``swapDeadline`` (a dead server,
    /// a playhead stuck buffering) ramps down gently and cuts over; if the queue moves on first,
    /// the copy is dropped.
    public func replaceCurrent(with item: PlayableItem) {
        replaceCurrent(with: item, preservePlayback: false)
    }

    /// Automatic lossless upgrades may decline a handoff. Other replacements keep their
    /// established fallback (including explicit selections and recovery).
    public func replaceCurrent(with item: PlayableItem, preservePlayback: Bool) {
        cancelSwap()
        lastSwap = nil
        guard let replacing = currentItem?.id, isPlaying, active.current?.item.id == replacing, !crossfade.isTransitioning else {
            if preservePlayback && playWhenReady { return }
            load(item, startingAt: position, playWhenReady: nil)
            return
        }
        swapGeneration += 1
        let generation = swapGeneration
        let expectedPlaybackGen = playbackGeneration
        let deck = standby
        isSwappingCurrent = true
        swapTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.swapGeneration == generation else { return }
            // Bound even a remote asset open that takes longer than the cue window.
            let watchdog = Task<Void, Never> { @MainActor [weak self] in
                guard preservePlayback, (try? await Task.sleep(for: .seconds(10))) != nil,
                      let self, self.swapGeneration == generation, self.swapTask != nil else { return }
                self.cancelSwap()
            }
            defer {
                watchdog.cancel()
                if self.swapGeneration == generation {
                    self.swapTask = nil
                    self.isSwappingCurrent = false
                }
            }
            let started = ContinuousClock.now
            let crossed = await self.crossOver(to: item, on: deck, replacing: replacing, expectedPlaybackGen: expectedPlaybackGen, preservePlayback: preservePlayback)
            guard !Task.isCancelled, self.swapGeneration == generation, self.playbackGeneration == expectedPlaybackGen else {
                if self.swapGeneration == generation, deck === self.standby { deck.retire(rate: self.rate) }
                return
            }
            if crossed {
                PlaybackLog.info("swapped \(replacing) for \(item.id) with no gap, \(TrackLog.ms(since: started))ms after it was asked for",
                                 about: item.trackID)
                return
            }
            if preservePlayback {
                if deck === self.standby { deck.retire(rate: self.rate) }
                PlaybackLog.info("upgrade deferred, keeping current audio after \(TrackLog.ms(since: started))ms", about: item.trackID)
                return
            }
            // Seamless standby crossover didn't settle within 8 s: retire the stalled standby deck,
            // apply a brief 120 ms fade-out on the outgoing deck, and cut over via the reliable
            // direct `load(item, startingAt: position)` path so the lossless track actually enters
            // the audio pipeline at the preserved playhead instead of silently staying lossy.
            if deck === self.standby { deck.retire(rate: self.rate) }
            guard self.currentItem?.id == replacing else { return }
            PlaybackLog.warning("\(item.id) wasn't ready for seamless crossover within \(Self.swapDeadline) (\(TrackLog.ms(since: started))ms); cutting over at \(String(format: "%.1f", self.position))s",
                                about: item.trackID)
            let cutSteps = 6
            for step in 1...cutSteps {
                guard !Task.isCancelled, self.swapGeneration == generation, self.playbackGeneration == expectedPlaybackGen,
                      self.currentItem?.id == replacing else {
                    self.active.volume = 1
                    return
                }
                self.active.volume = Float(cutSteps - step) / Float(cutSteps)
                try? await Task.sleep(for: .seconds(Self.swapCutFade / Double(cutSteps)))
            }
            guard !Task.isCancelled, self.swapGeneration == generation, self.playbackGeneration == expectedPlaybackGen,
                  self.currentItem?.id == replacing else {
                self.active.volume = 1
                return
            }
            let resumeAt = self.position
            self.swapTask = nil
            self.isSwappingCurrent = false
            self.active.volume = 1
            self.load(item, startingAt: resumeAt, playWhenReady: nil)
        }
    }

    /// Drops a swap in flight (for a new one, a load, a stop): the standby deck it held is emptied
    /// and the session deck back at full volume, whatever point the crossover had reached.
    func cancelSwap() {
        isSwappingCurrent = false
        guard let task = swapTask else { return }
        swapGeneration &+= 1
        task.cancel()
        standby.player.automaticallyWaitsToMinimizeStalling = true
        swapTask = nil
        standby.retire(rate: rate)
        active.volume = 1
    }

    /// Opens `item` on `deck`, cues it ahead of the playhead until it is `.readyToPlay`,
    /// `isPlaybackLikelyToKeepUp`, prerolled, and buffered for at least ``swapMinBuffer`` seconds
    /// past the cue, then starts it and hands the session over with a micro-crossfade. False when
    /// it never got there, or the session left `replacing` (a skip, a stop) on the way.
    private func crossOver(to item: PlayableItem, on deck: PlaybackDeck, replacing: String, expectedPlaybackGen: UInt64, preservePlayback: Bool) async -> Bool {
        let deadline = ContinuousClock.now + Self.swapDeadline
        deck.retire(rate: rate)
        deck.volume = 0
        // Precisely timed: the copy is cued mid-song, and the two have to meet on the same moment.
        guard let entry = try? await makeEntry(for: item, on: deck, preciselyTimed: true),
              !Task.isCancelled, playbackGeneration == expectedPlaybackGen, currentItem?.id == replacing else { return false }
        // Ask AVFoundation to eagerly buffer several seconds of lossless audio ahead of the cue
        // while parked on the standby deck.
        if entry.playerItem.preferredForwardBufferDuration < 4 {
            entry.playerItem.preferredForwardBufferDuration = 4
        }
        var lead = Self.swapLead
        var cue: TimeInterval?
        while ContinuousClock.now < deadline {
            guard !Task.isCancelled, playbackGeneration == expectedPlaybackGen, currentItem?.id == replacing, deck === standby else { return false }
            // Paused (nothing to hear: the cut is as good), or the copy failed to load: no point
            // waiting out the deadline.
            if !playWhenReady || (cue != nil && deck.isIdle) { return false }
            let session = active
            let at = session.position
            // A deck told to play is heard this long after, in the track's own seconds; and no less
            // than the time a synchronized start needs to be scheduled in (see `handOver`).
            let latency = max(crossfade.startLatency, Self.swapSyncLead) * Double(rate)
            var pollInterval: Duration = .milliseconds(80)
            if let target = cue, deck.current === entry, target - at <= lead + 1 {
                let late = at - (target - latency)
                let ready = deck.isReadyForSwap(at: target, minimumBuffer: Self.swapMinBuffer)
                // For upgrades, use the full scheduling window, not a single 50 ms poll.
                // A delayed main-thread tick must not throw away a ready, buffered cue.
                let missed = preservePlayback ? target - at < Self.swapSyncMargin * Double(rate) : late >= Self.swapSlack
                if missed || (!preservePlayback && late >= 0 && !ready) {
                    // Leave room for another attempt before the deadline.
                    lead = preservePlayback ? min(lead * 1.4, 3.5) : min(lead * 2, 6)
                    cue = nil
                    continue
                }
                if late >= 0, ready, playWhenReady {
                    if preservePlayback {
                        guard session.isPlaying else { return false }
                        let landed = await alignedHandoff(entry, on: deck, from: session, at: target,
                                                          replacing: replacing, playback: expectedPlaybackGen)
                        if landed { return true }
                        guard !Task.isCancelled, playbackGeneration == expectedPlaybackGen,
                              deck === standby, deck.current === entry, session === active,
                              playWhenReady, ContinuousClock.now + .seconds(2) < deadline else { return false }
                        deck.pause()
                        cue = nil
                        lead = 1.8 * Double(rate)
                        continue
                    }
                    return await handOver(to: entry, on: deck, at: target, from: session, replacing: replacing)
                }
                // Only tighten MainActor polling right before the scheduled handover; while still
                // pre-buffering remotely, stay at 80 ms so UI scroll gestures remain 120 Hz smooth.
                if (ready || preservePlayback), (target - latency) - at <= 0.6 {
                    pollInterval = .milliseconds(15)
                }
            } else {
                // Not cued yet, or a seek moved the playhead away from the cue.
                let next = at + lead
                // Too near the end to cue ahead of the playhead: the cut, now, rather than a cue
                // past the end that never gets ready while transitions are held.
                if let end = entry.effectiveEnd, next >= end - 1 { return false }
                cue = next
                deck.pause()
                deck.volume = 0
                deck.rate = rate
                if deck.current === entry { deck.seek(to: next) } else { deck.setCurrent(entry, at: next) }
                deck.preroll()
            }
            guard (try? await Task.sleep(for: pollInterval)) != nil else { return false }
        }
        return false
    }

    /// Run the replacement silently. Never mix two copies of the same recording.
    /// Clock agreement is a transport check, not proof of sample-identical masters.
    private func alignedHandoff(_ entry: DeckEntry, on deck: PlaybackDeck, from session: PlaybackDeck,
                                at cue: TimeInterval, replacing: String, playback: UInt64) async -> Bool {
        let generation = swapGeneration
        let speed = rate
        guard speed > 0, session.volume == 1, deck.volume == 0 else { return false }
        let inStep = deck.start(inStepWith: session, at: cue, margin: Self.swapSyncMargin)
        defer {
            if swapGeneration == generation, deck.current === entry {
                deck.player.automaticallyWaitsToMinimizeStalling = true
            }
        }
        if !inStep {
            // No host-clock scheduling on streaming playlists. Avoid starting a full
            // scheduling window early. The same measured alignment gate still applies.
            let due = ContinuousClock.now + .seconds(1.0 + max(0, cue - session.position) / Double(speed))
            let lead = max(0, crossfade.startLatency) * Double(speed)
            while session.position < cue - lead {
                guard ContinuousClock.now < due, !Task.isCancelled, generation == swapGeneration,
                      playbackGeneration == playback, session === active, deck === standby,
                      deck.current === entry, playWhenReady, session.isPlaying,
                      (try? await Task.sleep(for: .milliseconds(6))) != nil else { return false }
            }
            guard !Task.isCancelled, generation == swapGeneration, playbackGeneration == playback,
                  deck.current === entry, playWhenReady, deck === standby else { return false }
            deck.play()
        }
        let until = ContinuousClock.now + .seconds(1.2 + max(0, cue - session.position) / Double(speed))
        var gate = LosslessHandoffGate()
        while ContinuousClock.now < until {
            guard !Task.isCancelled, generation == swapGeneration, playbackGeneration == playback,
                  active === session, standby === deck, deck.current === entry, currentItem?.id == replacing,
                  playWhenReady, rate == speed, session.isPlaying, !deck.isIdle else { return false }
            let incoming = deck.position
            let outgoing = session.position
            if gate.ready(incoming: incoming, outgoing: outgoing, cue: cue, playing: deck.isPlaying) {
                let skew = incoming - outgoing
                guard entry.asset.url.isFileURL || deck.bufferedAhead(from: incoming) >= Self.swapMinBuffer else { return false }
                deck.player.automaticallyWaitsToMinimizeStalling = true
                // No await, fade, or processing between the last clock check and the switch.
                session.pause()
                deck.volume = 1
                active = deck
                standby = session
                lastSwap = (skew, inStep)
                session.retire(rate: rate)
                updateAdvancePolicy()
                itemBecameCurrent(entry.item, reason: .requested)
                recovery.itemBecameAudible(entry.item.id)
                entryBecameCurrent(entry)
                PlaybackLog.info("lossless handoff skew \(Int((skew * 1000).rounded()))ms, host sync \(inStep)", about: entry.item.trackID)
                return true
            }
            guard (try? await Task.sleep(for: .milliseconds(16))) != nil else { return false }
        }
        return false
    }

    /// Starts `deck` (silent), waits for it to be heard at `cue`, crosses the two over with a
    /// smooth equal-power volume ramp (``swapFade``) and moves the session onto it.
    private func handOver(to entry: DeckEntry, on deck: PlaybackDeck, at cue: TimeInterval, from session: PlaybackDeck,
                          replacing: String) async -> Bool {
        // Still the swap it began as: playing, on the same item and decks, and the two copies
        // still at the same point. They differ by at most the start latency plus the crossover;
        // more is a seek that moved only the session deck, and the fallback cut then lands where
        // the listener sought.
        let agreement = max(crossfade.startLatency, Self.swapSyncLead) * Double(rate) + Self.swapFade + 0.2
        func stillOn() -> Bool {
            !Task.isCancelled && playWhenReady && currentItem?.id == replacing && active === session && standby === deck
                && abs(session.position - deck.position) < agreement
        }
        // In step with the session deck by the host clock, so the copy is heard at the cue exactly
        // when the session is, whatever each deck's or the route's latency. Timed off the measured
        // latency instead, a copy that took longer to sound (a Bluetooth route) came in behind the
        // playhead and a moment was heard twice. A playlist starts with at least `swapPreSeekLead`
        // (150 ms) lead time so it arrives on beat.
        // Stall-waiting, which a synchronized start has to switch off, is back on however this ends.
        defer { deck.player.automaticallyWaitsToMinimizeStalling = true }
        let inStep = deck.start(inStepWith: session, at: cue, margin: Self.swapSyncMargin)
        if !inStep {
            // Timed off the measured latency (floored at 150 ms pre-seek lead for playlists).
            let measured = max(crossfade.startLatency, Self.swapPreSeekLead) * Double(rate)
            let due = ContinuousClock.now + .seconds(1) + .seconds(max(cue - session.position, 0) / Double(rate))
            while session.position < cue - measured {
                guard ContinuousClock.now < due, stillOn(), (try? await Task.sleep(for: .milliseconds(12))) != nil else { return false }
            }
            deck.play()
        }
        let sounding = ContinuousClock.now + .seconds(1) + .seconds(max(cue - session.position, 0) / Double(rate))
        while !(deck.isPlaying && deck.position > cue) {
            guard ContinuousClock.now < sounding, stillOn(), (try? await Task.sleep(for: .milliseconds(12))) != nil else {
                deck.pause()
                return false
            }
        }
        // Sounding: stall-waiting back on now, not only once the handover returns.
        deck.player.automaticallyWaitsToMinimizeStalling = true
        // Where the copy stands against the playing one as the fade begins: the swap's position,
        // pinned by the tests and the first thing to read in the log when a swap is heard to repeat.
        let skew = deck.position - session.position
        PlaybackLog.info("swap crossover: the copy is \(Int((abs(skew) * 1_000).rounded()))ms \(skew < 0 ? "behind" : "ahead of") the playing one, "
            + "buffered \(String(format: "%.1f", deck.bufferedAhead(from: cue)))s ahead, "
            + (inStep ? "started in step by the host clock" : "started by the measured latency"), about: entry.item.trackID)
        logClock("the swap's crossover", on: deck)
        defer { session.volume = 1 }
        let steps = Self.swapFadeSteps
        for step in 1...steps {
            let progress = Double(step) / Double(steps)
            deck.volume = TransitionGainCurve.equalPowerRise.gain(at: progress)
            session.volume = TransitionGainCurve.equalPowerFall.gain(at: progress)
            guard (try? await Task.sleep(for: .seconds(Self.swapFade / Double(steps)))) != nil, stillOn() else {
                // Whoever interrupted (a skip, a stop, another swap) has the decks now; the copy
                // goes quiet and the session deck, whatever it holds, back to full volume.
                deck.pause()
                return false
            }
        }
        active = deck
        standby = session
        lastSwap = (skew, inStep)
        deck.volume = 1
        session.retire(rate: rate)
        updateAdvancePolicy()
        itemBecameCurrent(entry.item, reason: .requested)
        recovery.itemBecameAudible(entry.item.id)
        entryBecameCurrent(entry)
        return true
    }
}
