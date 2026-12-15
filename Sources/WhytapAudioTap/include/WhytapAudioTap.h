#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns NO if AVFAudio rejects the input tap during a route change.
BOOL WhytapInstallInputTap(AVAudioNode *input, AVAudioFormat *format, AVAudioNodeTapBlock block);

NS_ASSUME_NONNULL_END
