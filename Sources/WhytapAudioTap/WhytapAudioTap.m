#import "WhytapAudioTap.h"

BOOL WhytapInstallInputTap(AVAudioNode *input, AVAudioFormat *format, AVAudioNodeTapBlock block) {
    // The device can change between reading its format and installing the tap.
    // Keep the entire throwing call here so no Swift frames are unwound.
    // WHY: docs/decisions/2026-12-15-streaming-input-format.md
    @try {
        [input installTapOnBus:0 bufferSize:1024 format:format block:block];
        return YES;
    } @catch (NSException *exception) {
        if (![exception.name isEqualToString:@"com.apple.coreaudio.avfaudio"]) {
            @throw;
        }
        return NO;
    }
}
