//
//  StreamView.m
//  Moonlight
//
//  Created by Cameron Gutman on 10/19/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "StreamView.h"
#include <Limelight.h>
#import "DataManager.h"
#import "ControllerSupport.h"
#import "KeyboardSupport.h"
#import "RelativeTouchHandler.h"
#import "AbsoluteTouchHandler.h"
#import "KeyboardInputField.h"
#import <AVFoundation/AVFoundation.h>

static const double X1_MOUSE_SPEED_DIVISOR = 2.5;

#if !TARGET_OS_TV
// Touches that begin in the letterbox bars are ignored, but we allow a little slop
// so a deliberate swipe in from the bezel still reaches the video.
static const CGFloat NATIVE_TOUCH_EDGE_TOLERANCE = 8.0f;

// A pen pressure of 0 means "unknown" to the host, so never report less than this
static const float PEN_MIN_PRESSURE = 0.001f;

// Floor for sin(altitude) when converting force to axial pressure (sin 15 degrees)
static const float PEN_MIN_SIN_ALTITUDE = 0.2588f;

// How long to wait before believing a hover ended instead of becoming a pen contact
static const double PEN_HOVER_LEAVE_DELAY = 0.03;

// Upper bound on coalesced pen samples sent per touchesMoved
static const NSUInteger PEN_MAX_COALESCED_SAMPLES = 4;

// A fourth finger can land just after the third, so the three-finger tap that opens the keyboard
// waits this long to see whether it is the start of a four-finger tap instead
static const double THREE_FINGER_TAP_DELAY = 0.15;

// Four fingers that lift within this long count as a tap
static const double FOUR_FINGER_TAP_TIME = 0.6;

// Marks a video layer kept from a stream that ended (to show its last frame while the next
// one starts), and the shape of its picture
static NSString* const RETIRED_VIDEO_LAYER = @"MLRetiredVideoLayer";
static NSString* const RETIRED_VIDEO_ASPECT = @"MLRetiredVideoAspect";
#endif

#if !TARGET_OS_TV
@interface StreamView () <OnScreenControlsDelegate>
@end
#endif

@implementation StreamView {
    OnScreenControls* onScreenControls;
    
    KeyboardInputField* keyInputField;
    BOOL isInputingText;
    NSMutableSet* keysDown;
    
    float streamAspectRatio;
    
    // iOS 13.4 mouse support
    NSInteger lastMouseButtonMask;
    float lastMouseX;
    float lastMouseY;
    CGPoint lastScrollTranslation;
    
    // Citrix X1 mouse support
    X1Mouse* x1mouse;
    double accumulatedMouseDeltaX;
    double accumulatedMouseDeltaY;
    
    UIResponder* touchHandler;
    
    // The stream screen, which owns this view
    __weak id<UserInteractionDelegate> interactionDelegate;
    NSTimer* interactionTimer;
    BOOL hasUserInteracted;
    
    dispatch_queue_t keyboardQueue;
    
#if !TARGET_OS_TV
    // Native touch and pen input (requires host support)
    BOOL absoluteTouchMode;
    BOOL pencilAsPen;
    StreamConfiguration* hostConfig;  // Its hostPlatform is filled in once the stream starts
    ControllerSupport* controllerSupportRef;
    BOOL oscShown;
    NSMapTable<UITouch*, NSNumber*>* nativeFingerIds;
    UITouch* activePenTouch;
    BOOL penHovering;
    BOOL penHoverLeavePending;
    NSUInteger penHoverGeneration;
    NSMapTable<UITouch*, NSValue*>* lastFingerPoints;
    BOOL fingerSendFailed;
    BOOL penEraserActive;
    BOOL penSecondaryArmed;
    NSInteger swipeGestures;          // For an absolute touch handler made after a mode switch
    BOOL ignoringTouchesUntilLift;    // Touches from before a mode switch are left alone
    NSUInteger keyboardTapGeneration; // Cancels a pending three-finger tap
    CFTimeInterval fourFingerTapStart;  // When four fingers came down; 0 when they aren't
    BOOL fourFingerTapCancelled;      // The system took the touches, so it wasn't a tap
    CGFloat touchpadSensitivity;
    BOOL swapCmdCtrlOnWindows;
    CGPoint lastDirectTouchLocation;
    CGFloat lastDirectTouchNormY;
    CFTimeInterval lastDirectTouchTimestamp;
    BOOL hasLastDirectTouchLocation;
    CGPoint prevDirectTouchLocation;
    CGFloat prevDirectTouchNormY;
    CFTimeInterval prevDirectTouchTimestamp;
    BOOL hasPrevDirectTouchLocation;
    dispatch_queue_t clipboardQueue;
    NSMutableArray<StreamKeyboardKeyButton*>* toolbarModifierButtons;
    UIButton* keyboardPageButton;
    NSInteger keyboardPageIndex;
    NSTimer* toolbarRepeatDelayTimer;
    NSTimer* toolbarRepeatFireTimer;
    short repeatingToolbarKeyCode;
    BOOL toolbarRepeatDidFire;
#endif
}

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig {
    self->interactionDelegate = interactionDelegate;
#if !TARGET_OS_TV
    self->hostConfig = streamConfig;
    self->controllerSupportRef = controllerSupport;
#endif
    self->streamAspectRatio = (float)streamConfig.width / (float)streamConfig.height;
    
    TemporarySettings* settings = [[[DataManager alloc] init] getSettings];
    
#if !TARGET_OS_TV
    absoluteTouchMode = [HostOverridesStore effectiveAbsoluteTouchModeWithHostUUID:streamConfig.hostUUID globalDefault:settings.absoluteTouchMode];
    pencilAsPen = settings.pencilAsPen;
    swipeGestures = settings.swipeGestures;
    touchpadSensitivity = [HostOverridesStore effectiveTouchpadSensitivity];
    swapCmdCtrlOnWindows = [HostOverridesStore effectiveSwapCmdCtrlOnWindowsWithHostUUID:streamConfig.hostUUID];
    clipboardQueue = dispatch_queue_create("com.moonlight.ClipboardPaste", DISPATCH_QUEUE_SERIAL);
    toolbarModifierButtons = [NSMutableArray array];
    nativeFingerIds = [NSMapTable strongToStrongObjectsMapTable];
    lastFingerPoints = [NSMapTable strongToStrongObjectsMapTable];
#endif
    
    keysDown = [[NSMutableSet alloc] init];
    keyboardQueue = dispatch_queue_create("com.moonlight.KeyboardInput",
                                          dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    keyInputField = [[KeyboardInputField alloc] initWithFrame:CGRectZero];
    [keyInputField setKeyboardType:UIKeyboardTypeDefault];
    [keyInputField setAutocorrectionType:UITextAutocorrectionTypeNo];
    [keyInputField setAutocapitalizationType:UITextAutocapitalizationTypeNone];
    [keyInputField setSpellCheckingType:UITextSpellCheckingTypeNo];
    [keyInputField addTarget:self action:@selector(onKeyboardPressed:) forControlEvents:UIControlEventEditingChanged];
    [self addSubview:keyInputField];
    
#if TARGET_OS_TV
    // tvOS requires RelativeTouchHandler to manage Apple Remote input
    self->touchHandler = [[RelativeTouchHandler alloc] initWithView:self];
#else
    // iOS uses RelativeTouchHandler or AbsoluteTouchHandler depending on user preference
    self->touchHandler = [self makeTouchHandlerForAbsoluteMode:absoluteTouchMode];
    
    onScreenControls = [[OnScreenControls alloc] initWithView:self controllerSup:controllerSupport streamConfig:streamConfig];
    onScreenControls.delegate = self;
    OnScreenControlsLevel level = (OnScreenControlsLevel)[HostOverridesStore effectiveOnScreenControlsWithHostUUID:streamConfig.hostUUID globalDefault:[settings.onscreenControls integerValue]];
    Log(LOG_I, @"Initializing on-screen controls level: %d", (int)level);
    [onScreenControls initializeWithConfiguredLevel:level];
    
    // It would be nice to just use GCMouse on iOS 14+ and the older API on iOS 13
    // but unfortunately that isn't possible today. GCMouse doesn't recognize many
    // mice correctly, but UIKit does. We will register for both and ignore UIKit
    // events if a GCMouse is connected.
    if (@available(iOS 13.4, *)) {
        [self addInteraction:[[UIPointerInteraction alloc] initWithDelegate:self]];
        
        UIPanGestureRecognizer *discreteMouseWheelRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(mouseWheelMovedDiscrete:)];
        discreteMouseWheelRecognizer.maximumNumberOfTouches = 0;
        discreteMouseWheelRecognizer.allowedScrollTypesMask = UIScrollTypeMaskDiscrete;
        discreteMouseWheelRecognizer.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
        [self addGestureRecognizer:discreteMouseWheelRecognizer];
        
        UIPanGestureRecognizer *continuousMouseWheelRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(mouseWheelMovedContinuous:)];
        continuousMouseWheelRecognizer.maximumNumberOfTouches = 0;
        continuousMouseWheelRecognizer.allowedScrollTypesMask = UIScrollTypeMaskContinuous;
        continuousMouseWheelRecognizer.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
        [self addGestureRecognizer:continuousMouseWheelRecognizer];
    }
    
    UIPencilInteraction* pencilInteraction = [[UIPencilInteraction alloc] init];
    pencilInteraction.delegate = self;
    [self addInteraction:pencilInteraction];
    
#if defined(__IPHONE_16_1) || defined(__TVOS_16_1)
    if (@available(iOS 16.1, *)) {
        UIHoverGestureRecognizer *stylusHoverRecognizer = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(sendStylusHoverEvent:)];
        stylusHoverRecognizer.allowedTouchTypes = @[@(UITouchTypePencil)];
        [self addGestureRecognizer:stylusHoverRecognizer];
    }
#endif
#endif
    
    x1mouse = [[X1Mouse alloc] init];
    x1mouse.delegate = self;
    
    if (settings.btMouseSupport) {
        [x1mouse start];
    }
    
    // This is critical to ensure keyboard events are delivered to this
    // StreamView and not our parent UIView, especially on tvOS.
    [self becomeFirstResponder];
}

- (void)startInteractionTimer {
    // Restart user interaction tracking
    hasUserInteracted = NO;
    
    BOOL timerAlreadyRunning = interactionTimer != nil;
    
    // Start/restart the timer
    [interactionTimer invalidate];
    interactionTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                        target:self
                        selector:@selector(interactionTimerExpired:)
                        userInfo:nil
                        repeats:NO];
    
    // Notify the delegate if this was a new user interaction
    if (!timerAlreadyRunning) {
        [interactionDelegate userInteractionBegan];
    }
}

- (void)interactionTimerExpired:(NSTimer *)timer {
    if (!hasUserInteracted) {
        // User has finished touching the screen
        interactionTimer = nil;
        [interactionDelegate userInteractionEnded];
    }
    else {
        // User is still touching the screen. Restart the timer.
        [self startInteractionTimer];
    }
}

- (void) showOnScreenControls {
#if !TARGET_OS_TV
    oscShown = YES;
    [onScreenControls show];
#endif
}

#if !TARGET_OS_TV
- (void) setOnScreenControlsArea:(CGRect)area {
    [onScreenControls setControlBounds:area];
}

- (void) resetOnScreenControls {
    [onScreenControls resetAllInputs];
}

- (OnScreenControlsLevel) getConfiguredOscLevel {
    if (onScreenControls == nil) {
        return OnScreenControlsLevelOff;
    }
    return [onScreenControls getConfiguredLevel];
}

- (void) setOnScreenControlsLevel:(OnScreenControlsLevel)level {
    [onScreenControls setConfiguredLevel:level];
}

- (void) toggleOnScreenControls {
    [onScreenControls toggleVisibility];
}

- (void) showOnScreenControlsCustomizer {
    if (onScreenControls == nil) {
        return;
    }
    if (!oscShown) {
        [self showOnScreenControls];
    }
    [onScreenControls presentSettingsCard];
}

- (void) enterOnScreenControlsEditMode {
    if (onScreenControls == nil) {
        return;
    }
    if (!oscShown) {
        [self showOnScreenControls];
    }
    [onScreenControls enterEditMode];
}

- (void) setHostKeysVisible:(BOOL)visible {
    [onScreenControls setHostKeysVisible:visible];
}

- (CGRect) onScreenControlsSafeOverlayRect {
    return onScreenControls != nil ? [onScreenControls safeStatsOverlayRect] : CGRectZero;
}

- (void) onScreenControlsDidChangeConfiguredLevel:(OnScreenControlsLevel)configuredLevel
                                   effectiveLevel:(OnScreenControlsLevel)effectiveLevel {
    if ([interactionDelegate respondsToSelector:@selector(onScreenControlsDidChange:effectiveLevel:)]) {
        [interactionDelegate onScreenControlsDidChange:configuredLevel effectiveLevel:effectiveLevel];
    }
}

- (void) onScreenControlsOverlayPresented:(BOOL)presented {
    if ([interactionDelegate respondsToSelector:@selector(onScreenControlsOverlayPresented:)]) {
        [interactionDelegate onScreenControlsOverlayPresented:presented];
    }
}
#endif

- (OnScreenControlsLevel) getCurrentOscState {
    if (onScreenControls == nil) {
        return OnScreenControlsLevelOff;
    }
    else {
        return [onScreenControls getLevel];
    }
}

- (CGSize) getVideoAreaSize {
    if (self.bounds.size.width > self.bounds.size.height * streamAspectRatio) {
        return CGSizeMake(self.bounds.size.height * streamAspectRatio, self.bounds.size.height);
    } else {
        return CGSizeMake(self.bounds.size.width, self.bounds.size.width / streamAspectRatio);
    }
}

- (CGPoint) adjustCoordinatesForVideoArea:(CGPoint)point {
    // These are now relative to the StreamView, however we need to scale them
    // further to make them relative to the actual video portion.
    float x = point.x - self.bounds.origin.x;
    float y = point.y - self.bounds.origin.y;
    
    // For some reason, we don't seem to always get to the bounds of the window
    // so we'll subtract 1 pixel if we're to the left/below of the origin and
    // and add 1 pixel if we're to the right/above. It should be imperceptible
    // to the user but it will allow activation of gestures that require contact
    // with the edge of the screen (like Aero Snap).
    if (x < self.bounds.size.width / 2) {
        x--;
    }
    else {
        x++;
    }
    if (y < self.bounds.size.height / 2) {
        y--;
    }
    else {
        y++;
    }
    
    // This logic mimics what iOS does with AVLayerVideoGravityResizeAspect
    CGSize videoSize = [self getVideoAreaSize];
    CGPoint videoOrigin = CGPointMake(self.bounds.size.width / 2 - videoSize.width / 2,
                                      self.bounds.size.height / 2 - videoSize.height / 2);
    
    // Confine the cursor to the video region. We don't just discard events outside
    // the region because we won't always get one exactly when the mouse leaves the region.
    return CGPointMake(MIN(MAX(x, videoOrigin.x), videoOrigin.x + videoSize.width) - videoOrigin.x,
                       MIN(MAX(y, videoOrigin.y), videoOrigin.y + videoSize.height) - videoOrigin.y);
}

#if !TARGET_OS_TV

- (uint16_t)getRotationFromAzimuthAngle:(float)azimuthAngle {
    // iOS reports azimuth of 0 when the stylus is pointing west, but Moonlight expects
    // rotation of 0 to mean the stylus is pointing north. Rotate the azimuth angle
    // clockwise by 90 degrees to convert from iOS to Moonlight rotation conventions.
    int32_t rotationAngle = (azimuthAngle - M_PI_2) * (180.f / M_PI);
    if (rotationAngle < 0) {
        rotationAngle += 360;
    }
    return (uint16_t)rotationAngle;
}

- (uint8_t)getTiltFromAltitudeAngle:(float)altitudeAngle {
    // iOS reports an altitude of 0 when the stylus is parallel to the touch surface,
    // while Moonlight expects a tilt of 0 when the stylus is perpendicular to the surface.
    // Subtract the tilt angle from 90 to convert from iOS to Moonlight tilt conventions.
    uint8_t altitudeDegs = abs((int16_t)(altitudeAngle * (180.f / M_PI)));
    return 90 - MIN(90, altitudeDegs);
}

- (BOOL)isNativeTouchActive {
    return absoluteTouchMode && (LiGetHostFeatureFlags() & LI_FF_PEN_TOUCH_EVENTS) != 0;
}

- (BOOL)isNativePenActive {
    return pencilAsPen && (LiGetHostFeatureFlags() & LI_FF_PEN_TOUCH_EVENTS) != 0;
}

- (UIResponder*)makeTouchHandlerForAbsoluteMode:(BOOL)absolute {
    if (absolute) {
        AbsoluteTouchHandler* absoluteHandler = [[AbsoluteTouchHandler alloc] initWithView:self];
        absoluteHandler.swipeGestures = swipeGestures;
        return absoluteHandler;
    }
    RelativeTouchHandler* relativeHandler = [[RelativeTouchHandler alloc] initWithView:self];
    relativeHandler.swipeGestures = swipeGestures;
    relativeHandler.pointerSensitivity = touchpadSensitivity > 0 ? touchpadSensitivity : 1.0;
    return relativeHandler;
}

- (BOOL)isAbsoluteTouchMode {
    return absoluteTouchMode;
}

- (void)setTouchpadSensitivity:(CGFloat)sensitivity {
    touchpadSensitivity = MAX(0.4, MIN(2.5, sensitivity));
    if ([touchHandler isKindOfClass:[RelativeTouchHandler class]]) {
        ((RelativeTouchHandler*)touchHandler).pointerSensitivity = touchpadSensitivity;
    }
}

- (void)setSwapCmdCtrlOnWindows:(BOOL)swap {
    swapCmdCtrlOnWindows = swap;
}

- (BOOL)effectiveSwapCmdCtrl {
    BOOL isMac = hostConfig.hostPlatform != nil && [hostConfig.hostPlatform caseInsensitiveCompare:@"macos"] == NSOrderedSame;
    return !isMac && swapCmdCtrlOnWindows;
}

- (BOOL)hasLastDirectTouchPoint {
    return hasLastDirectTouchLocation;
}

- (CGPoint)lastDirectTouchPoint {
    return lastDirectTouchLocation;
}

- (CGFloat)lastDirectTouchNormalizedY {
    if (!hasLastDirectTouchLocation) {
        return 0.85;
    }
    return lastDirectTouchNormY;
}

- (CFTimeInterval)lastDirectTouchAge {
    if (!hasLastDirectTouchLocation || lastDirectTouchTimestamp <= 0) {
        return DBL_MAX;
    }
    return MAX(0.0, CACurrentMediaTime() - lastDirectTouchTimestamp);
}

- (BOOL)pasteFromDeviceClipboard {
    NSString* raw = [UIPasteboard generalPasteboard].string;
    if (raw == nil || raw.length == 0) {
        if ([interactionDelegate respondsToSelector:@selector(streamViewDidAttemptClipboardPaste:)]) {
            [interactionDelegate streamViewDidAttemptClipboardPaste:NO];
        }
        return NO;
    }
    NSString* normalized = [[raw stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                            stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray<NSString*>* lines = [normalized componentsSeparatedByString:@"\n"];
    if (clipboardQueue == nil) {
        clipboardQueue = dispatch_queue_create("com.moonlight.ClipboardPaste", DISPATCH_QUEUE_SERIAL);
    }
    dispatch_async(clipboardQueue, ^{
        for (NSUInteger lineIdx = 0; lineIdx < lines.count; lineIdx++) {
            NSString* line = lines[lineIdx];
            NSUInteger pos = 0;
            while (pos < line.length) {
                NSUInteger len = MIN((NSUInteger)120, line.length - pos);
                // Respect surrogate pairs and keep UTF-8 payload safely under packet limits
                NSRange range = [line rangeOfComposedCharacterSequencesForRange:NSMakeRange(pos, len)];
                NSString* chunk = [line substringWithRange:range];
                while (chunk.length > 1 && [chunk lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 480) {
                    range = [line rangeOfComposedCharacterSequencesForRange:NSMakeRange(pos, range.length / 2)];
                    chunk = [line substringWithRange:range];
                }
                const char* utf8 = [chunk UTF8String];
                if (utf8 != NULL) {
                    LiSendUtf8TextEvent(utf8, (unsigned int)strlen(utf8));
                    usleep(8 * 1000);
                }
                pos = NSMaxRange(range);
            }
            if (lineIdx + 1 < lines.count) {
                LiSendKeyboardEvent(0x0D, KEY_ACTION_DOWN, 0);
                usleep(20 * 1000);
                LiSendKeyboardEvent(0x0D, KEY_ACTION_UP, 0);
                usleep(12 * 1000);
            }
        }
    });
    if ([interactionDelegate respondsToSelector:@selector(streamViewDidAttemptClipboardPaste:)]) {
        [interactionDelegate streamViewDidAttemptClipboardPaste:YES];
    }
    return YES;
}

// Switches between Touchscreen (absolute) and Touchpad (relative) while streaming. Whatever the
// old mode has down on the host is let go first, and fingers already on the screen are ignored
// until they all lift, so the new mode only ever sees whole gestures.
- (void)setAbsoluteTouchMode:(BOOL)absolute {
    if (absolute == absoluteTouchMode) {
        return;
    }
    Log(LOG_I, @"Switching to %@ touch mode", absolute ? @"touchscreen" : @"touchpad");
    
    // Native fingers and the pen: cancel every contact and end any pen hover
    [self cancelAllNativeTouches];
    
    // The mouse-emulating handler: a touch cancel with no touches left makes either one
    // release a held button (a touchpad drag, or a touchscreen press or long-press right
    // click) and stop its timers, so nothing new is pressed later
    if ([touchHandler isKindOfClass:[RelativeTouchHandler class]]) {
        [(RelativeTouchHandler*)touchHandler stopInertia];
    }
    [touchHandler touchesCancelled:[NSSet set] withEvent:nil];
    
    absoluteTouchMode = absolute;
    touchHandler = [self makeTouchHandlerForAbsoluteMode:absolute];
    ignoringTouchesUntilLift = YES;

    [onScreenControls resetAllInputs];
}

// While touches from before a mode switch are down, nothing reaches either touch path. The
// first event made only of new touches, or the one that lifts the last old one, ends this.
- (BOOL)shouldIgnoreTouchesForModeSwitch:(UIEvent*)event {
    if (!ignoringTouchesUntilLift) {
        return NO;
    }
    BOOL allNew = YES;
    BOOL allLifting = YES;
    for (UITouch* touch in [event allTouches]) {
        if (touch.type == UITouchTypeIndirectPointer) {
            continue;
        }
        if (touch.phase != UITouchPhaseBegan) {
            allNew = NO;
        }
        if (touch.phase != UITouchPhaseEnded && touch.phase != UITouchPhaseCancelled) {
            allLifting = NO;
        }
    }
    if (allNew) {
        ignoringTouchesUntilLift = NO;
        fourFingerTapStart = 0;
        return NO;
    }
    for (UITouch* touch in [event allTouches]) {
        if (touch.phase == UITouchPhaseCancelled) {
            fourFingerTapCancelled = YES;
        }
    }
    if (allLifting) {
        ignoringTouchesUntilLift = NO;
        if (fourFingerTapStart != 0) {
            BOOL tapped = !fourFingerTapCancelled && CACurrentMediaTime() - fourFingerTapStart <= FOUR_FINGER_TAP_TIME;
            fourFingerTapStart = 0;
            if (tapped && [interactionDelegate respondsToSelector:@selector(fourFingerTapRecognized)]) {
                [interactionDelegate fourFingerTapRecognized];
            }
        }
    }
    return YES;
}

// Four fingers on the screen start a four-finger tap, which belongs to the stream screen and not
// to the host: whatever the first three fingers started on the host is cancelled (natively, or by
// letting go of what the mouse-emulating handler holds), and the fingers are ignored until they
// all lift. Returns whether that happened.
- (BOOL)beginFourFingerTapIfNeeded:(UIEvent*)event {
    NSUInteger fingers = 0;
    for (UITouch* touch in [event allTouches]) {
        if (touch.type == UITouchTypeDirect && touch.phase != UITouchPhaseEnded && touch.phase != UITouchPhaseCancelled) {
            fingers++;
        }
    }
    if (fingers < 4) {
        return NO;
    }
    Log(LOG_D, @"Four-finger tap started");
    keyboardTapGeneration++;
    [self cancelPendingInput];
    fourFingerTapStart = CACurrentMediaTime();
    fourFingerTapCancelled = NO;
    return YES;
}

// Lets go of everything touches have down on the host and ignores the fingers on the screen until
// they lift, as a touch mode switch does, keeping the current mode
- (void)cancelPendingInput {
    [onScreenControls resetAllInputs];
    [self cancelAllNativeTouches];
    [touchHandler touchesCancelled:[NSSet set] withEvent:nil];
    touchHandler = [self makeTouchHandlerForAbsoluteMode:absoluteTouchMode];
    ignoringTouchesUntilLift = YES;
}

- (void)cancelInputForReconnect {
    keyboardTapGeneration++;
    [self cancelPendingInput];
    [self closeKeyboard];
}

- (void)tearDown {
    [interactionTimer invalidate];
    interactionTimer = nil;
    keyboardTapGeneration++;
    [self closeKeyboard];
    [self cancelAllNativeTouches];
    [touchHandler touchesCancelled:[NSSet set] withEvent:nil];
    if ([touchHandler isKindOfClass:[RelativeTouchHandler class]]) {
        [(RelativeTouchHandler*)touchHandler stopInertia];
    }
    [onScreenControls tearDown];
    [toolbarModifierButtons removeAllObjects];
    keyboardPageButton = nil;
    keyInputField.delegate = nil;
    [keyInputField removeFromSuperview];
    keyInputField = nil;
    x1mouse.delegate = nil;
    x1mouse = nil;
    [nativeFingerIds removeAllObjects];
    [lastFingerPoints removeAllObjects];
    // Both hold this view, so letting them go lets the view go
    touchHandler = nil;
    onScreenControls = nil;
}

- (void)closeKeyboard {
#if !TARGET_OS_TV
    [self stopToolbarKeyRepeat];
#endif
    if (isInputingText) {
        // Ending editing lets go of any modifier held on the keyboard bar
        [keyInputField resignFirstResponder];
        isInputingText = false;
    }
    [self releaseHeldSoftwareKeys];
}

#pragma mark - The video layer

// The video layer is made by the renderer at the size this view has at that moment, and made
// again whenever decoding fails, so it is sized here whenever this view lays out. A layer kept
// from an earlier stream keeps the shape of its own picture.
- (void)layoutSublayersOfLayer:(CALayer*)layer {
    [super layoutSublayersOfLayer:layer];
    if (layer == self.layer) {
        [self layoutVideoLayers];
#if !TARGET_OS_TV
        [onScreenControls updateLayout];
#endif
    }
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
#if !TARGET_OS_TV
    [onScreenControls updateLayout];
#endif
}

- (CGSize)videoAreaSizeForAspectRatio:(CGFloat)aspect {
    CGSize size = self.bounds.size;
    if (aspect <= 0) {
        return size;
    }
    if (size.width > size.height * aspect) {
        return CGSizeMake(size.height * aspect, size.height);
    }
    return CGSizeMake(size.width, size.width / aspect);
}

- (void)layoutVideoLayers {
    NSTimeInterval animDuration = UIView.inheritedAnimationDuration;
    [CATransaction begin];
    if (animDuration > 0) {
        [CATransaction setDisableActions:NO];
        [CATransaction setAnimationDuration:animDuration];
    } else {
        [CATransaction setDisableActions:YES];
    }
    for (CALayer* layer in self.layer.sublayers) {
        if (![layer isKindOfClass:[AVSampleBufferDisplayLayer class]]) {
            continue;
        }
        CGSize video = [layer.name isEqualToString:RETIRED_VIDEO_LAYER]
            ? [self videoAreaSizeForAspectRatio:[[layer valueForKey:RETIRED_VIDEO_ASPECT] doubleValue]]
            : [self getVideoAreaSize];
        layer.position = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
        layer.bounds = CGRectMake(0, 0, video.width, video.height);
    }
    [CATransaction commit];
}

- (void)retireVideoLayers {
    for (CALayer* layer in self.layer.sublayers) {
        if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]] && ![layer.name isEqualToString:RETIRED_VIDEO_LAYER]) {
            layer.name = RETIRED_VIDEO_LAYER;
            [layer setValue:@(streamAspectRatio) forKey:RETIRED_VIDEO_ASPECT];
        }
    }
}

- (void)removeRetiredVideoLayers {
    for (CALayer* layer in [self.layer.sublayers copy]) {
        if ([layer.name isEqualToString:RETIRED_VIDEO_LAYER]) {
            [layer removeFromSuperlayer];
        }
    }
}

- (void)updateStreamAspectRatio {
    streamAspectRatio = (float)hostConfig.width / (float)hostConfig.height;
    [self.layer setNeedsLayout];
}

// Converts a point in the view to a 0..1 position within the video area. The result is
// clamped to the video, and the return value says whether the point was inside it
// (give or take the edge tolerance).
- (BOOL)normalizeLocation:(CGPoint)location into:(CGPoint*)normalized {
    CGSize videoSize = [self getVideoAreaSize];
    if (videoSize.width <= 0 || videoSize.height <= 0) {
        *normalized = CGPointZero;
        return NO;
    }
    
    CGFloat x = location.x - self.bounds.origin.x - (self.bounds.size.width / 2 - videoSize.width / 2);
    CGFloat y = location.y - self.bounds.origin.y - (self.bounds.size.height / 2 - videoSize.height / 2);
    
    *normalized = CGPointMake(MIN(MAX(x / videoSize.width, 0.0f), 1.0f),
                              MIN(MAX(y / videoSize.height, 0.0f), 1.0f));
    return x >= -NATIVE_TOUCH_EDGE_TOLERANCE && x <= videoSize.width + NATIVE_TOUCH_EDGE_TOLERANCE &&
           y >= -NATIVE_TOUCH_EDGE_TOLERANCE && y <= videoSize.height + NATIVE_TOUCH_EDGE_TOLERANCE;
}

- (float)getPressureFromTouch:(UITouch*)touch {
    if (touch.maximumPossibleForce <= 0) {
        return PEN_MIN_PRESSURE;
    }
    
    // Convert the force along the screen normal to force along the pen axis, which is
    // what a digitizer reports. The floor keeps shallow angles from blowing up.
    float pressure = (touch.force / touch.maximumPossibleForce) / MAX(sinf(touch.altitudeAngle), PEN_MIN_SIN_ALTITUDE);
    if (isnan(pressure)) {
        pressure = 0.0f;
    }
    return MIN(MAX(pressure, PEN_MIN_PRESSURE), 1.0f);
}

- (uint8_t)currentPenTool {
    return penEraserActive ? LI_TOOL_TYPE_ERASER : LI_TOOL_TYPE_PEN;
}

- (uint8_t)currentPenButtons {
    return penSecondaryArmed ? LI_PEN_BUTTON_SECONDARY : 0;
}

- (void)sendPenEventType:(uint8_t)type forTouch:(UITouch*)touch {
    CGPoint location;
    [self normalizeLocation:[touch locationInView:self] into:&location];
    
    BOOL contact = type == LI_TOUCH_EVENT_DOWN || type == LI_TOUCH_EVENT_MOVE;
    LiSendPenEvent(type, [self currentPenTool], [self currentPenButtons],
                   location.x, location.y,
                   contact ? [self getPressureFromTouch:touch] : 0.0f,
                   0.0f, 0.0f,
                   [self getRotationFromAzimuthAngle:[touch azimuthAngleInView:self]],
                   [self getTiltFromAltitudeAngle:touch.altitudeAngle]);
}

- (void)sendPenHoverLeaveForTouch:(UITouch*)touch {
    CGPoint location;
    [self normalizeLocation:[touch locationInView:self] into:&location];
    LiSendPenEvent(LI_TOUCH_EVENT_HOVER_LEAVE, [self currentPenTool], 0, location.x, location.y,
                   0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
}

// If UIKit never delivers the end of a touch we're tracking, release it on the host
// so the pen or a finger can't get stuck down (and keep rejecting everything else).
- (void)pruneStaleNativeTouches:(UIEvent*)event {
    NSSet* liveTouches = [event allTouches];
    
    if (activePenTouch != nil && ![liveTouches containsObject:activePenTouch]) {
        LiSendPenEvent(LI_TOUCH_EVENT_CANCEL, [self currentPenTool], 0, 0.0f, 0.0f, 0.0f,
                       0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
        activePenTouch = nil;
        penSecondaryArmed = NO;
        penHoverLeavePending = NO;
    }
    
    for (UITouch* touch in [[nativeFingerIds keyEnumerator] allObjects]) {
        if (![liveTouches containsObject:touch]) {
            LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL, [nativeFingerIds objectForKey:touch].unsignedIntValue,
                             0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN);
            [nativeFingerIds removeObjectForKey:touch];
            [lastFingerPoints removeObjectForKey:touch];
        }
    }
}

- (void)handlePenTouch:(UITouch*)touch withEvent:(UIEvent*)event {
    switch (touch.phase) {
        case UITouchPhaseBegan: {
            CGPoint location;
            if (![self normalizeLocation:[touch locationInView:self] into:&location]) {
                return;
            }
            
            // Palm rejection: the pen wins over any fingers that are already down
            [self cancelNativeFingers];
            
            // A hover leave that's still waiting would lift the pen we're about to put down
            penHoverGeneration++;
            penHoverLeavePending = NO;
            
            activePenTouch = touch;
            [self sendPenEventType:LI_TOUCH_EVENT_DOWN forTouch:touch];
            break;
        }
        
        case UITouchPhaseMoved: {
            if (touch != activePenTouch) {
                return;
            }
            
            // The host merges queued pen moves, so sending the intermediate samples
            // is cheap. Cap them anyway and keep the most recent ones.
            NSArray<UITouch*>* samples = [event coalescedTouchesForTouch:touch];
            if (samples.count == 0) {
                samples = @[touch];
            }
            else if (samples.count > PEN_MAX_COALESCED_SAMPLES) {
                samples = [samples subarrayWithRange:NSMakeRange(samples.count - PEN_MAX_COALESCED_SAMPLES, PEN_MAX_COALESCED_SAMPLES)];
            }
            for (UITouch* sample in samples) {
                [self sendPenEventType:LI_TOUCH_EVENT_MOVE forTouch:sample];
            }
            break;
        }
        
        case UITouchPhaseEnded:
        case UITouchPhaseCancelled:
            if (touch != activePenTouch) {
                return;
            }
            [self sendPenEventType:touch.phase == UITouchPhaseEnded ? LI_TOUCH_EVENT_UP : LI_TOUCH_EVENT_CANCEL forTouch:touch];
            activePenTouch = nil;
            
            // The squeeze only applies to one stroke
            penSecondaryArmed = NO;
            
            // The pen left hover range while it was touching, so tell the host now
            if (penHoverLeavePending) {
                penHoverLeavePending = NO;
                [self sendPenHoverLeaveForTouch:touch];
            }
            break;
            
        default:
            break;
    }
}

- (uint32_t)allocateFingerId {
    uint32_t pointerId = 0;
    while (true) {
        BOOL inUse = NO;
        for (NSNumber* usedId in [nativeFingerIds objectEnumerator]) {
            if (usedId.unsignedIntValue == pointerId) {
                inUse = YES;
                break;
            }
        }
        if (!inUse) {
            return pointerId;
        }
        pointerId++;
    }
}

- (void)handleFingerTouch:(UITouch*)touch {
    NSNumber* pointerId = [nativeFingerIds objectForKey:touch];
    uint8_t type;
    
    switch (touch.phase) {
        case UITouchPhaseBegan: {
            CGPoint location;
            if (pointerId != nil || ![self normalizeLocation:[touch locationInView:self] into:&location]) {
                return;
            }
            
            // Palm rejection: ignore new fingers while the pen is touching or hovering
            if ([self isNativePenActive] && (activePenTouch != nil || penHovering)) {
                return;
            }
            
            pointerId = @([self allocateFingerId]);
            [nativeFingerIds setObject:pointerId forKey:touch];
            type = LI_TOUCH_EVENT_DOWN;
            break;
        }
        case UITouchPhaseMoved:
            type = LI_TOUCH_EVENT_MOVE;
            break;
        case UITouchPhaseEnded:
            type = LI_TOUCH_EVENT_UP;
            break;
        case UITouchPhaseCancelled:
            type = LI_TOUCH_EVENT_CANCEL;
            break;
        default:
            return;
    }
    
    // We ignore touches we aren't tracking (like ones that began in the letterbox)
    if (pointerId == nil) {
        return;
    }
    
    // Send the final position with the UP too, since moves are unreliable
    CGPoint location;
    [self normalizeLocation:[touch locationInView:self] into:&location];
    
    // Touch packets aren't batched by the host connection, so don't spend queue space
    // on moves that didn't go anywhere.
    if (type == LI_TOUCH_EVENT_MOVE) {
        NSValue* lastPoint = [lastFingerPoints objectForKey:touch];
        if (lastPoint != nil && CGPointEqualToPoint(lastPoint.CGPointValue, location)) {
            return;
        }
    }
    [lastFingerPoints setObject:[NSValue valueWithCGPoint:location] forKey:touch];
    
    // Send the finger's size so the host can hit-test it as an area, not a single point. UIKit
    // only reports a radius, so the contact is a circle; the host treats a zero minor axis that way.
    float contactArea = 0.0f;
    CGSize videoSize = [self getVideoAreaSize];
    if (type != LI_TOUCH_EVENT_UP && videoSize.width > 0) {
        contactArea = MIN(MAX((float)(touch.majorRadius * 2 / videoSize.width), 0.0f), 1.0f);
    }
    int err = LiSendTouchEvent(type, pointerId.unsignedIntValue, location.x, location.y,
                               0.0f, contactArea, 0.0f, LI_ROT_UNKNOWN);
    if (err < 0 && type != LI_TOUCH_EVENT_MOVE) {
        // The queue was full and a reliable event got dropped, so the host may think a
        // contact is still down. Clear everything once our fingers are up.
        fingerSendFailed = YES;
    }
    
    if (type == LI_TOUCH_EVENT_UP || type == LI_TOUCH_EVENT_CANCEL) {
        [nativeFingerIds removeObjectForKey:touch];
        [lastFingerPoints removeObjectForKey:touch];
        
        if (fingerSendFailed && nativeFingerIds.count == 0) {
            fingerSendFailed = NO;
            LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL_ALL, 0, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN);
        }
    }
}

- (void)cancelNativeFingers {
    for (NSNumber* pointerId in [[nativeFingerIds objectEnumerator] allObjects]) {
        LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL, pointerId.unsignedIntValue, 0.0f, 0.0f,
                         0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN);
    }
    [nativeFingerIds removeAllObjects];
    [lastFingerPoints removeAllObjects];
}

- (void)cancelAllNativeTouches {
    if (nativeFingerIds.count > 0 || fingerSendFailed) {
        LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL_ALL, 0, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN);
        [nativeFingerIds removeAllObjects];
        [lastFingerPoints removeAllObjects];
        fingerSendFailed = NO;
    }
    penHoverGeneration++;
    
    if (activePenTouch != nil) {
        LiSendPenEvent(LI_TOUCH_EVENT_CANCEL, [self currentPenTool], 0, 0.0f, 0.0f, 0.0f,
                       0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
        activePenTouch = nil;
    }
    
    if (penHovering) {
        LiSendPenEvent(LI_TOUCH_EVENT_HOVER_LEAVE, [self currentPenTool], 0, 0.0f, 0.0f, 0.0f,
                       0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
        penHovering = NO;
    }
    
    penHoverLeavePending = NO;
    penSecondaryArmed = NO;
}

// Sends pencil and finger touches natively when the host supports it. Returns the
// touches that still need to go through the legacy (mouse emulation) path.
- (NSSet*)processNativeTouches:(NSSet*)touches withEvent:(UIEvent*)event {
    BOOL penActive = [self isNativePenActive];
    BOOL fingersActive = [self isNativeTouchActive];
    if (!penActive && !fingersActive) {
        return touches;
    }
    
    [self pruneStaleNativeTouches:event];
    
    NSMutableSet* remaining = [touches mutableCopy];
    for (UITouch* touch in touches) {
        if (touch.type == UITouchTypePencil && penActive) {
            [self handlePenTouch:touch withEvent:event];
            [remaining removeObject:touch];
        }
        else if (fingersActive && (touch.type == UITouchTypeDirect || touch.type == UITouchTypePencil)) {
            [self handleFingerTouch:touch];
            [remaining removeObject:touch];
        }
    }
    return remaining;
}

- (void)pencilDidTap {
    // Always allow switching back from the eraser, but honor Ignore for switching to it
    if (!penEraserActive && UIPencilInteraction.preferredTapAction == UIPencilPreferredActionIgnore) {
        return;
    }
    
    // Switching tools in the middle of a stroke or a hover would confuse the host
    if (activePenTouch == nil && !penHovering) {
        penEraserActive = !penEraserActive;
    }
}

- (void)pencilDidSqueeze {
    if (@available(iOS 17.5, *)) {
        if (UIPencilInteraction.preferredSqueezeAction == UIPencilPreferredActionIgnore) {
            return;
        }
    }
    
    if (![self isNativePenActive] || (activePenTouch == nil && !penHovering)) {
        // Arm it for the next stroke
        penSecondaryArmed = [self isNativePenActive];
        return;
    }
    
    penSecondaryArmed = YES;
    LiSendPenEvent(LI_TOUCH_EVENT_BUTTON_ONLY, [self currentPenTool], [self currentPenButtons],
                   0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
}

- (void)pencilInteraction:(UIPencilInteraction*)interaction didReceiveTap:(UIPencilInteractionTap*)tap API_AVAILABLE(ios(17.5)) {
    [self pencilDidTap];
}

- (void)pencilInteraction:(UIPencilInteraction*)interaction didReceiveSqueeze:(UIPencilInteractionSqueeze*)squeeze API_AVAILABLE(ios(17.5)) {
    if (squeeze.phase == UIPencilInteractionPhaseEnded) {
        [self pencilDidSqueeze];
    }
}

- (void)pencilInteractionDidTap:(UIPencilInteraction*)interaction {
    // Only called before iOS 17.5, which prefers didReceiveTap: when it exists
    [self pencilDidTap];
}

- (void)sendStylusHoverEvent:(UIHoverGestureRecognizer*)gesture API_AVAILABLE(ios(13.0)) {
    uint8_t type;
    
    if (![self isNativePenActive]) {
        return;
    }
    
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged:
            // A hover that overlaps a contact would lift the pen on the host
            if (activePenTouch != nil) {
                return;
            }
            type = LI_TOUCH_EVENT_HOVER;
            penHovering = YES;
            penHoverGeneration++;
            break;

        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            penHovering = NO;
            if (activePenTouch != nil) {
                // Send it when the contact ends
                penHoverLeavePending = YES;
                return;
            }
            
            // The hover recognizer can end just before the touch that ends the hover is
            // delivered to us, so wait a moment to see if a pen contact follows.
            {
                CGPoint leaveLocation;
                [self normalizeLocation:[gesture locationInView:self] into:&leaveLocation];
                NSUInteger generation = ++penHoverGeneration;
                __weak StreamView* weakSelf = self;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PEN_HOVER_LEAVE_DELAY * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    StreamView* strongSelf = weakSelf;
                    if (strongSelf == nil || generation != strongSelf->penHoverGeneration ||
                        strongSelf->activePenTouch != nil || strongSelf->penHovering) {
                        return;
                    }
                    
                    // A squeeze while hovering holds the button, so let go of it
                    if (strongSelf->penSecondaryArmed) {
                        strongSelf->penSecondaryArmed = NO;
                        LiSendPenEvent(LI_TOUCH_EVENT_BUTTON_ONLY, [strongSelf currentPenTool], 0,
                                       0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
                    }
                    LiSendPenEvent(LI_TOUCH_EVENT_HOVER_LEAVE, [strongSelf currentPenTool], 0, leaveLocation.x, leaveLocation.y,
                                   0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
                });
            }
            return;

        default:
            return;
    }

    CGPoint location;
    [self normalizeLocation:[gesture locationInView:self] into:&location];
    
    float distance = 0.0f;
#if defined(__IPHONE_16_1) || defined(__TVOS_16_1)
    if (@available(iOS 16.1, *)) {
        distance = gesture.zOffset;
    }
#endif
    
    uint16_t rotationAngle = LI_ROT_UNKNOWN;
    uint8_t tiltAngle = LI_TILT_UNKNOWN;
#if defined(__IPHONE_16_4) || defined(__TVOS_16_4)
    if (@available(iOS 16.4, *)) {
        rotationAngle = [self getRotationFromAzimuthAngle:[gesture azimuthAngleInView:self]];
        tiltAngle = [self getTiltFromAltitudeAngle:gesture.altitudeAngle];
    }
#endif
    
    LiSendPenEvent(type, [self currentPenTool], [self currentPenButtons], location.x, location.y,
                   distance, 0.0f, 0.0f, rotationAngle, tiltAngle);
}

- (NSSet*)routeTouchesThroughOnScreenControls:(NSSet*)touches
                                     handler:(NSSet<UITouch *> *(^)(NSSet<UITouch *> *))handler {
    if (onScreenControls == nil || touches.count == 0) {
        return touches;
    }
    BOOL nativePen = [self isNativePenActive];
    NSMutableSet* oscCandidates = nil;
    NSMutableSet* bypassed = nil;
    for (UITouch* touch in touches) {
        if (touch.type == UITouchTypeIndirectPointer || (nativePen && touch.type == UITouchTypePencil)) {
            if (bypassed == nil) {
                bypassed = [NSMutableSet set];
            }
            [bypassed addObject:touch];
        } else {
            if (oscCandidates == nil) {
                oscCandidates = [NSMutableSet set];
            }
            [oscCandidates addObject:touch];
        }
    }
    if (oscCandidates.count == 0) {
        return touches;
    }
    NSSet<UITouch*>* remaining = handler(oscCandidates);
    if (bypassed.count == 0) {
        return remaining;
    }
    NSMutableSet* combined = [remaining mutableCopy];
    [combined unionSet:bypassed];
    return combined;
}

#endif

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    if ([self handleMouseButtonEvent:BUTTON_ACTION_PRESS
                          forTouches:touches
                           withEvent:event]) {
        // If it's a mouse event, we're done
        return;
    }
    
    Log(LOG_D, @"Touch down");
    
    // Notify of user interaction and start expiration timer
    [self startInteractionTimer];
    
#if !TARGET_OS_TV
    if ([self shouldIgnoreTouchesForModeSwitch:event]) {
        return;
    }
    touches = [self routeTouchesThroughOnScreenControls:touches handler:^NSSet<UITouch *> *(NSSet<UITouch *> *candidates) {
        return [self->onScreenControls handleTouchDownEvent:candidates];
    }];
    if ((onScreenControls == nil || ![onScreenControls hasActiveTouches]) &&
        [self beginFourFingerTapIfNeeded:event]) {
        return;
    }
    if (touches.count > 0 && absoluteTouchMode &&
        (onScreenControls == nil || ![onScreenControls hasActiveTouches])) {
        NSUInteger activeDirectCount = 0;
        UITouch* singleDirect = nil;
        for (UITouch* touch in [event allTouches]) {
            if (touch.type == UITouchTypeDirect &&
                touch.phase != UITouchPhaseEnded &&
                touch.phase != UITouchPhaseCancelled) {
                activeDirectCount++;
                singleDirect = touch;
            }
        }
        if (activeDirectCount == 1 && singleDirect != nil && [touches containsObject:singleDirect]) {
            CFTimeInterval now = CACurrentMediaTime();
            if (hasLastDirectTouchLocation && now - lastDirectTouchTimestamp > 0.25) {
                prevDirectTouchLocation = lastDirectTouchLocation;
                prevDirectTouchNormY = lastDirectTouchNormY;
                prevDirectTouchTimestamp = lastDirectTouchTimestamp;
                hasPrevDirectTouchLocation = YES;
            }
            lastDirectTouchLocation = [singleDirect locationInView:self];
            lastDirectTouchNormY = (self.bounds.size.height > 0)
                ? MAX(0.0, MIN(1.0, lastDirectTouchLocation.y / self.bounds.size.height))
                : 0.5;
            lastDirectTouchTimestamp = now;
            hasLastDirectTouchLocation = YES;
        }
    }
    if (touches.count == 0) {
        if (onScreenControls == nil || ![onScreenControls hasActiveTouches]) {
            [self toggleKeyboardIfThreeTouches:event];
        }
        return;
    }
    touches = [self processNativeTouches:touches withEvent:event];
    if (touches.count == 0) {
        // Native touches don't reach the touch handler, but the keyboard gesture still applies
        if (onScreenControls == nil || ![onScreenControls hasActiveTouches]) {
            [self toggleKeyboardIfThreeTouches:event];
        }
        return;
    }
#else
    if (onScreenControls != nil) {
        touches = [onScreenControls handleTouchDownEvent:touches];
    }
#endif
    
    if (touches.count > 0) {
        // We still inform the touch handler even if we're going trigger the
        // keyboard activation gesture. This is important to ensure the touch
        // handler has a consistent view of touch events to correctly suppress
        // activation of one or two finger gestures when a three finger gesture
        // is triggered.
        [touchHandler touchesBegan:touches withEvent:event];
        
        if (onScreenControls == nil || ![onScreenControls hasActiveTouches]) {
            [self toggleKeyboardIfThreeTouches:event];
        }
    }
}

- (void)toggleKeyboardIfThreeTouches:(UIEvent*)event {
    NSUInteger touchCount = [[event allTouches] count];
#if !TARGET_OS_TV
    if ([self isNativePenActive]) {
        // Don't count the pen, and don't let a palm resting next to it open the keyboard
        if (activePenTouch != nil || penHovering) {
            return;
        }
        touchCount = 0;
        for (UITouch* touch in [event allTouches]) {
            if (touch.type != UITouchTypePencil) {
                touchCount++;
            }
        }
    }
#endif
    if (touchCount == 3) {
#if TARGET_OS_TV
        [self toggleKeyboard];
#else
        if (hasLastDirectTouchLocation && CACurrentMediaTime() - lastDirectTouchTimestamp < 0.35) {
            if (hasPrevDirectTouchLocation) {
                lastDirectTouchLocation = prevDirectTouchLocation;
                lastDirectTouchNormY = prevDirectTouchNormY;
                lastDirectTouchTimestamp = prevDirectTouchTimestamp;
                hasPrevDirectTouchLocation = NO;
            } else {
                hasLastDirectTouchLocation = NO;
                lastDirectTouchNormY = 0.85;
                lastDirectTouchTimestamp = 0;
            }
        }
        NSUInteger generation = ++keyboardTapGeneration;
        __weak StreamView* weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(THREE_FINGER_TAP_DELAY * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            StreamView* strongSelf = weakSelf;
            if (strongSelf != nil && generation == strongSelf->keyboardTapGeneration) {
                [strongSelf toggleKeyboard];
            }
        });
#endif
    }
}

- (void)toggleKeyboard {
    if (isInputingText) {
        Log(LOG_D, @"Closing the keyboard");
#if !TARGET_OS_TV
        [self stopToolbarKeyRepeat];
#endif
        [keyInputField resignFirstResponder];
        isInputingText = false;
    } else {
        Log(LOG_D, @"Opening the keyboard");
        // Prepare the textbox used to capture keyboard events.
        keyInputField.delegate = self;
        keyInputField.text = @"0";
#if !TARGET_OS_TV
        [self stopToolbarKeyRepeat];
        [toolbarModifierButtons removeAllObjects];
        keyboardPageIndex = 0;

        SEL clicked = @selector(toolbarButtonClicked:);
        StreamKeyboardKeyButton* doneBtn = [StreamKeyboardBar makeChromeKeyWithSymbolName:@"keyboard.chevron.compact.down" label:@"Done" emphasized:YES];
        UIButton* doneKey = [self configureToolbarButton:doneBtn action:clicked keyCode:0x00 isToggleable:NO repeatable:NO];
        UIButton* pasteKey = [StreamKeyboardBar makeChromeKeyWithSymbolName:@"doc.on.clipboard" label:@"Paste from Device Clipboard" emphasized:NO];
        [pasteKey addTarget:self action:@selector(pasteFromDeviceClipboard) forControlEvents:UIControlEventTouchUpInside];

        UIButton* pageKey = [StreamKeyboardBar makePageButtonWithTitle:@"Keys" label:@"Switch keyboard bar page"];
        [pageKey addTarget:self action:@selector(cycleKeyboardToolbarPage) forControlEvents:UIControlEventTouchUpInside];
        keyboardPageButton = pageKey;

        NSArray<UIButton*>* modifierPage;
        BOOL isMac = hostConfig.hostPlatform != nil && [hostConfig.hostPlatform caseInsensitiveCompare:@"macos"] == NSOrderedSame;
        if (isMac) {
            // A Mac's own modifier keys, in the order of its keyboard. The key codes are the same:
            // the host maps the Windows key to Command and Alt to Option.
            modifierPage = @[
                [self createKeyWithSymbol:@"escape" imageNamed:nil label:@"Escape" action:clicked keyCode:0x1B isToggleable:NO repeatable:NO],
                [self createKeyWithSymbol:@"arrow.right.to.line" imageNamed:nil label:@"Tab" action:clicked keyCode:0x09 isToggleable:NO repeatable:NO],
                [self createKeyWithSymbol:@"shift" imageNamed:nil label:@"Shift" action:clicked keyCode:0xA0 isToggleable:YES repeatable:NO],
                [self createKeyWithSymbol:@"control" imageNamed:nil label:@"Control" action:clicked keyCode:0xA2 isToggleable:YES repeatable:NO],
                [self createKeyWithSymbol:@"option" imageNamed:nil label:@"Option" action:clicked keyCode:0xA4 isToggleable:YES repeatable:NO],
                [self createKeyWithSymbol:@"command" imageNamed:nil label:@"Command" action:clicked keyCode:0x5B isToggleable:YES repeatable:NO],
                [self createKeyWithSymbol:@"delete.right" imageNamed:nil label:@"Forward Delete" action:clicked keyCode:0x2E isToggleable:NO repeatable:YES],
            ];
        }
        else {
            modifierPage = @[
                [self createKeyWithSymbol:@"escape" imageNamed:nil label:@"Escape" action:clicked keyCode:0x1B isToggleable:NO repeatable:NO],
                [self createKeyWithSymbol:@"arrow.right.to.line" imageNamed:nil label:@"Tab" action:clicked keyCode:0x09 isToggleable:NO repeatable:NO],
                [self createKeyWithSymbol:@"shift" imageNamed:nil label:@"Shift" action:clicked keyCode:0xA0 isToggleable:YES repeatable:NO],
                [self createKeyWithSymbol:@"control" imageNamed:nil label:@"Control" action:clicked keyCode:0xA2 isToggleable:YES repeatable:NO],
                [self createKeyWithSymbol:@"alt" imageNamed:nil label:@"Alt" action:clicked keyCode:0xA4 isToggleable:YES repeatable:NO],
                [self createKeyWithSymbol:nil imageNamed:@"WindowsIcon.png" label:@"Windows" action:clicked keyCode:0x5B isToggleable:YES repeatable:NO],
                [self createKeyWithSymbol:@"delete.right" imageNamed:nil label:@"Delete" action:clicked keyCode:0x2E isToggleable:NO repeatable:YES],
            ];
        }

        NSArray<UIButton*>* navPage = @[
            [self createKeyWithSymbol:@"arrow.left" imageNamed:nil label:@"Left Arrow" action:clicked keyCode:0x25 isToggleable:NO repeatable:YES],
            [self createKeyWithSymbol:@"arrow.up" imageNamed:nil label:@"Up Arrow" action:clicked keyCode:0x26 isToggleable:NO repeatable:YES],
            [self createKeyWithSymbol:@"arrow.down" imageNamed:nil label:@"Down Arrow" action:clicked keyCode:0x28 isToggleable:NO repeatable:YES],
            [self createKeyWithSymbol:@"arrow.right" imageNamed:nil label:@"Right Arrow" action:clicked keyCode:0x27 isToggleable:NO repeatable:YES],
            [self createTextKeyWithTitle:@"Home" label:@"Home" action:clicked keyCode:0x24],
            [self createTextKeyWithTitle:@"End" label:@"End" action:clicked keyCode:0x23],
            [self createTextKeyWithTitle:@"PgUp" label:@"Page Up" action:clicked keyCode:0x21],
            [self createTextKeyWithTitle:@"PgDn" label:@"Page Down" action:clicked keyCode:0x22],
        ];

        NSMutableArray<UIButton*>* fnPage = [NSMutableArray array];
        for (int f = 1; f <= 12; f++) {
            NSString* label = [NSString stringWithFormat:@"F%d", f];
            [fnPage addObject:[self createTextKeyWithTitle:label label:label action:clicked keyCode:(0x70 + (f - 1))]];
        }
        [fnPage addObject:[self createTextKeyWithTitle:@"Ins" label:@"Insert" action:clicked keyCode:0x2D]];
        [fnPage addObject:[self createTextKeyWithTitle:@"PrtSc" label:@"Print Screen" action:clicked keyCode:0x2A]];

        keyInputField.inputAccessoryView = [StreamKeyboardBar makeMultiPageBarWithDoneKey:doneKey
                                                                                 pasteKey:pasteKey
                                                                                  pageKey:pageKey
                                                                                    pages:@[modifierPage, navPage, fnPage]
                                                                                    width:self.bounds.size.width];
#endif
        [keyInputField becomeFirstResponder];
        
        // Undo causes issues for our state management, so turn it off
        [keyInputField.undoManager disableUndoRegistration];
        
        isInputingText = true;
    }
}

- (dispatch_queue_t)ensureKeyboardQueue {
    if (keyboardQueue == nil) {
        keyboardQueue = dispatch_queue_create("com.moonlight.KeyboardInput",
                                              dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    }
    return keyboardQueue;
}

- (void)releaseHeldSoftwareKeys {
#if !TARGET_OS_TV
    for (StreamKeyboardKeyButton* modBtn in toolbarModifierButtons) {
        modBtn.modifierState = 0;
        objc_setAssociatedObject(modBtn, "modifierState", @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
#endif
    if (keysDown.count == 0) {
        return;
    }
    NSArray<NSNumber*>* keysToRelease = [keysDown allObjects];
    [keysDown removeAllObjects];
    dispatch_async([self ensureKeyboardQueue], ^{
        for (NSNumber* keyCode in keysToRelease) {
            LiSendKeyboardEvent([keyCode shortValue], KEY_ACTION_UP, 0);
        }
    });
}

#if !TARGET_OS_TV
- (UIButton *)createKeyWithSymbol:(NSString *)symbolName imageNamed:(NSString *)imageName label:(NSString *)label action:(SEL)action keyCode:(NSInteger)keyCode isToggleable:(BOOL)isToggleable repeatable:(BOOL)repeatable {
    StreamKeyboardKeyButton *button = [StreamKeyboardBar makeKeyWithSymbolName:symbolName imageName:imageName label:label];
    return [self configureToolbarButton:button action:action keyCode:keyCode isToggleable:isToggleable repeatable:repeatable];
}

- (UIButton *)createTextKeyWithTitle:(NSString *)title label:(NSString *)label action:(SEL)action keyCode:(NSInteger)keyCode {
    StreamKeyboardKeyButton *button = [StreamKeyboardBar makeTextKeyWithTitle:title label:label];
    return [self configureToolbarButton:button action:action keyCode:keyCode isToggleable:NO repeatable:NO];
}

- (UIButton *)configureToolbarButton:(StreamKeyboardKeyButton *)button action:(SEL)action keyCode:(NSInteger)keyCode isToggleable:(BOOL)isToggleable repeatable:(BOOL)repeatable {
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    if (repeatable && keyCode != 0) {
        [button addTarget:self action:@selector(toolbarKeyTouchDown:) forControlEvents:UIControlEventTouchDown];
        [button addTarget:self action:@selector(stopToolbarKeyRepeat) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    }
    objc_setAssociatedObject(button, "keyCode", @(keyCode), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, "isToggleable", @(isToggleable), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, "modifierState", @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (isToggleable) {
        [toolbarModifierButtons addObject:button];
    }
    return button;
}

- (void)cycleKeyboardToolbarPage {
    keyboardPageIndex = (keyboardPageIndex + 1) % 3;
    if (keyInputField.inputAccessoryView != nil) {
        [StreamKeyboardBar setPage:keyboardPageIndex in:keyInputField.inputAccessoryView];
    }
    if (keyboardPageButton != nil) {
        NSString* activeTitle = keyboardPageIndex == 0 ? @"Keys" : (keyboardPageIndex == 1 ? @"Nav" : @"Fn");
        [StreamKeyboardBar updatePageButton:keyboardPageButton title:activeTitle];
    }
}

- (void)toolbarKeyTouchDown:(UIButton *)sender {
    [self stopToolbarKeyRepeat];
    short keyCode = [objc_getAssociatedObject(sender, "keyCode") shortValue];
    if (keyCode == 0) {
        return;
    }
    repeatingToolbarKeyCode = keyCode;
    toolbarRepeatDidFire = NO;
    toolbarRepeatDelayTimer = [NSTimer scheduledTimerWithTimeInterval:0.35
                                                               target:self
                                                             selector:@selector(beginToolbarRepeatFire)
                                                             userInfo:nil
                                                              repeats:NO];
}

- (void)beginToolbarRepeatFire {
    toolbarRepeatDelayTimer = nil;
    if (repeatingToolbarKeyCode == 0) {
        return;
    }
    toolbarRepeatDidFire = YES;
    [self sendTapKeyCode:repeatingToolbarKeyCode];
    toolbarRepeatFireTimer = [NSTimer scheduledTimerWithTimeInterval:0.065
                                                              target:self
                                                            selector:@selector(fireRepeatingToolbarKey)
                                                            userInfo:nil
                                                             repeats:YES];
}

- (void)fireRepeatingToolbarKey {
    if (repeatingToolbarKeyCode == 0) {
        [self stopToolbarKeyRepeat];
        return;
    }
    [self sendTapKeyCode:repeatingToolbarKeyCode];
}

- (void)stopToolbarKeyRepeat {
    [toolbarRepeatDelayTimer invalidate];
    toolbarRepeatDelayTimer = nil;
    [toolbarRepeatFireTimer invalidate];
    toolbarRepeatFireTimer = nil;
    repeatingToolbarKeyCode = 0;
}

- (void)sendTapKeyCode:(short)keyCode {
    dispatch_async([self ensureKeyboardQueue], ^{
        LiSendKeyboardEvent(keyCode, KEY_ACTION_DOWN, 0);
        usleep(15 * 1000);
        LiSendKeyboardEvent(keyCode, KEY_ACTION_UP, 0);
    });
}

- (void)scheduleReleaseOneShotToolbarModifiers {
    BOOL hasOneShot = NO;
    for (StreamKeyboardKeyButton* modBtn in toolbarModifierButtons) {
        if (modBtn.modifierState == 1) {
            hasOneShot = YES;
            break;
        }
    }
    if (!hasOneShot) {
        return;
    }
    __weak StreamView* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        StreamView* strongSelf = weakSelf;
        if (strongSelf == nil) {
            return;
        }
        NSMutableArray<NSNumber*>* releaseCodes = nil;
        for (StreamKeyboardKeyButton* modBtn in strongSelf->toolbarModifierButtons) {
            if (modBtn.modifierState == 1) {
                short modCode = [objc_getAssociatedObject(modBtn, "keyCode") shortValue];
                modBtn.modifierState = 0;
                objc_setAssociatedObject(modBtn, "modifierState", @(0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                [strongSelf->keysDown removeObject:@(modCode)];
                if (releaseCodes == nil) {
                    releaseCodes = [NSMutableArray array];
                }
                [releaseCodes addObject:@(modCode)];
            }
        }
        if (releaseCodes.count > 0) {
            dispatch_async([strongSelf ensureKeyboardQueue], ^{
                for (NSNumber* code in releaseCodes) {
                    LiSendKeyboardEvent(code.shortValue, KEY_ACTION_UP, 0);
                }
            });
        }
    });
}
#endif

- (void)toolbarButtonClicked:(UIButton *)sender {
#if !TARGET_OS_TV
    BOOL wasRepeating = toolbarRepeatDidFire;
    toolbarRepeatDidFire = NO;
    [self stopToolbarKeyRepeat];
    if (wasRepeating) {
        [self scheduleReleaseOneShotToolbarModifiers];
        return;
    }
#endif
    BOOL isToggleable = [objc_getAssociatedObject(sender, "isToggleable") boolValue];
    short keyCode = [objc_getAssociatedObject(sender, "keyCode") shortValue];
    // Close keyboard if done button clicked
    if (!keyCode) {
#if !TARGET_OS_TV
        [self closeKeyboard];
#else
        if (isInputingText) {
            [keyInputField resignFirstResponder];
            isInputingText = false;
        }
        [self releaseHeldSoftwareKeys];
#endif
        return;
    }
    if (isToggleable) {
        NSInteger nextState = ([objc_getAssociatedObject(sender, "modifierState") integerValue] + 1) % 3;
        objc_setAssociatedObject(sender, "modifierState", @(nextState), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#if !TARGET_OS_TV
        if ([sender isKindOfClass:[StreamKeyboardKeyButton class]]) {
            ((StreamKeyboardKeyButton*)sender).modifierState = nextState;
        } else {
            sender.selected = (nextState != 0);
        }
#else
        sender.selected = (nextState != 0);
#endif
        if (nextState == 1) {
            [keysDown addObject:@(keyCode)];
            dispatch_async([self ensureKeyboardQueue], ^{
                LiSendKeyboardEvent(keyCode, KEY_ACTION_DOWN, 0);
            });
        } else if (nextState == 0) {
            [keysDown removeObject:@(keyCode)];
            dispatch_async([self ensureKeyboardQueue], ^{
                LiSendKeyboardEvent(keyCode, KEY_ACTION_UP, 0);
            });
        }
    }
    else {
#if !TARGET_OS_TV
        [self sendTapKeyCode:keyCode];
        [self scheduleReleaseOneShotToolbarModifiers];
#else
        dispatch_async([self ensureKeyboardQueue], ^{
            LiSendKeyboardEvent(keyCode, KEY_ACTION_DOWN, 0);
            usleep(15 * 1000);
            LiSendKeyboardEvent(keyCode, KEY_ACTION_UP, 0);
        });
#endif
    }
}

#if DEBUG && !TARGET_OS_TV
- (void)previewKeyboardHoldingKeyCode:(short)keyCode {
    if (!isInputingText) {
        [self toggleKeyboard];
    }
    UIView* accessory = keyInputField.inputAccessoryView;
    if (accessory == nil) {
        return;
    }
    NSMutableArray<UIView*>* pending = [NSMutableArray arrayWithObject:accessory];
    while (pending.count > 0) {
        UIView* view = pending.lastObject;
        [pending removeLastObject];
        [pending addObjectsFromArray:view.subviews];
        if ([view isKindOfClass:[UIButton class]]) {
            NSNumber* associatedCode = objc_getAssociatedObject(view, "keyCode");
            if (associatedCode != nil && associatedCode.shortValue == keyCode) {
                [self toolbarButtonClicked:(UIButton*)view];
                return;
            }
        }
    }
}
#endif

- (BOOL)handleMouseButtonEvent:(int)buttonAction forTouches:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    if (@available(iOS 13.4, *)) {
        UITouch* touch = [touches anyObject];
        if (touch.type == UITouchTypeIndirectPointer) {
            if (@available(iOS 14.0, *)) {
                if ([GCMouse current] != nil) {
                    // We'll handle this with GCMouse. Do nothing here.
                    return YES;
                }
            }
            
            UIEventButtonMask normalizedButtonMask;
            
            // iOS 14 includes the released button in the buttonMask for the release
            // event, while iOS 13 does not. Normalize that behavior here.
            if (@available(iOS 14.0, *)) {
                if (buttonAction == BUTTON_ACTION_RELEASE) {
                    normalizedButtonMask = lastMouseButtonMask & ~event.buttonMask;
                }
                else {
                    normalizedButtonMask = event.buttonMask;
                }
            }
            else {
                normalizedButtonMask = event.buttonMask;
            }
            
            UIEventButtonMask changedButtons = lastMouseButtonMask ^ normalizedButtonMask;
                        
            for (int i = BUTTON_LEFT; i <= BUTTON_X2; i++) {
                UIEventButtonMask buttonFlag;
                
                switch (i) {
                    // Right and Middle are reversed from what iOS uses
                    case BUTTON_RIGHT:
                        buttonFlag = UIEventButtonMaskForButtonNumber(2);
                        break;
                    case BUTTON_MIDDLE:
                        buttonFlag = UIEventButtonMaskForButtonNumber(3);
                        break;
                        
                    default:
                        buttonFlag = UIEventButtonMaskForButtonNumber(i);
                        break;
                }
                
                if (changedButtons & buttonFlag) {
                    LiSendMouseButtonEvent(buttonAction, i);
                }
            }
            
            lastMouseButtonMask = normalizedButtonMask;
            return YES;
        }
    }
#endif
    
    return NO;
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    // Native touches skip the legacy path below, but still count as user interaction
    hasUserInteracted = YES;
    
    if (((UITouch*)[touches anyObject]).type != UITouchTypeIndirectPointer &&
        [self shouldIgnoreTouchesForModeSwitch:event]) {
        return;
    }
    
    if (@available(iOS 13.4, *)) {
        UITouch *touch = [touches anyObject];
        if (touch.type == UITouchTypeIndirectPointer) {
            if (@available(iOS 14.0, *)) {
                if ([GCMouse current] != nil) {
                    // We'll handle this with GCMouse. Do nothing here.
                    return;
                }
            }
            
            // We must handle this event to properly support
            // drags while the middle, X1, or X2 mouse buttons are
            // held down. For some reason, left and right buttons
            // don't require this, but we do it anyway for them too.
            // Cursor movement without a button held down is handled
            // in pointerInteraction:regionForRequest:defaultRegion.
            [self updateCursorLocation:[touch locationInView:self] isMouse:YES];
            return;
        }
    }
    
    touches = [self routeTouchesThroughOnScreenControls:touches handler:^NSSet<UITouch *> *(NSSet<UITouch *> *candidates) {
        return [self->onScreenControls handleTouchMovedEvent:candidates];
    }];
    if (touches.count == 0) {
        return;
    }
    touches = [self processNativeTouches:touches withEvent:event];
    if (touches.count == 0) {
        return;
    }
#else
    hasUserInteracted = YES;
    
    if (onScreenControls != nil) {
        touches = [onScreenControls handleTouchMovedEvent:touches];
    }
#endif
    if (touches.count > 0) {
        [touchHandler touchesMoved:touches withEvent:event];
    }
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    BOOL handled = NO;
#if !TARGET_OS_TV
    BOOL swapCmdCtrl = [self effectiveSwapCmdCtrl];
#else
    BOOL swapCmdCtrl = NO;
#endif
    
    if (@available(iOS 13.4, tvOS 13.4, *)) {
        for (UIPress* press in presses) {
            // For now, we'll treated it as handled if we handle at least one of the
            // UIPress events inside the set.
            if ([KeyboardSupport sendKeyEventForPress:press down:YES swapCmdCtrl:swapCmdCtrl]) {
                // This will prevent the legacy UITextField from receiving the event
                handled = YES;
            }
        }
    }
    
    if (!handled) {
        [super pressesBegan:presses withEvent:event];
    }
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    BOOL handled = NO;
#if !TARGET_OS_TV
    BOOL swapCmdCtrl = [self effectiveSwapCmdCtrl];
#else
    BOOL swapCmdCtrl = NO;
#endif
    
    if (@available(iOS 13.4, tvOS 13.4, *)) {
        for (UIPress* press in presses) {
            // For now, we'll treated it as handled if we handle at least one of the
            // UIPress events inside the set.
            if ([KeyboardSupport sendKeyEventForPress:press down:NO swapCmdCtrl:swapCmdCtrl]) {
                // This will prevent the legacy UITextField from receiving the event
                handled = YES;
            }
        }
    }
    
    if (!handled) {
        [super pressesEnded:presses withEvent:event];
    }
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    BOOL handled = NO;
#if !TARGET_OS_TV
    BOOL swapCmdCtrl = [self effectiveSwapCmdCtrl];
#else
    BOOL swapCmdCtrl = NO;
#endif
    
    if (@available(iOS 13.4, tvOS 13.4, *)) {
        for (UIPress* press in presses) {
            if ([KeyboardSupport sendKeyEventForPress:press down:NO swapCmdCtrl:swapCmdCtrl]) {
                handled = YES;
            }
        }
    }
    
    if (!handled) {
        [super pressesCancelled:presses withEvent:event];
    }
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if ([self handleMouseButtonEvent:BUTTON_ACTION_RELEASE
                          forTouches:touches
                           withEvent:event]) {
        // If it's a mouse event, we're done
        return;
    }
    
    Log(LOG_D, @"Touch up");
    
    hasUserInteracted = YES;
    
#if !TARGET_OS_TV
    if ([self shouldIgnoreTouchesForModeSwitch:event]) {
        // An on-screen control held by one of these fingers still lets go
        if (onScreenControls != nil) {
            [onScreenControls handleTouchUpEvent:touches];
        }
        return;
    }
    touches = [self routeTouchesThroughOnScreenControls:touches handler:^NSSet<UITouch *> *(NSSet<UITouch *> *candidates) {
        return [self->onScreenControls handleTouchUpEvent:candidates];
    }];
    if (touches.count == 0) {
        return;
    }
    touches = [self processNativeTouches:touches withEvent:event];
    if (touches.count == 0) {
        return;
    }
#else
    if (onScreenControls != nil) {
        touches = [onScreenControls handleTouchUpEvent:touches];
    }
#endif
    if (touches.count > 0) {
        [touchHandler touchesEnded:touches withEvent:event];
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    if ([self shouldIgnoreTouchesForModeSwitch:event]) {
        if (onScreenControls != nil) {
            [onScreenControls handleTouchCancelledEvent:touches];
        }
        [self handleMouseButtonEvent:BUTTON_ACTION_RELEASE forTouches:touches withEvent:event];
        return;
    }
    touches = [self routeTouchesThroughOnScreenControls:touches handler:^NSSet<UITouch *> *(NSSet<UITouch *> *candidates) {
        return [self->onScreenControls handleTouchCancelledEvent:candidates];
    }];
    if (touches.count == 0) {
        return;
    }
    touches = [self processNativeTouches:touches withEvent:event];
    if (touches.count == 0) {
        return;
    }
#else
    if (onScreenControls != nil) {
        touches = [onScreenControls handleTouchCancelledEvent:touches];
        if (touches.count == 0) {
            return;
        }
    }
#endif
    
    [touchHandler touchesCancelled:touches withEvent:event];
    [self handleMouseButtonEvent:BUTTON_ACTION_RELEASE
                      forTouches:touches
                       withEvent:event];
}

#if !TARGET_OS_TV
- (void) updateCursorLocation:(CGPoint)location isMouse:(BOOL)isMouse {
    CGPoint normalizedLocation = [self adjustCoordinatesForVideoArea:location];
    CGSize videoSize = [self getVideoAreaSize];
    
    // Send the mouse position relative to the video region if it has changed
    // if we're receiving coordinates from a real mouse.
    //
    // NB: It is important for functionality (not just optimization) to only
    // send it if the value has changed. We will receive one of these events
    // any time the user presses a modifier key, which can result in errant
    // mouse motion when using a Citrix X1 mouse.
    if (normalizedLocation.x != lastMouseX || normalizedLocation.y != lastMouseY || !isMouse) {
        if (lastMouseX != 0 || lastMouseY != 0 || !isMouse) {
            LiSendMousePositionEvent(normalizedLocation.x, normalizedLocation.y, videoSize.width, videoSize.height);
        }
        
        if (isMouse) {
            lastMouseX = normalizedLocation.x;
            lastMouseY = normalizedLocation.y;
        }
    }
}

- (UIPointerRegion *)pointerInteraction:(UIPointerInteraction *)interaction
                       regionForRequest:(UIPointerRegionRequest *)request
                          defaultRegion:(UIPointerRegion *)defaultRegion API_AVAILABLE(ios(13.4)) {
    if (@available(iOS 14.0, *)) {
        if ([GCMouse current] != nil) {
            // We'll handle this with GCMouse. Do nothing here.
            return nil;
        }
    }
    
    // This logic mimics what iOS does with AVLayerVideoGravityResizeAspect
    CGSize videoSize;
    CGPoint videoOrigin;
    if (self.bounds.size.width > self.bounds.size.height * streamAspectRatio) {
        videoSize = CGSizeMake(self.bounds.size.height * streamAspectRatio, self.bounds.size.height);
    } else {
        videoSize = CGSizeMake(self.bounds.size.width, self.bounds.size.width / streamAspectRatio);
    }
    videoOrigin = CGPointMake(self.bounds.size.width / 2 - videoSize.width / 2,
                              self.bounds.size.height / 2 - videoSize.height / 2);
    
    // Move the cursor on the host if no buttons are pressed.
    // Motion with buttons pressed in handled in touchesMoved:
    if (lastMouseButtonMask == 0) {
        [self updateCursorLocation:request.location isMouse:YES];
    }
    
    // The pointer interaction should cover the video region only
    return [UIPointerRegion regionWithRect:CGRectMake(videoOrigin.x, videoOrigin.y, videoSize.width, videoSize.height) identifier:nil];
}

- (UIPointerStyle *)pointerInteraction:(UIPointerInteraction *)interaction styleForRegion:(UIPointerRegion *)region  API_AVAILABLE(ios(13.4)) {
    // Always hide the mouse cursor over our stream view
    return [UIPointerStyle hiddenPointerStyle];
}

- (void)mouseWheelMovedContinuous:(UIPanGestureRecognizer *)gesture {
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged:
            break;
        
        case UIGestureRecognizerStateEnded:
        default:
            // Ignore recognition failure and other states
            lastScrollTranslation = CGPointMake(0, 0);
            return;
    }
    
    CGSize boundsSize = self.bounds.size;
    if (boundsSize.width <= 0 || boundsSize.height <= 0) {
        return;
    }

    CGPoint currentScrollTranslation = [gesture translationInView:self];
    const short translationMultiplier = 120 * 20; // WHEEL_DELTA * 20
    
    {
        short translationDeltaY = ((currentScrollTranslation.y - lastScrollTranslation.y) / boundsSize.height) * translationMultiplier;
        if (translationDeltaY != 0) {
            LiSendHighResScrollEvent(translationDeltaY);
            lastScrollTranslation = currentScrollTranslation;
        }
    }

    {
        short translationDeltaX = ((currentScrollTranslation.x - lastScrollTranslation.x) / boundsSize.width) * translationMultiplier;
        if (translationDeltaX != 0) {
            // Direction is reversed from vertical scrolling
            LiSendHighResHScrollEvent(-translationDeltaX);
            lastScrollTranslation = currentScrollTranslation;
        }
    }
}

- (void)mouseWheelMovedDiscrete:(UIPanGestureRecognizer *)gesture {
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
        case UIGestureRecognizerStateChanged:
            break;
        
        case UIGestureRecognizerStateEnded:
        default:
            // Ignore recognition failure and other states
            lastScrollTranslation = CGPointMake(0, 0);
            return;
    }
    
    // Using velocityInView is 0 for discrete scroll events
    // when scrolling very slowly, but translationInView does work.
    CGPoint currentScrollTranslation = [gesture translationInView:self];
    
    {
        short translationDeltaY = currentScrollTranslation.y - lastScrollTranslation.y;
        if (translationDeltaY != 0) {
            LiSendScrollEvent(translationDeltaY > 0 ? 1 : -1);
        }
    }

    {
        short translationDeltaX = currentScrollTranslation.x - lastScrollTranslation.x;
        if (translationDeltaX != 0) {
            // Direction is reversed from vertical scrolling
            LiSendHScrollEvent(translationDeltaX < 0 ? 1 : -1);
        }
    }
    
    lastScrollTranslation = currentScrollTranslation;
}

#endif

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (@available(iOS 13.0, *)) {
        // Disable the 3 finger tap gestures that trigger the copy/paste/undo toolbar on iOS 13+
        return gestureRecognizer.name == nil || ![gestureRecognizer.name hasPrefix:@"kbProductivity."];
    }
    else {
        return YES;
    }
}

static void SendLowLevelKeyEventSync(struct KeyEvent event) {
    // When we want to send a modified key (like uppercase letters) we need to send the
    // modifier ("shift") separately from the key itself.
    if (event.modifier != 0) {
        static const struct {
            u_char flag;
            short vk;
        } modifierMap[] = {
            { MODIFIER_CTRL, 0x11 },
            { MODIFIER_ALT, 0x12 },
            { MODIFIER_META, 0x5B },
            { MODIFIER_SHIFT, 0x10 },
        };
        BOOL sentAny = NO;
        for (size_t i = 0; i < sizeof(modifierMap) / sizeof(modifierMap[0]); i++) {
            if (event.modifier & modifierMap[i].flag) {
                LiSendKeyboardEvent(modifierMap[i].vk, KEY_ACTION_DOWN, event.modifier);
                sentAny = YES;
            }
        }
        if (!sentAny && event.modifierKeycode != 0) {
            LiSendKeyboardEvent(event.modifierKeycode, KEY_ACTION_DOWN, event.modifier);
        }
    }
    // Let the host know these are not (necessarily) normalized to US English scancodes
    LiSendKeyboardEvent2(event.keycode, KEY_ACTION_DOWN, event.modifier, SS_KBE_FLAG_NON_NORMALIZED);
    usleep(15 * 1000);
    LiSendKeyboardEvent2(event.keycode, KEY_ACTION_UP, event.modifier, SS_KBE_FLAG_NON_NORMALIZED);
    if (event.modifier != 0) {
        static const struct {
            u_char flag;
            short vk;
        } modifierMap[] = {
            { MODIFIER_SHIFT, 0x10 },
            { MODIFIER_META, 0x5B },
            { MODIFIER_ALT, 0x12 },
            { MODIFIER_CTRL, 0x11 },
        };
        BOOL releasedAny = NO;
        for (size_t i = 0; i < sizeof(modifierMap) / sizeof(modifierMap[0]); i++) {
            if (event.modifier & modifierMap[i].flag) {
                LiSendKeyboardEvent(modifierMap[i].vk, KEY_ACTION_UP, event.modifier);
                releasedAny = YES;
            }
        }
        if (!releasedAny && event.modifierKeycode != 0) {
            LiSendKeyboardEvent(event.modifierKeycode, KEY_ACTION_UP, event.modifier);
        }
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    // This method is called when the "Return" key is pressed.
    dispatch_async([self ensureKeyboardQueue], ^{
        LiSendKeyboardEvent(0x0d, KEY_ACTION_DOWN, 0);
        usleep(15 * 1000);
        LiSendKeyboardEvent(0x0d, KEY_ACTION_UP, 0);
    });
#if !TARGET_OS_TV
    [self scheduleReleaseOneShotToolbarModifiers];
#endif
    return NO;
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
#if !TARGET_OS_TV
    [self stopToolbarKeyRepeat];
#endif
    isInputingText = false;
    [self releaseHeldSoftwareKeys];
}

- (void)onKeyboardPressed:(UITextField *)textField {
    NSString* inputText = textField.text;
    dispatch_async([self ensureKeyboardQueue], ^{
        // If the text became empty, we know the user pressed the backspace key.
        if (inputText.length == 0) {
            LiSendKeyboardEvent(0x08, KEY_ACTION_DOWN, 0);
            usleep(15 * 1000);
            LiSendKeyboardEvent(0x08, KEY_ACTION_UP, 0);
        } else {
            // Character 0 is our sentinel value ('0') when unchanged at the start
            BOOL hasSentinel = [inputText hasPrefix:@"0"];
            NSUInteger startIdx = hasSentinel ? 1 : 0;
            if (startIdx >= [inputText length]) {
                return;
            }

            // Check if any characters exist which can't be represented in a basic key event
            for (NSUInteger i = startIdx; i < [inputText length]; i++) {
                struct KeyEvent event = [KeyboardSupport translateKeyEvent:[inputText characterAtIndex:i] withModifierFlags:0];
                if (event.keycode == 0) {
                    // We found an unknown key, so send the string as UTF-8
                    NSString* payload = hasSentinel ? [inputText substringFromIndex:1] : inputText;
                    const char* utf8String = [payload UTF8String];
                    if (utf8String != NULL && utf8String[0] != '\0') {
                        LiSendUtf8TextEvent(utf8String, (int)strlen(utf8String));
                    }
                    return;
                }
            }
            
            // We didn't find any unknown characters, so send them all in order as basic key events
            for (NSUInteger i = startIdx; i < [inputText length]; i++) {
                struct KeyEvent event = [KeyboardSupport translateKeyEvent:[inputText characterAtIndex:i] withModifierFlags:0];
                if (event.keycode != 0) {
                    SendLowLevelKeyEventSync(event);
                }
            }
        }
    });
#if !TARGET_OS_TV
    [self scheduleReleaseOneShotToolbarModifiers];
#endif
    
    // Reset text field back to known state
    textField.text = @"0";
    
    // Move the insertion point back to the end of the text box
    UITextRange *textRange = [textField textRangeFromPosition:textField.endOfDocument toPosition:textField.endOfDocument];
    [textField setSelectedTextRange:textRange];
}

+ (NSDictionary<NSString *, NSNumber *> *)specialCharCodes {
    static NSDictionary<NSString *, NSNumber *> *codes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        codes = @{
            @"\r": @(0x0d),
            @"\b": @(0x08),
            UIKeyInputEscape: @(0x1b),
            UIKeyInputDownArrow: @(0x28),
            UIKeyInputUpArrow: @(0x26),
            UIKeyInputLeftArrow: @(0x25),
            UIKeyInputRightArrow: @(0x27),
        };
    });
    return codes;
}

- (void)specialCharPressed:(UIKeyCommand *)cmd {
#if !TARGET_OS_TV
    BOOL swap = [self effectiveSwapCmdCtrl];
#else
    BOOL swap = NO;
#endif
    NSNumber *vk = [StreamView specialCharCodes][cmd.input];
    if (vk == nil) {
        return;
    }
    struct KeyEvent event = [KeyboardSupport translateKeyEvent:0x20 withModifierFlags:[cmd modifierFlags] swapCmdCtrl:swap];
    event.keycode = vk.intValue;
    [self sendLowLevelEvent:event];
#if !TARGET_OS_TV
    [self scheduleReleaseOneShotToolbarModifiers];
#endif
}

- (void)keyPressed:(UIKeyCommand *)cmd {
#if !TARGET_OS_TV
    BOOL swap = [self effectiveSwapCmdCtrl];
#else
    BOOL swap = NO;
#endif
    struct KeyEvent event = [KeyboardSupport translateKeyEvent:[[cmd input] characterAtIndex:0] withModifierFlags:[cmd modifierFlags] swapCmdCtrl:swap];
    [self sendLowLevelEvent:event];
#if !TARGET_OS_TV
    [self scheduleReleaseOneShotToolbarModifiers];
#endif
}

- (void)sendLowLevelEvent:(struct KeyEvent)event {
    dispatch_async([self ensureKeyboardQueue], ^{
        SendLowLevelKeyEventSync(event);
    });
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (NSArray<UIKeyCommand *> *)keyCommands
{
    static NSArray<UIKeyCommand *> *cachedCommands;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *charset = @"qwertyuiopasdfghjklzxcvbnm1234567890\t§[]\\'\"/.,`<>-´ç+¡º;ñ= ";
        NSDictionary<NSString *, NSNumber *> *specialCodes = [StreamView specialCharCodes];
        NSMutableArray<UIKeyCommand *> *commands = [NSMutableArray arrayWithCapacity:charset.length * 4 + specialCodes.count * 7];
        NSMutableSet<NSString *> *seenChars = [NSMutableSet setWithCapacity:charset.length];

        [charset enumerateSubstringsInRange:NSMakeRange(0, charset.length)
                                    options:NSStringEnumerationByComposedCharacterSequences
                                 usingBlock:^(NSString *substring, NSRange substringRange, NSRange enclosingRange, BOOL *stop) {
                                     if ([seenChars containsObject:substring]) {
                                         return;
                                     }
                                     [seenChars addObject:substring];
                                     [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:0 action:@selector(keyPressed:)]];
                                     [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierShift action:@selector(keyPressed:)]];
                                     [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierControl action:@selector(keyPressed:)]];
                                     [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierAlternate action:@selector(keyPressed:)]];
                                 }];

        for (NSString *c in specialCodes) {
            [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                    modifierFlags:0
                                                           action:@selector(specialCharPressed:)]];
            [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                    modifierFlags:UIKeyModifierShift
                                                           action:@selector(specialCharPressed:)]];
            [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                    modifierFlags:UIKeyModifierShift | UIKeyModifierAlternate
                                                           action:@selector(specialCharPressed:)]];
            [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                    modifierFlags:UIKeyModifierShift | UIKeyModifierControl
                                                           action:@selector(specialCharPressed:)]];
            [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                    modifierFlags:UIKeyModifierControl
                                                           action:@selector(specialCharPressed:)]];
            [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                    modifierFlags:UIKeyModifierControl | UIKeyModifierAlternate
                                                           action:@selector(specialCharPressed:)]];
            [commands addObject:[UIKeyCommand keyCommandWithInput:c
                                                    modifierFlags:UIKeyModifierAlternate
                                                           action:@selector(specialCharPressed:)]];
        }

        cachedCommands = [commands copy];
    });
    return cachedCommands;
}

- (void)connectedStateDidChangeWithIdentifier:(NSUUID * _Nonnull)identifier isConnected:(BOOL)isConnected {
    NSLog(@"Citrix X1 mouse state change: %@ -> %s",
          identifier, isConnected ? "connected" : "disconnected");
}

- (void)mouseDidMoveWithIdentifier:(NSUUID * _Nonnull)identifier deltaX:(int16_t)deltaX deltaY:(int16_t)deltaY {
    accumulatedMouseDeltaX += deltaX / X1_MOUSE_SPEED_DIVISOR;
    accumulatedMouseDeltaY += deltaY / X1_MOUSE_SPEED_DIVISOR;
    
    short shortX = (short)accumulatedMouseDeltaX;
    short shortY = (short)accumulatedMouseDeltaY;
    
    if (shortX == 0 && shortY == 0) {
        return;
    }
    
    LiSendMouseMoveEvent(shortX, shortY);
    
    accumulatedMouseDeltaX -= shortX;
    accumulatedMouseDeltaY -= shortY;
}

- (int) buttonFromX1ButtonCode:(enum X1MouseButton)button {
    switch (button) {
        case X1MouseButtonLeft:
            return BUTTON_LEFT;
        case X1MouseButtonRight:
            return BUTTON_RIGHT;
        case X1MouseButtonMiddle:
            return BUTTON_MIDDLE;
        default:
            return -1;
    }
}

- (void)mouseDownWithIdentifier:(NSUUID * _Nonnull)identifier button:(enum X1MouseButton)button {
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, [self buttonFromX1ButtonCode:button]);
}

- (void)mouseUpWithIdentifier:(NSUUID * _Nonnull)identifier button:(enum X1MouseButton)button {
    LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, [self buttonFromX1ButtonCode:button]);
}

- (void)wheelDidScrollWithIdentifier:(NSUUID * _Nonnull)identifier deltaZ:(int8_t)deltaZ {
    LiSendScrollEvent(deltaZ);
}

#if !TARGET_OS_TV
- (BOOL)isMultipleTouchEnabled {
    return YES;
}
#endif

@end
