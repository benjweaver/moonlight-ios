//
//  StreamView.h
//  Moonlight
//
//  Created by Cameron Gutman on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "ControllerSupport.h"
#import "OnScreenControls.h"
#import "Moonlight-Swift.h"
#import "StreamConfiguration.h"

@protocol UserInteractionDelegate <NSObject>

- (void) userInteractionBegan;
- (void) userInteractionEnded;

@end

#if TARGET_OS_TV
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate>
#else
@interface StreamView : UIView <X1KitMouseDelegate, UITextFieldDelegate, UIPointerInteractionDelegate, UIPencilInteractionDelegate>
#endif

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig;
- (void) showOnScreenControls;
- (OnScreenControlsLevel) getCurrentOscState;

#if !TARGET_OS_TV
- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse;
- (BOOL) isNativeTouchActive;
- (CGSize) getVideoAreaSize;
- (void) toggleKeyboard;
- (void) cancelAllNativeTouches;
// Touchscreen (absolute) or Touchpad (relative), which can change while streaming
- (BOOL) isAbsoluteTouchMode;
- (void) setAbsoluteTouchMode:(BOOL)absolute;
#endif

#if DEBUG && !TARGET_OS_TV
// Opens the keyboard and holds the bar's key with this key code, for the stream screen's preview
- (void) previewKeyboardHoldingKeyCode:(short)keyCode;
#endif

@end
