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
    
    NSDictionary<NSString *, NSNumber *> *dictCodes;
    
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
    absoluteTouchMode = settings.absoluteTouchMode;
    pencilAsPen = settings.pencilAsPen;
    swipeGestures = settings.swipeGestures;
    nativeFingerIds = [NSMapTable strongToStrongObjectsMapTable];
    lastFingerPoints = [NSMapTable strongToStrongObjectsMapTable];
#endif
    
    keysDown = [[NSMutableSet alloc] init];
    keyInputField = [[KeyboardInputField alloc] initWithFrame:CGRectZero];
    [keyInputField setKeyboardType:UIKeyboardTypeDefault];
    [keyInputField setAutocorrectionType:UITextAutocorrectionTypeNo];
    [keyInputField setAutocapitalizationType:UITextAutocapitalizationTypeNone];
    [keyInputField setSpellCheckingType:UITextSpellCheckingTypeNo];
    [self addSubview:keyInputField];
    
#if TARGET_OS_TV
    // tvOS requires RelativeTouchHandler to manage Apple Remote input
    self->touchHandler = [[RelativeTouchHandler alloc] initWithView:self];
#else
    // iOS uses RelativeTouchHandler or AbsoluteTouchHandler depending on user preference
    self->touchHandler = [self makeTouchHandlerForAbsoluteMode:settings.absoluteTouchMode];
    
    onScreenControls = [[OnScreenControls alloc] initWithView:self controllerSup:controllerSupport streamConfig:streamConfig];
    onScreenControls.delegate = self;
    OnScreenControlsLevel level = (OnScreenControlsLevel)[settings.onscreenControls integerValue];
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
    return [[RelativeTouchHandler alloc] initWithView:self];
}

- (BOOL)isAbsoluteTouchMode {
    return absoluteTouchMode;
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
    [onScreenControls tearDown];
    // Both hold this view, so letting them go lets the view go
    touchHandler = nil;
    onScreenControls = nil;
}

- (void)closeKeyboard {
    if (isInputingText) {
        // Ending editing lets go of any modifier held on the keyboard bar
        [keyInputField resignFirstResponder];
        isInputingText = false;
    }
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
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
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
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PEN_HOVER_LEAVE_DELAY * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    if (generation != self->penHoverGeneration || self->activePenTouch != nil || self->penHovering) {
                        return;
                    }
                    
                    // A squeeze while hovering holds the button, so let go of it
                    if (self->penSecondaryArmed) {
                        self->penSecondaryArmed = NO;
                        LiSendPenEvent(LI_TOUCH_EVENT_BUTTON_ONLY, [self currentPenTool], 0,
                                       0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN, LI_TILT_UNKNOWN);
                    }
                    LiSendPenEvent(LI_TOUCH_EVENT_HOVER_LEAVE, [self currentPenTool], 0, leaveLocation.x, leaveLocation.y,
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
        NSUInteger generation = ++keyboardTapGeneration;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(THREE_FINGER_TAP_DELAY * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (generation == self->keyboardTapGeneration) {
                [self toggleKeyboard];
            }
        });
#endif
    }
}

- (void)toggleKeyboard {
    if (isInputingText) {
        Log(LOG_D, @"Closing the keyboard");
        [keyInputField resignFirstResponder];
        isInputingText = false;
    } else {
        Log(LOG_D, @"Opening the keyboard");
        // Prepare the textbox used to capture keyboard events.
        keyInputField.delegate = self;
        keyInputField.text = @"0";
#if !TARGET_OS_TV
        // The bar above the keyboard holds the keys a touch keyboard lacks
        SEL clicked = @selector(toolbarButtonClicked:);
        UIButton* doneKey = [self createKeyWithSymbol:@"keyboard.chevron.compact.down" imageNamed:nil label:@"Done" action:clicked keyCode:0x00 isToggleable:NO];
        NSArray<UIButton*>* keys;
        BOOL isMac = hostConfig.hostPlatform != nil && [hostConfig.hostPlatform caseInsensitiveCompare:@"macos"] == NSOrderedSame;
        if (isMac) {
            // A Mac's own modifier keys, in the order of its keyboard. The key codes are the same:
            // the host maps the Windows key to Command and Alt to Option.
            keys = @[
                [self createKeyWithSymbol:@"escape" imageNamed:nil label:@"Escape" action:clicked keyCode:0x1B isToggleable:NO],
                [self createKeyWithSymbol:@"arrow.right.to.line" imageNamed:nil label:@"Tab" action:clicked keyCode:0x09 isToggleable:NO],
                [self createKeyWithSymbol:@"shift" imageNamed:nil label:@"Shift" action:clicked keyCode:0xA0 isToggleable:YES],
                [self createKeyWithSymbol:@"control" imageNamed:nil label:@"Control" action:clicked keyCode:0xA2 isToggleable:YES],
                [self createKeyWithSymbol:@"option" imageNamed:nil label:@"Option" action:clicked keyCode:0xA4 isToggleable:YES],
                [self createKeyWithSymbol:@"command" imageNamed:nil label:@"Command" action:clicked keyCode:0x5B isToggleable:YES],
                [self createKeyWithSymbol:@"delete.right" imageNamed:nil label:@"Forward Delete" action:clicked keyCode:0x2E isToggleable:NO],
            ];
        }
        else {
            // Windows's keys, in the order of its keyboard. Only the Windows logo has no symbol.
            keys = @[
                [self createKeyWithSymbol:nil imageNamed:@"WindowsIcon.png" label:@"Windows" action:clicked keyCode:0x5B isToggleable:YES],
                [self createKeyWithSymbol:@"escape" imageNamed:nil label:@"Escape" action:clicked keyCode:0x1B isToggleable:NO],
                [self createKeyWithSymbol:@"arrow.right.to.line" imageNamed:nil label:@"Tab" action:clicked keyCode:0x09 isToggleable:NO],
                [self createKeyWithSymbol:@"shift" imageNamed:nil label:@"Shift" action:clicked keyCode:0xA0 isToggleable:YES],
                [self createKeyWithSymbol:@"control" imageNamed:nil label:@"Control" action:clicked keyCode:0xA2 isToggleable:YES],
                [self createKeyWithSymbol:@"alt" imageNamed:nil label:@"Alt" action:clicked keyCode:0xA4 isToggleable:YES],
                [self createKeyWithSymbol:@"delete.right" imageNamed:nil label:@"Delete" action:clicked keyCode:0x2E isToggleable:NO],
            ];
        }
        keyInputField.inputAccessoryView = [StreamKeyboardBar makeBarWithDoneKey:doneKey keys:keys width:self.bounds.size.width];
#endif
        [keyInputField becomeFirstResponder];
        [keyInputField addTarget:self action:@selector(onKeyboardPressed:) forControlEvents:UIControlEventEditingChanged];
        
        // Undo causes issues for our state management, so turn it off
        [keyInputField.undoManager disableUndoRegistration];
        
        isInputingText = true;
    }
}

#if !TARGET_OS_TV
- (UIButton *)createKeyWithSymbol:(NSString *)symbolName imageNamed:(NSString *)imageName label:(NSString *)label action:(SEL)action keyCode:(NSInteger)keyCode isToggleable:(BOOL)isToggleable {
    UIButton *button = [StreamKeyboardBar makeKeyWithSymbolName:symbolName imageName:imageName label:label];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(button, "keyCode", @(keyCode), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, "isToggleable", @(isToggleable), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, "isOn", @(NO), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return button;
}
#endif

- (void)toolbarButtonClicked:(UIButton *)sender {
    BOOL isToggleable = [objc_getAssociatedObject(sender, "isToggleable") boolValue];
    BOOL isOn = [objc_getAssociatedObject(sender, "isOn") boolValue];
    if (isToggleable){
        isOn = !isOn;
        // A held key is drawn filled, and VoiceOver reads it as selected
        sender.selected = isOn;
    }
    // Update the new on/off state of the button
    objc_setAssociatedObject(sender, "isOn", @(isOn), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Get the keyCode parameter and convert to short for key press event
    short keyCode = [objc_getAssociatedObject(sender, "keyCode") shortValue];
    // Close keyboard if done button clicked
    if (!keyCode) {
        [keyInputField resignFirstResponder];
        isInputingText = false;
    }
    else {
        // Send key press event using keyCode parameter, toggle if necessary
        if (isToggleable){
            if (isOn){
                LiSendKeyboardEvent(keyCode, KEY_ACTION_DOWN, 0);
                [keysDown addObject:@(keyCode)];
            } else {
                LiSendKeyboardEvent(keyCode, KEY_ACTION_UP, 0);
                [keysDown removeObject:@(keyCode)];
            }
        }
        else {
            LiSendKeyboardEvent(keyCode, KEY_ACTION_DOWN, 0);
            usleep(50 * 1000);
            LiSendKeyboardEvent(keyCode, KEY_ACTION_UP, 0);
        }
    }
}

#if DEBUG && !TARGET_OS_TV
- (void)previewKeyboardHoldingKeyCode:(short)keyCode {
    if (!isInputingText) {
        [self toggleKeyboard];
    }
    NSMutableArray<UIView*>* pending = [NSMutableArray arrayWithObject:keyInputField.inputAccessoryView];
    while (pending.count > 0) {
        UIView* view = pending.lastObject;
        [pending removeLastObject];
        [pending addObjectsFromArray:view.subviews];
        if ([view isKindOfClass:[UIButton class]] && [objc_getAssociatedObject(view, "keyCode") shortValue] == keyCode) {
            [self toolbarButtonClicked:(UIButton*)view];
            return;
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
    
    if (@available(iOS 13.4, tvOS 13.4, *)) {
        for (UIPress* press in presses) {
            // For now, we'll treated it as handled if we handle at least one of the
            // UIPress events inside the set.
            if ([KeyboardSupport sendKeyEventForPress:press down:YES]) {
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
    
    if (@available(iOS 13.4, tvOS 13.4, *)) {
        for (UIPress* press in presses) {
            // For now, we'll treated it as handled if we handle at least one of the
            // UIPress events inside the set.
            if ([KeyboardSupport sendKeyEventForPress:press down:NO]) {
                // This will prevent the legacy UITextField from receiving the event
                handled = YES;
            }
        }
    }
    
    if (!handled) {
        [super pressesEnded:presses withEvent:event];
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
    
    CGPoint currentScrollTranslation = [gesture translationInView:self];
    const short translationMultiplier = 120 * 20; // WHEEL_DELTA * 20
    
    {
        short translationDeltaY = ((currentScrollTranslation.y - lastScrollTranslation.y) / self.bounds.size.height) * translationMultiplier;
        if (translationDeltaY != 0) {
            LiSendHighResScrollEvent(translationDeltaY);
            lastScrollTranslation = currentScrollTranslation;
        }
    }

    {
        short translationDeltaX = ((currentScrollTranslation.x - lastScrollTranslation.x) / self.bounds.size.width) * translationMultiplier;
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

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    // This method is called when the "Return" key is pressed.
    LiSendKeyboardEvent(0x0d, KEY_ACTION_DOWN, 0);
    usleep(50 * 1000);
    LiSendKeyboardEvent(0x0d, KEY_ACTION_UP, 0);
    return NO;
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    for (NSNumber* keyCode in keysDown) {
        LiSendKeyboardEvent([keyCode shortValue], KEY_ACTION_UP, 0);
    }
    [keysDown removeAllObjects];
}

- (void)onKeyboardPressed:(UITextField *)textField {
    NSString* inputText = textField.text;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        // If the text became empty, we know the user pressed the backspace key.
        if ([inputText isEqual:@""]) {
            LiSendKeyboardEvent(0x08, KEY_ACTION_DOWN, 0);
            usleep(50 * 1000);
            LiSendKeyboardEvent(0x08, KEY_ACTION_UP, 0);
        } else {
            // Character 0 will be our known sentinel value
            
            // Check if any characters exist which can't be represented in a basic key event
            for (int i = 1; i < [inputText length]; i++) {
                struct KeyEvent event = [KeyboardSupport translateKeyEvent:[inputText characterAtIndex:i] withModifierFlags:0];
                if (event.keycode == 0) {
                    // We found an unknown key, so send the entire string as UTF-8
                    const char* utf8String = [inputText UTF8String];
                    
                    // Skip the first character which is our sentinel
                    LiSendUtf8TextEvent(utf8String + 1, (int)strlen(utf8String) - 1);
                    return;
                }
            }
            
            // We didn't find any unknown characters, so send them all as basic key events
            for (int i = 1; i < [inputText length]; i++) {
                struct KeyEvent event = [KeyboardSupport translateKeyEvent:[inputText characterAtIndex:i] withModifierFlags:0];
                assert(event.keycode != 0);
                [self sendLowLevelEvent:event];
            }
        }
    });
    
    // Reset text field back to known state
    textField.text = @"0";
    
    // Move the insertion point back to the end of the text box
    UITextRange *textRange = [textField textRangeFromPosition:textField.endOfDocument toPosition:textField.endOfDocument];
    [textField setSelectedTextRange:textRange];
}

- (void)specialCharPressed:(UIKeyCommand *)cmd {
    struct KeyEvent event = [KeyboardSupport translateKeyEvent:0x20 withModifierFlags:[cmd modifierFlags]];
    event.keycode = [[dictCodes valueForKey:[cmd input]] intValue];
    [self sendLowLevelEvent:event];
}

- (void)keyPressed:(UIKeyCommand *)cmd {
    struct KeyEvent event = [KeyboardSupport translateKeyEvent:[[cmd input] characterAtIndex:0] withModifierFlags:[cmd modifierFlags]];
    [self sendLowLevelEvent:event];
}

- (void)sendLowLevelEvent:(struct KeyEvent)event {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        // When we want to send a modified key (like uppercase letters) we need to send the
        // modifier ("shift") seperately from the key itself.
        if (event.modifier != 0) {
            LiSendKeyboardEvent(event.modifierKeycode, KEY_ACTION_DOWN, event.modifier);
        }
        // Let the host know these are not (necessarily) normalized to US English scancodes
        LiSendKeyboardEvent2(event.keycode, KEY_ACTION_DOWN, event.modifier, SS_KBE_FLAG_NON_NORMALIZED);
        usleep(50 * 1000);
        LiSendKeyboardEvent2(event.keycode, KEY_ACTION_UP, event.modifier, SS_KBE_FLAG_NON_NORMALIZED);
        if (event.modifier != 0) {
            LiSendKeyboardEvent(event.modifierKeycode, KEY_ACTION_UP, event.modifier);
        }
    });
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (NSArray<UIKeyCommand *> *)keyCommands
{
    NSString *charset = @"qwertyuiopasdfghjklzxcvbnm1234567890\t§[]\\'\"/.,`<>-´ç+`¡'º;ñ= ";
    
    NSMutableArray<UIKeyCommand *> * commands = [NSMutableArray<UIKeyCommand *> array];
    dictCodes = [[NSDictionary alloc] initWithObjectsAndKeys: [NSNumber numberWithInt: 0x0d], @"\r", [NSNumber numberWithInt: 0x08], @"\b", [NSNumber numberWithInt: 0x1b], UIKeyInputEscape, [NSNumber numberWithInt: 0x28], UIKeyInputDownArrow, [NSNumber numberWithInt: 0x26], UIKeyInputUpArrow, [NSNumber numberWithInt: 0x25], UIKeyInputLeftArrow, [NSNumber numberWithInt: 0x27], UIKeyInputRightArrow, nil];
    
    [charset enumerateSubstringsInRange:NSMakeRange(0, charset.length)
                                options:NSStringEnumerationByComposedCharacterSequences
                             usingBlock:^(NSString *substring, NSRange substringRange, NSRange enclosingRange, BOOL *stop) {
                                 [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:0 action:@selector(keyPressed:)]];
                                 [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierShift action:@selector(keyPressed:)]];
                                 [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierControl action:@selector(keyPressed:)]];
                                 [commands addObject:[UIKeyCommand keyCommandWithInput:substring modifierFlags:UIKeyModifierAlternate action:@selector(keyPressed:)]];
                             }];
    
    for (NSString *c in [dictCodes keyEnumerator]) {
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
    
    return commands;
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
