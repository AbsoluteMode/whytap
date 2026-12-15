/*
 * WhytapMicrophone.c: the "Whytap Microphone" Core Audio HAL plug-in
 * (AudioServerPlugIn), installed as /Library/Audio/Plug-Ins/HAL/WhytapMicrophone.driver.
 *
 * It publishes two devices on one shared clock:
 *   - "Whytap Microphone" (UID com.rootwise.sidekey.microphone.input): a
 *     visible, input-only device that call apps (Zoom, Meet, Teams, Telegram)
 *     pick as their microphone.
 *   - "Whytap Microphone Feed" (UID com.rootwise.sidekey.microphone.feed): a
 *     hidden, output-only device. Whytap opens it by UID and plays its mix
 *     (quiet original voice plus translated speech) into it.
 * What the Feed plays at sample time T is what the Microphone records at
 * sample time T (a loopback through one ring buffer). Without a running Feed
 * the Microphone records silence, never stale audio.
 *
 * The plug-in only moves samples. It opens no network connection, file,
 * shared memory or IPC channel, starts no daemon and never calls the client
 * HAL API (QA1811), so it does not link CoreAudio.framework. Passthrough of the
 * real microphone happens in the app, not here.
 *
 * Written for Whytap directly against <CoreAudio/AudioServerPlugIn.h> (MIT,
 * see LICENSE at the repository root). It contains no code from Apple's
 * sample drivers, BlackHole (GPL-3.0) or Background Music (GPL-2.0).
 *
 * Bump CFBundleVersion in Info.plist with every change to this file: the app
 * compares it with the installed copy to offer an update.
 *
 * WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md
 */

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define WT_EXPORT __attribute__((visibility("default")))

#pragma mark - Identity

enum {
    kObjectPlugIn = kAudioObjectPlugInObject,
    kObjectMicrophone = 2,
    kObjectMicrophoneStream = 3,
    kObjectFeed = 4,
    kObjectFeedStream = 5
};

enum { kDeviceMicrophone = 0, kDeviceFeed = 1, kDeviceCount = 2 };

#define kManufacturer CFSTR("Whytap")
#define kMicrophoneName CFSTR("Whytap Microphone")
#define kMicrophoneUID CFSTR("com.rootwise.sidekey.microphone.input")
#define kFeedName CFSTR("Whytap Microphone Feed")
#define kFeedUID CFSTR("com.rootwise.sidekey.microphone.feed")
#define kModelUID CFSTR("com.rootwise.sidekey.microphone.model")

/* Both devices report this clock domain: they run on one clock. */
#define kClockDomain 0x57544D43u /* 'WTMC' */

typedef struct {
    AudioObjectID object;
    AudioObjectID stream;
    Boolean isInput;
    UInt32 isHidden;
    UInt32 canBeDefault;
} DeviceInfo;

static const DeviceInfo kDevices[kDeviceCount] = {
    /* The Microphone may become the default input if the user picks it. */
    { kObjectMicrophone, kObjectMicrophoneStream, true, 0, 1 },
    /* The Feed must never become the default output: system sound would go
       into the call. */
    { kObjectFeed, kObjectFeedStream, false, 1, 0 },
};

static CFStringRef DeviceName(int index) {
    return index == kDeviceMicrophone ? kMicrophoneName : kFeedName;
}

static CFStringRef DeviceUID(int index) {
    return index == kDeviceMicrophone ? kMicrophoneUID : kFeedUID;
}

static int DeviceIndexForObject(AudioObjectID object) {
    for (int index = 0; index < kDeviceCount; index++) {
        if (kDevices[index].object == object) return index;
    }
    return -1;
}

static int DeviceIndexForStream(AudioObjectID object) {
    for (int index = 0; index < kDeviceCount; index++) {
        if (kDevices[index].stream == object) return index;
    }
    return -1;
}

#pragma mark - Format and timing

#define kChannelCount 2u
#define kBitsPerChannel 32u
#define kBytesPerFrame ((UInt32)(kChannelCount * sizeof(Float32)))
#define kDefaultSampleRate 48000.0
static const Float64 kSampleRates[] = { 44100.0, 48000.0 };
#define kSampleRateCount ((UInt32)(sizeof(kSampleRates) / sizeof(kSampleRates[0])))

/* Frames between two zero time stamps. AudioServerPlugIn.h requires at
   least 10923. */
#define kZeroTimeStampPeriod 16384u
/* Nothing is converted or buffered in hardware; small fixed offsets keep the
   Host's read and write windows apart. */
#define kSafetyOffsetFrames 32u
#define kLatencyFrames 0u

/* Loopback ring indexed by sample time. A power of two, far larger than the
   distance between the Feed's write position and the Microphone's read
   position (a few IO buffers). */
#define kRingFrames 65536u
#define kRingMask (kRingFrames - 1u)
#define kNoSampleTime INT64_MIN

static Boolean IsSupportedRate(Float64 rate) {
    for (UInt32 index = 0; index < kSampleRateCount; index++) {
        if (rate == kSampleRates[index]) return true;
    }
    return false;
}

static AudioStreamBasicDescription FormatForRate(Float64 rate) {
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    format.mSampleRate = rate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    format.mBytesPerPacket = kBytesPerFrame;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = kBytesPerFrame;
    format.mChannelsPerFrame = kChannelCount;
    format.mBitsPerChannel = kBitsPerChannel;
    return format;
}

static Boolean FormatMatchesExceptRate(const AudioStreamBasicDescription *format) {
    AudioStreamBasicDescription expected = FormatForRate(format->mSampleRate);
    return format->mFormatID == expected.mFormatID
        && format->mFormatFlags == expected.mFormatFlags
        && format->mBytesPerPacket == expected.mBytesPerPacket
        && format->mFramesPerPacket == expected.mFramesPerPacket
        && format->mBytesPerFrame == expected.mBytesPerFrame
        && format->mChannelsPerFrame == expected.mChannelsPerFrame
        && format->mBitsPerChannel == expected.mBitsPerChannel;
}

#pragma mark - State

/* Guards the Host, the reference count, the sample rate, the timeline and
   the IO client counts. Held only for a few instructions, also on the IO
   threads (GetZeroTimeStamp). */
static pthread_mutex_t gMutex = PTHREAD_MUTEX_INITIALIZER;
static AudioServerPlugInHostRef gHost = NULL;
static UInt32 gRefCount = 0;
static Float64 gSampleRate = kDefaultSampleRate;
static Float64 gHostTicksPerSecond = 0;
static Float64 gHostTicksPerFrame = 0;
static UInt64 gAnchorHostTime = 0;
static UInt64 gTimelineSeed = 1;
/* Written under gMutex with atomic stores; the Feed's count is also read on
   its IO thread without the lock. */
static UInt32 gIOClients[kDeviceCount] = { 0, 0 };
/* kAudioStreamPropertyIsActive per device's stream; the Host may switch it. */
static UInt32 gStreamIsActive[kDeviceCount] = { 1, 1 };

/* Interleaved stereo frames and, per slot, the sample time the slot holds. */
static Float32 gRing[kRingFrames * kChannelCount];
static SInt64 gRingSampleTime[kRingFrames];

static void ResetRing(void) {
    for (UInt32 slot = 0; slot < kRingFrames; slot++) {
        __atomic_store_n(&gRingSampleTime[slot], kNoSampleTime, __ATOMIC_RELAXED);
    }
}

/* Each slot is a tiny sequence lock: the writer clears the slot's sample time,
   writes the frame and publishes the new time; the reader takes the frame
   only when the slot holds exactly the time it asks for, before and after
   copying. A slot that holds any other time reads as silence. */
static void RingWrite(SInt64 sampleTime, UInt32 frames, const Float32 *source) {
    for (UInt32 frame = 0; frame < frames; frame++) {
        SInt64 time = sampleTime + (SInt64)frame;
        UInt32 slot = (UInt32)((UInt64)time & kRingMask);
        __atomic_store_n(&gRingSampleTime[slot], kNoSampleTime, __ATOMIC_RELAXED);
        __atomic_thread_fence(__ATOMIC_RELEASE);
        for (UInt32 channel = 0; channel < kChannelCount; channel++) {
            gRing[slot * kChannelCount + channel] = source[frame * kChannelCount + channel];
        }
        __atomic_store_n(&gRingSampleTime[slot], time, __ATOMIC_RELEASE);
    }
}

static void RingRead(SInt64 sampleTime, UInt32 frames, Float32 *destination) {
    for (UInt32 frame = 0; frame < frames; frame++) {
        SInt64 time = sampleTime + (SInt64)frame;
        UInt32 slot = (UInt32)((UInt64)time & kRingMask);
        Float32 samples[kChannelCount] = { 0 };
        if (__atomic_load_n(&gRingSampleTime[slot], __ATOMIC_ACQUIRE) == time) {
            for (UInt32 channel = 0; channel < kChannelCount; channel++) {
                samples[channel] = gRing[slot * kChannelCount + channel];
            }
            __atomic_thread_fence(__ATOMIC_ACQUIRE);
            if (__atomic_load_n(&gRingSampleTime[slot], __ATOMIC_RELAXED) != time) {
                memset(samples, 0, sizeof(samples));
            }
        }
        for (UInt32 channel = 0; channel < kChannelCount; channel++) {
            destination[frame * kChannelCount + channel] = samples[channel];
        }
    }
}

static void SetSampleRateLocked(Float64 rate) {
    gSampleRate = rate;
    gHostTicksPerFrame = gHostTicksPerSecond / rate;
}

/* A new timeline: sample time 0 is now. Old ring contents belong to the old
   timeline and must never be read as new audio. */
static void AnchorTimelineLocked(void) {
    gAnchorHostTime = mach_absolute_time();
    gTimelineSeed += 1;
    ResetRing();
}

static UInt32 IOClientCount(int index) {
    return __atomic_load_n(&gIOClients[index], __ATOMIC_RELAXED);
}

static SInt64 SampleTimeOf(const AudioTimeStamp *timeStamp) {
    return (SInt64)llround(timeStamp->mSampleTime);
}

#pragma mark - Driver interface declarations

static HRESULT WT_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface);
static ULONG WT_AddRef(void *inDriver);
static ULONG WT_Release(void *inDriver);
static OSStatus WT_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus WT_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                const AudioServerPlugInClientInfo *inClientInfo, AudioObjectID *outDeviceObjectID);
static OSStatus WT_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus WT_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                   const AudioServerPlugInClientInfo *inClientInfo);
static OSStatus WT_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      const AudioServerPlugInClientInfo *inClientInfo);
static OSStatus WT_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                    UInt64 inChangeAction, void *inChangeInfo);
static OSStatus WT_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                  UInt64 inChangeAction, void *inChangeInfo);
static Boolean WT_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                              const AudioObjectPropertyAddress *inAddress);
static OSStatus WT_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                      pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                      Boolean *outIsSettable);
static OSStatus WT_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                       pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                       UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize);
static OSStatus WT_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                   pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                   UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize,
                                   UInt32 *outDataSize, void *outData);
static OSStatus WT_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                   pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                   UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize,
                                   const void *inData);
static OSStatus WT_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus WT_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus WT_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    UInt32 inClientID, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed);
static OSStatus WT_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                     UInt32 inClientID, UInt32 inOperationID, Boolean *outWillDo,
                                     Boolean *outWillDoInPlace);
static OSStatus WT_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                    const AudioServerPlugInIOCycleInfo *inIOCycleInfo);
static OSStatus WT_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                 AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID,
                                 UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo,
                                 void *ioMainBuffer, void *ioSecondaryBuffer);
static OSStatus WT_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                  UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                  const AudioServerPlugInIOCycleInfo *inIOCycleInfo);

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    WT_QueryInterface,
    WT_AddRef,
    WT_Release,
    WT_Initialize,
    WT_CreateDevice,
    WT_DestroyDevice,
    WT_AddDeviceClient,
    WT_RemoveDeviceClient,
    WT_PerformDeviceConfigurationChange,
    WT_AbortDeviceConfigurationChange,
    WT_HasProperty,
    WT_IsPropertySettable,
    WT_GetPropertyDataSize,
    WT_GetPropertyData,
    WT_SetPropertyData,
    WT_StartIO,
    WT_StopIO,
    WT_GetZeroTimeStamp,
    WT_WillDoIOOperation,
    WT_BeginIOOperation,
    WT_DoIOOperation,
    WT_EndIOOperation
};
static AudioServerPlugInDriverInterface *gInterfacePointer = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePointer;

#pragma mark - Factory

/* Named in Info.plist (CFPlugInFactories); the only exported symbol. */
WT_EXPORT void *WhytapMicrophone_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (inRequestedTypeUUID != NULL && CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return gDriverRef;
    }
    return NULL;
}

#pragma mark - IUnknown

static HRESULT WT_QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (outInterface == NULL) return kAudioHardwareIllegalOperationError;
    *outInterface = NULL;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) return kAudioHardwareIllegalOperationError;
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gMutex);
        if (gRefCount < UINT32_MAX) gRefCount += 1;
        pthread_mutex_unlock(&gMutex);
        *outInterface = gDriverRef;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG WT_AddRef(void *inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gMutex);
    if (gRefCount < UINT32_MAX) gRefCount += 1;
    ULONG count = gRefCount;
    pthread_mutex_unlock(&gMutex);
    return count;
}

static ULONG WT_Release(void *inDriver) {
    if (inDriver != gDriverRef) return 0;
    pthread_mutex_lock(&gMutex);
    if (gRefCount > 0) gRefCount -= 1;
    ULONG count = gRefCount;
    pthread_mutex_unlock(&gMutex);
    return count;
}

#pragma mark - Basic operations

static OSStatus WT_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || timebase.numer == 0) {
        return kAudioHardwareUnspecifiedError;
    }
    pthread_mutex_lock(&gMutex);
    gHost = inHost;
    gHostTicksPerSecond = 1.0e9 * (Float64)timebase.denom / (Float64)timebase.numer;
    SetSampleRateLocked(gSampleRate);
    ResetRing();
    pthread_mutex_unlock(&gMutex);
    return noErr;
}

static OSStatus WT_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                const AudioServerPlugInClientInfo *inClientInfo, AudioObjectID *outDeviceObjectID) {
    (void)inDescription;
    (void)inClientInfo;
    (void)outDeviceObjectID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus WT_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDeviceObjectID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus WT_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                   const AudioServerPlugInClientInfo *inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef || DeviceIndexForObject(inDeviceObjectID) < 0) return kAudioHardwareBadObjectError;
    return noErr;
}

static OSStatus WT_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      const AudioServerPlugInClientInfo *inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef || DeviceIndexForObject(inDeviceObjectID) < 0) return kAudioHardwareBadObjectError;
    return noErr;
}

/* The only configuration change is the sample rate, shared by both devices.
   The change action carries the new rate in Hz. */
static OSStatus WT_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                    UInt64 inChangeAction, void *inChangeInfo) {
    (void)inChangeInfo;
    if (inDriver != gDriverRef || DeviceIndexForObject(inDeviceObjectID) < 0) return kAudioHardwareBadObjectError;
    Float64 rate = (Float64)inChangeAction;
    if (!IsSupportedRate(rate)) return kAudioHardwareIllegalOperationError;
    pthread_mutex_lock(&gMutex);
    if (gSampleRate != rate) {
        SetSampleRateLocked(rate);
        if (gIOClients[kDeviceMicrophone] > 0 || gIOClients[kDeviceFeed] > 0) AnchorTimelineLocked();
    }
    pthread_mutex_unlock(&gMutex);
    return noErr;
}

static OSStatus WT_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                  UInt64 inChangeAction, void *inChangeInfo) {
    (void)inChangeAction;
    (void)inChangeInfo;
    if (inDriver != gDriverRef || DeviceIndexForObject(inDeviceObjectID) < 0) return kAudioHardwareBadObjectError;
    return noErr;
}

#pragma mark - Property replies

/* One code path answers both the size query (data == NULL) and the data
   query, so the two can never disagree. */
typedef struct {
    UInt32 capacity;
    UInt32 *size;
    void *data;
} Reply;

static OSStatus ReplyBytes(Reply *reply, const void *bytes, UInt32 byteCount) {
    if (reply->data == NULL) {
        *reply->size = byteCount;
        return noErr;
    }
    if (reply->capacity < byteCount) return kAudioHardwareBadPropertySizeError;
    memcpy(reply->data, bytes, byteCount);
    *reply->size = byteCount;
    return noErr;
}

/* A list answers with as many items as fit in the caller's buffer. */
static OSStatus ReplyList(Reply *reply, const void *items, UInt32 itemSize, UInt32 itemCount) {
    if (reply->data == NULL) {
        *reply->size = itemSize * itemCount;
        return noErr;
    }
    UInt32 count = reply->capacity / itemSize;
    if (count > itemCount) count = itemCount;
    if (count > 0) memcpy(reply->data, items, (size_t)count * itemSize);
    *reply->size = count * itemSize;
    return noErr;
}

static OSStatus ReplyUInt32(Reply *reply, UInt32 value) {
    return ReplyBytes(reply, &value, sizeof(value));
}

static OSStatus ReplyFloat64(Reply *reply, Float64 value) {
    return ReplyBytes(reply, &value, sizeof(value));
}

static OSStatus ReplyObject(Reply *reply, AudioObjectID value) {
    return ReplyBytes(reply, &value, sizeof(value));
}

static OSStatus ReplyClass(Reply *reply, AudioClassID value) {
    return ReplyBytes(reply, &value, sizeof(value));
}

/* The caller releases the string it receives. */
static OSStatus ReplyString(Reply *reply, CFStringRef value) {
    OSStatus status = ReplyBytes(reply, &value, sizeof(value));
    if (status == noErr && reply->data != NULL) CFRetain(value);
    return status;
}

static Float64 CurrentSampleRate(void) {
    pthread_mutex_lock(&gMutex);
    Float64 rate = gSampleRate;
    pthread_mutex_unlock(&gMutex);
    return rate;
}

static OSStatus PlugInProperty(const AudioObjectPropertyAddress *address, UInt32 qualifierSize,
                               const void *qualifier, Reply *reply) {
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass:
        return ReplyClass(reply, kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        return ReplyClass(reply, kAudioPlugInClassID);
    case kAudioObjectPropertyOwner:
        return ReplyObject(reply, kAudioObjectUnknown);
    case kAudioObjectPropertyManufacturer:
        return ReplyString(reply, kManufacturer);
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList: {
        AudioObjectID devices[kDeviceCount] = { kObjectMicrophone, kObjectFeed };
        return ReplyList(reply, devices, sizeof(AudioObjectID), kDeviceCount);
    }
    case kAudioPlugInPropertyTranslateUIDToDevice: {
        AudioObjectID found = kAudioObjectUnknown;
        if (reply->data != NULL) {
            if (qualifierSize != sizeof(CFStringRef) || qualifier == NULL) return kAudioHardwareBadPropertySizeError;
            CFStringRef uid = *(const CFStringRef *)qualifier;
            for (int index = 0; uid != NULL && index < kDeviceCount; index++) {
                if (CFEqual(uid, DeviceUID(index))) found = kDevices[index].object;
            }
        }
        return ReplyObject(reply, found);
    }
    case kAudioPlugInPropertyBoxList:
        return ReplyList(reply, NULL, sizeof(AudioObjectID), 0);
    case kAudioPlugInPropertyTranslateUIDToBox:
        return ReplyObject(reply, kAudioObjectUnknown);
    case kAudioPlugInPropertyResourceBundle:
        return ReplyString(reply, CFSTR(""));
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

static Boolean QualifierAsksForStreams(UInt32 qualifierSize, const void *qualifier) {
    if (qualifier == NULL || qualifierSize < sizeof(AudioClassID)) return true;
    const AudioClassID *classes = (const AudioClassID *)qualifier;
    for (UInt32 index = 0; index < qualifierSize / sizeof(AudioClassID); index++) {
        if (classes[index] == kAudioStreamClassID || classes[index] == kAudioObjectClassID) return true;
    }
    return false;
}

static OSStatus ReplyChannelLayout(Reply *reply) {
    UInt32 size = (UInt32)(offsetof(AudioChannelLayout, mChannelDescriptions)
                           + kChannelCount * sizeof(AudioChannelDescription));
    if (reply->data == NULL) {
        *reply->size = size;
        return noErr;
    }
    if (reply->capacity < size) return kAudioHardwareBadPropertySizeError;
    AudioChannelLayout *layout = (AudioChannelLayout *)reply->data;
    memset(layout, 0, size);
    layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
    layout->mNumberChannelDescriptions = kChannelCount;
    AudioChannelDescription *descriptions = layout->mChannelDescriptions;
    const AudioChannelLabel labels[kChannelCount] = { kAudioChannelLabel_Left, kAudioChannelLabel_Right };
    for (UInt32 channel = 0; channel < kChannelCount; channel++) {
        descriptions[channel].mChannelLabel = labels[channel];
    }
    *reply->size = size;
    return noErr;
}

static OSStatus DeviceProperty(int index, const AudioObjectPropertyAddress *address, UInt32 qualifierSize,
                               const void *qualifier, Reply *reply) {
    const DeviceInfo *device = &kDevices[index];
    AudioObjectPropertyScope ownScope = device->isInput ? kAudioObjectPropertyScopeInput
                                                        : kAudioObjectPropertyScopeOutput;
    Boolean scopeHasStream = address->mScope == kAudioObjectPropertyScopeGlobal || address->mScope == ownScope;
    Boolean directional = address->mScope == kAudioObjectPropertyScopeInput
        || address->mScope == kAudioObjectPropertyScopeOutput;

    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass:
        return ReplyClass(reply, kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        return ReplyClass(reply, kAudioDeviceClassID);
    case kAudioObjectPropertyOwner:
        return ReplyObject(reply, kObjectPlugIn);
    case kAudioObjectPropertyName:
        return ReplyString(reply, DeviceName(index));
    case kAudioObjectPropertyManufacturer:
        return ReplyString(reply, kManufacturer);
    case kAudioObjectPropertyOwnedObjects: {
        Boolean include = scopeHasStream && QualifierAsksForStreams(qualifierSize, qualifier);
        return ReplyList(reply, &device->stream, sizeof(AudioObjectID), include ? 1 : 0);
    }
    case kAudioDevicePropertyStreams:
        return ReplyList(reply, &device->stream, sizeof(AudioObjectID), scopeHasStream ? 1 : 0);
    case kAudioObjectPropertyControlList:
        return ReplyList(reply, NULL, sizeof(AudioObjectID), 0);
    case kAudioDevicePropertyDeviceUID:
        return ReplyString(reply, DeviceUID(index));
    case kAudioDevicePropertyModelUID:
        return ReplyString(reply, kModelUID);
    case kAudioDevicePropertyTransportType:
        return ReplyUInt32(reply, kAudioDeviceTransportTypeVirtual);
    case kAudioDevicePropertyRelatedDevices:
        return ReplyList(reply, &device->object, sizeof(AudioObjectID), 1);
    case kAudioDevicePropertyClockDomain:
        return ReplyUInt32(reply, kClockDomain);
    case kAudioDevicePropertyDeviceIsAlive:
        return ReplyUInt32(reply, 1);
    case kAudioDevicePropertyDeviceIsRunning: {
        pthread_mutex_lock(&gMutex);
        UInt32 running = gIOClients[index] > 0 ? 1 : 0;
        pthread_mutex_unlock(&gMutex);
        return ReplyUInt32(reply, running);
    }
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        return ReplyUInt32(reply, (device->canBeDefault && scopeHasStream) ? 1 : 0);
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        return ReplyUInt32(reply, 0);
    case kAudioDevicePropertyLatency:
        if (!directional) return kAudioHardwareUnknownPropertyError;
        return ReplyUInt32(reply, kLatencyFrames);
    case kAudioDevicePropertySafetyOffset:
        if (!directional) return kAudioHardwareUnknownPropertyError;
        return ReplyUInt32(reply, kSafetyOffsetFrames);
    case kAudioDevicePropertyNominalSampleRate:
        return ReplyFloat64(reply, CurrentSampleRate());
    case kAudioDevicePropertyAvailableNominalSampleRates: {
        AudioValueRange ranges[kSampleRateCount];
        for (UInt32 rate = 0; rate < kSampleRateCount; rate++) {
            ranges[rate].mMinimum = kSampleRates[rate];
            ranges[rate].mMaximum = kSampleRates[rate];
        }
        return ReplyList(reply, ranges, sizeof(AudioValueRange), kSampleRateCount);
    }
    case kAudioDevicePropertyIsHidden:
        return ReplyUInt32(reply, device->isHidden);
    case kAudioDevicePropertyPreferredChannelsForStereo: {
        if (!directional) return kAudioHardwareUnknownPropertyError;
        UInt32 channels[2] = { 1, 2 };
        return ReplyBytes(reply, channels, sizeof(channels));
    }
    case kAudioDevicePropertyPreferredChannelLayout:
        if (!directional) return kAudioHardwareUnknownPropertyError;
        return ReplyChannelLayout(reply);
    case kAudioDevicePropertyZeroTimeStampPeriod:
        return ReplyUInt32(reply, kZeroTimeStampPeriod);
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus StreamProperty(int index, const AudioObjectPropertyAddress *address, Reply *reply) {
    const DeviceInfo *device = &kDevices[index];
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass:
        return ReplyClass(reply, kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        return ReplyClass(reply, kAudioStreamClassID);
    case kAudioObjectPropertyOwner:
        return ReplyObject(reply, device->object);
    case kAudioObjectPropertyOwnedObjects:
        return ReplyList(reply, NULL, sizeof(AudioObjectID), 0);
    case kAudioStreamPropertyIsActive: {
        pthread_mutex_lock(&gMutex);
        UInt32 active = gStreamIsActive[index];
        pthread_mutex_unlock(&gMutex);
        return ReplyUInt32(reply, active);
    }
    case kAudioStreamPropertyDirection:
        return ReplyUInt32(reply, device->isInput ? 1 : 0);
    case kAudioStreamPropertyTerminalType:
        return ReplyUInt32(reply, device->isInput ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine);
    case kAudioStreamPropertyStartingChannel:
        return ReplyUInt32(reply, 1);
    case kAudioStreamPropertyLatency:
        return ReplyUInt32(reply, kLatencyFrames);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat: {
        AudioStreamBasicDescription format = FormatForRate(CurrentSampleRate());
        return ReplyBytes(reply, &format, sizeof(format));
    }
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats: {
        AudioStreamRangedDescription formats[kSampleRateCount];
        for (UInt32 rate = 0; rate < kSampleRateCount; rate++) {
            formats[rate].mFormat = FormatForRate(kSampleRates[rate]);
            formats[rate].mSampleRateRange.mMinimum = kSampleRates[rate];
            formats[rate].mSampleRateRange.mMaximum = kSampleRates[rate];
        }
        return ReplyList(reply, formats, sizeof(AudioStreamRangedDescription), kSampleRateCount);
    }
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus ObjectProperty(AudioObjectID object, const AudioObjectPropertyAddress *address,
                               UInt32 qualifierSize, const void *qualifier, Reply *reply) {
    if (address == NULL) return kAudioHardwareIllegalOperationError;
    if (object == kObjectPlugIn) return PlugInProperty(address, qualifierSize, qualifier, reply);
    int index = DeviceIndexForObject(object);
    if (index >= 0) return DeviceProperty(index, address, qualifierSize, qualifier, reply);
    index = DeviceIndexForStream(object);
    if (index >= 0) return StreamProperty(index, address, reply);
    return kAudioHardwareBadObjectError;
}

static OSStatus PropertyExists(AudioObjectID object, const AudioObjectPropertyAddress *address) {
    UInt32 size = 0;
    Reply reply = { 0, &size, NULL };
    return ObjectProperty(object, address, 0, NULL, &reply);
}

static Boolean IsSettable(AudioObjectID object, AudioObjectPropertySelector selector) {
    if (DeviceIndexForObject(object) >= 0) return selector == kAudioDevicePropertyNominalSampleRate;
    if (DeviceIndexForStream(object) >= 0) {
        return selector == kAudioStreamPropertyVirtualFormat || selector == kAudioStreamPropertyPhysicalFormat
            || selector == kAudioStreamPropertyIsActive;
    }
    return false;
}

#pragma mark - Property operations

static Boolean WT_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                              const AudioObjectPropertyAddress *inAddress) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL) return false;
    return PropertyExists(inObjectID, inAddress) == noErr;
}

static OSStatus WT_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                      pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                      Boolean *outIsSettable) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || outIsSettable == NULL) return kAudioHardwareIllegalOperationError;
    OSStatus status = PropertyExists(inObjectID, inAddress);
    if (status != noErr) return status;
    *outIsSettable = IsSettable(inObjectID, inAddress->mSelector);
    return noErr;
}

static OSStatus WT_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                       pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                       UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (outDataSize == NULL) return kAudioHardwareIllegalOperationError;
    Reply reply = { 0, outDataSize, NULL };
    return ObjectProperty(inObjectID, inAddress, inQualifierDataSize, inQualifierData, &reply);
}

static OSStatus WT_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                   pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                   UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize,
                                   UInt32 *outDataSize, void *outData) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (outDataSize == NULL || outData == NULL) return kAudioHardwareIllegalOperationError;
    Reply reply = { inDataSize, outDataSize, outData };
    return ObjectProperty(inObjectID, inAddress, inQualifierDataSize, inQualifierData, &reply);
}

static void RequestRateChangeOnQueue(void *context) {
    UInt64 rate = (UInt64)(uintptr_t)context;
    pthread_mutex_lock(&gMutex);
    AudioServerPlugInHostRef host = gHost;
    pthread_mutex_unlock(&gMutex);
    if (host == NULL || host->RequestDeviceConfigurationChange == NULL) return;
    host->RequestDeviceConfigurationChange(host, kObjectMicrophone, rate, NULL);
    host->RequestDeviceConfigurationChange(host, kObjectFeed, rate, NULL);
}

/* Both devices always run at one rate, so a rate set on either of them is
   requested for both. The request leaves the Host's SetPropertyData call
   first, as the Host performs configuration changes on its own schedule. */
static OSStatus RequestSampleRate(Float64 rate) {
    pthread_mutex_lock(&gMutex);
    Boolean changes = gSampleRate != rate;
    Boolean hasHost = gHost != NULL;
    pthread_mutex_unlock(&gMutex);
    if (!changes) return noErr;
    if (!hasHost) return kAudioHardwareNotRunningError;
    dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), (void *)(uintptr_t)(UInt64)rate,
                     RequestRateChangeOnQueue);
    return noErr;
}

static OSStatus WT_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID,
                                   pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress,
                                   UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize,
                                   const void *inData) {
    (void)inClientProcessID;
    (void)inQualifierDataSize;
    (void)inQualifierData;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    if (inAddress == NULL || inData == NULL) return kAudioHardwareIllegalOperationError;
    OSStatus status = PropertyExists(inObjectID, inAddress);
    if (status != noErr) return status;
    if (!IsSettable(inObjectID, inAddress->mSelector)) return kAudioHardwareUnsupportedOperationError;

    if (DeviceIndexForObject(inObjectID) >= 0) {
        if (inDataSize != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        Float64 rate = *(const Float64 *)inData;
        if (!IsSupportedRate(rate)) return kAudioHardwareIllegalOperationError;
        return RequestSampleRate(rate);
    }
    if (inAddress->mSelector == kAudioStreamPropertyIsActive) {
        /* Neither IO nor the device's structure depends on it: store it and
           tell the Host. */
        if (inDataSize != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
        int index = DeviceIndexForStream(inObjectID);
        UInt32 active = *(const UInt32 *)inData != 0 ? 1 : 0;
        pthread_mutex_lock(&gMutex);
        Boolean changed = gStreamIsActive[index] != active;
        gStreamIsActive[index] = active;
        AudioServerPlugInHostRef host = gHost;
        pthread_mutex_unlock(&gMutex);
        if (changed && host != NULL && host->PropertiesChanged != NULL) {
            host->PropertiesChanged(host, inObjectID, 1, inAddress);
        }
        return noErr;
    }
    if (inDataSize != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
    const AudioStreamBasicDescription *format = (const AudioStreamBasicDescription *)inData;
    if (!FormatMatchesExceptRate(format) || !IsSupportedRate(format->mSampleRate)) {
        return kAudioDeviceUnsupportedFormatError;
    }
    return RequestSampleRate(format->mSampleRate);
}

#pragma mark - IO operations

static OSStatus WT_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    int index = DeviceIndexForObject(inDeviceObjectID);
    if (inDriver != gDriverRef || index < 0) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gMutex);
    if (gIOClients[index] == UINT32_MAX) {
        pthread_mutex_unlock(&gMutex);
        return kAudioHardwareIllegalOperationError;
    }
    /* The first IO on either device starts the shared timeline; a device that
       joins later runs on the timeline already in use. */
    if (gIOClients[kDeviceMicrophone] == 0 && gIOClients[kDeviceFeed] == 0) AnchorTimelineLocked();
    __atomic_store_n(&gIOClients[index], gIOClients[index] + 1, __ATOMIC_RELAXED);
    pthread_mutex_unlock(&gMutex);
    return noErr;
}

static OSStatus WT_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    int index = DeviceIndexForObject(inDeviceObjectID);
    if (inDriver != gDriverRef || index < 0) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gMutex);
    if (gIOClients[index] == 0) {
        pthread_mutex_unlock(&gMutex);
        return kAudioHardwareIllegalOperationError;
    }
    UInt32 remaining = gIOClients[index] - 1;
    __atomic_store_n(&gIOClients[index], remaining, __ATOMIC_RELAXED);
    /* When Whytap stops feeding, the Microphone goes silent at once: nothing
       written earlier, even ahead of the read position, is played. */
    if (index == kDeviceFeed && remaining == 0) ResetRing();
    pthread_mutex_unlock(&gMutex);
    return noErr;
}

/* Both devices answer from the same anchor and rate, so a sample time means
   the same moment on each. */
static OSStatus WT_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    UInt32 inClientID, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed) {
    (void)inClientID;
    if (inDriver != gDriverRef || DeviceIndexForObject(inDeviceObjectID) < 0) return kAudioHardwareBadObjectError;
    if (outSampleTime == NULL || outHostTime == NULL || outSeed == NULL) return kAudioHardwareIllegalOperationError;
    pthread_mutex_lock(&gMutex);
    UInt64 now = mach_absolute_time();
    Float64 ticksPerPeriod = gHostTicksPerFrame * (Float64)kZeroTimeStampPeriod;
    UInt64 elapsed = now > gAnchorHostTime ? now - gAnchorHostTime : 0;
    UInt64 periods = ticksPerPeriod > 0 ? (UInt64)((Float64)elapsed / ticksPerPeriod) : 0;
    *outSampleTime = (Float64)periods * (Float64)kZeroTimeStampPeriod;
    *outHostTime = gAnchorHostTime + (UInt64)((Float64)periods * ticksPerPeriod);
    *outSeed = gTimelineSeed;
    pthread_mutex_unlock(&gMutex);
    return noErr;
}

static OSStatus WT_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                     UInt32 inClientID, UInt32 inOperationID, Boolean *outWillDo,
                                     Boolean *outWillDoInPlace) {
    (void)inClientID;
    int index = DeviceIndexForObject(inDeviceObjectID);
    if (inDriver != gDriverRef || index < 0) return kAudioHardwareBadObjectError;
    if (outWillDo == NULL || outWillDoInPlace == NULL) return kAudioHardwareIllegalOperationError;
    *outWillDo = (index == kDeviceMicrophone && inOperationID == kAudioServerPlugInIOOperationReadInput)
        || (index == kDeviceFeed && inOperationID == kAudioServerPlugInIOOperationWriteMix);
    *outWillDoInPlace = true;
    return noErr;
}

static OSStatus WT_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                    const AudioServerPlugInIOCycleInfo *inIOCycleInfo) {
    (void)inClientID;
    (void)inOperationID;
    (void)inIOBufferFrameSize;
    (void)inIOCycleInfo;
    if (inDriver != gDriverRef || DeviceIndexForObject(inDeviceObjectID) < 0) return kAudioHardwareBadObjectError;
    return noErr;
}

/* Realtime: no locks, no allocation, no system calls. */
static OSStatus WT_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                 AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID,
                                 UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo,
                                 void *ioMainBuffer, void *ioSecondaryBuffer) {
    (void)inClientID;
    (void)ioSecondaryBuffer;
    int index = DeviceIndexForObject(inDeviceObjectID);
    if (inDriver != gDriverRef || index < 0) return kAudioHardwareBadObjectError;
    if (inStreamObjectID != kDevices[index].stream) return kAudioHardwareBadStreamError;
    if (ioMainBuffer == NULL || inIOCycleInfo == NULL) return noErr;

    if (index == kDeviceMicrophone && inOperationID == kAudioServerPlugInIOOperationReadInput) {
        RingRead(SampleTimeOf(&inIOCycleInfo->mInputTime), inIOBufferFrameSize, (Float32 *)ioMainBuffer);
    } else if (index == kDeviceFeed && inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        if (IOClientCount(kDeviceFeed) > 0) {
            RingWrite(SampleTimeOf(&inIOCycleInfo->mOutputTime), inIOBufferFrameSize, (const Float32 *)ioMainBuffer);
        }
    }
    return noErr;
}

static OSStatus WT_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                  UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                  const AudioServerPlugInIOCycleInfo *inIOCycleInfo) {
    (void)inClientID;
    (void)inOperationID;
    (void)inIOBufferFrameSize;
    (void)inIOCycleInfo;
    if (inDriver != gDriverRef || DeviceIndexForObject(inDeviceObjectID) < 0) return kAudioHardwareBadObjectError;
    return noErr;
}
