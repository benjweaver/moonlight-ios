//
//  LoadingFrameViewController.h
//  Moonlight
//
//  Created by Diego Waxemberg on 2/24/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//
//  Covers the screen while Moonlight waits on a computer (connecting, pairing, adding one,
//  testing the network). On iOS it's a small card that says what Moonlight is doing.
//

#import <UIKit/UIKit.h>

@interface LoadingFrameViewController : UIViewController

- (void)showLoadingFrame:(void (^)(void))completion;

- (void)dismissLoadingFrame:(void (^)(void))completion;

- (BOOL)isShown;

// What Moonlight is waiting for, such as "Connecting…". Set it before showing the frame.
@property (copy, nonatomic) NSString *statusText;

@property (weak, nonatomic) IBOutlet UIActivityIndicatorView *loadingSpinner;
@end
