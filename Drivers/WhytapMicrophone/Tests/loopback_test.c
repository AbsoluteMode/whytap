/*
 * loopback_test.c: checks a built WhytapMicrophone.driver without installing
 * it. Built and run by `scripts/build-hal-driver.sh --test`:
 *
 *   loopback_test <path to WhytapMicrophone.driver>
 *
 * It loads the bundle into this process (dlopen and CFPlugIn, the way the
 * Host does), initializes the driver with a fake AudioServerPlugInHostInterface
 * and drives it through the AudioServerPlugInDriverInterface only: devices,
 * names, UIDs, visibility, directions, formats and rates, the shared sample
 * rate, the shared clock, and the loopback (what the Feed's WriteMix writes is
 * what the Microphone's ReadInput reads at the same sample time; with the Feed
 * stopped the Microphone reads zeros). No coreaudiod, no real device, no
 * administrator rights.
 *
 * WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md
 */

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define kMicrophoneUID "com.rootwise.sidekey.microphone.input"
#define kFeedUID "com.rootwise.sidekey.microphone.feed"
#define kBundleIdentifier "com.rootwise.sidekey.microphone"
#define kFactoryName "WhytapMicrophone_Create"
#define kRingFrames 65536
#define kFrames 512
#define kChannels 2

static int gChecks = 0;
static int gFailures = 0;

#define CHECK(condition, ...)                                   \
    do {                                                        \
        gChecks++;                                              \
        if (!(condition)) {                                     \
            gFailures++;                                        \
            fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); \
            fprintf(stderr, __VA_ARGS__);                       \
            fprintf(stderr, "\n");                              \
        }                                                       \
    } while (0)

#define REQUIRE(condition, ...)                                 \
    do {                                                        \
        CHECK(condition, __VA_ARGS__);                          \
        if (!(condition)) {                                     \
            fprintf(stderr, "cannot continue\n");               \
            exit(1);                                            \
        }                                                       \
    } while (0)

#pragma mark - Fake host

typedef struct {
    AudioObjectID device;
    UInt64 action;
} ConfigurationRequest;

static pthread_mutex_t gHostMutex = PTHREAD_MUTEX_INITIALIZER;
static ConfigurationRequest gRequests[16];
static int gRequestCount = 0;
static int gPropertiesChanged = 0;

static OSStatus FakePropertiesChanged(AudioServerPlugInHostRef host, AudioObjectID object, UInt32 count,
                                      const AudioObjectPropertyAddress *addresses) {
    (void)host; (void)object; (void)addresses;
    pthread_mutex_lock(&gHostMutex);
    gPropertiesChanged += (int)count;
    pthread_mutex_unlock(&gHostMutex);
    return noErr;
}

static OSStatus FakeCopyFromStorage(AudioServerPlugInHostRef host, CFStringRef key, CFPropertyListRef *outData) {
    (void)host; (void)key;
    *outData = NULL;
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus FakeWriteToStorage(AudioServerPlugInHostRef host, CFStringRef key, CFPropertyListRef data) {
    (void)host; (void)key; (void)data;
    return noErr;
}

static OSStatus FakeDeleteFromStorage(AudioServerPlugInHostRef host, CFStringRef key) {
    (void)host; (void)key;
    return noErr;
}

static OSStatus FakeRequestDeviceConfigurationChange(AudioServerPlugInHostRef host, AudioObjectID device,
                                                     UInt64 action, void *info) {
    (void)host; (void)info;
    pthread_mutex_lock(&gHostMutex);
    if (gRequestCount < 16) {
        gRequests[gRequestCount].device = device;
        gRequests[gRequestCount].action = action;
        gRequestCount++;
    }
    pthread_mutex_unlock(&gHostMutex);
    return noErr;
}

static AudioServerPlugInHostInterface gFakeHost = {
    FakePropertiesChanged,
    FakeCopyFromStorage,
    FakeWriteToStorage,
    FakeDeleteFromStorage,
    FakeRequestDeviceConfigurationChange
};

#pragma mark - Property helpers

static AudioServerPlugInDriverRef gDriver = NULL;

static AudioObjectPropertyAddress Address(AudioObjectPropertySelector selector, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress address = { selector, scope, kAudioObjectPropertyElementMain };
    return address;
}

static OSStatus GetData(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope,
                        UInt32 qualifierSize, const void *qualifier, UInt32 capacity, void *data, UInt32 *size) {
    AudioObjectPropertyAddress address = Address(selector, scope);
    return (*gDriver)->GetPropertyData(gDriver, object, getpid(), &address, qualifierSize, qualifier, capacity, size,
                                       data);
}

static UInt32 GetUInt32(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope) {
    UInt32 value = 0xDEADBEEF, size = 0;
    OSStatus status = GetData(object, selector, scope, 0, NULL, sizeof(value), &value, &size);
    CHECK(status == noErr && size == sizeof(value), "UInt32 property '%.4s' on %u: status %d size %u",
          (const char *)&selector, object, (int)status, size);
    return value;
}

static Float64 GetFloat64(AudioObjectID object, AudioObjectPropertySelector selector) {
    Float64 value = -1;
    UInt32 size = 0;
    OSStatus status = GetData(object, selector, kAudioObjectPropertyScopeGlobal, 0, NULL, sizeof(value), &value, &size);
    CHECK(status == noErr && size == sizeof(value), "Float64 property on %u: status %d", object, (int)status);
    return value;
}

static Boolean StringEquals(AudioObjectID object, AudioObjectPropertySelector selector, const char *expected) {
    CFStringRef value = NULL;
    UInt32 size = 0;
    OSStatus status = GetData(object, selector, kAudioObjectPropertyScopeGlobal, 0, NULL, sizeof(value), &value, &size);
    if (status != noErr || value == NULL) return false;
    char buffer[256] = { 0 };
    Boolean converted = CFStringGetCString(value, buffer, sizeof(buffer), kCFStringEncodingUTF8);
    CFRelease(value);
    return converted && strcmp(buffer, expected) == 0;
}

/* Number of AudioObjectIDs in a list property; the first ones land in out. */
static UInt32 GetObjectList(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope,
                            AudioObjectID *out, UInt32 capacity) {
    AudioObjectPropertyAddress address = Address(selector, scope);
    UInt32 size = 0;
    OSStatus status = (*gDriver)->GetPropertyDataSize(gDriver, object, getpid(), &address, 0, NULL, &size);
    CHECK(status == noErr, "list size '%.4s' on %u: status %d", (const char *)&selector, object, (int)status);
    if (status != noErr || size == 0) return 0;
    UInt32 count = size / sizeof(AudioObjectID);
    AudioObjectID *items = calloc(count, sizeof(AudioObjectID));
    UInt32 written = 0;
    status = GetData(object, selector, scope, 0, NULL, count * (UInt32)sizeof(AudioObjectID), items, &written);
    CHECK(status == noErr && written == size, "list data '%.4s' on %u", (const char *)&selector, object);
    for (UInt32 index = 0; index < count && index < capacity; index++) out[index] = items[index];
    free(items);
    return count;
}

static AudioObjectID TranslateUID(const char *uid) {
    CFStringRef string = CFStringCreateWithCString(NULL, uid, kCFStringEncodingUTF8);
    AudioObjectID device = 0xFFFF;
    UInt32 size = 0;
    OSStatus status = GetData(kAudioObjectPlugInObject, kAudioPlugInPropertyTranslateUIDToDevice,
                              kAudioObjectPropertyScopeGlobal, sizeof(string), &string, sizeof(device), &device, &size);
    CFRelease(string);
    CHECK(status == noErr, "TranslateUIDToDevice(%s): status %d", uid, (int)status);
    return device;
}

static Boolean HasProperty(AudioObjectID object, AudioObjectPropertySelector selector,
                           AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress address = Address(selector, scope);
    return (*gDriver)->HasProperty(gDriver, object, getpid(), &address);
}

static OSStatus SetFloat64(AudioObjectID object, AudioObjectPropertySelector selector, Float64 value) {
    AudioObjectPropertyAddress address = Address(selector, kAudioObjectPropertyScopeGlobal);
    return (*gDriver)->SetPropertyData(gDriver, object, getpid(), &address, 0, NULL, sizeof(value), &value);
}

static AudioStreamBasicDescription GetFormat(AudioObjectID stream, AudioObjectPropertySelector selector) {
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    UInt32 size = 0;
    OSStatus status = GetData(stream, selector, kAudioObjectPropertyScopeGlobal, 0, NULL, sizeof(format), &format, &size);
    CHECK(status == noErr && size == sizeof(format), "format of stream %u: status %d", stream, (int)status);
    return format;
}

/* Waits for the driver's asynchronous rate request for both devices, then
   performs it as the Host would. */
static void PerformRequestedRate(AudioObjectID microphone, AudioObjectID feed, Float64 rate) {
    int count = 0;
    for (int attempt = 0; attempt < 200; attempt++) {
        pthread_mutex_lock(&gHostMutex);
        count = gRequestCount;
        pthread_mutex_unlock(&gHostMutex);
        if (count >= 2) break;
        usleep(10000);
    }
    REQUIRE(count == 2, "expected 2 configuration requests for %.0f Hz, got %d", rate, count);
    Boolean sawMicrophone = false, sawFeed = false;
    for (int index = 0; index < count; index++) {
        CHECK(gRequests[index].action == (UInt64)rate, "request carries %llu, expected %.0f",
              gRequests[index].action, rate);
        sawMicrophone |= gRequests[index].device == microphone;
        sawFeed |= gRequests[index].device == feed;
        OSStatus status = (*gDriver)->PerformDeviceConfigurationChange(gDriver, gRequests[index].device,
                                                                       gRequests[index].action, NULL);
        CHECK(status == noErr, "PerformDeviceConfigurationChange: %d", (int)status);
    }
    CHECK(sawMicrophone && sawFeed, "the rate change must be requested for both devices");
    gRequestCount = 0;
}

#pragma mark - IO helpers

static AudioServerPlugInIOCycleInfo CycleAt(Float64 sampleTime) {
    AudioServerPlugInIOCycleInfo cycle;
    memset(&cycle, 0, sizeof(cycle));
    cycle.mIOCycleCounter = 1;
    cycle.mNominalIOBufferFrameSize = kFrames;
    cycle.mInputTime.mSampleTime = sampleTime;
    cycle.mInputTime.mFlags = kAudioTimeStampSampleTimeValid;
    cycle.mOutputTime.mSampleTime = sampleTime;
    cycle.mOutputTime.mFlags = kAudioTimeStampSampleTimeValid;
    return cycle;
}

static OSStatus WriteFeed(AudioObjectID feed, AudioObjectID stream, Float64 sampleTime, Float32 *frames) {
    AudioServerPlugInIOCycleInfo cycle = CycleAt(sampleTime);
    return (*gDriver)->DoIOOperation(gDriver, feed, stream, 0, kAudioServerPlugInIOOperationWriteMix, kFrames,
                                     &cycle, frames, NULL);
}

static OSStatus ReadMicrophone(AudioObjectID microphone, AudioObjectID stream, Float64 sampleTime, Float32 *frames) {
    for (int index = 0; index < kFrames * kChannels; index++) frames[index] = 12345.0f; /* must be overwritten */
    AudioServerPlugInIOCycleInfo cycle = CycleAt(sampleTime);
    return (*gDriver)->DoIOOperation(gDriver, microphone, stream, 0, kAudioServerPlugInIOOperationReadInput, kFrames,
                                     &cycle, frames, NULL);
}

static void FillSignal(Float32 *frames, int seed) {
    for (int frame = 0; frame < kFrames; frame++) {
        frames[frame * kChannels] = 0.5f * sinf((Float32)(frame + seed) * 0.05f);
        frames[frame * kChannels + 1] = -0.25f * cosf((Float32)(frame + seed) * 0.031f) + 0.001f * (Float32)seed;
    }
}

static Boolean AllZero(const Float32 *frames, int fromFrame, int toFrame) {
    for (int index = fromFrame * kChannels; index < toFrame * kChannels; index++) {
        if (frames[index] != 0.0f) return false;
    }
    return true;
}

static Boolean SameFrames(const Float32 *a, const Float32 *b, int frameCount) {
    return memcmp(a, b, (size_t)frameCount * kChannels * sizeof(Float32)) == 0;
}

static void ZeroTimeStamp(AudioObjectID device, Float64 *sampleTime, UInt64 *hostTime, UInt64 *seed) {
    OSStatus status = (*gDriver)->GetZeroTimeStamp(gDriver, device, 0, sampleTime, hostTime, seed);
    CHECK(status == noErr, "GetZeroTimeStamp(%u): %d", device, (int)status);
}

#pragma mark - Bundle checks

static CFStringRef DictionaryString(CFDictionaryRef dictionary, const char *key) {
    CFStringRef cfKey = CFStringCreateWithCString(NULL, key, kCFStringEncodingUTF8);
    CFTypeRef value = CFDictionaryGetValue(dictionary, cfKey);
    CFRelease(cfKey);
    return (value != NULL && CFGetTypeID(value) == CFStringGetTypeID()) ? (CFStringRef)value : NULL;
}

static Boolean CFStringIs(CFStringRef value, const char *expected) {
    if (value == NULL) return false;
    char buffer[256] = { 0 };
    return CFStringGetCString(value, buffer, sizeof(buffer), kCFStringEncodingUTF8) && strcmp(buffer, expected) == 0;
}

static void CheckBundle(const char *bundlePath) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)bundlePath, (CFIndex)strlen(bundlePath),
                                                           true);
    CFBundleRef bundle = CFBundleCreate(NULL, url);
    REQUIRE(bundle != NULL, "not a bundle: %s", bundlePath);
    CFDictionaryRef info = CFBundleGetInfoDictionary(bundle);
    REQUIRE(info != NULL, "bundle has no Info.plist");
    CHECK(CFStringIs(DictionaryString(info, "CFBundleIdentifier"), kBundleIdentifier), "CFBundleIdentifier");
    CFStringRef version = DictionaryString(info, "CFBundleVersion");
    CHECK(version != NULL && CFStringGetIntValue(version) >= 1, "CFBundleVersion must be an integer >= 1");
    CHECK(CFStringIs(DictionaryString(info, "CFBundlePackageType"), "BNDL"), "CFBundlePackageType");

    /* The registration the Host reads: a factory for the AudioServerPlugIn
       type that names the exported function. */
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInType(kAudioServerPlugInTypeUUID);
    CFPlugInRef plugIn = CFBundleGetPlugIn(bundle);
    CHECK(plugIn != NULL, "the bundle is not registered as a CFPlugIn");
    CFArrayRef ownFactories = plugIn ? CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, plugIn)
                                     : NULL;
    CHECK(ownFactories != NULL && CFArrayGetCount(ownFactories) == 1,
          "Info.plist must register exactly one AudioServerPlugIn factory");
    if (ownFactories != NULL && CFArrayGetCount(ownFactories) == 1) {
        CFUUIDRef factory = (CFUUIDRef)CFArrayGetValueAtIndex(ownFactories, 0);
        void *instance = CFPlugInInstanceCreate(NULL, factory, kAudioServerPlugInTypeUUID);
        CHECK(instance != NULL, "CFPlugInInstanceCreate returned NULL");
    }
    if (ownFactories) CFRelease(ownFactories);
    if (factories) CFRelease(factories);
    CFRelease(url);
    /* The bundle stays loaded for the rest of the run. */
}

#pragma mark - Main

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s <WhytapMicrophone.driver>\n", argv[0]);
        return 2;
    }
    const char *bundlePath = argv[1];
    char executable[4096];
    snprintf(executable, sizeof(executable), "%s/Contents/MacOS/WhytapMicrophone", bundlePath);

    void *image = dlopen(executable, RTLD_NOW | RTLD_LOCAL);
    REQUIRE(image != NULL, "dlopen: %s", dlerror());
    typedef void *(*Factory)(CFAllocatorRef, CFUUIDRef);
    Factory create = (Factory)dlsym(image, kFactoryName);
    REQUIRE(create != NULL, "factory %s is not exported", kFactoryName);
    CHECK(dlsym(image, "WT_Initialize") == NULL, "only the factory may be exported");

    CHECK(create(NULL, kAudioServerPlugInDriverInterfaceUUID) == NULL, "factory must refuse other types");
    void *created = create(NULL, kAudioServerPlugInTypeUUID);
    REQUIRE(created != NULL, "factory returned NULL for the AudioServerPlugIn type");

    /* The Host asks for the driver interface through IUnknown. */
    AudioServerPlugInDriverRef unknown = (AudioServerPlugInDriverRef)created;
    void *interface = NULL;
    HRESULT result = (*unknown)->QueryInterface(unknown, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID),
                                                &interface);
    REQUIRE(result == S_OK && interface != NULL, "QueryInterface(driver interface): %d", (int)result);
    gDriver = (AudioServerPlugInDriverRef)interface;
    void *other = (void *)1;
    CFUUIDRef otherUUID = CFUUIDCreate(NULL);
    result = (*gDriver)->QueryInterface(gDriver, CFUUIDGetUUIDBytes(otherUUID), &other);
    CFRelease(otherUUID);
    CHECK(result == E_NOINTERFACE && other == NULL, "QueryInterface(unknown UUID) must fail");

    CheckBundle(bundlePath);

    REQUIRE((*gDriver)->Initialize(gDriver, &gFakeHost) == noErr, "Initialize");

    /* Plug-in object */
    CHECK(GetUInt32(kAudioObjectPlugInObject, kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal)
              == kAudioPlugInClassID, "plug-in class");
    CHECK(StringEquals(kAudioObjectPlugInObject, kAudioObjectPropertyManufacturer, "Whytap"), "plug-in manufacturer");
    AudioObjectID devices[4] = { 0 };
    UInt32 deviceCount = GetObjectList(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList,
                                       kAudioObjectPropertyScopeGlobal, devices, 4);
    REQUIRE(deviceCount == 2, "device list has %u devices, expected 2", deviceCount);

    AudioObjectID microphone = TranslateUID(kMicrophoneUID);
    AudioObjectID feed = TranslateUID(kFeedUID);
    CHECK(TranslateUID("com.example.unknown") == kAudioObjectUnknown, "an unknown UID must translate to Unknown");
    REQUIRE(microphone != kAudioObjectUnknown && feed != kAudioObjectUnknown && microphone != feed,
            "both UIDs must translate to distinct devices");
    CHECK((devices[0] == microphone && devices[1] == feed) || (devices[0] == feed && devices[1] == microphone),
          "the device list holds exactly the two devices");

    /* Devices */
    CHECK(GetUInt32(microphone, kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal) == kAudioDeviceClassID,
          "Microphone class");
    CHECK(StringEquals(microphone, kAudioObjectPropertyName, "Whytap Microphone"), "Microphone name");
    CHECK(StringEquals(feed, kAudioObjectPropertyName, "Whytap Microphone Feed"), "Feed name");
    CHECK(StringEquals(microphone, kAudioDevicePropertyDeviceUID, kMicrophoneUID), "Microphone UID");
    CHECK(StringEquals(feed, kAudioDevicePropertyDeviceUID, kFeedUID), "Feed UID");
    CHECK(StringEquals(microphone, kAudioObjectPropertyManufacturer, "Whytap"), "Microphone manufacturer");
    CHECK(StringEquals(feed, kAudioObjectPropertyManufacturer, "Whytap"), "Feed manufacturer");
    CHECK(GetUInt32(microphone, kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal) == 0,
          "the Microphone is visible");
    CHECK(GetUInt32(feed, kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal) == 1, "the Feed is hidden");
    CHECK(GetUInt32(microphone, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
              == kAudioDeviceTransportTypeVirtual, "Microphone transport type is virtual");
    CHECK(GetUInt32(feed, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
              == kAudioDeviceTransportTypeVirtual, "Feed transport type is virtual");
    UInt32 microphoneDomain = GetUInt32(microphone, kAudioDevicePropertyClockDomain, kAudioObjectPropertyScopeGlobal);
    CHECK(microphoneDomain != 0
              && microphoneDomain == GetUInt32(feed, kAudioDevicePropertyClockDomain, kAudioObjectPropertyScopeGlobal),
          "both devices share one nonzero clock domain");
    CHECK(GetUInt32(microphone, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput) == 1,
          "the Microphone can be the default input");
    CHECK(GetUInt32(feed, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) == 0,
          "the Feed can never be the default output");
    CHECK(GetUInt32(feed, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeOutput) == 0,
          "the Feed can never be the system output");
    CHECK(GetUInt32(microphone, kAudioDevicePropertyZeroTimeStampPeriod, kAudioObjectPropertyScopeGlobal) >= 10923,
          "zero time stamp period must be at least 10923 frames");
    CHECK(GetUInt32(microphone, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeInput) <= 256,
          "Microphone safety offset is small");
    CHECK(GetUInt32(feed, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput) <= 256,
          "Feed safety offset is small");
    CHECK(GetUInt32(microphone, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal) == 1, "alive");
    CHECK(!HasProperty(microphone, 'zzzz', kAudioObjectPropertyScopeGlobal), "unknown selectors are absent");
    CHECK(!HasProperty(99, kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal), "unknown objects are absent");

    /* Streams and directions */
    AudioObjectID streams[4] = { 0 };
    CHECK(GetObjectList(microphone, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, streams, 4) == 0,
          "the Microphone has no output stream");
    REQUIRE(GetObjectList(microphone, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, streams, 4) == 1,
            "the Microphone has one input stream");
    AudioObjectID microphoneStream = streams[0];
    CHECK(GetObjectList(feed, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, streams, 4) == 0,
          "the Feed has no input stream");
    REQUIRE(GetObjectList(feed, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, streams, 4) == 1,
            "the Feed has one output stream");
    AudioObjectID feedStream = streams[0];
    CHECK(GetUInt32(microphoneStream, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == 1,
          "Microphone stream direction is input");
    CHECK(GetUInt32(feedStream, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == 0,
          "Feed stream direction is output");
    CHECK(GetUInt32(microphoneStream, kAudioObjectPropertyOwner, kAudioObjectPropertyScopeGlobal) == microphone,
          "Microphone stream owner");
    CHECK(GetUInt32(feedStream, kAudioStreamPropertyStartingChannel, kAudioObjectPropertyScopeGlobal) == 1,
          "starting channel");
    CHECK(GetUInt32(microphoneStream, kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal) == 1,
          "streams start active");
    AudioObjectPropertyAddress activeAddress = Address(kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal);
    UInt32 inactive = 0, active = 1;
    CHECK((*gDriver)->SetPropertyData(gDriver, microphoneStream, getpid(), &activeAddress, 0, NULL, sizeof(inactive),
                                      &inactive) == noErr && gPropertiesChanged == 1,
          "the Host may deactivate a stream and is told about it");
    CHECK(GetUInt32(microphoneStream, kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal) == 0,
          "stream deactivated");
    (*gDriver)->SetPropertyData(gDriver, microphoneStream, getpid(), &activeAddress, 0, NULL, sizeof(active), &active);
    CHECK(GetUInt32(microphoneStream, kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal) == 1
              && gPropertiesChanged == 2, "stream active again");

    AudioObjectID pair[2] = { microphoneStream, feedStream };
    for (int index = 0; index < 2; index++) {
        AudioStreamBasicDescription format = GetFormat(pair[index], kAudioStreamPropertyVirtualFormat);
        CHECK(format.mFormatID == kAudioFormatLinearPCM && (format.mFormatFlags & kAudioFormatFlagIsFloat)
                  && (format.mFormatFlags & kAudioFormatFlagIsPacked)
                  && !(format.mFormatFlags & kAudioFormatFlagIsNonInterleaved),
              "interleaved packed float");
        CHECK(format.mChannelsPerFrame == 2 && format.mBitsPerChannel == 32 && format.mBytesPerFrame == 8,
              "2 channels of Float32 (got %u ch, %u bits)", format.mChannelsPerFrame, format.mBitsPerChannel);
        CHECK(format.mSampleRate == 48000.0, "default rate 48000 (got %.0f)", format.mSampleRate);
        AudioStreamRangedDescription ranged[4];
        UInt32 size = 0;
        OSStatus status = GetData(pair[index], kAudioStreamPropertyAvailableVirtualFormats,
                                  kAudioObjectPropertyScopeGlobal, 0, NULL, sizeof(ranged), ranged, &size);
        CHECK(status == noErr && size == 2 * sizeof(AudioStreamRangedDescription), "two available formats");
    }

    /* Sample rates: both devices, one rate */
    CHECK(GetFloat64(microphone, kAudioDevicePropertyNominalSampleRate) == 48000.0, "Microphone at 48000");
    CHECK(GetFloat64(feed, kAudioDevicePropertyNominalSampleRate) == 48000.0, "Feed at 48000");
    AudioValueRange rates[4];
    UInt32 ratesSize = 0;
    GetData(microphone, kAudioDevicePropertyAvailableNominalSampleRates, kAudioObjectPropertyScopeGlobal, 0, NULL,
            sizeof(rates), rates, &ratesSize);
    CHECK(ratesSize == 2 * sizeof(AudioValueRange)
              && ((rates[0].mMinimum == 44100.0 && rates[1].mMinimum == 48000.0)
                  || (rates[0].mMinimum == 48000.0 && rates[1].mMinimum == 44100.0)),
          "available rates are 44100 and 48000");
    AudioObjectPropertyAddress rateAddress = Address(kAudioDevicePropertyNominalSampleRate,
                                                     kAudioObjectPropertyScopeGlobal);
    Boolean settable = false;
    CHECK((*gDriver)->IsPropertySettable(gDriver, feed, getpid(), &rateAddress, &settable) == noErr && settable,
          "the rate is settable");
    AudioObjectPropertyAddress hiddenAddress = Address(kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal);
    CHECK((*gDriver)->IsPropertySettable(gDriver, feed, getpid(), &hiddenAddress, &settable) == noErr && !settable,
          "visibility is fixed");
    CHECK(SetFloat64(microphone, kAudioDevicePropertyNominalSampleRate, 22050.0) != noErr,
          "an unsupported rate is refused");
    CHECK(SetFloat64(microphone, kAudioDevicePropertyNominalSampleRate, 44100.0) == noErr, "set 44100");
    PerformRequestedRate(microphone, feed, 44100.0);
    CHECK(GetFloat64(microphone, kAudioDevicePropertyNominalSampleRate) == 44100.0, "Microphone moved to 44100");
    CHECK(GetFloat64(feed, kAudioDevicePropertyNominalSampleRate) == 44100.0, "Feed moved to 44100 with it");
    CHECK(GetFormat(microphoneStream, kAudioStreamPropertyPhysicalFormat).mSampleRate == 44100.0, "stream at 44100");
    AudioStreamBasicDescription back = GetFormat(feedStream, kAudioStreamPropertyVirtualFormat);
    back.mSampleRate = 48000.0;
    AudioObjectPropertyAddress formatAddress = Address(kAudioStreamPropertyVirtualFormat,
                                                       kAudioObjectPropertyScopeGlobal);
    CHECK((*gDriver)->SetPropertyData(gDriver, feedStream, getpid(), &formatAddress, 0, NULL, sizeof(back), &back)
              == noErr, "set 48000 through the Feed's stream format");
    PerformRequestedRate(microphone, feed, 48000.0);
    CHECK(GetFloat64(microphone, kAudioDevicePropertyNominalSampleRate) == 48000.0, "back at 48000");

    /* IO operations each device performs */
    Boolean willDo = false, inPlace = false;
    (*gDriver)->WillDoIOOperation(gDriver, microphone, 0, kAudioServerPlugInIOOperationReadInput, &willDo, &inPlace);
    CHECK(willDo, "the Microphone reads input");
    (*gDriver)->WillDoIOOperation(gDriver, microphone, 0, kAudioServerPlugInIOOperationWriteMix, &willDo, &inPlace);
    CHECK(!willDo, "the Microphone writes no output");
    (*gDriver)->WillDoIOOperation(gDriver, feed, 0, kAudioServerPlugInIOOperationWriteMix, &willDo, &inPlace);
    CHECK(willDo, "the Feed writes its mix");
    (*gDriver)->WillDoIOOperation(gDriver, feed, 0, kAudioServerPlugInIOOperationReadInput, &willDo, &inPlace);
    CHECK(!willDo, "the Feed reads no input");

    /* Shared clock */
    CHECK((*gDriver)->StartIO(gDriver, microphone, 1) == noErr, "StartIO Microphone");
    CHECK((*gDriver)->StartIO(gDriver, feed, 2) == noErr, "StartIO Feed");
    CHECK(GetUInt32(microphone, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 1,
          "Microphone running");
    CHECK(GetUInt32(feed, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 1, "Feed running");
    Float64 sampleA, sampleB, sampleC;
    UInt64 hostA, hostB, hostC, seedA, seedB, seedC;
    ZeroTimeStamp(microphone, &sampleA, &hostA, &seedA);
    ZeroTimeStamp(feed, &sampleB, &hostB, &seedB);
    ZeroTimeStamp(microphone, &sampleC, &hostC, &seedC);
    CHECK(seedA == seedB, "one timeline seed for both devices");
    CHECK((sampleA == sampleB && hostA == hostB) || (sampleC == sampleB && hostC == hostB),
          "both devices report the same zero time stamp");
    CHECK(fmod(sampleB, 16384.0) == 0.0, "zero time stamps fall on period boundaries");

    /* Loopback at the same sample times */
    Float32 written[kFrames * kChannels], read[kFrames * kChannels];
    const Float64 start = 1000.0;
    FillSignal(written, 1);
    CHECK(WriteFeed(feed, feedStream, start, written) == noErr, "WriteMix on the Feed");
    CHECK(ReadMicrophone(microphone, microphoneStream, start, read) == noErr, "ReadInput on the Microphone");
    CHECK(SameFrames(written, read, kFrames), "the Microphone reads exactly what the Feed wrote");
    ReadMicrophone(microphone, microphoneStream, start + kFrames, read);
    CHECK(AllZero(read, 0, kFrames), "sample times the Feed did not write read as silence");
    ReadMicrophone(microphone, microphoneStream, start - kFrames / 2, read);
    CHECK(AllZero(read, 0, kFrames / 2) && SameFrames(read + (kFrames / 2) * kChannels, written, kFrames / 2),
          "a read straddling the written range is silence then signal");
    ReadMicrophone(microphone, microphoneStream, start + kRingFrames, read);
    CHECK(AllZero(read, 0, kFrames), "one ring later the same slots read as silence, not stale audio");

    const Float64 wrapping = 3.0 * kRingFrames - 100.0;
    FillSignal(written, 7);
    WriteFeed(feed, feedStream, wrapping, written);
    ReadMicrophone(microphone, microphoneStream, wrapping, read);
    CHECK(SameFrames(written, read, kFrames), "loopback across the ring's end");
    AudioServerPlugInIOCycleInfo wrongCycle = CycleAt(wrapping);
    CHECK((*gDriver)->DoIOOperation(gDriver, microphone, feedStream, 0, kAudioServerPlugInIOOperationReadInput, kFrames,
                                    &wrongCycle, read, NULL) == kAudioHardwareBadStreamError,
          "a stream of the other device is refused");

    /* Feed stopped: silence */
    CHECK((*gDriver)->StopIO(gDriver, feed, 2) == noErr, "StopIO Feed");
    CHECK(GetUInt32(feed, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 0, "Feed stopped");
    ReadMicrophone(microphone, microphoneStream, wrapping, read);
    CHECK(AllZero(read, 0, kFrames), "after the Feed stops, audio it wrote is not played");
    FillSignal(written, 9);
    WriteFeed(feed, feedStream, 20000.0, written);
    ReadMicrophone(microphone, microphoneStream, 20000.0, read);
    CHECK(AllZero(read, 0, kFrames), "while the Feed is stopped the Microphone reads zeros");

    /* Feed restarted on the Microphone's running timeline */
    CHECK((*gDriver)->StartIO(gDriver, feed, 2) == noErr, "StartIO Feed again");
    ZeroTimeStamp(feed, &sampleB, &hostB, &seedB);
    CHECK(seedB == seedA, "a device joining a running timeline keeps it");
    FillSignal(written, 11);
    WriteFeed(feed, feedStream, 40000.0, written);
    ReadMicrophone(microphone, microphoneStream, 40000.0, read);
    CHECK(SameFrames(written, read, kFrames), "loopback works again after the Feed restarts");

    /* Everything stopped, then a new timeline */
    CHECK((*gDriver)->StopIO(gDriver, feed, 2) == noErr && (*gDriver)->StopIO(gDriver, microphone, 1) == noErr,
          "StopIO both");
    CHECK((*gDriver)->StopIO(gDriver, microphone, 1) != noErr, "StopIO without StartIO is refused");
    CHECK(GetUInt32(microphone, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 0,
          "Microphone stopped");
    CHECK((*gDriver)->StartIO(gDriver, microphone, 1) == noErr, "StartIO Microphone alone");
    ZeroTimeStamp(microphone, &sampleC, &hostC, &seedC);
    CHECK(seedC != seedA, "a new timeline after all IO stopped");
    ReadMicrophone(microphone, microphoneStream, 40000.0, read);
    CHECK(AllZero(read, 0, kFrames), "the Microphone alone reads silence");
    (*gDriver)->StopIO(gDriver, microphone, 1);

    AudioObjectID newDevice = 0;
    CFDictionaryRef description = CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                     &kCFTypeDictionaryValueCallBacks);
    AudioServerPlugInClientInfo client = { 0, getpid(), true, NULL };
    CHECK((*gDriver)->CreateDevice(gDriver, description, &client, &newDevice) == kAudioHardwareUnsupportedOperationError,
          "CreateDevice is unsupported");
    CFRelease(description);
    (*gDriver)->Release(gDriver);

    if (gFailures > 0) {
        fprintf(stderr, "loopback_test: %d of %d checks failed\n", gFailures, gChecks);
        return 1;
    }
#if defined(__arm64__)
    const char *arch = "arm64";
#elif defined(__x86_64__)
    const char *arch = "x86_64";
#else
    const char *arch = "unknown";
#endif
    printf("loopback_test (%s): %d checks passed\n", arch, gChecks);
    return 0;
}
