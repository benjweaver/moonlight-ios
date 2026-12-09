//
//  RelativeTouchHandler.h
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "StreamView.h"

NS_ASSUME_NONNULL_BEGIN

@interface RelativeTouchHandler : UIResponder

// Three-finger swipes: 0 = Off, 1 = Mac (Spaces), 2 = Windows (Virtual desktops)
@property (nonatomic, assign) NSInteger swipeGestures;
// Pointer speed multiplier (default 1.0)
@property (nonatomic, assign) CGFloat pointerSensitivity;

-(id)initWithView:(StreamView*)view;
-(void)stopInertia;

@end

NS_ASSUME_NONNULL_END
