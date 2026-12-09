//
//  StreamManager.m
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamManager.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Utils.h"

#import "StreamView.h"
#import "ServerInfoResponse.h"
#import "HttpResponse.h"
#import "HttpRequest.h"
#import "IdManager.h"

#include <Limelight.h>

// Entered while a launch or resume request is with a host, and left when its answer arrives, even
// for a stream that was cancelled meanwhile. HttpManager can't take a request back, so the host may
// still start the app and set up a session; the next stream waits for that answer before asking
// the host anything, so the two don't race.
static dispatch_group_t sLaunchRequestsInFlight;

@implementation StreamManager {
    // Shared with the screen, which reads what main fills in (the host's platform, for one)
    StreamConfiguration* _config;

    // Both held weakly: a manager still finishing a request for a screen that has closed keeps
    // neither alive. Only used on the main queue.
    __weak UIView* _renderView;
    __weak id<ConnectionCallbacks> _callbacks;

    // Guards everything below
    NSLock* _lock;
    // Made on the main queue once the host has started the app
    Connection* _connection;
    // Set by cancel or stopStream: no connection is made from then on, and nothing more is sent to
    // the screen
    BOOL _stopRequested;
    // main has begun asking the host for the stream
    BOOL _launchStarted;
    // and has since finished without a connection, or the main queue has made one
    BOOL _launchEnded;
    // Stop completions waiting for _launchEnded
    NSMutableArray<dispatch_block_t>* _pendingStopCompletions;
    // What main is waiting on (a host request, or an earlier stream's stop), signaled by a stop so
    // the wait ends at once
    dispatch_semaphore_t _wake;
}

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callbacks {
    self = [super init];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sLaunchRequestsInFlight = dispatch_group_create();
    });
    _config = config;
    _renderView = view;
    _callbacks = callbacks;
    _lock = [[NSLock alloc] init];
    _pendingStopCompletions = [[NSMutableArray alloc] init];
    _config.riKey = [Utils randomBytes:16];
    _config.riKeyId = arc4random();
    return self;
}

- (BOOL)stopRequested {
    [_lock lock];
    BOOL stopRequested = _stopRequested;
    [_lock unlock];
    return stopRequested;
}

// Blocks this operation's thread until block calls its argument, or until a stop. Returns NO if the
// stream was stopped.
- (BOOL)waitFor:(void (^)(dispatch_block_t done))block {
    dispatch_semaphore_t wake = dispatch_semaphore_create(0);
    [_lock lock];
    if (_stopRequested) {
        [_lock unlock];
        return NO;
    }
    _wake = wake;
    [_lock unlock];

    block(^{
        dispatch_semaphore_signal(wake);
    });
    dispatch_semaphore_wait(wake, DISPATCH_TIME_FOREVER);

    [_lock lock];
    _wake = nil;
    BOOL stopRequested = _stopRequested;
    [_lock unlock];
    return !stopRequested;
}

// Runs a host request without holding this operation past a stop: the request runs on a queue of
// its own, and a stop ends the wait for it. Returns NO if the stream was stopped, in which case
// the response must not be used.
- (BOOL)executeRequest:(HttpRequest*)request withManager:(HttpManager*)hMan launch:(BOOL)launch {
    return [self waitFor:^(dispatch_block_t done) {
        if (launch) {
            dispatch_group_enter(sLaunchRequestsInFlight);
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [hMan executeRequestSynchronously:request];
            if (launch) {
                dispatch_group_leave(sLaunchRequestsInFlight);
            }
            done();
        });
    }];
}

// Every way out of main that doesn't make a connection goes through here
- (void)endLaunch {
    [_lock lock];
    _launchEnded = YES;
    NSArray<dispatch_block_t>* completions = [_pendingStopCompletions copy];
    [_pendingStopCompletions removeAllObjects];
    [_lock unlock];
    for (dispatch_block_t completion in completions) {
        dispatch_async(dispatch_get_main_queue(), completion);
    }
}

// Tells the screen the launch failed, on the main queue, unless the stream was stopped first. The
// screen cancels and stops on the main queue, so once it has, this can't reach it.
- (void)reportLaunchFailure:(NSString*)message {
    [self endLaunch];
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self stopRequested]) {
            Log(LOG_I, @"Not reporting a launch failure for a stream that was stopped: %@", message);
            return;
        }
        [self->_callbacks launchFailed:message];
    });
}

- (void)main {
    // A stream that was stopped or taken off the screen by now doesn't start
    [_lock lock];
    BOOL stopRequested = _stopRequested;
    _launchStarted = !stopRequested;
    [_lock unlock];
    if (stopRequested) {
        return;
    }

    // Let an earlier stream finish with the host first: its connection stopping (moonlight-common-c
    // runs one at a time, and a host may turn down a second session), and any launch request it
    // left with the host. Usually nothing is pending and this goes on at once.
    BOOL waited = [self waitFor:^(dispatch_block_t done) {
        [Connection afterPendingStops:^{
            dispatch_group_notify(sLaunchRequestsInFlight, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), done);
        }];
    }];
    if (!waited) {
        [self endLaunch];
        return;
    }

    [CryptoManager generateKeyPairUsingSSL];

    HttpManager* hMan = [[HttpManager alloc] initWithAddress:_config.host httpsPort:_config.httpsPort
                                                     serverCert:_config.serverCert];

    if (_fastReconnect && _config.appVersion.length > 0 && _config.serverCert != nil && _config.httpsPort > 0) {
        NSString* fastSessionUrl = nil;
        BOOL stopped = NO;
        if ([self tryFastResume:hMan receiveSessionUrl:&fastSessionUrl stopped:&stopped]) {
            if ([self stopRequested]) {
                [self endLaunch];
                return;
            }
            _config.rtspSessionUrl = fastSessionUrl;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self makeConnection];
            });
            return;
        }
        if (stopped) {
            return;
        }
        Log(LOG_I, @"Fast reconnect resume skipped/rejected by host; falling back to full serverinfo handshake");
    }

    ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
    if (![self executeRequest:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]
                  withManager:hMan launch:NO]) {
        [self endLaunch];
        return;
    }
    NSString* pairStatus = [serverInfoResp getStringTag:@"PairStatus"];
    NSString* appversion = [serverInfoResp getStringTag:@"appversion"];
    NSString* gfeVersion = [serverInfoResp getStringTag:@"GfeVersion"];
    NSString* serverState = [serverInfoResp getStringTag:@"state"];
    if (![serverInfoResp isStatusOk]) {
        [self reportLaunchFailure:serverInfoResp.statusMessage];
        return;
    }
    else if (pairStatus == NULL || appversion == NULL || serverState == NULL) {
        [self reportLaunchFailure:@"Failed to connect to PC"];
        return;
    }

    if (![pairStatus isEqualToString:@"1"]) {
        // Not paired
        [self reportLaunchFailure:@"Device not paired to PC"];
        return;
    }

    // Only perform this check on GFE (as indicated by MJOLNIR in state value)
    if ((_config.width > 4096 || _config.height > 4096) && [serverState containsString:@"MJOLNIR"]) {
        // Pascal added support for 8K HEVC encoding support. Maxwell 2 could encode HEVC but only up to 4K.
        // We can't directly identify Pascal, but we can look for HEVC Main10 which was added in the same generation.
        NSString* codecSupport = [serverInfoResp getStringTag:@"ServerCodecModeSupport"];
        if (codecSupport == nil || !([codecSupport intValue] & 0x200)) {
            [self reportLaunchFailure:@"Your host PC's GPU doesn't support streaming video resolutions over 4K."];
            return;
        }
    }

    // Populate the config's version fields from serverinfo
    _config.appVersion = appversion;
    NSString* hostPlatform = [[serverInfoResp getStringTag:@"HostPlatform"] trim];
    if (hostPlatform.length > 0) {
        _config.hostPlatform = hostPlatform.lowercaseString;
    }
    _config.gfeVersion = gfeVersion;

    // The last point at which a stopped stream leaves nothing behind on the host
    if ([self stopRequested]) {
        [self endLaunch];
        return;
    }

    // resumeApp and launchApp handle reporting the failure
    NSString* sessionUrl;
    if ([serverState hasSuffix:@"_SERVER_BUSY"]) {
        // App already running, resume it
        if (![self resumeApp:hMan receiveSessionUrl:&sessionUrl]) {
            return;
        }
    } else {
        // Start app
        if (![self launchApp:hMan receiveSessionUrl:&sessionUrl]) {
            return;
        }
    }

    // Populate RTSP session URL from launch/resume response
    _config.rtspSessionUrl = sessionUrl;

    // Initializing the renderer must be done on the main thread
    dispatch_async(dispatch_get_main_queue(), ^{
        [self makeConnection];
    });
}

// On the main queue, once the host has started the app
- (void)makeConnection {
    UIView* renderView = _renderView;
    id<ConnectionCallbacks> callbacks = _callbacks;
    [_lock lock];
    if (_stopRequested || renderView == nil || callbacks == nil) {
        [_lock unlock];
        // Stopped while the host was starting the app. The app stays running on the host, as it
        // does after any stream ends, and the host drops the session it set up when no client
        // connects to it.
        Log(LOG_I, @"Not connecting a stream that was stopped while the host started it");
        [self endLaunch];
        return;
    }
    VideoDecoderRenderer* renderer = [[VideoDecoderRenderer alloc] initWithView:renderView callbacks:callbacks streamAspectRatio:(float)_config.width / (float)_config.height useFramePacing:_config.useFramePacing];
    _connection = [[Connection alloc] initWithConfig:_config renderer:renderer connectionCallbacks:callbacks];
    _launchEnded = YES;
    NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
    [opQueue addOperation:_connection];
    [_lock unlock];
}

- (void)cancel {
    [super cancel];
    [self requestStopWithCompletion:nil];
}

- (void) stopStream
{
    [self requestStopWithCompletion:nil];
}

- (void) stopStreamWithCompletion:(dispatch_block_t)completion
{
    [self requestStopWithCompletion:completion ?: ^{}];
}

- (void)requestStopWithCompletion:(dispatch_block_t)completion {
    [_lock lock];
    _stopRequested = YES;
    dispatch_semaphore_t wake = _wake;
    Connection* connection = _connection;
    BOOL waitForLaunch = connection == nil && _launchStarted && !_launchEnded;
    if (waitForLaunch && completion != nil) {
        // main is still asking the host; it gives up at the wake below or at its next step
        [_pendingStopCompletions addObject:completion];
    }
    [_lock unlock];

    if (wake != nil) {
        dispatch_semaphore_signal(wake);
    }
    if (connection != nil) {
        [connection terminateWithCompletion:completion];
    }
    else if (completion != nil && !waitForLaunch) {
        // Never started, or done without a connection; if main runs later it returns at once
        dispatch_async(dispatch_get_main_queue(), completion);
    }
}

- (BOOL) launchApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* launchResp = [[HttpResponse alloc] init];
    if (![self executeRequest:[HttpRequest requestForResponse:launchResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"launch" config:_config]]
                  withManager:hMan launch:YES]) {
        [self endLaunch];
        return FALSE;
    }
    NSString *gameSession = [launchResp getStringTag:@"gamesession"];
    if (![launchResp isStatusOk]) {
        [self reportLaunchFailure:launchResp.statusMessage];
        Log(LOG_E, @"Failed Launch Response: %@", launchResp.statusMessage);
        return FALSE;
    } else if (gameSession == NULL || [gameSession isEqualToString:@"0"]) {
        [self reportLaunchFailure:@"Failed to launch app"];
        Log(LOG_E, @"Failed to parse game session");
        return FALSE;
    }

    *sessionUrl = [launchResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (BOOL) resumeApp:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl {
    HttpResponse* resumeResp = [[HttpResponse alloc] init];
    if (![self executeRequest:[HttpRequest requestForResponse:resumeResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"resume" config:_config]]
                  withManager:hMan launch:YES]) {
        [self endLaunch];
        return FALSE;
    }
    NSString* resume = [resumeResp getStringTag:@"resume"];
    if (![resumeResp isStatusOk]) {
        [self reportLaunchFailure:resumeResp.statusMessage];
        Log(LOG_E, @"Failed Resume Response: %@", resumeResp.statusMessage);
        return FALSE;
    } else if (resume == NULL || [resume isEqualToString:@"0"]) {
        [self reportLaunchFailure:@"Failed to resume app"];
        Log(LOG_E, @"Failed to parse resume response");
        return FALSE;
    }

    *sessionUrl = [resumeResp getStringTag:@"sessionUrl0"];
    return TRUE;
}

- (BOOL) tryFastResume:(HttpManager*)hMan receiveSessionUrl:(NSString**)sessionUrl stopped:(BOOL*)stopped {
    HttpResponse* resumeResp = [[HttpResponse alloc] init];
    if (![self executeRequest:[HttpRequest requestForResponse:resumeResp withUrlRequest:[hMan newLaunchOrResumeRequest:@"resume" config:_config]]
                  withManager:hMan launch:YES]) {
        [self endLaunch];
        *stopped = YES;
        return FALSE;
    }
    NSString* resume = [resumeResp getStringTag:@"resume"];
    if (![resumeResp isStatusOk] || resume == NULL || [resume isEqualToString:@"0"]) {
        *stopped = NO;
        return FALSE;
    }
    *sessionUrl = [resumeResp getStringTag:@"sessionUrl0"];
    *stopped = NO;
    return TRUE;
}

- (NSString*) getStatsOverlayText {
    video_stats_t stats;

    [_lock lock];
    Connection* connection = _connection;
    [_lock unlock];
    if (!connection) {
        return nil;
    }

    if (![connection getVideoStats:&stats]) {
        return nil;
    }

    uint32_t rtt, variance;
    NSString* latencyString;
    if ([connection getEstimatedRtt:&rtt variance:&variance]) {
        latencyString = [NSString stringWithFormat:@"%u ms (variance: %u ms)", rtt, variance];
    }
    else {
        latencyString = @"N/A";
    }

    NSString* hostProcessingString;
    if (stats.framesWithHostProcessingLatency != 0) {
        hostProcessingString = [NSString stringWithFormat:@"\nHost processing latency min/max/avg: %.1f/%.1f/%.1f ms",
                                stats.minHostProcessingLatency / 10.f,
                                stats.maxHostProcessingLatency / 10.f,
                                (float)stats.totalHostProcessingLatency / stats.framesWithHostProcessingLatency / 10.f];
    }
    else {
        hostProcessingString = @"";
    }

    float interval = stats.endTime - stats.startTime;
    return [NSString stringWithFormat:@"Video stream: %dx%d %.2f FPS (Codec: %@)\nFrames dropped by your network connection: %.2f%%\nAverage network latency: %@%@",
            _config.width,
            _config.height,
            stats.totalFrames / interval,
            [connection getActiveCodecName],
            stats.networkDroppedFrames / interval,
            latencyString,
            hostProcessingString];
}

@end
