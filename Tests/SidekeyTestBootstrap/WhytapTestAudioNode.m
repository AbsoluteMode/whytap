#import "SidekeyTestBootstrap.h"

@implementation WhytapTestAudioNode

- (AVAudioFormat *)inputFormatForBus:(AVAudioNodeBus)bus { return self.hardware; }
- (AVAudioFormat *)outputFormatForBus:(AVAudioNodeBus)bus { return self.output; }

- (void)installTapOnBus:(AVAudioNodeBus)bus bufferSize:(AVAudioFrameCount)size
                 format:(AVAudioFormat *)format block:(AVAudioNodeTapBlock)block {
    self.attempts++;
    // Throw from Objective-C just as AVFAudio does, without unwinding Swift.
    if (self.rejectTaps || ![format isEqual:self.hardware]) {
        [NSException raise:@"com.apple.coreaudio.avfaudio" format:@"Format mismatch"];
    }
    self.installedFormat = format;
    self.tap = block;
}

- (void)removeTapOnBus:(AVAudioNodeBus)bus {
    self.installedFormat = nil;
    self.tap = nil;
}

@end
