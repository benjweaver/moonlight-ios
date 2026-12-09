//
//  Connection.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "Connection.h"
#import "Utils.h"

#import <VideoToolbox/VideoToolbox.h>

#define SDL_MAIN_HANDLED
#import <SDL.h>

#include "Limelight.h"
#include "opus_multistream.h"

#include <os/lock.h>
#include <stdatomic.h>

NSString* const ConnectionDidStopNotification = @"ConnectionDidStopNotification";

@implementation Connection {
    // Set in init, then read by the library through LiStartConnection, on sLibraryQueue
    SERVER_INFORMATION _serverInfo;
    STREAM_CONFIGURATION _streamConfig;
    CONNECTION_LISTENER_CALLBACKS _clCallbacks;
    DECODER_RENDERER_CALLBACKS _drCallbacks;
    AUDIO_RENDERER_CALLBACKS _arCallbacks;
    char _hostString[256];
    char _appVersionString[32];
    char _gfeVersionString[32];
    char _rtspSessionUrl[128];

    // Set in init. The screen is held weakly, so neither this connection nor the library keeps a
    // closed screen alive; the renderer is held until this connection is let go of.
    __weak id<ConnectionCallbacks> _callbacks;
    VideoDecoderRenderer* _renderer;

    // Set once by terminate, from any thread; read by the library's callbacks on their threads
    atomic_bool _stopRequested;
    // Only on sLibraryQueue
    BOOL _startAttempted;   // LiStartConnection was called for this connection
    BOOL _stopped;          // and the library has let go of it since
    // Under sOwnerLock: LiStartConnection returned success and LiStopConnection hasn't begun
    BOOL _live;

    // The video statistics. The current window is only touched by DrSubmitDecodeUnit, which the
    // renderer calls on the main thread; the last complete window is guarded by _statsLock.
    int _lastFrameNumber;
    video_stats_t _currentVideoStats;
    video_stats_t _lastVideoStats;
    os_unfair_lock _statsLock;
    atomic_int _activeVideoFormat;
}

// Every LiStartConnection and LiStopConnection runs on this serial queue, in the order they were
// asked for. moonlight-common-c keeps its state in globals and supports one connection at a time,
// so this is what keeps a new connection from starting under one that is still stopping.
static dispatch_queue_t sLibraryQueue;
// Entered when a stop is asked for, left on the main queue once it is done
static dispatch_group_t sPendingStops;
// Guards sOwner and each connection's _live
static os_unfair_lock sOwnerLock = OS_UNFAIR_LOCK_INIT;
// The connection the library is running: set on sLibraryQueue just before LiStartConnection, and
// cleared there once the library has let go of it. The library's callbacks have no context
// pointer, so this is how they find their connection. A connection's own threads only run between
// those two points; the one exception is the termination callback, below.
static Connection* sOwner;
// Bumped on sLibraryQueue before each LiStartConnection
static atomic_uint sSessionGeneration;

// Only touched by the library's audio callbacks, which belong to the connection the library is
// running: ArInit and ArCleanup run inside LiStartConnection and LiStopConnection on
// sLibraryQueue, and ArDecodeAndPlaySample on the audio thread those start and join.
static OpusMSDecoder* opusDecoder;
static SDL_AudioDeviceID audioDevice;
static OPUS_MULTISTREAM_CONFIGURATION audioConfig;
static void* audioBuffer;
static int audioFrameSize;
static BOOL sAudioSubsystemInitialized = NO;
static atomic_bool sAudioMuted = NO;
static atomic_bool sKeepAudioDeviceForReconnect = false;

static void InitializeLibraryState(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sLibraryQueue = dispatch_queue_create("Connection.library",
                                              dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        sPendingStops = dispatch_group_create();
    });
}

static Connection* LibraryOwner(void)
{
    os_unfair_lock_lock(&sOwnerLock);
    Connection* owner = sOwner;
    os_unfair_lock_unlock(&sOwnerLock);
    return owner;
}

// Whether a listener callback from the library should reach its screen: only while its connection
// is the one the library is running and no stop has been asked for. Plain C, free of UIKit.
static BOOL ShouldForwardListenerCallback(BOOL hasOwner, BOOL stopRequested)
{
    return hasOwner && !stopRequested;
}

// The screen to tell about a library event, or nil when the event belongs to a connection that has
// been stopped or superseded. Hand the result to LetGoOnMain when done with it.
static id<ConnectionCallbacks> ActiveListener(void)
{
    Connection* owner = LibraryOwner();
    if (!ShouldForwardListenerCallback(owner != nil, owner != nil && atomic_load(&owner->_stopRequested))) {
        return nil;
    }
    return owner->_callbacks;
}

static void ReleaseObject(void* object)
{
    CFRelease(object);
}

// Lets go of a strong reference taken on a library thread on the main queue instead, so a screen
// that closed meanwhile is still deallocated on the main thread
static void LetGoOnMain(__strong id<ConnectionCallbacks>* object)
{
    if (*object == nil) {
        return;
    }
    if ([NSThread isMainThread]) {
        *object = nil;
        return;
    }
    void* retained = (void*)CFBridgingRetain(*object);
    *object = nil;
    dispatch_async_f(dispatch_get_main_queue(), retained, ReleaseObject);
}

+(void) afterPendingStops:(dispatch_block_t)block
{
    InitializeLibraryState();
    dispatch_group_notify(sPendingStops, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), block);
}

+(uint32_t) sessionGeneration
{
    return atomic_load(&sSessionGeneration);
}

+(BOOL) isAudioMuted
{
    return atomic_load(&sAudioMuted);
}

+(void) setAudioMuted:(BOOL)muted
{
    atomic_store(&sAudioMuted, muted);
}

static void CloseAudioDeviceAndSubsystem(void)
{
    if (opusDecoder != NULL) {
        opus_multistream_decoder_destroy(opusDecoder);
        opusDecoder = NULL;
    }
    if (audioDevice != 0) {
        SDL_CloseAudioDevice(audioDevice);
        audioDevice = 0;
    }
    if (audioBuffer != NULL) {
        SDL_free(audioBuffer);
        audioBuffer = NULL;
    }
    audioFrameSize = 0;
    memset(&audioConfig, 0, sizeof(audioConfig));
    if (sAudioSubsystemInitialized) {
        SDL_QuitSubSystem(SDL_INIT_AUDIO);
        sAudioSubsystemInitialized = NO;
    }
}

+(void) beginReconnectAudioReuse
{
    InitializeLibraryState();
    atomic_store(&sKeepAudioDeviceForReconnect, true);
}

+(void) endReconnectAudioReuse
{
    InitializeLibraryState();
    atomic_store(&sKeepAudioDeviceForReconnect, false);
    dispatch_async(sLibraryQueue, ^{
        if (LibraryOwner() == nil && (audioDevice != 0 || audioBuffer != NULL || sAudioSubsystemInitialized)) {
            CloseAudioDeviceAndSubsystem();
        }
    });
}

int DrDecoderSetup(int videoFormat, int width, int height, int redrawRate, void* context, int drFlags)
{
    Connection* owner = LibraryOwner();
    if (owner == nil) {
        return 0;
    }
    [owner->_renderer setupWithVideoFormat:videoFormat width:width height:height frameRate:redrawRate];
    atomic_store(&owner->_activeVideoFormat, videoFormat);
    // Before the renderer starts pulling frames, so not yet touched on the main thread
    owner->_lastFrameNumber = 0;
    memset(&owner->_currentVideoStats, 0, sizeof(owner->_currentVideoStats));
    os_unfair_lock_lock(&owner->_statsLock);
    memset(&owner->_lastVideoStats, 0, sizeof(owner->_lastVideoStats));
    os_unfair_lock_unlock(&owner->_statsLock);
    return 0;
}

void DrStart(void)
{
    Connection* owner = LibraryOwner();
    if (owner != nil) {
        [owner->_renderer start];
    }
}

void DrStop(void)
{
    Connection* owner = LibraryOwner();
    if (owner != nil) {
        [owner->_renderer stop];
    }
}

-(BOOL) getVideoStats:(video_stats_t*)stats
{
    // We return lastVideoStats because it is a complete 1 second window
    os_unfair_lock_lock(&_statsLock);
    if (_lastVideoStats.endTime != 0) {
        memcpy(stats, &_lastVideoStats, sizeof(*stats));
        os_unfair_lock_unlock(&_statsLock);
        return YES;
    }
    
    // No stats yet
    os_unfair_lock_unlock(&_statsLock);
    return NO;
}

-(BOOL) getEstimatedRtt:(uint32_t*)rtt variance:(uint32_t*)variance
{
    // The library allows this only between LiStartConnection and LiStopConnection; the stop
    // clears _live under the same lock before it begins
    BOOL result = NO;
    os_unfair_lock_lock(&sOwnerLock);
    if (sOwner == self && _live) {
        result = LiGetEstimatedRttInfo(rtt, variance);
    }
    os_unfair_lock_unlock(&sOwnerLock);
    return result;
}

-(NSString*) getActiveCodecName
{
    switch (atomic_load(&_activeVideoFormat))
    {
        case VIDEO_FORMAT_H264:
            return @"H.264";
        case VIDEO_FORMAT_H264_HIGH8_444:
            return @"H.264 (4:4:4)";
        case VIDEO_FORMAT_H265:
            return @"HEVC";
        case VIDEO_FORMAT_H265_REXT8_444:
            return @"HEVC (4:4:4)";
        case VIDEO_FORMAT_H265_MAIN10:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"HEVC Main 10 HDR";
            }
            else {
                return @"HEVC Main 10 SDR";
            }
        case VIDEO_FORMAT_H265_REXT10_444:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"HEVC Main 10 HDR (4:4:4)";
            }
            else {
                return @"HEVC Main 10 SDR (4:4:4)";
            }
        case VIDEO_FORMAT_AV1_MAIN8:
            return @"AV1";
        case VIDEO_FORMAT_AV1_HIGH8_444:
            return @"AV1 (4:4:4)";
        case VIDEO_FORMAT_AV1_MAIN10:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"AV1 10-bit HDR";
            }
            else {
                return @"AV1 10-bit SDR";
            }
        case VIDEO_FORMAT_AV1_HIGH10_444:
            if (LiGetCurrentHostDisplayHdrMode()) {
                return @"AV1 10-bit HDR (4:4:4)";
            }
            else {
                return @"AV1 10-bit SDR (4:4:4)";
            }
        default:
            return @"UNKNOWN";
    }
}

int DrSubmitDecodeUnit(PDECODE_UNIT decodeUnit)
{
    // Called by the renderer on the main thread while the library is running its connection
    Connection* owner = LibraryOwner();
    if (owner == nil || decodeUnit == NULL) {
        return DR_OK;
    }
    VideoDecoderRenderer* renderer = owner->_renderer;
    if (renderer == nil) {
        return DR_NEED_IDR;
    }
    video_stats_t* currentVideoStats = &owner->_currentVideoStats;
    int offset = 0;
    int ret;
    
    CFTimeInterval now = CACurrentMediaTime();
    if (!owner->_lastFrameNumber) {
        currentVideoStats->startTime = now;
        owner->_lastFrameNumber = decodeUnit->frameNumber;
    }
    else {
        // Flip stats roughly every second
        if (now - currentVideoStats->startTime >= 1.0f) {
            currentVideoStats->endTime = now;
            
            os_unfair_lock_lock(&owner->_statsLock);
            owner->_lastVideoStats = *currentVideoStats;
            os_unfair_lock_unlock(&owner->_statsLock);
            
            memset(currentVideoStats, 0, sizeof(*currentVideoStats));
            currentVideoStats->startTime = now;
        }
        
        // Any frame number greater than m_LastFrameNumber + 1 represents a dropped frame
        if (decodeUnit->frameNumber > owner->_lastFrameNumber + 1) {
            int dropped = decodeUnit->frameNumber - (owner->_lastFrameNumber + 1);
            currentVideoStats->networkDroppedFrames += dropped;
            currentVideoStats->totalFrames += dropped;
        }
        owner->_lastFrameNumber = decodeUnit->frameNumber;
    }
    
    if (decodeUnit->frameHostProcessingLatency != 0) {
        if (currentVideoStats->minHostProcessingLatency == 0 || decodeUnit->frameHostProcessingLatency < currentVideoStats->minHostProcessingLatency) {
            currentVideoStats->minHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        if (decodeUnit->frameHostProcessingLatency > currentVideoStats->maxHostProcessingLatency) {
            currentVideoStats->maxHostProcessingLatency = decodeUnit->frameHostProcessingLatency;
        }
        
        currentVideoStats->framesWithHostProcessingLatency++;
        currentVideoStats->totalHostProcessingLatency += decodeUnit->frameHostProcessingLatency;
    }
    
    currentVideoStats->receivedFrames++;
    currentVideoStats->totalFrames++;

    // Submit parameter set NALUs directly first and compute the exact PICDATA payload size
    // so we avoid allocating/freeing on CSD errors or empty decode units.
    size_t totalLength = 0;
    PLENTRY entry = decodeUnit->bufferList;
    while (entry != NULL) {
        if (entry->bufferType != BUFFER_TYPE_PICDATA) {
            ret = [renderer submitDecodeBuffer:(unsigned char*)entry->data
                                        length:entry->length
                                    bufferType:entry->bufferType
                                     decodeUnit:decodeUnit];
            if (ret != DR_OK) {
                return ret;
            }
        }
        else if (entry->data != NULL && entry->length > 0) {
            if ((size_t)entry->length > (size_t)INT_MAX - totalLength) {
                return DR_NEED_IDR;
            }
            totalLength += (size_t)entry->length;
        }

        entry = entry->next;
    }

    if (totalLength == 0) {
        return (decodeUnit->frameType == FRAME_TYPE_IDR) ? DR_OK : DR_NEED_IDR;
    }

    unsigned char* data = (unsigned char*)malloc(totalLength);
    if (data == NULL) {
        // A frame was lost due to OOM condition
        return DR_NEED_IDR;
    }

    entry = decodeUnit->bufferList;
    while (entry != NULL) {
        if (entry->bufferType == BUFFER_TYPE_PICDATA && entry->data != NULL && entry->length > 0) {
            if ((size_t)offset + (size_t)entry->length > totalLength) {
                free(data);
                return DR_NEED_IDR;
            }
            memcpy(&data[offset], entry->data, (size_t)entry->length);
            offset += entry->length;
        }
        entry = entry->next;
    }

    if (offset <= 0) {
        free(data);
        return DR_NEED_IDR;
    }

    // This function will take ownership of our picture data buffer and free it
    return [renderer submitDecodeBuffer:data
                                 length:offset
                             bufferType:BUFFER_TYPE_PICDATA
                             decodeUnit:decodeUnit];
}

int ArInit(int audioConfiguration, POPUS_MULTISTREAM_CONFIGURATION opusConfig, void* context, int flags)
{
    int err;
    SDL_AudioSpec want, have;
    
    if (opusConfig == NULL || opusConfig->sampleRate <= 0 || opusConfig->channelCount <= 0 || opusConfig->samplesPerFrame <= 0) {
        Log(LOG_E, @"Invalid Opus audio configuration");
        return -1;
    }

    size_t frameBytes = (size_t)opusConfig->samplesPerFrame * sizeof(short) * (size_t)opusConfig->channelCount;
    if (frameBytes == 0 || frameBytes > INT_MAX) {
        Log(LOG_E, @"Invalid audio frame size");
        return -1;
    }

    if (audioDevice != 0 &&
        audioBuffer != NULL &&
        audioFrameSize == (int)frameBytes &&
        audioConfig.sampleRate == opusConfig->sampleRate &&
        audioConfig.channelCount == opusConfig->channelCount &&
        audioConfig.samplesPerFrame == opusConfig->samplesPerFrame) {
        if (opusDecoder != NULL) {
            opus_multistream_decoder_destroy(opusDecoder);
            opusDecoder = NULL;
        }
        opusDecoder = opus_multistream_decoder_create(opusConfig->sampleRate,
                                                      opusConfig->channelCount,
                                                      opusConfig->streams,
                                                      opusConfig->coupledStreams,
                                                      opusConfig->mapping,
                                                      &err);
        if (opusDecoder == NULL) {
            Log(LOG_E, @"Failed to recreate Opus decoder on warm audio device");
            CloseAudioDeviceAndSubsystem();
            return -1;
        }
        audioConfig = *opusConfig;
        SDL_ClearQueuedAudio(audioDevice);
        SDL_PauseAudioDevice(audioDevice, 0);
        return 0;
    }

    if (audioDevice != 0 || audioBuffer != NULL || sAudioSubsystemInitialized) {
        CloseAudioDeviceAndSubsystem();
    }

    if (SDL_InitSubSystem(SDL_INIT_AUDIO) < 0) {
        Log(LOG_E, @"Failed to initialize audio subsystem: %s\n", SDL_GetError());
        return -1;
    }
    sAudioSubsystemInitialized = YES;
        
    SDL_zero(want);
    want.freq = opusConfig->sampleRate;
    want.format = AUDIO_S16;
    want.channels = opusConfig->channelCount;
    want.samples = opusConfig->samplesPerFrame;

    audioDevice = SDL_OpenAudioDevice(NULL, 0, &want, &have, 0);
    if (audioDevice == 0) {
        Log(LOG_E, @"Failed to open audio device: %s\n", SDL_GetError());
        CloseAudioDeviceAndSubsystem();
        return -1;
    }
    
    audioConfig = *opusConfig;
    audioFrameSize = (int)frameBytes;
    audioBuffer = SDL_malloc(frameBytes);
    if (audioBuffer == NULL) {
        Log(LOG_E, @"Failed to allocate audio frame buffer");
        CloseAudioDeviceAndSubsystem();
        return -1;
    }
    
    opusDecoder = opus_multistream_decoder_create(opusConfig->sampleRate,
                                                  opusConfig->channelCount,
                                                  opusConfig->streams,
                                                  opusConfig->coupledStreams,
                                                  opusConfig->mapping,
                                                  &err);
    if (opusDecoder == NULL) {
        Log(LOG_E, @"Failed to create Opus decoder");
        CloseAudioDeviceAndSubsystem();
        return -1;
    }
    
    // Start playback
    SDL_PauseAudioDevice(audioDevice, 0);
    
    // Disable lowering volume of other audio streams (SDL sets AVAudioSessionCategoryOptionDuckOthers by default)
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    
    return 0;
}

void ArCleanup(void)
{
    if (opusDecoder != NULL) {
        opus_multistream_decoder_destroy(opusDecoder);
        opusDecoder = NULL;
    }

    if (atomic_load(&sKeepAudioDeviceForReconnect) && audioDevice != 0 && audioBuffer != NULL) {
        SDL_PauseAudioDevice(audioDevice, 1);
        SDL_ClearQueuedAudio(audioDevice);
        return;
    }

    CloseAudioDeviceAndSubsystem();
}

void ArDecodeAndPlaySample(char* sampleData, int sampleLength)
{
    int decodeLen;
    
    if (opusDecoder == NULL || audioBuffer == NULL || audioDevice == 0 ||
        audioFrameSize <= 0 || audioConfig.samplesPerFrame <= 0 || audioConfig.channelCount <= 0) {
        return;
    }
    
    if (sampleData == NULL && sampleLength > 0) {
        return;
    }
    
    // Don't queue if there's already more than 30 ms of audio data waiting
    // in Moonlight's audio queue.
    if (LiGetPendingAudioDuration() > 30) {
        return;
    }
    
    decodeLen = opus_multistream_decode(opusDecoder, (unsigned char *)sampleData, sampleLength,
                                        (short*)audioBuffer, audioConfig.samplesPerFrame, 0);
    if (decodeLen > 0) {
        if (decodeLen > audioConfig.samplesPerFrame) {
            decodeLen = audioConfig.samplesPerFrame;
        }
        size_t decodedBytes = (size_t)decodeLen * (size_t)audioConfig.channelCount * sizeof(short);
        if (atomic_load(&sAudioMuted)) {
            memset(audioBuffer, 0, decodedBytes);
        }
        // Provide backpressure on the queue to ensure too many frames don't build up
        // in SDL's audio queue, bounded so audio unit suspension/stalls cannot hang this thread.
        const int kMaxBackpressureRetries = 50;
        int retries = 0;
        while ((SDL_GetQueuedAudioSize(audioDevice) / (Uint32)audioFrameSize) > 10) {
            Connection* owner = LibraryOwner();
            if (owner == nil || atomic_load(&owner->_stopRequested) || retries >= kMaxBackpressureRetries) {
                return;
            }
            SDL_Delay(1);
            retries++;
        }
        
        if (SDL_QueueAudio(audioDevice,
                           audioBuffer,
                           (Uint32)decodedBytes) < 0) {
            Log(LOG_E, @"Failed to queue audio sample: %s\n", SDL_GetError());
        }
    }
}

// The library's listener callbacks. They have no context pointer; each finds its screen through
// ActiveListener, which drops events from a connection that has been stopped or superseded. They
// run on the library's threads: the stage callbacks and connectionStarted inside LiStartConnection
// on sLibraryQueue, the rest on threads LiStopConnection joins, except connectionTerminated (below).

void ClStageStarting(int stage)
{
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener stageStarting:LiGetStageName(stage)];
    LetGoOnMain(&listener);
}

void ClStageComplete(int stage)
{
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener stageComplete:LiGetStageName(stage)];
    LetGoOnMain(&listener);
}

void ClStageFailed(int stage, int errorCode)
{
    // The library may report a failure caused by LiInterruptConnection or LiStopConnection; that
    // only happens after terminate, so it is dropped here
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener stageFailed:LiGetStageName(stage) withError:errorCode portTestFlags:LiGetPortFlagsFromStage(stage)];
    LetGoOnMain(&listener);
}

void ClConnectionStarted(void)
{
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener connectionStarted];
    LetGoOnMain(&listener);
}

void ClConnectionTerminated(int errorCode)
{
    // The library calls this on a detached thread of its own, which it never joins, and never once
    // LiStopConnection has begun. The thread is made the moment the library sees the connection
    // fail; a new connection can only become the owner after this one is stopped and a new
    // stream has asked the host to start again, so in practice this still finds its own connection.
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener connectionTerminated: errorCode];
    LetGoOnMain(&listener);
}

void ClLogMessage(const char* format, ...)
{
    va_list va;
    va_start(va, format);
    vfprintf(stderr, format, va);
    va_end(va);
}

void ClRumble(unsigned short controllerNumber, unsigned short lowFreqMotor, unsigned short highFreqMotor)
{
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
    LetGoOnMain(&listener);
}

void ClConnectionStatusUpdate(int status)
{
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener connectionStatusUpdate:status];
    LetGoOnMain(&listener);
}

void ClSetHdrMode(bool enabled)
{
    Connection* owner = LibraryOwner();
    if (owner != nil) {
        [owner->_renderer setHdrMode:enabled];
    }
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener setHdrMode:enabled];
    LetGoOnMain(&listener);
}

void ClRumbleTriggers(uint16_t controllerNumber, uint16_t leftTriggerMotor, uint16_t rightTriggerMotor)
{
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener rumbleTriggers:controllerNumber leftTrigger:leftTriggerMotor rightTrigger:rightTriggerMotor];
    LetGoOnMain(&listener);
}

void ClSetMotionEventState(uint16_t controllerNumber, uint8_t motionType, uint16_t reportRateHz)
{
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
    LetGoOnMain(&listener);
}

void ClSetControllerLED(uint16_t controllerNumber, uint8_t r, uint8_t g, uint8_t b)
{
    id<ConnectionCallbacks> listener = ActiveListener();
    [listener setControllerLed:controllerNumber r:r g:g b:b];
    LetGoOnMain(&listener);
}

-(void) terminate
{
    [self terminateWithCompletion:nil];
}

-(void) terminateWithCompletion:(dispatch_block_t)completion
{
    // From here on, none of this connection's callbacks reach the screen, and the renderer stops
    // telling it about frames
    atomic_store(&_stopRequested, true);
    [_renderer stopNotifying];
    
    // Interrupt a LiStartConnection() in progress for this connection. Done here rather than on
    // sLibraryQueue, which is busy with that start. Only for this connection: the flag is global,
    // and a late stop of an old connection must not interrupt a new one.
    os_unfair_lock_lock(&sOwnerLock);
    if (sOwner == self) {
        LiInterruptConnection();
    }
    os_unfair_lock_unlock(&sOwnerLock);
    
    // Stop on sLibraryQueue, after any start already asked for. This can be called from a library
    // thread inside a callback, so it never waits here. The connection is kept alive until then
    // and let go of on the main queue, since its renderer holds video layers.
    dispatch_group_enter(sPendingStops);
    void* retainedSelf = (void*)CFBridgingRetain(self);
    dispatch_async(sLibraryQueue, ^{
        __unsafe_unretained Connection* connection = (__bridge Connection*)retainedSelf;
        BOOL wasRunning = [connection stopOnLibraryQueue];
        dispatch_async(dispatch_get_main_queue(), ^{
            Connection* stopped = CFBridgingRelease(retainedSelf);
            if (wasRunning) {
                [[NSNotificationCenter defaultCenter] postNotificationName:ConnectionDidStopNotification object:stopped];
            }
            if (completion != nil) {
                completion();
            }
            dispatch_group_leave(sPendingStops);
        });
    });
}

// On sLibraryQueue. Returns whether this call took the connection down.
-(BOOL) stopOnLibraryQueue
{
    if (!_startAttempted || _stopped) {
        // Never started, already stopped, or the library cleaned up after a failed start
        return NO;
    }
    _stopped = YES;
    atomic_store(&_stopRequested, true);
    
    os_unfair_lock_lock(&sOwnerLock);
    BOOL owner = sOwner == self;
    _live = NO;
    os_unfair_lock_unlock(&sOwnerLock);
    
    if (owner) {
        // Joins every library thread but the termination callback's; DrStop stops the renderer and
        // ArCleanup closes the audio device on the way
        LiStopConnection();
        
        os_unfair_lock_lock(&sOwnerLock);
        sOwner = nil;
        os_unfair_lock_unlock(&sOwnerLock);
    }
    return YES;
}

// On sLibraryQueue
-(void) startOnLibraryQueue
{
    if (atomic_load(&_stopRequested)) {
        // Stopped before its turn came
        return;
    }
    
    Connection* previous = LibraryOwner();
    if (previous != nil) {
        // Every connection is expected to be stopped before the next starts; one that wasn't
        // can't be left running under this one
        Log(LOG_W, @"Stopping a connection that was never stopped before starting the next");
        [previous->_renderer stopNotifying];
        if ([previous stopOnLibraryQueue]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:ConnectionDidStopNotification object:previous];
            });
        }
    }
    
    // terminate sets _stopRequested before it looks for its connection under sOwnerLock, so a stop
    // asked for from here on is either seen here or interrupts the start below. (LiStartConnection
    // clears the interrupt flag as it begins, so an interrupt in that first instant is lost; the
    // start then runs its course with its callbacks dropped, and the stop queued behind it ends it.)
    os_unfair_lock_lock(&sOwnerLock);
    BOOL stopRequested = atomic_load(&_stopRequested);
    if (!stopRequested) {
        sOwner = self;
    }
    os_unfair_lock_unlock(&sOwnerLock);
    if (stopRequested) {
        return;
    }
    _startAttempted = YES;
    atomic_fetch_add(&sSessionGeneration, 1);
    
    int err = LiStartConnection(&_serverInfo,
                                &_streamConfig,
                                &_clCallbacks,
                                &_drCallbacks,
                                &_arCallbacks,
                                NULL, 0,
                                NULL, 0);
    
    os_unfair_lock_lock(&sOwnerLock);
    if (err != 0) {
        // LiStartConnection has already undone its work, so the library is free again
        sOwner = nil;
    }
    else {
        _live = YES;
    }
    os_unfair_lock_unlock(&sOwnerLock);
    if (err != 0) {
        _stopped = YES;
    }
}

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks
{
    self = [super init];
    InitializeLibraryState();
    _statsLock = OS_UNFAIR_LOCK_INIT;
    atomic_init(&_stopRequested, false);
    atomic_init(&_activeVideoFormat, 0);
    
    NSString *rawAddress = [Utils addressPortStringToAddress:config.host];
    const char *hostCStr = [rawAddress cStringUsingEncoding:NSUTF8StringEncoding];
    strncpy(_hostString,
            hostCStr != NULL ? hostCStr : "",
            sizeof(_hostString) - 1);
    const char *appVerCStr = [config.appVersion cStringUsingEncoding:NSUTF8StringEncoding];
    strncpy(_appVersionString,
            appVerCStr != NULL ? appVerCStr : "",
            sizeof(_appVersionString) - 1);
    if (config.gfeVersion != nil) {
        const char *gfeVerCStr = [config.gfeVersion cStringUsingEncoding:NSUTF8StringEncoding];
        strncpy(_gfeVersionString,
                gfeVerCStr != NULL ? gfeVerCStr : "",
                sizeof(_gfeVersionString) - 1);
    }
    if (config.rtspSessionUrl != nil) {
        const char *rtspCStr = [config.rtspSessionUrl cStringUsingEncoding:NSUTF8StringEncoding];
        strncpy(_rtspSessionUrl,
                rtspCStr != NULL ? rtspCStr : "",
                sizeof(_rtspSessionUrl) - 1);
    }

    LiInitializeServerInformation(&_serverInfo);
    _serverInfo.address = _hostString;
    _serverInfo.serverInfoAppVersion = _appVersionString;
    if (config.gfeVersion != nil) {
        _serverInfo.serverInfoGfeVersion = _gfeVersionString;
    }
    if (config.rtspSessionUrl != nil) {
        _serverInfo.rtspSessionUrl = _rtspSessionUrl;
    }
    _serverInfo.serverCodecModeSupport = config.serverCodecModeSupport;

    _renderer = myRenderer;
    _callbacks = callbacks;

    LiInitializeStreamConfiguration(&_streamConfig);
    _streamConfig.width = config.width;
    _streamConfig.height = config.height;
    _streamConfig.fps = config.frameRate;
    _streamConfig.bitrate = config.bitRate;
    _streamConfig.supportedVideoFormats = config.supportedVideoFormats;
    _streamConfig.audioConfiguration = config.audioConfiguration;
    
    // Since we require iOS 12 or above, we're guaranteed to be running
    // on a 64-bit device with ARMv8 crypto instructions, so we don't
    // need to check for that here.
    _streamConfig.encryptionFlags = ENCFLG_ALL;
    
    if ([Utils isActiveNetworkVPN]) {
        // Force remote streaming mode when a VPN is connected
        _streamConfig.streamingRemotely = STREAM_CFG_REMOTE;
        _streamConfig.packetSize = 1024;
    }
    else {
        // Detect remote streaming automatically based on the IP address of the target
        _streamConfig.streamingRemotely = STREAM_CFG_AUTO;
        _streamConfig.packetSize = 1392;
    }

    memcpy(_streamConfig.remoteInputAesKey, [config.riKey bytes], [config.riKey length]);
    memset(_streamConfig.remoteInputAesIv, 0, 16);
    int riKeyId = htonl(config.riKeyId);
    memcpy(_streamConfig.remoteInputAesIv, &riKeyId, sizeof(riKeyId));

    LiInitializeVideoCallbacks(&_drCallbacks);
    _drCallbacks.setup = DrDecoderSetup;
    _drCallbacks.start = DrStart;
    _drCallbacks.stop = DrStop;
    _drCallbacks.capabilities = CAPABILITY_PULL_RENDERER |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_HEVC |
                                CAPABILITY_REFERENCE_FRAME_INVALIDATION_AV1;

    LiInitializeAudioCallbacks(&_arCallbacks);
    _arCallbacks.init = ArInit;
    _arCallbacks.cleanup = ArCleanup;
    _arCallbacks.decodeAndPlaySample = ArDecodeAndPlaySample;
    _arCallbacks.capabilities = CAPABILITY_SUPPORTS_ARBITRARY_AUDIO_DURATION;

    LiInitializeConnectionCallbacks(&_clCallbacks);
    _clCallbacks.stageStarting = ClStageStarting;
    _clCallbacks.stageComplete = ClStageComplete;
    _clCallbacks.stageFailed = ClStageFailed;
    _clCallbacks.connectionStarted = ClConnectionStarted;
    _clCallbacks.connectionTerminated = ClConnectionTerminated;
    _clCallbacks.logMessage = ClLogMessage;
    _clCallbacks.rumble = ClRumble;
    _clCallbacks.connectionStatusUpdate = ClConnectionStatusUpdate;
    _clCallbacks.setHdrMode = ClSetHdrMode;
    _clCallbacks.rumbleTriggers = ClRumbleTriggers;
    _clCallbacks.setMotionEventState = ClSetMotionEventState;
    _clCallbacks.setControllerLED = ClSetControllerLED;

    return self;
}

-(void) main
{
    // Waits its turn behind any start or stop asked for before it, as the operation used to wait
    // for the old init lock. Nothing that runs on sLibraryQueue waits on this thread.
    dispatch_sync(sLibraryQueue, ^{
        [self startOnLibraryQueue];
    });
}

@end
