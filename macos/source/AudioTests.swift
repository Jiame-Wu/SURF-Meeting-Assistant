import Foundation
import AVFoundation
import CoreMedia

@main
struct AudioTests {
    static func main() throws {
        for rate in [24000.0, 48000.0] {
            let count = Int(rate)
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true)!
            var description: CMAudioFormatDescription?
            precondition(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: format.streamDescription,
                layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &description) == noErr)
            var floats = [Float](repeating: 0, count: count * 2)
            for i in 0..<count {
                let signal = Float(sin(Double(i) * 2 * .pi * 440 / rate) * 0.25)
                floats[2*i] = signal; floats[2*i+1] = signal
            }
            var block: CMBlockBuffer?
            let byteCount = floats.count * MemoryLayout<Float>.size
            precondition(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block) == noErr)
            floats.withUnsafeBytes { raw in
                precondition(CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block!,
                    offsetIntoDestination: 0, dataLength: byteCount) == noErr)
            }
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)),
                                            presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            precondition(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block,
                formatDescription: description, sampleCount: count, sampleTimingEntryCount: 1,
                sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                sampleBufferOut: &sample) == noErr)
            let capture = AudioCapture()
            var output = Data(), energies: [Double] = []
            capture.onError = { fatalError($0) }
            capture.onAudio = { data, rms in output.append(data); energies.append(rms) }
            capture.processAudio(sample!)
            precondition(output.count >= 43200 && output.count <= 48000, "Must resample one second to 24k mono PCM16")
            precondition(energies.allSatisfy { $0 > 0.16 && $0 < 0.19 }, "Output RMS preserves a quarter-scale sine")
            let values = output.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            precondition(values.contains { $0 > 7000 } && values.contains { $0 < -7000 }, "Signed PCM16 survives conversion")
            print("Passed audio conversion: \(Int(rate)) Hz stereo Float32 → 24000 Hz mono PCM16, \(output.count) bytes.")
        }
    }
}
