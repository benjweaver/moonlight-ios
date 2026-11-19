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
    
    id<UserInteractionDelegate> interactionDelegate;
    NSTimer* interactionTimer;
    BOOL hasUserInteracted;
    
    NSDictionary<NSString *, NSNumber *> *dictCodes;
    
#if !TARGET_OS_TV
    // Native touch and pen input (requires host support)
    BOOL absoluteTouchMode;
    BOOL pencilAsPen;
    NSMapTable<UITouch*, NSNumber*>* nativeFingerIds;
    UITouch* activePenTouch;
    BOOL penHovering;
    BOOL penHoverLeavePending;
    NSUInteger penHoverGeneration;
    NSMapTable<UITouch*, NSValue*>* lastFingerPoints;
    NSMapTable<UITouch*, NSValue*>* heldEdgeStarts;  // Normalized start of a finger held at the top or bottom edge
    NSMapTable<UITouch*, NSNumber*>* heldEdgeTimes;
    NSMutableSet<UITouch*>* pendingLifts;  // Edge taps put down and waiting for their lift
    BOOL fingerSendFailed;
    BOOL penEraserActive;
    BOOL penSecondaryArmed;
#endif
}

- (void) setupStreamView:(ControllerSupport*)controllerSupport
     interactionDelegate:(id<UserInteractionDelegate>)interactionDelegate
                  config:(StreamConfiguration*)streamConfig {
    self->interactionDelegate = interactionDelegate;
    self->streamAspectRatio = (float)streamConfig.width / (float)streamConfig.height;
    
    TemporarySettings* settings = [[[DataManager alloc] init] getSettings];
    
#if !TARGET_OS_TV
    absoluteTouchMode = settings.absoluteTouchMode;
    pencilAsPen = settings.pencilAsPen;
    nativeFingerIds = [NSMapTable strongToStrongObjectsMapTable];
    lastFingerPoints = [NSMapTable strongToStrongObjectsMapTable];
    heldEdgeStarts = [NSMapTable strongToStrongObjectsMapTable];
    heldEdgeTimes = [NSMapTable strongToStrongObjectsMapTable];
    pendingLifts = [NSMutableSet set];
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
    if (settings.absoluteTouchMode) {
        AbsoluteTouchHandler* absoluteHandler = [[AbsoluteTouchHandler alloc] initWithView:self];
        absoluteHandler.swipeGestures = settings.swipeGestures;
        self->touchHandler = absoluteHandler;
    }
    else {
        self->touchHandler = [[RelativeTouchHandler alloc] initWithView:self];
    }
    
    onScreenControls = [[OnScreenControls alloc] initWithView:self controllerSup:controllerSupport streamConfig:streamConfig];
    OnScreenControlsLevel level = (OnScreenControlsLevel)[settings.onscreenControls integerValue];
    if (settings.absoluteTouchMode) {
        Log(LOG_I, @"On-screen controls disabled in absolute touch mode");
        [onScreenControls setLevel:OnScreenControlsLevelOff];
    }
    else if (level == OnScreenControlsLevelAuto) {
        [controllerSupport initAutoOnScreenControlMode:onScreenControls];
    }
    else {
        Log(LOG_I, @"Setting manual on-screen controls level: %d", (int)level);
        [onScreenControls setLevel:level];
    }
    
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
    [onScreenControls show];
#endif
}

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
        // An edge tap's touch has ended, but its lift is still on its way
        if (![liveTouches containsObject:touch] && ![pendingLifts containsObject:touch]) {
            LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL, [nativeFingerIds objectForKey:touch].unsignedIntValue,
                             0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN);
            [nativeFingerIds removeObjectForKey:touch];
            [lastFingerPoints removeObjectForKey:touch];
            [heldEdgeStarts removeObjectForKey:touch];
            [heldEdgeTimes removeObjectForKey:touch];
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

// A fingertip lands a few points in from the edge of the phone, which on the host's much larger
// display is too far in for it to start an edge swipe (the Dock, the menu bar). UIKit points are
// nearly the same physical size on every iPhone (about 2.5 mm and 1.2 mm here) and a little larger
// on an iPad (about 3 mm and 1.5 mm), which is still a fingertip's width.
#define EDGE_START_ZONE 16.0
#define EDGE_START_SLOP 8.0
#define EDGE_START_HOLD 0.15
#define EDGE_TAP_LENGTH 0.04

- (void)sendFingerDownWithPointerId:(NSNumber*)pointerId location:(CGPoint)location touch:(UITouch*)touch {
    CGSize videoSize = [self getVideoAreaSize];
    float contactArea = videoSize.width > 0 ? MIN(MAX((float)(touch.majorRadius * 2 / videoSize.width), 0.0f), 1.0f) : 0.0f;
    LiSendTouchEvent(LI_TOUCH_EVENT_DOWN, pointerId.unsignedIntValue, location.x, location.y,
                     0.0f, contactArea, 0.0f, LI_ROT_UNKNOWN);
    [lastFingerPoints setObject:[NSValue valueWithCGPoint:location] forKey:touch];
}

// Puts a held finger down: on the edge it started near, or where it landed.
- (void)releaseHeldTouch:(UITouch*)touch onEdge:(BOOL)onEdge {
    NSValue* held = [heldEdgeStarts objectForKey:touch];
    NSNumber* pointerId = [nativeFingerIds objectForKey:touch];
    if (held == nil || pointerId == nil) {
        return;
    }
    CGPoint start = held.CGPointValue;
    CGPoint startLocation;
    [self normalizeLocation:start into:&startLocation];
    if (onEdge) {
        startLocation.y = start.y >= CGRectGetMidY(self.bounds) ? 1.0f : 0.0f;
    }
    [heldEdgeStarts removeObjectForKey:touch];
    [heldEdgeTimes removeObjectForKey:touch];
    [self sendFingerDownWithPointerId:pointerId location:startLocation touch:touch];
}

// Holds a finger that lands at the top or bottom edge until it shows what it is: moving inward
// sends its down exactly on the edge, so the host sees an edge swipe; anything else (moving
// another way, staying put for EDGE_START_HOLD, lifting) sends it where it landed, so taps and
// presses near the edge stay exact. Returns whether the caller should go on to send this event.
- (BOOL)resolveEdgeStartForTouch:(UITouch*)touch pointerId:(NSNumber*)pointerId type:(uint8_t)type location:(CGPoint)location {
    CGPoint point = [touch locationInView:self];
    if (type == LI_TOUCH_EVENT_DOWN) {
        // Only where the view's edge is the screen's edge: on an iPad with Stage Manager, Split
        // View, or Slide Over, the window can end short of it, and swipes from the real edge
        // belong to iPadOS anyway.
        UIScreen* screen = self.window.windowScene.screen;
        CGRect onScreen = screen != nil ? [self convertRect:self.bounds toCoordinateSpace:screen.coordinateSpace] : CGRectNull;
        BOOL topIsScreenEdge = !CGRectIsNull(onScreen) && CGRectGetMinY(onScreen) <= CGRectGetMinY(screen.bounds) + 1;
        BOOL bottomIsScreenEdge = !CGRectIsNull(onScreen) && CGRectGetMaxY(onScreen) >= CGRectGetMaxY(screen.bounds) - 1;
        BOOL nearTop = topIsScreenEdge && point.y <= CGRectGetMinY(self.bounds) + EDGE_START_ZONE;
        BOOL nearBottom = bottomIsScreenEdge && point.y >= CGRectGetMaxY(self.bounds) - EDGE_START_ZONE;
        if (!nearTop && !nearBottom) {
            return YES;
        }
        [heldEdgeStarts setObject:[NSValue valueWithCGPoint:point] forKey:touch];
        [heldEdgeTimes setObject:@(touch.timestamp) forKey:touch];
        
        // A finger that stays put gets no more events, so a timer puts it down where it landed.
        __weak StreamView* weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(EDGE_START_HOLD * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf releaseHeldTouch:touch onEdge:NO];
        });
        return NO;
    }
    
    NSValue* held = [heldEdgeStarts objectForKey:touch];
    if (held == nil) {
        return YES;
    }
    CGPoint start = held.CGPointValue;
    
    switch (type) {
        case LI_TOUCH_EVENT_MOVE: {
            BOOL fromBottom = start.y >= CGRectGetMidY(self.bounds);
            CGFloat inward = fromBottom ? start.y - point.y : point.y - start.y;
            if (inward >= EDGE_START_SLOP) {
                [self releaseHeldTouch:touch onEdge:YES];
                return YES;
            }
            if (hypot(point.x - start.x, point.y - start.y) >= EDGE_START_SLOP) {
                [self releaseHeldTouch:touch onEdge:NO];
                return YES;
            }
            return NO;
        }
        case LI_TOUCH_EVENT_UP: {
            // A quick tap. Put it down now and lift it a moment later: a landing and a lift
            // with no time between them isn't a tap to the host.
            [self releaseHeldTouch:touch onEdge:NO];
            [pendingLifts addObject:touch];
            __weak StreamView* weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(EDGE_TAP_LENGTH * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf finishPendingLift:touch];
            });
            return NO;
        }
        default:
            // Cancelled before it was put down: the host never saw it, so only forget it.
            [heldEdgeStarts removeObjectForKey:touch];
            [heldEdgeTimes removeObjectForKey:touch];
            [nativeFingerIds removeObjectForKey:touch];
            [lastFingerPoints removeObjectForKey:touch];
            return NO;
    }
}

- (void)finishPendingLift:(UITouch*)touch {
    NSNumber* pointerId = [nativeFingerIds objectForKey:touch];
    if (![pendingLifts containsObject:touch] || pointerId == nil) {
        return;
    }
    [pendingLifts removeObject:touch];
    CGPoint location = [lastFingerPoints objectForKey:touch].CGPointValue;
    if (LiSendTouchEvent(LI_TOUCH_EVENT_UP, pointerId.unsignedIntValue, location.x, location.y,
                         0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN) < 0) {
        fingerSendFailed = YES;
    }
    [nativeFingerIds removeObjectForKey:touch];
    [lastFingerPoints removeObjectForKey:touch];
    if (fingerSendFailed && nativeFingerIds.count == 0) {
        fingerSendFailed = NO;
        LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL_ALL, 0, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN);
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
    
    if (![self resolveEdgeStartForTouch:touch pointerId:pointerId type:type location:location]) {
        return;
    }
    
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
    [heldEdgeStarts removeAllObjects];
    [heldEdgeTimes removeAllObjects];
    [pendingLifts removeAllObjects];
}

- (void)cancelAllNativeTouches {
    if (nativeFingerIds.count > 0 || fingerSendFailed) {
        LiSendTouchEvent(LI_TOUCH_EVENT_CANCEL_ALL, 0, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, LI_ROT_UNKNOWN);
        [nativeFingerIds removeAllObjects];
        [lastFingerPoints removeAllObjects];
        [heldEdgeStarts removeAllObjects];
        [heldEdgeTimes removeAllObjects];
        [pendingLifts removeAllObjects];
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
    touches = [self processNativeTouches:touches withEvent:event];
    if (touches.count == 0) {
        // Native touches don't reach the touch handler, but the keyboard gesture still applies
        [self toggleKeyboardIfThreeTouches:event];
        return;
    }
#endif
    
    if (![onScreenControls handleTouchDownEvent:touches]) {
        // We still inform the touch handler even if we're going trigger the
        // keyboard activation gesture. This is important to ensure the touch
        // handler has a consistent view of touch events to correctly suppress
        // activation of one or two finger gestures when a three finger gesture
        // is triggered.
        [touchHandler touchesBegan:touches withEvent:event];
        
        [self toggleKeyboardIfThreeTouches:event];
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
            // Prepare the toolbar above the keyboard for more options
            UIToolbar *customToolbarView = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, self.bounds.size.width, 44)];
            
            UIBarButtonItem *doneBarButton = [self createButtonWithImageNamed:@"DoneIcon.png" backgroundColor:[UIColor clearColor] target:self action:@selector(toolbarButtonClicked:) keyCode:0x00 isToggleable:NO];
            UIBarButtonItem *windowsBarButton = [self createButtonWithImageNamed:@"WindowsIcon.png" backgroundColor:[UIColor blackColor] target:self action:@selector(toolbarButtonClicked:) keyCode:0x5B isToggleable:YES];
            UIBarButtonItem *tabBarButton = [self createButtonWithImageNamed:@"TabIcon.png" backgroundColor:[UIColor blackColor] target:self action:@selector(toolbarButtonClicked:) keyCode:0x09 isToggleable:NO];
            UIBarButtonItem *shiftBarButton = [self createButtonWithImageNamed:@"ShiftIcon.png" backgroundColor:[UIColor blackColor] target:self action:@selector(toolbarButtonClicked:) keyCode:0xA0 isToggleable:YES];
            UIBarButtonItem *escapeBarButton = [self createButtonWithImageNamed:@"EscapeIcon.png" backgroundColor:[UIColor blackColor] target:self action:@selector(toolbarButtonClicked:) keyCode:0x1B isToggleable:NO];
            UIBarButtonItem *controlBarButton = [self createButtonWithImageNamed:@"ControlIcon.png" backgroundColor:[UIColor blackColor] target:self action:@selector(toolbarButtonClicked:) keyCode:0xA2 isToggleable:YES];
            UIBarButtonItem *altBarButton = [self createButtonWithImageNamed:@"AltIcon.png" backgroundColor:[UIColor blackColor] target:self action:@selector(toolbarButtonClicked:) keyCode:0xA4 isToggleable:YES];
            UIBarButtonItem *deleteBarButton = [self createButtonWithImageNamed:@"DeleteIcon.png" backgroundColor:[UIColor blackColor] target:self action:@selector(toolbarButtonClicked:) keyCode:0x2E isToggleable:NO];
            UIBarButtonItem *flexibleSpace = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil];
            
            [customToolbarView setItems:[NSArray arrayWithObjects:doneBarButton, windowsBarButton, escapeBarButton, tabBarButton, shiftBarButton, controlBarButton, altBarButton, deleteBarButton, flexibleSpace, nil]];
            keyInputField.inputAccessoryView = customToolbarView;
#endif
            [keyInputField becomeFirstResponder];
            [keyInputField addTarget:self action:@selector(onKeyboardPressed:) forControlEvents:UIControlEventEditingChanged];
            
            // Undo causes issues for our state management, so turn it off
            [keyInputField.undoManager disableUndoRegistration];
            
            isInputingText = true;
        }
    }
}

- (UIBarButtonItem *)createButtonWithImageNamed:(NSString *)imageName backgroundColor:(UIColor *)backgroundColor target:(id)target action:(SEL)action keyCode:(NSInteger)keyCode isToggleable:(BOOL)isToggleable {
    UIImage *image = [UIImage imageNamed:imageName];
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setImage:image forState:UIControlStateNormal];
    button.frame = CGRectMake(0, 0, 30, 30);
    // Toolbars lay out custom views with Auto Layout and ignore their frames, so without these
    // constraints the keys grow to their images' full size and overlap (iOS 26 and later).
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [button.widthAnchor constraintEqualToConstant:30],
        [button.heightAnchor constraintEqualToConstant:30],
    ]];
    button.imageView.contentMode = UIViewContentModeScaleAspectFit;
    button.imageView.backgroundColor = backgroundColor;
    button.imageView.layer.cornerRadius = 10.0;
    button.imageEdgeInsets = UIEdgeInsetsMake(6, 6, 6, 6);
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(button, "keyCode", @(keyCode), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, "isToggleable", @(isToggleable), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, "isOn", @(NO), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIBarButtonItem *barButton = [[UIBarButtonItem alloc] initWithCustomView:button];
    return barButton;
}

- (void)toolbarButtonClicked:(UIButton *)sender {
    BOOL isToggleable = [objc_getAssociatedObject(sender, "isToggleable") boolValue];
    BOOL isOn = [objc_getAssociatedObject(sender, "isOn") boolValue];
    if (isToggleable){
        isOn = !isOn;
        // Update the button's appearance based on its new state
        if (isOn) {
            sender.imageView.backgroundColor = [UIColor lightGrayColor];
        } else {
            sender.imageView.backgroundColor = [UIColor blackColor];
        }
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
    
    touches = [self processNativeTouches:touches withEvent:event];
    if (touches.count == 0) {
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
#endif
    
    hasUserInteracted = YES;
    
    if (![onScreenControls handleTouchMovedEvent:touches]) {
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
    touches = [self processNativeTouches:touches withEvent:event];
    if (touches.count == 0) {
        return;
    }
#endif
    
    if (![onScreenControls handleTouchUpEvent:touches]) {
        [touchHandler touchesEnded:touches withEvent:event];
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
#if !TARGET_OS_TV
    touches = [self processNativeTouches:touches withEvent:event];
    if (touches.count == 0) {
        return;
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
