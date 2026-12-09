//
//  StreamManager.h
//  Moonlight
//
//  Created by Diego Waxemberg on 10/20/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamConfiguration.h"
#import "Connection.h"

// Asks the host to start or resume the app, then makes the connection. Holds the screen
// (the callbacks) and the render view weakly.
@interface StreamManager : NSOperation

// Skips the redundant /serverinfo query when reconnecting an active session (rotation/resize),
// falling back cleanly to the full handshake if fast resume fails.
@property (nonatomic, assign) BOOL fastReconnect;

- (id) initWithConfig:(StreamConfiguration*)config renderView:(UIView*)view connectionCallbacks:(id<ConnectionCallbacks>)callback;

// Stops the stream for good, from any thread: stops its connection if it has one, and otherwise
// keeps it from making one, ending any wait on the host at once. After a stop (or cancel), the
// manager no longer reports a launch failure. Safe to call more than once.
- (void) stopStream;
// The same, then runs completion on the main queue once the stream is fully down: its connection
// has stopped, or it is certain never to make one. A stream started after this completion runs
// never overlaps this one. (A stream started earlier waits for this one internally anyway.)
- (void) stopStreamWithCompletion:(dispatch_block_t)completion;

- (NSString*) getStatsOverlayText;

@end
