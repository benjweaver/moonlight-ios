//
//  AbsoluteTouchHandler.h
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "StreamView.h"

NS_ASSUME_NONNULL_BEGIN

@interface AbsoluteTouchHandler : UIResponder

// 0 = off, 1 = Mac host shortcuts, 2 = Windows host shortcuts
@property (nonatomic) NSInteger swipeGestures;

-(id)initWithView:(StreamView*)view;

@end

NS_ASSUME_NONNULL_END
