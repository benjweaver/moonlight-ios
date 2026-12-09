//
//  Connection.h
//  Moonlight
//
//  Created by Diego Waxemberg on 1/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "VideoDecoderRenderer.h"
#import "StreamConfiguration.h"

#define CONN_TEST_SERVER "ios.conntest.moonlight-stream.org"

typedef struct {
    CFTimeInterval startTime;
    CFTimeInterval endTime;
    int totalFrames;
    int receivedFrames;
    int networkDroppedFrames;
    int totalHostProcessingLatency;
    int framesWithHostProcessingLatency;
    int maxHostProcessingLatency;
    int minHostProcessingLatency;
} video_stats_t;

// Posted on the main queue when a connection that was handed to moonlight-common-c has fully
// stopped, before the next connection can start. What a host is told once per session (controller
// arrivals, motion reports) starts over from here.
extern NSString* const ConnectionDidStopNotification;

// One connection to the host through moonlight-common-c, which runs one at a time: starts and
// stops run in the order they were asked for, so a connection never starts until every connection
// asked to stop before it has stopped. Its callbacks reach the screen (held weakly) only while it is
// the library's connection and no stop has been asked for.
@interface Connection : NSOperation <NSStreamDelegate>

-(id) initWithConfig:(StreamConfiguration*)config renderer:(VideoDecoderRenderer*)myRenderer connectionCallbacks:(id<ConnectionCallbacks>)callbacks;
// Stops the connection, or keeps it from starting. Safe from any thread, including from inside its
// callbacks, and more than once. Once this returns, no new callback reaches the screen.
-(void) terminate;
// The same, then runs completion on the main queue once the connection is fully down (or never
// started), so the next one can start then and not before. Completion may be nil.
-(void) terminateWithCompletion:(dispatch_block_t)completion;
-(void) main;
-(BOOL) getVideoStats:(video_stats_t*)stats;
-(NSString*) getActiveCodecName;
// The library's round-trip estimate, only while this connection is up
-(BOOL) getEstimatedRtt:(uint32_t*)rtt variance:(uint32_t*)variance;

// Runs block on a background queue once every connection asked to stop so far has stopped
+(void) afterPendingStops:(dispatch_block_t)block;
// Changes just before each connection is handed to moonlight-common-c, so what is sent to a host
// once per session can be tagged with the session it went to
+(uint32_t) sessionGeneration;
+(BOOL) isAudioMuted;
+(void) setAudioMuted:(BOOL)muted;
+(void) beginReconnectAudioReuse;
+(void) endReconnectAudioReuse;

@end
