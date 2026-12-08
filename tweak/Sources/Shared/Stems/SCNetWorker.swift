// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Copyright (C) 2026 Raka-Saka
//
// SCNet Background Worker
// Sliding-window scheduler and crossfading for SCNet Core ML inference.
//
// The model always takes the fixed 11.0 s window. Every hopSize new frames it runs on the newest window and emits
// the hopSize frames that end futureSize before the newest frame, so each emitted frame has at least futureSize of
// context after it. Run k's window ends at absolute frame futureSize + k * hopSize and it emits
// [(k - 1) * hopSize, k * hopSize). Its last futureSize frames crossfade into the next run's first ones.
// Frames before the first pushed frame are zeros. SCNetEngine.mm plays the stems kDelaySeconds behind the newest frame
// pushed (it reads that far ahead of what plays, or in its fallback plays everything that late), so a run has
// kDelaySeconds - hopSize - futureSize to finish. While its read-ahead builds the lead, frames come up to twice as fast.

import Foundation

public typealias SCNetWriteCallback = @convention(c) (
    UnsafePointer<Float>?, // drums
    UnsafePointer<Float>?, // bass
    UnsafePointer<Float>?, // other
    UnsafePointer<Float>?, // vocals
    Int32,                 // numFrames
    Int64,                 // startFrame: absolute input frame of the first one, counted from the last reset
    Int64                  // generation the frames belong to (SCNetWorkerReset's)
) -> Void

// SGLog on the C side: NSLog alone never reaches the app's Settings -> Device logs.
public typealias SCNetLogCallback = @convention(c) (UnsafePointer<CChar>?) -> Void

@available(iOS 18.0, macOS 27.0, *)
private final class SCNetWorkerSession: @unchecked Sendable {
    static let shared = SCNetWorkerSession()

    private var separator: SCNetSeparator?
    private var modelPath: String?
    private var isRunning = false
    private var isModelReady = false

    private let queue = DispatchQueue(label: "com.spoti.pw.scnet.worker", qos: .userInitiated)
    private let inputLock = NSLock()

    private var writeCallback: SCNetWriteCallback?
    private var logCallback: SCNetLogCallback?
    private var runsLogged = 0                                // the first runs' times are logged, then only slow ones
    private var startToken = 0                                // bumped by start(): a load from an earlier one is stale

    private let windowSize = SCNetSpectralDSP.chunkSamples   // 486,400 frames (~11.0 s), fixed by the model
    private let hopSize = 176_400                            // 4 s emitted per run
    private let futureSize = 44_100                          // 1 s of context after them; also the crossfade

    // All below under inputLock.
    private var history: [Float] = []   // interleaved stereo, absolute frames [historyStart, received)
    private var historyStart = 0
    private var received = 0
    private var nextRun = 1
    private var generation: Int64 = 0
    private var busy = false            // one inference at a time
    private var tailRun = 0             // the run whose future tail is in prevTails; 0 = none

    // Worker only: the last run's frames after its emitted ones, per stem [drums, bass, other, vocals].
    private var prevTails: [[Float]] = []

    private func log(_ text: String) {
        if let logCallback { text.withCString { logCallback($0) } } else { NSLog("[spotifyglass] %@", text) }
    }

    func start(modelPath: String, callback: @escaping SCNetWriteCallback, log: SCNetLogCallback?) {
        self.writeCallback = callback
        self.logCallback = log
        self.modelPath = modelPath
        self.isRunning = true
        runsLogged = 0
        startToken += 1
        let token = startToken
        inputLock.lock()
        // The window plus what arrives during a run that keeps up, so the render thread's appends do not reallocate;
        // two hops more for the read-ahead's lead building, when frames come twice as fast.
        // history.reserveCapacity((windowSize + 2 * hopSize) * 2)
        history.reserveCapacity((windowSize + 4 * hopSize) * 2)
        inputLock.unlock()

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            do {
                let url = URL(fileURLWithPath: modelPath)
                let sep = try await SCNetSeparator(modelURL: url)
                try await sep.warmUp()
                // Stems turned off (or reloaded) while this loaded: let it go rather than hold a second model.
                guard self.isRunning, self.startToken == token else { return }
                self.separator = sep
                self.isModelReady = true
                self.queue.async { self.runNext() }
            } catch {
                self.log("SCNet failed to initialize: \(error)")
                if self.startToken == token { self.isModelReady = false }
            }
        }
    }

    func stop() {
        isRunning = false
        isModelReady = false
        separator = nil
        reset(generation: generation)
    }

    // Render thread (SCNetEngine.mm): no allocation or freeing here.
    func reset(generation: Int64) {
        inputLock.lock()
        history.removeAll(keepingCapacity: true)
        historyStart = 0
        received = 0
        nextRun = 1
        tailRun = 0
        self.generation = generation
        inputLock.unlock()
    }

    func isReady() -> Bool {
        return isModelReady
    }

    func pushAudio(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frames: Int) {
        guard isRunning else { return }
        inputLock.lock()
        received += frames
        if !isModelReady {
            // Nothing can use it yet; keep only the position so memory does not grow while the model loads.
            history.removeAll(keepingCapacity: true)
            historyStart = received
            inputLock.unlock()
            return
        }
        for i in 0..<frames {
            history.append(left[i])
            history.append(right[i])
        }
        let due = !busy && received >= futureSize + nextRun * hopSize
        inputLock.unlock()

        if due {
            queue.async { [weak self] in
                self?.runNext()
            }
        }
    }

    // Worker queue.
    private func runNext() {
        guard isRunning, isModelReady, let separator = separator else { return }
        // Allocated before the lock: the render thread waits on inputLock, so only the copy happens under it.
        var chunk = [Float](repeating: 0, count: windowSize * 2)

        inputLock.lock()
        if busy {
            inputLock.unlock()
            return
        }
        // Frames before historyStart were never kept (model loading): start at the first run whose emitted
        // frames are all real audio.
        let firstUsable = (historyStart + hopSize - 1) / hopSize + 1
        if nextRun < firstUsable {
            nextRun = firstUsable
            tailRun = 0
        }
        // Runs slower than hopSize: go to the newest due window rather than fall further behind every run (its
        // stems would come after their frames were played, and the history would grow without end).
        let newest = (received - futureSize) / hopSize
        if nextRun < newest {
            nextRun = newest
        }
        let end = futureSize + nextRun * hopSize
        guard received >= end else {
            inputLock.unlock()
            return
        }
        let start = end - windowSize
        let copyFrom = max(start, historyStart)
        chunk.replaceSubrange((copyFrom - start) * 2..<windowSize * 2,
                              with: history[(copyFrom - historyStart) * 2..<(end - historyStart) * 2])
        let run = nextRun
        let runGeneration = generation
        let crossfade = tailRun != 0 && tailRun == run - 1
        busy = true
        // Keep only what the next window needs.
        let keepFrom = max(historyStart, end + hopSize - windowSize)
        if keepFrom > historyStart {
            history.removeFirst((keepFrom - historyStart) * 2)
            historyStart = keepFrom
        }
        inputLock.unlock()

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            let began = Date()
            do {
                let stems = try await separator.separate(stereoPcm: chunk)
                let took = Date().timeIntervalSince(began), limit = Double(self.hopSize) / 44100.0
                // Every run would fill the app's log (it keeps 256 KB) within hours: the first three, then slow ones.
                if self.runsLogged < 3 || took > limit {
                    self.runsLogged += 1
                    self.log(String(format: "SCNet run %ld took %.2f s (limit %.2f s)", run, took, limit))
                }
                self.emit(stems: stems, run: run, end: end, generation: runGeneration, crossfade: crossfade)
            } catch {
                self.log("SCNet inference error: \(error)")
            }
            self.inputLock.lock()
            if runGeneration == self.generation && self.nextRun == run { self.nextRun = run + 1 }
            self.busy = false
            self.inputLock.unlock()
            self.queue.async { self.runNext() } // more audio may be waiting
        }
    }

    private func emit(stems: SCNetSeparatedStems, run: Int, end: Int, generation runGeneration: Int64, crossfade: Bool) {
        guard let callback = writeCallback else { return }

        let hop = hopSize, future = futureSize
        let regionStart = windowSize - future - hop   // window index of the first emitted frame
        let tailStart = windowSize - future
        let sources = [stems.drums, stems.bass, stems.other, stems.vocals]
        assert(sources.allSatisfy { $0.count >= windowSize * 2 }, "SCNet decode must return the whole window")

        var outs = [[Float]](repeating: [], count: 4)
        for s in 0..<4 {
            var out = Array(sources[s][regionStart * 2..<(regionStart + hop) * 2])
            if crossfade && prevTails.count == 4 {
                // The previous run's tail covers the same absolute frames as our first `future` ones.
                for i in 0..<future {
                    let weight = Float(i) / Float(future)
                    for ch in 0..<2 {
                        let idx = i * 2 + ch
                        out[idx] = prevTails[s][idx] * (1 - weight) + out[idx] * weight
                    }
                }
            }
            outs[s] = out
        }
        prevTails = sources.map { Array($0[tailStart * 2..<windowSize * 2]) }

        inputLock.lock()
        let current = runGeneration == generation
        if current { tailRun = run }
        inputLock.unlock()
        guard current else { return }

        let startFrame = Int64(end - future - hop)
        outs[0].withUnsafeBufferPointer { dPtr in
            outs[1].withUnsafeBufferPointer { bPtr in
                outs[2].withUnsafeBufferPointer { oPtr in
                    outs[3].withUnsafeBufferPointer { vPtr in
                        callback(dPtr.baseAddress, bPtr.baseAddress, oPtr.baseAddress, vPtr.baseAddress,
                                 Int32(hop), startFrame, runGeneration)
                    }
                }
            }
        }
    }
}

// C-compatible bridge exports
@_cdecl("SCNetWorkerStart")
public func scnetWorkerStart(_ modelPath: UnsafePointer<CChar>?, _ callback: SCNetWriteCallback?,
                             _ log: SCNetLogCallback?) -> Int32 {
    guard #available(iOS 18.0, macOS 27.0, *), let modelPath, let callback else { return 0 }
    let path = String(cString: modelPath)
    SCNetWorkerSession.shared.start(modelPath: path, callback: callback, log: log)
    return 1
}

@_cdecl("SCNetWorkerStop")
public func scnetWorkerStop() {
    if #available(iOS 18.0, macOS 27.0, *) {
        SCNetWorkerSession.shared.stop()
    }
}

@_cdecl("SCNetWorkerReset")
public func scnetWorkerReset(_ generation: Int64) {
    if #available(iOS 18.0, macOS 27.0, *) {
        SCNetWorkerSession.shared.reset(generation: generation)
    }
}

@_cdecl("SCNetWorkerIsReady")
public func scnetWorkerIsReady() -> Int32 {
    if #available(iOS 18.0, macOS 27.0, *) {
        return SCNetWorkerSession.shared.isReady() ? 1 : 0
    }
    return 0
}

@_cdecl("SCNetWorkerPushAudio")
public func scnetWorkerPushAudio(_ left: UnsafePointer<Float>?, _ right: UnsafePointer<Float>?, _ frames: Int32) {
    guard #available(iOS 18.0, macOS 27.0, *), let left, let right, frames > 0 else { return }
    SCNetWorkerSession.shared.pushAudio(left: left, right: right, frames: Int(frames))
}
