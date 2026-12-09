//
//  VideoDecoderRenderer.m
//  Moonlight
//
//  Created by Cameron Gutman on 10/18/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "VideoDecoderRenderer.h"
#import "StreamView.h"

#include <os/lock.h>

#include <libavcodec/avcodec.h>
#include <libavcodec/cbs.h>
#include <libavcodec/cbs_av1.h>
#include <libavformat/avio.h>
#include <libavutil/mem.h>

// Private libavformat API for writing the AV1 Codec Configuration Box
extern int ff_isom_write_av1c(AVIOContext *pb, const uint8_t *buf, int size,
                              int write_seq_header);

typedef struct {
    int offset;
    int dataLength;
} AnnexBNaluSlice;

static inline BOOL AppendAnnexBNaluSlice(AnnexBNaluSlice **slices,
                                         AnnexBNaluSlice *stackSlices,
                                         size_t *count,
                                         size_t *capacity,
                                         int offset,
                                         int dataLength)
{
    if (*count == *capacity) {
        size_t newCapacity = (*capacity) * 2;
        if (newCapacity < *capacity || newCapacity > SIZE_MAX / sizeof(AnnexBNaluSlice)) {
            return NO;
        }
        AnnexBNaluSlice *newSlices = (*slices == stackSlices)
            ? (AnnexBNaluSlice *)malloc(newCapacity * sizeof(AnnexBNaluSlice))
            : (AnnexBNaluSlice *)realloc(*slices, newCapacity * sizeof(AnnexBNaluSlice));
        if (newSlices == NULL) {
            return NO;
        }
        if (*slices == stackSlices) {
            memcpy(newSlices, stackSlices, (*count) * sizeof(AnnexBNaluSlice));
        }
        *slices = newSlices;
        *capacity = newCapacity;
    }
    (*slices)[(*count)++] = (AnnexBNaluSlice){ offset, dataLength };
    return YES;
}

@implementation VideoDecoderRenderer {
    // Both held weakly, so a renderer still being stopped keeps neither the stream view nor the
    // screen alive. The view is only used on the main thread; stopNotifying clears _callbacks from
    // any thread (weak loads and stores are atomic).
    __weak StreamView* _view;
    // The view the video layers go in: the stream view, or the view on a connected display
    __weak UIView* _layerHost;
    __weak id<ConnectionCallbacks> _callbacks;
    float _streamAspectRatio;
    
    AVSampleBufferDisplayLayer* displayLayer;
    int videoFormat;
    int frameRate;
    
    NSMutableArray *parameterSetBuffers;
    os_unfair_lock _hdrLock;
    NSData *masteringDisplayColorVolume;
    NSData *contentLightLevelInfo;
    CMVideoFormatDescriptionRef formatDesc;
    
    // Guards _displayLink and _stopped. The display link runs on the main thread and pulls frames
    // from the library while holding it, and stop (on the library's stopping thread) takes it, so
    // once stop returns no frame is being pulled and none will be: the library can free its queue.
    os_unfair_lock _renderLock;
    CADisplayLink* _displayLink;
    BOOL _stopped;
    // Only on the main thread: a key frame was shown during this display link callback
    BOOL _showedKeyFrame;
    BOOL framePacing;
}

- (void)dealloc
{
    if (formatDesc != NULL) {
        CFRelease(formatDesc);
        formatDesc = NULL;
    }
}

- (void)reinitializeDisplayLayer
{
    AVSampleBufferDisplayLayer *oldLayer = displayLayer;
    UIView* host = _layerHost;
    
    if (oldLayer != nil) {
        [oldLayer flushAndRemoveImage];
    }
    
    [parameterSetBuffers removeAllObjects];
    
    if (formatDesc != nil) {
        CFRelease(formatDesc);
        formatDesc = nil;
    }
    
    if (host == nil) {
        [oldLayer removeFromSuperlayer];
        displayLayer = nil;
        return;
    }
    
    displayLayer = [[AVSampleBufferDisplayLayer alloc] init];
    displayLayer.backgroundColor = [UIColor blackColor].CGColor;
    
    // Ensure the AVSampleBufferDisplayLayer is sized to preserve the aspect ratio
    // of the video stream. We used to use AVLayerVideoGravityResizeAspect, but that
    // respects the PAR encoded in the SPS which causes our computed video-relative
    // touch location to be wrong in StreamView if the aspect ratio of the host
    // desktop doesn't match the aspect ratio of the stream.
    CGSize videoSize;
    CGFloat aspectRatio = _streamAspectRatio > 0.0f ? _streamAspectRatio : (16.0f / 9.0f);
    if (host.bounds.size.width > host.bounds.size.height * aspectRatio) {
        videoSize = CGSizeMake(host.bounds.size.height * aspectRatio, host.bounds.size.height);
    } else {
        videoSize = CGSizeMake(host.bounds.size.width, host.bounds.size.width / aspectRatio);
    }
    displayLayer.position = CGPointMake(CGRectGetMidX(host.bounds), CGRectGetMidY(host.bounds));
    displayLayer.bounds = CGRectMake(0, 0, videoSize.width, videoSize.height);
    displayLayer.videoGravity = AVLayerVideoGravityResize;

    // Hide the layer until we get an IDR frame. This ensures we
    // can see the loading progress label as the stream is starting.
    displayLayer.hidden = YES;
    
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (oldLayer != nil) {
        // Switch out the old display layer with the new one
        [host.layer replaceSublayer:oldLayer with:displayLayer];
    }
    else {
        [host.layer addSublayer:displayLayer];
    }
    [CATransaction commit];
}

- (id)initWithView:(StreamView*)view callbacks:(id<ConnectionCallbacks>)callbacks streamAspectRatio:(float)aspectRatio useFramePacing:(BOOL)useFramePacing
{
    self = [super init];
    
    _renderLock = OS_UNFAIR_LOCK_INIT;
    _hdrLock = OS_UNFAIR_LOCK_INIT;
    _view = view;
    _layerHost = view.videoLayerHost ?: view;
    _callbacks = callbacks;
    _streamAspectRatio = aspectRatio;
    framePacing = useFramePacing;
    
    parameterSetBuffers = [[NSMutableArray alloc] init];
    
    [self reinitializeDisplayLayer];
    
    return self;
}

- (void)setupWithVideoFormat:(int)videoFormat width:(int)videoWidth height:(int)videoHeight frameRate:(int)frameRate
{
    self->videoFormat = videoFormat;
    self->frameRate = frameRate;
}

- (void)start
{
    os_unfair_lock_lock(&_renderLock);
    if (_stopped || _displayLink != nil) {
        os_unfair_lock_unlock(&_renderLock);
        return;
    }
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(displayLinkCallback:)];
    if (@available(iOS 15.0, tvOS 15.0, *)) {
        _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(self->frameRate, self->frameRate, self->frameRate);
    }
    else {
        _displayLink.preferredFramesPerSecond = self->frameRate;
    }
    [_displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    os_unfair_lock_unlock(&_renderLock);
}

// TODO: Refactor this
int DrSubmitDecodeUnit(PDECODE_UNIT decodeUnit);

- (void)displayLinkCallback:(CADisplayLink *)sender
{
    VIDEO_FRAME_HANDLE handle;
    PDECODE_UNIT du;
    
    os_unfair_lock_lock(&_renderLock);
    if (_stopped) {
        // The stop's invalidation of the display link is still on its way to the main thread
        os_unfair_lock_unlock(&_renderLock);
        return;
    }
    
    _showedKeyFrame = NO;
    while (LiPollNextVideoFrame(&handle, &du)) {
        LiCompleteVideoFrame(handle, DrSubmitDecodeUnit(du));
        
        if (framePacing) {
            // Calculate the actual display refresh rate
            CFTimeInterval frameDuration = sender.targetTimestamp - sender.timestamp;
            double displayRefreshRate = frameDuration > 0.0 ? (1.0 / frameDuration) : 0.0;
            
            // Only pace frames if the display refresh rate is >= 90% of our stream frame rate.
            // Battery saver, accessibility settings, or device thermals can cause the actual
            // refresh rate of the display to drop below the physical maximum.
            if (displayRefreshRate >= frameRate * 0.9f) {
                // Keep one pending frame to smooth out gaps due to
                // network jitter at the cost of 1 frame of latency
                if (LiGetPendingVideoFrames() == 1) {
                    break;
                }
            }
        }
    }
    BOOL showedKeyFrame = _showedKeyFrame;
    os_unfair_lock_unlock(&_renderLock);
    
    if (showedKeyFrame) {
        // Tell our parent VC to hide the progress indicator, outside the lock
        [_callbacks videoContentShown];
    }
}

- (void)stop
{
    os_unfair_lock_lock(&_renderLock);
    _stopped = YES;
    CADisplayLink* displayLink = _displayLink;
    _displayLink = nil;
    os_unfair_lock_unlock(&_renderLock);
    
    // A display link belongs to the main run loop; let it go there. Until then its callbacks see
    // _stopped and pull nothing.
    dispatch_async(dispatch_get_main_queue(), ^{
        [displayLink invalidate];
    });
}

- (void)stopNotifying
{
    _callbacks = nil;
}

#define NALU_START_PREFIX_SIZE 3
#define NAL_LENGTH_PREFIX_SIZE 4

- (BOOL)updateAnnexBBufferForRange:(CMBlockBufferRef)frameBuffer dataBlock:(CMBlockBufferRef)dataBuffer offset:(int)offset length:(int)nalLength
{
    OSStatus status;
    const int dataLength = nalLength - NALU_START_PREFIX_SIZE;
    if (dataLength <= 0) {
        return NO;
    }

    size_t oldOffset = CMBlockBufferGetDataLength(frameBuffer);
    
    // Append a 4 byte buffer to the frame block for the length prefix
    status = CMBlockBufferAppendMemoryBlock(frameBuffer, NULL,
                                            NAL_LENGTH_PREFIX_SIZE,
                                            kCFAllocatorDefault, NULL, 0,
                                            NAL_LENGTH_PREFIX_SIZE, 0);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferAppendMemoryBlock failed: %d", (int)status);
        return NO;
    }
    
    // Write the length prefix to the new buffer
    const uint8_t lengthBytes[] = {(uint8_t)(dataLength >> 24), (uint8_t)(dataLength >> 16),
        (uint8_t)(dataLength >> 8), (uint8_t)dataLength};
    status = CMBlockBufferReplaceDataBytes(lengthBytes, frameBuffer,
                                           oldOffset, NAL_LENGTH_PREFIX_SIZE);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferReplaceDataBytes failed: %d", (int)status);
        return NO;
    }
    
    // Attach the data buffer to the frame buffer by reference
    status = CMBlockBufferAppendBufferReference(frameBuffer, dataBuffer, offset + NALU_START_PREFIX_SIZE, dataLength, 0);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferAppendBufferReference failed: %d", (int)status);
        return NO;
    }
    
    return YES;
}

- (NSData*)getAv1CodecConfigurationBox:(NSData*)frameData  {
    AVIOContext* ioctx = NULL;
    int err;
    
    err = avio_open_dyn_buf(&ioctx);
    if (err < 0) {
        Log(LOG_E, @"avio_open_dyn_buf() failed: %d", err);
        return nil;
    }

    // Submit the IDR frame to write the av1C blob
    err = ff_isom_write_av1c(ioctx, (uint8_t*)frameData.bytes, (int)frameData.length, 1);
    if (err < 0) {
        Log(LOG_E, @"ff_isom_write_av1c() failed: %d", err);
        // Fall-through to close and free buffer
    }
    
    // Close the dynbuf and get the underlying buffer back (which we must free)
    uint8_t* av1cBuf = NULL;
    int av1cBufLen = avio_close_dyn_buf(ioctx, &av1cBuf);
    
    Log(LOG_I, @"av1C block is %d bytes", av1cBufLen);
    
    // Only return data if ff_isom_write_av1c() was successful
    NSData* data = nil;
    if (err >= 0 && av1cBufLen > 0) {
        data = [NSData dataWithBytes:av1cBuf length:av1cBufLen];
    }
    else {
        data = nil;
    }
    
    av_free(av1cBuf);
    return data;
}

// Much of this logic comes from Chrome
- (CMVideoFormatDescriptionRef)createAV1FormatDescriptionForIDRFrame:(NSData*)frameData {
    NSMutableDictionary* extensions = [[NSMutableDictionary alloc] init];

    CodedBitstreamContext* cbsCtx = NULL;
    int err = ff_cbs_init(&cbsCtx, AV_CODEC_ID_AV1, NULL);
    if (err < 0) {
        Log(LOG_E, @"ff_cbs_init() failed: %d", err);
        return nil;
    }
    
    AVPacket avPacket = {};
    avPacket.data = (uint8_t*)frameData.bytes;
    avPacket.size = (int)frameData.length;
    
    // Read the sequence header OBU
    CodedBitstreamFragment cbsFrag = {};
    err = ff_cbs_read_packet(cbsCtx, &cbsFrag, &avPacket);
    if (err < 0) {
        Log(LOG_E, @"ff_cbs_read_packet() failed: %d", err);
        ff_cbs_close(&cbsCtx);
        return nil;
    }
    
#define SET_CFSTR_EXTENSION(key, value) extensions[(__bridge NSString*)key] = (__bridge NSString*)(value)
#define SET_EXTENSION(key, value) extensions[(__bridge NSString*)key] = (value)

    SET_EXTENSION(kCMFormatDescriptionExtension_FormatName, @"av01");
    
    // We use the value for YUV without alpha, same as Chrome
    // https://developer.apple.com/library/archive/qa/qa1183/_index.html
    SET_EXTENSION(kCMFormatDescriptionExtension_Depth, @24);
    
    CodedBitstreamAV1Context* bitstreamCtx = (CodedBitstreamAV1Context*)cbsCtx->priv_data;
    AV1RawSequenceHeader* seqHeader = bitstreamCtx->sequence_header;
    if (seqHeader == NULL) {
        Log(LOG_E, @"AV1 sequence header not found in IDR frame!");
        ff_cbs_fragment_free(&cbsFrag);
        ff_cbs_close(&cbsCtx);
        return nil;
    }
    
    switch (seqHeader->color_config.color_primaries) {
        case 1: // CP_BT_709
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ColorPrimaries,
                                kCMFormatDescriptionColorPrimaries_ITU_R_709_2);
            break;
            
        case 6: // CP_BT_601
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ColorPrimaries,
                                kCMFormatDescriptionColorPrimaries_SMPTE_C);
            break;
            
        case 9: // CP_BT_2020
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ColorPrimaries,
                                kCMFormatDescriptionColorPrimaries_ITU_R_2020);
            break;
            
        default:
            Log(LOG_W, @"Unsupported color_primaries value: %d", seqHeader->color_config.color_primaries);
            break;
    }
    
    switch (seqHeader->color_config.transfer_characteristics) {
        case 1: // TC_BT_709
        case 6: // TC_BT_601
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_ITU_R_709_2);
            break;
            
        case 7: // TC_SMPTE_240
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_SMPTE_240M_1995);
            break;
            
        case 8: // TC_LINEAR
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_Linear);
            break;
            
        case 14: // TC_BT_2020_10_BIT
        case 15: // TC_BT_2020_12_BIT
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_ITU_R_2020);
            break;
            
        case 16: // TC_SMPTE_2084
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ);
            break;
            
        case 17: // TC_HLG
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_TransferFunction,
                                kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG);
            break;
            
        default:
            Log(LOG_W, @"Unsupported transfer_characteristics value: %d", seqHeader->color_config.transfer_characteristics);
            break;
    }
    
    switch (seqHeader->color_config.matrix_coefficients) {
        case 1: // MC_BT_709
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_YCbCrMatrix,
                                kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2);
            break;
            
        case 6: // MC_BT_601
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_YCbCrMatrix,
                                kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4);
            break;
            
        case 7: // MC_SMPTE_240
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_YCbCrMatrix,
                                kCMFormatDescriptionYCbCrMatrix_SMPTE_240M_1995);
            break;
            
        case 9: // MC_BT_2020_NCL
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_YCbCrMatrix,
                                kCMFormatDescriptionYCbCrMatrix_ITU_R_2020);
            break;
            
        default:
            Log(LOG_W, @"Unsupported matrix_coefficients value: %d", seqHeader->color_config.matrix_coefficients);
            break;
    }
    
    SET_EXTENSION(kCMFormatDescriptionExtension_FullRangeVideo, @(seqHeader->color_config.color_range == 1));
    
    // Progressive content
    SET_EXTENSION(kCMFormatDescriptionExtension_FieldCount, @(1));
    
    switch (seqHeader->color_config.chroma_sample_position) {
        case 1: // CSP_VERTICAL
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ChromaLocationTopField,
                                kCMFormatDescriptionChromaLocation_Left);
            break;
            
        case 2: // CSP_COLOCATED
            SET_CFSTR_EXTENSION(kCMFormatDescriptionExtension_ChromaLocationTopField,
                                kCMFormatDescriptionChromaLocation_TopLeft);
            break;
            
        default:
            Log(LOG_W, @"Unsupported chroma_sample_position value: %d", seqHeader->color_config.chroma_sample_position);
            break;
    }
    
    os_unfair_lock_lock(&_hdrLock);
    NSData *clli = contentLightLevelInfo;
    NSData *mdcv = masteringDisplayColorVolume;
    os_unfair_lock_unlock(&_hdrLock);

    if (clli) {
        SET_EXTENSION(kCMFormatDescriptionExtension_ContentLightLevelInfo, clli);
    }
    
    if (mdcv) {
        SET_EXTENSION(kCMFormatDescriptionExtension_MasteringDisplayColorVolume, mdcv);
    }
    
    NSData *av1C = [self getAv1CodecConfigurationBox:frameData];
    if (av1C == nil) {
        ff_cbs_fragment_free(&cbsFrag);
        ff_cbs_close(&cbsCtx);
        return nil;
    }
    
    // Referenced the VP9 code in Chrome that performs a similar function
    // https://source.chromium.org/chromium/chromium/src/+/main:media/gpu/mac/vt_config_util.mm;drc=977dc02c431b4979e34c7792bc3d646f649dacb4;l=155
    extensions[(__bridge NSString*)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] =
    @{
        @"av1C" : av1C,
    };
    extensions[@"BitsPerComponent"] = @(bitstreamCtx->bit_depth);
    
#undef SET_EXTENSION
#undef SET_CFSTR_EXTENSION
    
    // AV1 doesn't have a special format description function like H.264 and HEVC have, so we just use the generic one
    CMVideoFormatDescriptionRef newFormatDesc = NULL;
    OSStatus status = CMVideoFormatDescriptionCreate(kCFAllocatorDefault, kCMVideoCodecType_AV1,
                                                     bitstreamCtx->frame_width, bitstreamCtx->frame_height,
                                                     (__bridge CFDictionaryRef)extensions,
                                                     &newFormatDesc);
    if (status != noErr) {
        Log(LOG_E, @"Failed to create AV1 format description: %d", (int)status);
        newFormatDesc = NULL;
    }
    
    ff_cbs_fragment_free(&cbsFrag);
    ff_cbs_close(&cbsCtx);
    return newFormatDesc;
}

// This function must free data for bufferType == BUFFER_TYPE_PICDATA
- (int)submitDecodeBuffer:(unsigned char *)data length:(int)length bufferType:(int)bufferType decodeUnit:(PDECODE_UNIT)du
{
    OSStatus status;
    
    // Construct a new format description object each time we receive an IDR frame
    if (du->frameType == FRAME_TYPE_IDR) {
        if (bufferType != BUFFER_TYPE_PICDATA) {
            if ((bufferType == BUFFER_TYPE_VPS || bufferType == BUFFER_TYPE_SPS || bufferType == BUFFER_TYPE_PPS) &&
                data != NULL && length > NALU_START_PREFIX_SIZE) {
                // Add new parameter set into the parameter set array
                int startLen = (data[0] == 0 && data[1] == 0 && data[2] == 0x01) ? 3 : 4;
                if (length > startLen) {
                    [parameterSetBuffers addObject:[NSData dataWithBytes:&data[startLen] length:length - startLen]];
                }
            }
            
            // Data is NOT to be freed here. It's a direct usage of the caller's buffer.
            
            // No frame data to submit for these NALUs
            return DR_OK;
        }
        
        // Create the new format description when we get the first picture data buffer of an IDR frame.
        // This is the only way we know that there is no more CSD for this frame.
        //
        // NB: This logic depends on the fact that we submit all picture data in one buffer!
        
        // Free the old format description
        if (formatDesc != NULL) {
            CFRelease(formatDesc);
            formatDesc = NULL;
        }
        
        if (videoFormat & VIDEO_FORMAT_MASK_H264) {
            size_t parameterSetCount = [parameterSetBuffers count];
            if (parameterSetCount > 0) {
                // Construct parameter set arrays for the format description
                const uint8_t* parameterSetPointers[parameterSetCount];
                size_t parameterSetSizes[parameterSetCount];
                for (size_t i = 0; i < parameterSetCount; i++) {
                    NSData* parameterSet = parameterSetBuffers[i];
                    parameterSetPointers[i] = parameterSet.bytes;
                    parameterSetSizes[i] = parameterSet.length;
                }
                
                Log(LOG_I, @"Constructing new H264 format description");
                status = CMVideoFormatDescriptionCreateFromH264ParameterSets(kCFAllocatorDefault,
                                                                             parameterSetCount,
                                                                             parameterSetPointers,
                                                                             parameterSetSizes,
                                                                             NAL_LENGTH_PREFIX_SIZE,
                                                                             &formatDesc);
                if (status != noErr) {
                    Log(LOG_E, @"Failed to create H264 format description: %d", (int)status);
                    formatDesc = NULL;
                }
            }
            
            // Free parameter set buffers after submission
            [parameterSetBuffers removeAllObjects];
        }
        else if (videoFormat & VIDEO_FORMAT_MASK_H265) {
            size_t parameterSetCount = [parameterSetBuffers count];
            if (parameterSetCount > 0) {
                // Construct parameter set arrays for the format description
                const uint8_t* parameterSetPointers[parameterSetCount];
                size_t parameterSetSizes[parameterSetCount];
                for (size_t i = 0; i < parameterSetCount; i++) {
                    NSData* parameterSet = parameterSetBuffers[i];
                    parameterSetPointers[i] = parameterSet.bytes;
                    parameterSetSizes[i] = parameterSet.length;
                }
                
                Log(LOG_I, @"Constructing new HEVC format description");
                
                NSMutableDictionary* videoFormatParams = [[NSMutableDictionary alloc] init];
                
                os_unfair_lock_lock(&_hdrLock);
                NSData *clli = contentLightLevelInfo;
                NSData *mdcv = masteringDisplayColorVolume;
                os_unfair_lock_unlock(&_hdrLock);

                if (clli) {
                    [videoFormatParams setObject:clli forKey:(__bridge NSString*)kCMFormatDescriptionExtension_ContentLightLevelInfo];
                }
                
                if (mdcv) {
                    [videoFormatParams setObject:mdcv forKey:(__bridge NSString*)kCMFormatDescriptionExtension_MasteringDisplayColorVolume];
                }
                
                status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(kCFAllocatorDefault,
                                                                             parameterSetCount,
                                                                             parameterSetPointers,
                                                                             parameterSetSizes,
                                                                             NAL_LENGTH_PREFIX_SIZE,
                                                                             (__bridge CFDictionaryRef)videoFormatParams,
                                                                             &formatDesc);
                
                if (status != noErr) {
                    Log(LOG_E, @"Failed to create HEVC format description: %d", (int)status);
                    formatDesc = NULL;
                }
            }
            
            // Free parameter set buffers after submission
            [parameterSetBuffers removeAllObjects];
        }
        else if (videoFormat & VIDEO_FORMAT_MASK_AV1) {
            if (data != NULL && length > 0) {
                NSData* fullFrameData = [NSData dataWithBytesNoCopy:data length:length freeWhenDone:NO];
                
                Log(LOG_I, @"Constructing new AV1 format description");
                formatDesc = [self createAV1FormatDescriptionForIDRFrame:fullFrameData];
            }
        }
        else {
            // Unsupported codec!
            abort();
        }
    }
    
    if (data == NULL || length <= 0 || formatDesc == NULL) {
        // Can't decode if we haven't gotten our parameter sets yet or buffer is empty
        free(data);
        return DR_NEED_IDR;
    }
    
    // Check for previous decoder errors before doing anything
    if (displayLayer == nil || displayLayer.status == AVQueuedSampleBufferRenderingStatusFailed) {
        Log(LOG_E, @"Display layer rendering failed: %@", displayLayer.error);
        
        // Recreate the display layer. We are already on the main thread,
        // so this is safe to do right here.
        [self reinitializeDisplayLayer];
        
        // Request an IDR frame to initialize the new decoder
        free(data);
        return DR_NEED_IDR;
    }
    
    // Now we're decoding actual frame data here
    CMBlockBufferRef frameBlockBuffer = NULL;
    CMBlockBufferRef dataBlockBuffer = NULL;
    
    status = CMBlockBufferCreateWithMemoryBlock(NULL, data, length, kCFAllocatorDefault, NULL, 0, length, 0, &dataBlockBuffer);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferCreateWithMemoryBlock failed: %d", (int)status);
        free(data);
        return DR_NEED_IDR;
    }
    
    // From now on, CMBlockBuffer owns the data pointer and will free it when it's dereferenced
    
    status = CMBlockBufferCreateEmpty(NULL, 0, 0, &frameBlockBuffer);
    if (status != noErr) {
        Log(LOG_E, @"CMBlockBufferCreateEmpty failed: %d", (int)status);
        CFRelease(dataBlockBuffer);
        return DR_NEED_IDR;
    }
    
    // H.264 and HEVC formats require NAL prefix fixups from Annex B to length-delimited
    if (videoFormat & (VIDEO_FORMAT_MASK_H264 | VIDEO_FORMAT_MASK_H265)) {
        enum { kStackNaluCapacity = 32 };
        AnnexBNaluSlice stackSlices[kStackNaluCapacity];
        AnnexBNaluSlice *slices = stackSlices;
        size_t sliceCount = 0;
        size_t sliceCapacity = kStackNaluCapacity;
        BOOL scanOk = YES;

        int lastOffset = -1;
        if (length > NALU_START_PREFIX_SIZE) {
            const unsigned char *searchEnd = data + length - 1;
            const unsigned char *p = data + 2;
            while (p < searchEnd) {
                const unsigned char *hit = (const unsigned char *)memchr(p, 0x01, (size_t)(searchEnd - p));
                if (hit == NULL) {
                    break;
                }
                if (hit[-2] == 0 && hit[-1] == 0) {
                    int offset = (int)(hit - 2 - data);
                    if (lastOffset != -1) {
                        int dataLength = offset - lastOffset - NALU_START_PREFIX_SIZE;
                        if (dataLength > 0 && !AppendAnnexBNaluSlice(&slices, stackSlices, &sliceCount, &sliceCapacity, lastOffset, dataLength)) {
                            scanOk = NO;
                            break;
                        }
                    }
                    lastOffset = offset;
                }
                // Any 0x01 byte cannot be followed by 0x00 0x00 at hit[0], so the next start code's
                // 0x01 cannot appear before hit + 3.
                p = hit + 3;
            }
        }

        if (scanOk && lastOffset != -1) {
            int dataLength = length - lastOffset - NALU_START_PREFIX_SIZE;
            if (dataLength > 0 && !AppendAnnexBNaluSlice(&slices, stackSlices, &sliceCount, &sliceCapacity, lastOffset, dataLength)) {
                scanOk = NO;
            }
        }

        if (!scanOk || sliceCount == 0) {
            if (slices != stackSlices) {
                free(slices);
            }
            CFRelease(dataBlockBuffer);
            CFRelease(frameBlockBuffer);
            return DR_NEED_IDR;
        }

        BOOL framedOk = YES;
        if (sliceCount == 1) {
            framedOk = [self updateAnnexBBufferForRange:frameBlockBuffer
                                              dataBlock:dataBlockBuffer
                                                 offset:slices[0].offset
                                                 length:slices[0].dataLength + NALU_START_PREFIX_SIZE];
        } else {
            size_t prefixBufferSize = sliceCount * NAL_LENGTH_PREFIX_SIZE;
            uint8_t *prefixBuffer = (uint8_t *)malloc(prefixBufferSize);
            if (prefixBuffer == NULL) {
                framedOk = NO;
            } else {
                for (size_t i = 0; i < sliceCount; i++) {
                    uint32_t dataLength = (uint32_t)slices[i].dataLength;
                    uint8_t *dst = prefixBuffer + i * NAL_LENGTH_PREFIX_SIZE;
                    dst[0] = (uint8_t)(dataLength >> 24);
                    dst[1] = (uint8_t)(dataLength >> 16);
                    dst[2] = (uint8_t)(dataLength >> 8);
                    dst[3] = (uint8_t)dataLength;
                }

                CMBlockBufferRef prefixBlockBuffer = NULL;
                status = CMBlockBufferCreateWithMemoryBlock(NULL,
                                                            prefixBuffer,
                                                            prefixBufferSize,
                                                            kCFAllocatorDefault,
                                                            NULL,
                                                            0,
                                                            prefixBufferSize,
                                                            0,
                                                            &prefixBlockBuffer);
                if (status != noErr) {
                    Log(LOG_E, @"CMBlockBufferCreateWithMemoryBlock (prefix) failed: %d", (int)status);
                    free(prefixBuffer);
                    framedOk = NO;
                } else {
                    for (size_t i = 0; i < sliceCount; i++) {
                        status = CMBlockBufferAppendBufferReference(frameBlockBuffer,
                                                                    prefixBlockBuffer,
                                                                    i * NAL_LENGTH_PREFIX_SIZE,
                                                                    NAL_LENGTH_PREFIX_SIZE,
                                                                    0);
                        if (status != noErr) {
                            Log(LOG_E, @"CMBlockBufferAppendBufferReference (prefix) failed: %d", (int)status);
                            framedOk = NO;
                            break;
                        }
                        status = CMBlockBufferAppendBufferReference(frameBlockBuffer,
                                                                    dataBlockBuffer,
                                                                    (size_t)slices[i].offset + NALU_START_PREFIX_SIZE,
                                                                    (size_t)slices[i].dataLength,
                                                                    0);
                        if (status != noErr) {
                            Log(LOG_E, @"CMBlockBufferAppendBufferReference (NALU) failed: %d", (int)status);
                            framedOk = NO;
                            break;
                        }
                    }
                    CFRelease(prefixBlockBuffer);
                }
            }
        }

        if (slices != stackSlices) {
            free(slices);
        }
        if (!framedOk) {
            CFRelease(dataBlockBuffer);
            CFRelease(frameBlockBuffer);
            return DR_NEED_IDR;
        }
    }
    else {
        // For formats that require no length-changing fixups, just append a reference to the raw data block
        status = CMBlockBufferAppendBufferReference(frameBlockBuffer, dataBlockBuffer, 0, length, 0);
        if (status != noErr) {
            Log(LOG_E, @"CMBlockBufferAppendBufferReference failed: %d", (int)status);
            CFRelease(dataBlockBuffer);
            CFRelease(frameBlockBuffer);
            return DR_NEED_IDR;
        }
    }
    
    if (CMBlockBufferIsEmpty(frameBlockBuffer) || CMBlockBufferGetDataLength(frameBlockBuffer) == 0) {
        CFRelease(dataBlockBuffer);
        CFRelease(frameBlockBuffer);
        return DR_NEED_IDR;
    }
        
    CMSampleBufferRef sampleBuffer;
    
    CMSampleTimingInfo sampleTiming = {kCMTimeInvalid, CMTimeMake(du->presentationTimeUs, 1000000), kCMTimeInvalid};
    
    status = CMSampleBufferCreateReady(kCFAllocatorDefault,
                                  frameBlockBuffer,
                                  formatDesc, 1, 1,
                                  &sampleTiming, 0, NULL,
                                  &sampleBuffer);
    if (status != noErr) {
        Log(LOG_E, @"CMSampleBufferCreate failed: %d", (int)status);
        CFRelease(dataBlockBuffer);
        CFRelease(frameBlockBuffer);
        return DR_NEED_IDR;
    }

    // Enqueue the next frame
    [self->displayLayer enqueueSampleBuffer:sampleBuffer];
    
    if (du->frameType == FRAME_TYPE_IDR) {
        // Ensure the layer is visible now
        self->displayLayer.hidden = NO;
        
        // The display link callback tells the screen once it has let go of the render lock
        self->_showedKeyFrame = YES;
    }
    
    // Dereference the buffers
    CFRelease(dataBlockBuffer);
    CFRelease(frameBlockBuffer);
    CFRelease(sampleBuffer);
    
    return DR_OK;
}

- (void)setHdrMode:(BOOL)enabled {
    SS_HDR_METADATA hdrMetadata;
    
    BOOL hasMetadata = enabled && LiGetHdrMetadata(&hdrMetadata);
    BOOL metadataChanged = NO;
    
    if (hasMetadata && hdrMetadata.displayPrimaries[0].x != 0 && hdrMetadata.maxDisplayLuminance != 0) {
        // This data is all in big-endian
        struct {
          vector_ushort2 primaries[3];
          vector_ushort2 white_point;
          uint32_t luminance_max;
          uint32_t luminance_min;
        } __attribute__((packed, aligned(4))) mdcv;

        // mdcv is in GBR order while SS_HDR_METADATA is in RGB order
        mdcv.primaries[0].x = __builtin_bswap16(hdrMetadata.displayPrimaries[1].x);
        mdcv.primaries[0].y = __builtin_bswap16(hdrMetadata.displayPrimaries[1].y);
        mdcv.primaries[1].x = __builtin_bswap16(hdrMetadata.displayPrimaries[2].x);
        mdcv.primaries[1].y = __builtin_bswap16(hdrMetadata.displayPrimaries[2].y);
        mdcv.primaries[2].x = __builtin_bswap16(hdrMetadata.displayPrimaries[0].x);
        mdcv.primaries[2].y = __builtin_bswap16(hdrMetadata.displayPrimaries[0].y);

        mdcv.white_point.x = __builtin_bswap16(hdrMetadata.whitePoint.x);
        mdcv.white_point.y = __builtin_bswap16(hdrMetadata.whitePoint.y);

        // These luminance values are in 10000ths of a nit
        mdcv.luminance_max = __builtin_bswap32((uint32_t)hdrMetadata.maxDisplayLuminance * 10000);
        mdcv.luminance_min = __builtin_bswap32(hdrMetadata.minDisplayLuminance);

        NSData* newMdcv = [NSData dataWithBytes:&mdcv length:sizeof(mdcv)];
        os_unfair_lock_lock(&_hdrLock);
        if (masteringDisplayColorVolume == nil || ![newMdcv isEqualToData:masteringDisplayColorVolume]) {
            masteringDisplayColorVolume = newMdcv;
            metadataChanged = YES;
        }
        os_unfair_lock_unlock(&_hdrLock);
    }
    else {
        os_unfair_lock_lock(&_hdrLock);
        if (masteringDisplayColorVolume != nil) {
            masteringDisplayColorVolume = nil;
            metadataChanged = YES;
        }
        os_unfair_lock_unlock(&_hdrLock);
    }
    
    if (hasMetadata && hdrMetadata.maxContentLightLevel != 0 && hdrMetadata.maxFrameAverageLightLevel != 0) {
        // This data is all in big-endian
        struct {
            uint16_t max_content_light_level;
            uint16_t max_frame_average_light_level;
        } __attribute__((packed, aligned(2))) cll;

        cll.max_content_light_level = __builtin_bswap16(hdrMetadata.maxContentLightLevel);
        cll.max_frame_average_light_level = __builtin_bswap16(hdrMetadata.maxFrameAverageLightLevel);

        NSData* newCll = [NSData dataWithBytes:&cll length:sizeof(cll)];
        os_unfair_lock_lock(&_hdrLock);
        if (contentLightLevelInfo == nil || ![newCll isEqualToData:contentLightLevelInfo]) {
            contentLightLevelInfo = newCll;
            metadataChanged = YES;
        }
        os_unfair_lock_unlock(&_hdrLock);
    }
    else {
        os_unfair_lock_lock(&_hdrLock);
        if (contentLightLevelInfo != nil) {
            contentLightLevelInfo = nil;
            metadataChanged = YES;
        }
        os_unfair_lock_unlock(&_hdrLock);
    }
    
    // If the metadata changed, request an IDR frame to re-create the CMVideoFormatDescription
    if (metadataChanged) {
        LiRequestIdrFrame();
    }
}

@end
