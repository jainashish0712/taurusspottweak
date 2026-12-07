// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Copyright (C) 2026 Raka-Saka
//
// SCNet Core ML Separator
// High-performance Core ML interface for SCNet Base 4-Stem Audio Separation.

import CoreML
import Foundation

public struct SCNetSeparatedStems: Sendable {
    public let drums: [Float]
    public let bass: [Float]
    public let other: [Float]
    public let vocals: [Float]

    public init(drums: [Float], bass: [Float], other: [Float], vocals: [Float]) {
        self.drums = drums
        self.bass = bass
        self.other = other
        self.vocals = vocals
    }
}

public enum SCNetError: Error {
    case invalidModel
    case invalidInput
    case predictionFailed
}

@available(iOS 18.0, macOS 27.0, *)
public actor SCNetSeparator {
    private let model: MLModel
    private let dsp: SCNetSpectralDSP
    private let inputTensor: MLMultiArray
    private let featureProvider: MLDictionaryFeatureProvider

    public init(modelURL: URL) async throws {
        guard let dsp = SCNetSpectralDSP() else {
            throw SCNetError.invalidModel
        }
        self.dsp = dsp

        let config = MLModelConfiguration()
        // Player -> Tuning -> Stems engine (SGRKeyTuneStemsEngine): 0, the default, the Neural Engine where Core ML can
        // place a layer there, else the GPU, else the CPU, layer by layer, less power and heat than the GPU alone (the
        // first load compiles for it: slower once, then cached); 1 the GPU only, as before.
        let gpuOnly = UserDefaults.standard.integer(forKey: "spotifyglass.tuning.stemsEngine") == 1
        config.computeUnits = gpuOnly ? .cpuAndGPU : .all
        config.allowLowPrecisionAccumulationOnGPU = true

        let loadedModel = try await MLModel.load(contentsOf: modelURL, configuration: config)
        self.model = loadedModel

        // Input shape: [1, 4, 2049, 476]
        let shape: [NSNumber] = [1, 4, NSNumber(value: SCNetSpectralDSP.freqBins), NSNumber(value: SCNetSpectralDSP.timeFrames)]
        let tensor = try MLMultiArray(shape: shape, dataType: .float32)
        // encode() and standardize() treat the input as one compact block.
        let bins = SCNetSpectralDSP.freqBins, frames = SCNetSpectralDSP.timeFrames
        guard tensor.strides.map({ $0.intValue }) == [4 * bins * frames, bins * frames, frames, 1] else {
            throw SCNetError.invalidInput
        }
        self.inputTensor = tensor
        self.featureProvider = try MLDictionaryFeatureProvider(dictionary: ["spectrogram": tensor])
    }

    public func warmUp() async throws {
        let dummy = [Float](repeating: 0.0, count: SCNetSpectralDSP.chunkSamples * 2)
        _ = try await separate(stereoPcm: dummy)
    }

    public func separate(stereoPcm: [Float]) async throws -> SCNetSeparatedStems {
        guard stereoPcm.count >= SCNetSpectralDSP.chunkSamples * 2 else {
            throw SCNetError.invalidInput
        }

        // 1. Encode PCM to STFT Spectrogram
        let tensorPtr = UnsafeMutableBufferPointer<Float>(
            start: inputTensor.dataPointer.assumingMemoryBound(to: Float.self),
            count: inputTensor.count
        )
        guard dsp.encode(interleavedStereo: stereoPcm, into: tensorPtr) else {
            throw SCNetError.invalidInput
        }
        // SCNet standardises the spectrogram around its network (SCNet.py, forward()) and the Core ML model is only the
        // network. Before this, it was fed the raw spectrogram and its raw output was played as the stems.
        let (mean, std) = dsp.standardize(tensorPtr)

        // 2. Run Core ML Prediction on GPU
        let prediction = try await model.prediction(from: featureProvider)
        guard let outputFeature = prediction.featureValue(for: "separated")?.multiArrayValue,
              outputFeature.dataType == .float32, outputFeature.strides.count == 4 else {
            throw SCNetError.predictionFailed
        }

        // 3. Decode 4 discrete stems from output [1, 16, 2049, 476], through the array's own strides: Core ML may pad
        // its rows, and reading it as compact would then mix up bins and frames.
        let strides = outputFeature.strides.map { $0.intValue }
        let span = zip(outputFeature.shape, strides).reduce(1) { $0 + ($1.0.intValue - 1) * $1.1 }
        let outPtr = UnsafeBufferPointer<Float>(
            start: outputFeature.dataPointer.assumingMemoryBound(to: Float.self),
            count: span
        )
        let layout = Array(strides[1...])

        // Stems mapping: 0 = Drums, 1 = Bass, 2 = Other, 3 = Vocals
        let drums = dsp.decode(sourceIndex: 0, from: outPtr, strides: layout, mean: mean, std: std)
        let bass = dsp.decode(sourceIndex: 1, from: outPtr, strides: layout, mean: mean, std: std)
        let other = dsp.decode(sourceIndex: 2, from: outPtr, strides: layout, mean: mean, std: std)
        let vocals = dsp.decode(sourceIndex: 3, from: outPtr, strides: layout, mean: mean, std: std)

        return SCNetSeparatedStems(drums: drums, bass: bass, other: other, vocals: vocals)
    }
}
