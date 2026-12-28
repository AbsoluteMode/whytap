import Foundation

/// Back off live re-decodes only when both the words and the sound are
/// steady. The complete recording is always kept for the final pass.
// WHY: .project-docs/decisions/2026-12-28-ultra-dictation.md
struct OnDevicePreviewActivity {
    private var unchangedPreviews = 0
    private var referencePower: Int64?

    var canDefer: Bool { unchangedPreviews >= 2 && referencePower != nil }

    mutating func decoded(textChanged: Bool) {
        if textChanged {
            self = Self()
        } else {
            unchangedPreviews = min(2, unchangedPreviews + 1)
        }
    }

    /// Compare 20 ms PCM16 frames against the background after a stable or
    /// empty preview. A change of ~3 dB in either direction immediately
    /// restores the usual cadence, with no minimum volume for quiet speech.
    mutating func observe(_ pcm: Data) {
        guard unchangedPreviews > 0 else { return }
        let frameBytes = 320 * MemoryLayout<Int16>.size
        guard pcm.count.isMultiple(of: frameBytes) else {
            // A short residual or another packet shape is never deferred.
            self = Self()
            return
        }
        pcm.withUnsafeBytes { bytes in
            for start in stride(from: 0, to: bytes.count, by: frameBytes) {
                var power: Int64 = 0
                for offset in stride(from: start, to: start + frameBytes, by: 2) {
                    let sample = Int64(bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                    power += sample * sample
                }
                guard let referencePower else {
                    self.referencePower = power
                    continue
                }
                if power > 2 * referencePower || referencePower > 2 * power {
                    self = Self()
                    return
                }
            }
        }
    }
}
