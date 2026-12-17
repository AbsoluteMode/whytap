// Test-only. See SidekeyTestBootstrap.m.
void WhytapTestBootstrapAnchor(void);

#import <AVFAudio/AVFAudio.h>

// An unattached node can exercise tap installation without microphone access.
@interface WhytapTestAudioNode : AVAudioPlayerNode
@property(nonatomic, strong, nonnull) AVAudioFormat *hardware;
@property(nonatomic, strong, nonnull) AVAudioFormat *output;
@property(nonatomic, strong, nullable) AVAudioFormat *installedFormat;
@property(nonatomic, copy, nullable) AVAudioNodeTapBlock tap;
@property(nonatomic) NSInteger attempts;
@property(nonatomic) BOOL rejectTaps;
@end
