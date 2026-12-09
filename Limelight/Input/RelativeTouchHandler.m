//
//  RelativeTouchHandler.m
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "RelativeTouchHandler.h"

#include <Limelight.h>

static const int REFERENCE_WIDTH = 1280;
static const int REFERENCE_HEIGHT = 720;

static const NSTimeInterval kHoldDragDelay = 0.420;
static const NSTimeInterval kDoubleTapDragWindow = 0.280;
static const CGFloat kDoubleTapDragMaxDistance = 28.0f;
static const CGFloat kThreeFingerSwipeDistance = 70.0f;
static const short VK_TAB = 0x09;
static const short VK_LEFT = 0x25;
static const short VK_UP = 0x26;
static const short VK_RIGHT = 0x27;
static const short VK_DOWN = 0x28;
static const short VK_D = 0x44;
static const short VK_LWIN = 0x5B;
static const short VK_LCONTROL = 0xA2;

static inline short ClampToInt16(double value) {
    if (!isfinite(value)) {
        return 0;
    }
    if (value > (double)INT16_MAX) {
        return INT16_MAX;
    }
    if (value < (double)INT16_MIN) {
        return INT16_MIN;
    }
    return (short)trunc(value);
}

@interface MLRelativeTouchDisplayLinkProxy : NSObject
- (instancetype)initWithTarget:(id)target selector:(SEL)selector;
- (void)handleDisplayLink:(CADisplayLink *)link;
@end

@implementation MLRelativeTouchDisplayLinkProxy {
    __weak id _target;
    SEL _selector;
}

- (instancetype)initWithTarget:(id)target selector:(SEL)selector {
    self = [super init];
    if (self) {
        _target = target;
        _selector = selector;
    }
    return self;
}

- (void)handleDisplayLink:(CADisplayLink *)link {
    id target = _target;
    if (target != nil) {
        void (*imp)(id, SEL, CADisplayLink *) = (void (*)(id, SEL, CADisplayLink *))[target methodForSelector:_selector];
        imp(target, _selector, link);
    } else {
        [link invalidate];
    }
}

@end

@implementation RelativeTouchHandler {
    CGPoint touchLocation, originalLocation;
    BOOL touchMoved;
    BOOL isDragging;
    NSTimer* dragTimer;
    NSUInteger peakTouchCount;

    // Fractional accumulators & acceleration timing
    double pointerAccumX;
    double pointerAccumY;
    CFTimeInterval lastMoveTime;
    NSTimeInterval lastTapUpTime;
    CGPoint lastTapUpLocation;

    // Two-finger scroll accumulators & momentum inertia
    double scrollAccumX;
    double scrollAccumY;
    double scrollVelocityX;
    double scrollVelocityY;
    CFTimeInterval lastScrollTime;
    CADisplayLink* inertiaDisplayLink;
    CFTimeInterval lastInertiaTimestamp;

    // Three-finger swipe gestures
    BOOL threeFingerSwipeCandidate;
    CGPoint threeFingerStartCentroid;

#if !TARGET_OS_TV
    UIImpactFeedbackGenerator* hapticGenerator;
#endif
    
#if TARGET_OS_TV
    UIGestureRecognizer* remotePressRecognizer;
    UIGestureRecognizer* remoteLongPressRecognizer;
#endif
    
    __weak UIView* view;
    dispatch_queue_t clickQueue;
}

- (id)initWithView:(StreamView*)view {
    self = [self init];
    self->view = view;
    self->clickQueue = dispatch_queue_create("com.moonlight.RelativeTouchClick",
                                             dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    self.pointerSensitivity = 1.0;
#if !TARGET_OS_TV
    hapticGenerator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
#endif
    
#if TARGET_OS_TV
    remotePressRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(remoteButtonPressed:)];
    remotePressRecognizer.allowedPressTypes = @[@(UIPressTypeSelect)];
    
    remoteLongPressRecognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(remoteButtonLongPressed:)];
    remoteLongPressRecognizer.allowedPressTypes = @[@(UIPressTypeSelect)];
    
    [self->view addGestureRecognizer:remotePressRecognizer];
    [self->view addGestureRecognizer:remoteLongPressRecognizer];
#endif
    
    return self;
}

- (void)dealloc {
    [dragTimer invalidate];
    dragTimer = nil;
    [inertiaDisplayLink invalidate];
    inertiaDisplayLink = nil;
}

- (void)stopInertia {
    [inertiaDisplayLink invalidate];
    inertiaDisplayLink = nil;
    scrollVelocityX = 0;
    scrollVelocityY = 0;
    lastInertiaTimestamp = 0;
}

- (void)startScrollInertia {
    [self stopInertia];
    // Only animate inertia if velocity is meaningful
    if (!isfinite(scrollVelocityX) || !isfinite(scrollVelocityY) || hypot(scrollVelocityX, scrollVelocityY) < 40.0) {
        scrollVelocityX = 0;
        scrollVelocityY = 0;
        return;
    }
    scrollVelocityX = MAX(-2400.0, MIN(2400.0, scrollVelocityX));
    scrollVelocityY = MAX(-2400.0, MIN(2400.0, scrollVelocityY));
    lastInertiaTimestamp = CACurrentMediaTime();
    MLRelativeTouchDisplayLinkProxy *proxy = [[MLRelativeTouchDisplayLinkProxy alloc] initWithTarget:self
                                                                                            selector:@selector(stepScrollInertia:)];
    inertiaDisplayLink = [CADisplayLink displayLinkWithTarget:proxy selector:@selector(handleDisplayLink:)];
    [inertiaDisplayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)stepScrollInertia:(CADisplayLink*)link {
    if (view == nil || !isfinite(scrollVelocityX) || !isfinite(scrollVelocityY)) {
        [self stopInertia];
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    double dt = lastInertiaTimestamp > 0 ? MIN(0.05, MAX(0.001, now - lastInertiaTimestamp)) : (1.0 / 60.0);
    lastInertiaTimestamp = now;

    double decay = pow(0.91, dt * 60.0);
    scrollVelocityX *= decay;
    scrollVelocityY *= decay;

    scrollAccumX += scrollVelocityX * dt * 10.0;
    scrollAccumY += scrollVelocityY * dt * 10.0;

    short stepY = ClampToInt16(scrollAccumY);
    short stepX = ClampToInt16(scrollAccumX);
    if (stepY != 0) {
        LiSendHighResScrollEvent(stepY);
        scrollAccumY -= stepY;
    }
    if (stepX != 0) {
        LiSendHighResHScrollEvent(-stepX);
        scrollAccumX -= stepX;
    }

    if (hypot(scrollVelocityX, scrollVelocityY) < 25.0) {
        [self stopInertia];
    }
}

- (CGPoint)centroidOfTouches:(NSSet*)touches {
    NSUInteger count = touches.count;
    if (count == 0) {
        return CGPointZero;
    }
    UIView *targetView = view;
    CGFloat x = 0, y = 0;
    for (UITouch* touch in touches) {
        CGPoint location = [touch locationInView:targetView];
        x += location.x;
        y += location.y;
    }
    return CGPointMake(x / (CGFloat)count, y / (CGFloat)count);
}

- (void)sendShortcut:(const short[])keys count:(int)count {
    char modifiers = 0;
    for (int i = 0; i < count; i++) {
        if (keys[i] == VK_LCONTROL) {
            modifiers |= MODIFIER_CTRL;
        }
        else if (keys[i] == VK_LWIN) {
            modifiers |= MODIFIER_META;
        }
        LiSendKeyboardEvent(0x8000 | keys[i], KEY_ACTION_DOWN, modifiers);
    }

    NSMutableArray<NSNumber*>* releaseKeys = [[NSMutableArray alloc] init];
    for (int i = count - 1; i >= 0; i--) {
        [releaseKeys addObject:@(keys[i])];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.050 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        char remaining = modifiers;
        for (NSNumber* releaseKey in releaseKeys) {
            short key = releaseKey.shortValue;
            if (key == VK_LCONTROL) {
                remaining &= ~MODIFIER_CTRL;
            }
            else if (key == VK_LWIN) {
                remaining &= ~MODIFIER_META;
            }
            LiSendKeyboardEvent(0x8000 | key, KEY_ACTION_UP, remaining);
        }
    });
}

- (void)performSwipeWithDeltaX:(CGFloat)dx deltaY:(CGFloat)dy {
    BOOL horizontal = fabs(dx) > fabs(dy);
    BOOL mac = self.swipeGestures == 1;
    if (mac) {
        short key = horizontal ? (dx < 0 ? VK_RIGHT : VK_LEFT) : (dy < 0 ? VK_UP : VK_DOWN);
        const short keys[] = { VK_LCONTROL, key };
        [self sendShortcut:keys count:2];
    }
    else if (horizontal) {
        const short keys[] = { VK_LCONTROL, VK_LWIN, dx < 0 ? VK_RIGHT : VK_LEFT };
        [self sendShortcut:keys count:3];
    }
    else if (dy < 0) {
        const short keys[] = { VK_LWIN, VK_TAB };
        [self sendShortcut:keys count:2];
    }
    else {
        const short keys[] = { VK_LWIN, VK_D };
        [self sendShortcut:keys count:2];
    }
#if !TARGET_OS_TV
    [hapticGenerator impactOccurred];
#endif
}

- (BOOL)isConfirmedMove:(CGPoint)currentPoint from:(CGPoint)originalPoint {
    // Movements of greater than 5 pixels are considered confirmed
    return hypot(originalPoint.x - currentPoint.x, originalPoint.y - currentPoint.y) >= 5.0;
}

- (void)onDragStart:(NSTimer*)timer {
    dragTimer = nil;
    if (!touchMoved && !isDragging) {
        isDragging = true;
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
#if !TARGET_OS_TV
        [hapticGenerator impactOccurred];
#endif
    }
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [self stopInertia];
    touchMoved = false;
    NSUInteger count = [[event allTouches] count];
    peakTouchCount = MAX(peakTouchCount, count);
    if (count > 2) {
        [dragTimer invalidate];
        dragTimer = nil;
        if (isDragging) {
            isDragging = false;
            LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
        }
        threeFingerSwipeCandidate = (count == 3 && self.swipeGestures != 0);
        if (threeFingerSwipeCandidate) {
            threeFingerStartCentroid = [self centroidOfTouches:[event allTouches]];
        }
        touchMoved = true;
        return;
    }

    threeFingerSwipeCandidate = NO;
    if (count == 1) {
        UITouch *touch = [[event allTouches] anyObject];
        originalLocation = touchLocation = [touch locationInView:view];
        pointerAccumX = 0;
        pointerAccumY = 0;
        lastMoveTime = CACurrentMediaTime();

        NSTimeInterval now = lastMoveTime;
        if (!isDragging &&
            lastTapUpTime > 0 &&
            (now - lastTapUpTime) <= kDoubleTapDragWindow &&
            hypot(originalLocation.x - lastTapUpLocation.x, originalLocation.y - lastTapUpLocation.y) <= kDoubleTapDragMaxDistance) {
            isDragging = true;
            lastTapUpTime = 0;
            LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
#if !TARGET_OS_TV
            [hapticGenerator impactOccurred];
#endif
        } else if (!isDragging) {
            [dragTimer invalidate];
            dragTimer = [NSTimer scheduledTimerWithTimeInterval:kHoldDragDelay
                                                     target:self
                                                   selector:@selector(onDragStart:)
                                                   userInfo:nil
                                                    repeats:NO];
        }
    }
    else if (count == 2) {
        [dragTimer invalidate];
        dragTimer = nil;
        CGPoint avg = [self centroidOfTouches:[event allTouches]];
        originalLocation = touchLocation = avg;
        scrollAccumX = 0;
        scrollAccumY = 0;
        scrollVelocityX = 0;
        scrollVelocityY = 0;
        lastScrollTime = CACurrentMediaTime();
    }
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    NSUInteger count = [[event allTouches] count];
    if (count == 3 && threeFingerSwipeCandidate) {
        CGPoint centroid = [self centroidOfTouches:[event allTouches]];
        CGFloat dx = centroid.x - threeFingerStartCentroid.x;
        CGFloat dy = centroid.y - threeFingerStartCentroid.y;
        if (fabs(dx) >= kThreeFingerSwipeDistance || fabs(dy) >= kThreeFingerSwipeDistance) {
            threeFingerSwipeCandidate = NO;
            [self performSwipeWithDeltaX:dx deltaY:dy];
        }
        return;
    }
    if (count == 1) {
        UITouch *touch = [[event allTouches] anyObject];
        CGPoint currentLocation = [touch locationInView:view];

        if (touchLocation.x != currentLocation.x ||
            touchLocation.y != currentLocation.y)
        {
            CFTimeInterval now = CACurrentMediaTime();
            double dt = lastMoveTime > 0 ? MAX(0.004, MIN(0.1, now - lastMoveTime)) : (1.0 / 60.0);
            lastMoveTime = now;

            CGFloat rawDx = currentLocation.x - touchLocation.x;
            CGFloat rawDy = currentLocation.y - touchLocation.y;
            double speed = hypot(rawDx, rawDy) / dt;
            double t = MIN(1.0, MAX(0.0, (speed - 60.0) / 700.0));
            double sens = MAX(0.4, MIN(2.5, (double)self.pointerSensitivity));
            double gain = sens * (0.65 + 0.85 * t);

            CGFloat viewW = MAX(1.0, view.bounds.size.width);
            CGFloat viewH = MAX(1.0, view.bounds.size.height);
            pointerAccumX += rawDx * (REFERENCE_WIDTH / viewW) * gain;
            pointerAccumY += rawDy * (REFERENCE_HEIGHT / viewH) * gain;

            short deltaX = ClampToInt16(pointerAccumX);
            short deltaY = ClampToInt16(pointerAccumY);
            if (deltaX != 0 || deltaY != 0) {
                LiSendMouseMoveEvent(deltaX, deltaY);
                pointerAccumX -= deltaX;
                pointerAccumY -= deltaY;
            }
            touchLocation = currentLocation;

            if ([self isConfirmedMove:touchLocation from:originalLocation]) {
                touchMoved = true;
                [dragTimer invalidate];
                dragTimer = nil;
            }
        }
    } else if (count == 2) {
        CGPoint avgLocation = [self centroidOfTouches:[event allTouches]];
        CFTimeInterval now = CACurrentMediaTime();
        double dt = lastScrollTime > 0 ? MAX(0.004, MIN(0.1, now - lastScrollTime)) : (1.0 / 60.0);
        lastScrollTime = now;

        CGFloat dx = avgLocation.x - touchLocation.x;
        CGFloat dy = avgLocation.y - touchLocation.y;

        if (dx != 0 || dy != 0) {
            scrollAccumY += dy * 10.0;
            scrollAccumX += dx * 10.0;

            short sendY = ClampToInt16(scrollAccumY);
            short sendX = ClampToInt16(scrollAccumX);
            if (sendY != 0) {
                LiSendHighResScrollEvent(sendY);
                scrollAccumY -= sendY;
            }
            if (sendX != 0) {
                LiSendHighResHScrollEvent(-sendX);
                scrollAccumX -= sendX;
            }

            // Exponentially smoothed velocity (points/sec) for clean inertia on lift
            double instVx = dx / dt;
            double instVy = dy / dt;
            scrollVelocityX = scrollVelocityX * 0.65 + instVx * 0.35;
            scrollVelocityY = scrollVelocityY * 0.65 + instVy * 0.35;
        }

        if ([self isConfirmedMove:avgLocation from:originalLocation]) {
            touchMoved = true;
        }

        touchLocation = avgLocation;
    }
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    [dragTimer invalidate];
    dragTimer = nil;
    threeFingerSwipeCandidate = NO;
    NSUInteger allCount = [[event allTouches] count];
    NSUInteger endedCount = [touches count];
    NSUInteger remainingCount = allCount > endedCount ? (allCount - endedCount) : 0;

    if (isDragging && remainingCount == 0) {
        isDragging = false;
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
        lastTapUpTime = 0;
    } else if (!touchMoved && remainingCount == 0) {
        dispatch_queue_t queue = clickQueue ?: dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0);
        if (peakTouchCount == 2) {
            lastTapUpTime = 0;
            dispatch_async(queue, ^{
                Log(LOG_D, @"Sending right mouse button press");
                
                LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_RIGHT);
                
                // Wait 100 ms to simulate a real button press
                usleep(100 * 1000);
                
                LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
            });
        } else if (peakTouchCount == 1) {
            lastTapUpTime = CACurrentMediaTime();
            lastTapUpLocation = touchLocation;
            dispatch_async(queue, ^{
                Log(LOG_D, @"Sending left mouse button press");
                
                LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
                
                // Wait 100 ms to simulate a real button press
                usleep(100 * 1000);
                
                LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
            });
        }
    } else if (touchMoved && peakTouchCount == 2 && remainingCount == 0) {
        [self startScrollInertia];
    }

    if (remainingCount == 0) {
        peakTouchCount = 0;
    } else if (remainingCount == 1) {
        NSMutableSet *activeSet = [[NSMutableSet alloc] initWithCapacity:[[event allTouches] count]];
        [activeSet unionSet:[event allTouches]];
        [activeSet minusSet:touches];
        UITouch *remainingTouch = [activeSet anyObject];
        if (remainingTouch != nil) {
            touchLocation = [remainingTouch locationInView:view];
        }
        pointerAccumX = 0;
        pointerAccumY = 0;
        lastMoveTime = CACurrentMediaTime();
        touchMoved = true;
    } else if (remainingCount == 2) {
        NSMutableSet *activeSet = [[NSMutableSet alloc] initWithCapacity:[[event allTouches] count]];
        [activeSet unionSet:[event allTouches]];
        [activeSet minusSet:touches];
        touchLocation = [self centroidOfTouches:activeSet];
        scrollAccumX = 0;
        scrollAccumY = 0;
        lastScrollTime = CACurrentMediaTime();
        touchMoved = true;
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    [dragTimer invalidate];
    dragTimer = nil;
    [self stopInertia];
    threeFingerSwipeCandidate = NO;
    if (isDragging) {
        isDragging = false;
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    }
    peakTouchCount = 0;
    lastTapUpTime = 0;
}

#if TARGET_OS_TV
- (void)remoteButtonPressed:(id)sender {
    // Mark this as touchMoved on main thread to avoid a duplicate press on touch up
    touchMoved = true;
    dispatch_queue_t queue = clickQueue ?: dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0);
    dispatch_async(queue, ^{
        Log(LOG_D, @"Sending left mouse button press");
        
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
        
        // Wait 100 ms to simulate a real button press
        usleep(100 * 1000);
            
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
    });
}
- (void)remoteButtonLongPressed:(id)sender {
    Log(LOG_D, @"Holding left mouse button");
    
    isDragging = true;
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
}
#endif

@end
