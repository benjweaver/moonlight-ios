//
//  LoadingFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 2/24/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import "LoadingFrameViewController.h"
#import "AppDelegate.h"

@implementation LoadingFrameViewController {
    BOOL presented;
#if !TARGET_OS_TV
    UILabel* _statusLabel;
    NSUInteger _showAttempt;
#endif
};

- (void)viewDidLoad {
    [super viewDidLoad];
#if TARGET_OS_TV
    // center the loading spinner
    self.loadingSpinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
#else
    [self buildCard];
#endif
}

#if !TARGET_OS_TV
// A small card in the middle of the screen: a spinner and what Moonlight is doing. The screen
// behind stays visible, and touches on it are held until the work is done.
- (void)buildCard {
    self.view.backgroundColor = [UIColor clearColor];
    [self.loadingSpinner removeFromSuperview];
    
    UIVisualEffectView* card = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial]];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.layer.cornerRadius = 16; // Theme.Radius.card
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    
    UIActivityIndicatorView* spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    [spinner startAnimating];
    
    _statusLabel = [[UILabel alloc] init];
    _statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _statusLabel.adjustsFontForContentSizeCategory = YES;
    _statusLabel.textColor = [UIColor labelColor];
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    _statusLabel.numberOfLines = 0;
    
    UIStackView* stack = [[UIStackView alloc] initWithArrangedSubviews:@[spinner, _statusLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12; // Theme.Space.medium
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card.contentView addSubview:stack];
    [self.view addSubview:card];
    
    UILayoutGuide* margins = self.view.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [card.widthAnchor constraintGreaterThanOrEqualToConstant:200],
        [card.widthAnchor constraintLessThanOrEqualToConstant:360],
        [card.leadingAnchor constraintGreaterThanOrEqualToAnchor:margins.leadingAnchor],
        [card.trailingAnchor constraintLessThanOrEqualToAnchor:margins.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:card.contentView.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:card.contentView.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor constant:-24],
    ]];
    
    // VoiceOver stays on the card while it shows
    self.view.accessibilityViewIsModal = YES;
}
#endif

- (void)setStatusText:(NSString *)statusText {
    _statusText = [statusText copy];
#if !TARGET_OS_TV
    _statusLabel.text = _statusText.length > 0 ? _statusText : @"Loading…";
#endif
}

- (UIViewController*) activeViewController {
    UIViewController *topController = ((AppDelegate*)[UIApplication sharedApplication].delegate).window.rootViewController;
    
    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }
    
    return topController;
}

- (void)showLoadingFrame:(void (^)(void))completion {
    if (!presented) {
        Log(LOG_I, @"Loading frame presenting start");
        presented = YES;
#if !TARGET_OS_TV
        [self loadViewIfNeeded];
        self.statusText = self.statusText;
#endif
#if !TARGET_OS_TV
        // The work waiting on the card runs once: when the card is up, or without it if UIKit
        // turns the presentation down (as it can while the screen under it is still moving, such
        // as when the stream screen leaves). Its completion never runs then, and the card would
        // stay "shown" forever, holding up every later card.
        NSUInteger attempt = ++_showAttempt;
        __block BOOL ran = NO;
        void (^runOnce)(void) = ^{
            if (!ran) {
                ran = YES;
                if (completion) {
                    completion();
                }
            }
        };
#endif
        [[self activeViewController] presentViewController:self animated:NO completion:^{
            Log(LOG_I, @"Loading frame presenting complete");
#if !TARGET_OS_TV
            if (!self->presented || attempt != self->_showAttempt) {
                // It came up late, after the work went on without it or was finished
                [self dismissViewControllerAnimated:NO completion:nil];
                return;
            }
            UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, self->_statusLabel);
            runOnce();
#else
            if (completion) {
                completion();
            }
#endif
        }];
#if !TARGET_OS_TV
        if (self.presentingViewController == nil && !self.isBeingPresented) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (attempt == self->_showAttempt && self.presentingViewController == nil && !ran) {
                    Log(LOG_W, @"Loading frame couldn't be presented; going on without it");
                    self->presented = NO;
                    self->_showAttempt++;
                    runOnce();
                }
            });
        }
#endif
    }
    else if (completion) {
        Log(LOG_E, @"Loading frame already shown!");
        completion();
    }
}

- (void)dismissLoadingFrame:(void (^)(void))completion {
#if !TARGET_OS_TV
    if (presented && self.presentingViewController == nil && !self.isBeingPresented) {
        // Something else took the card down (or it hasn't gone up yet): there's nothing to
        // dismiss, and UIKit wouldn't call back, so go on at once. A late presentation sees the
        // new attempt number and takes itself down.
        presented = NO;
        _showAttempt++;
    }
#endif
    if (presented) {
        Log(LOG_I, @"Loading frame hiding start");
        [self dismissViewControllerAnimated:NO completion:^{
            Log(LOG_I, @"Loading frame hiding complete");
            
            // Since presented is set to NO here rather than
            // immediately in dismissLoadingFrame, we may
            // falsely avoid displaying the loading frame if
            // a dismiss is in progress while attempting to show
            // the frame. That's preferable to crashing due to
            // displaying the same VC twice though.
            //
            // This scenario can happen if the app is suspended
            // while the dismiss is in progress then on resume
            // it attempts to display it again before the dismiss
            // completes. It can be reproduced by rapidly pressing
            // Home and switching back to Moonlight while in the app grid.
            // It reproduces more easily if the VC transitions are animated.
            self->presented = NO;
            
            if (completion) {
                completion();
            }
        }];
    }
    else if (completion) {
        completion();
    }
}

- (BOOL)isShown {
    return presented;
}

@end
