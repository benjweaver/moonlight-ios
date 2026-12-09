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

@optional
// Four fingers tapped the screen. The touches were not sent to the host.
- (void) fourFingerTapRecognized;
- (void) onScreenControlsDidChange:(OnScreenControlsLevel)configuredLevel
                    effectiveLevel:(OnScreenControlsLevel)effectiveLevel;
- (void) onScreenControlsOverlayPresented:(BOOL)presented;
- (void) streamViewDidAttemptClipboardPaste:(BOOL)hadText;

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

// Where the renderer puts its video layers when that isn't this view: the view on a connected
// display. Nil for this view. Read when a stream starts.
@property (nonatomic, weak) UIView* videoLayerHost;

#if !TARGET_OS_TV
- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse;
- (BOOL) isNativeTouchActive;
- (CGSize) getVideoAreaSize;
- (void) toggleKeyboard;
- (void) cancelAllNativeTouches;
- (void) setOnScreenControlsArea:(CGRect)area;
- (void) resetOnScreenControls;
- (OnScreenControlsLevel) getConfiguredOscLevel;
- (void) setOnScreenControlsLevel:(OnScreenControlsLevel)level;
- (void) toggleOnScreenControls;
- (void) showOnScreenControlsCustomizer;
- (void) enterOnScreenControlsEditMode;
- (void) setHostKeysVisible:(BOOL)visible;
- (CGRect) onScreenControlsSafeOverlayRect;
// Touchscreen (absolute) or Touchpad (relative), which can change while streaming
- (BOOL) isAbsoluteTouchMode;
- (void) setAbsoluteTouchMode:(BOOL)absolute;
- (void) closeKeyboard;
// Lets go of input and of what keeps this view alive, as the stream screen closes
- (void) tearDown;
// Lets go of everything input has down on the host, closes the keyboard, and ignores the fingers
// on the screen until they lift, for a reconnect
- (void) cancelInputForReconnect;
// Sizes the video layers to this view's bounds; also done whenever the view lays out
- (void) layoutVideoLayers;
// Keeps the current video layer showing its last frame, at its own shape, until removed
- (void) retireVideoLayers;
- (void) removeRetiredVideoLayers;
// Reads the stream's width and height again after they change
- (void) updateStreamAspectRatio;
// Pastes plain text from the iOS/iPadOS clipboard to the host via UTF-8 text events
- (BOOL) pasteFromDeviceClipboard;
// Coordinates of the most recent direct non-OSC touch in StreamView's coordinate space
- (BOOL) hasLastDirectTouchPoint;
- (CGPoint) lastDirectTouchPoint;
- (CGFloat) lastDirectTouchNormalizedY;
- (CFTimeInterval) lastDirectTouchAge;
// Live updates from stream/settings UI
- (void) setTouchpadSensitivity:(CGFloat)sensitivity;
- (void) setSwapCmdCtrlOnWindows:(BOOL)swap;
#endif

#if DEBUG && !TARGET_OS_TV
// Opens the keyboard and holds the bar's key with this key code, for the stream screen's preview
- (void) previewKeyboardHoldingKeyCode:(short)keyCode;
#endif

@end
