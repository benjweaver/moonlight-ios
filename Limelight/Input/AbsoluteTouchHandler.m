//
//  AbsoluteTouchHandler.m
//  Moonlight
//
//  Created by Cameron Gutman on 11/1/20.
//  Copyright © 2020 Moonlight Game Streaming Project. All rights reserved.
//

#import "AbsoluteTouchHandler.h"

#include <Limelight.h>

// How long the finger must be stationary to start a right click
#define LONG_PRESS_ACTIVATION_DELAY 0.350f

// How far the finger can move before it cancels a right click
#define LONG_PRESS_ACTIVATION_DELTA 0.01f

// How long the double tap deadzone stays in effect between touch up and touch down
#define DOUBLE_TAP_DEAD_ZONE_DELAY 0.250f

// How far the finger can move before it can override the double tap deadzone
#define DOUBLE_TAP_DEAD_ZONE_DELTA 0.025f

// How long we wait before pressing the left button. A second finger that arrives in this
// time turns the gesture into a right click or a scroll instead of a stray left click.
#define LEFT_PRESS_DEFER_DELAY 0.100f

// How long a button stays down for a tap, so the host sees a real press
#define TAP_RELEASE_DELAY 0.050f

// A two finger tap must be this quick, and the fingers must move less than this many points
#define TWO_FINGER_TAP_MAX_DURATION 0.350f
#define TWO_FINGER_TAP_MAX_MOVE 12.0f

// Holding two fingers still this long middle clicks
#define MIDDLE_CLICK_HOLD_DELAY 0.500f

// How far three fingers must travel to count as a swipe
#define THREE_FINGER_SWIPE_DISTANCE 70.0f

// Windows virtual key codes, which is what the host expects
#define VK_TAB 0x09
#define VK_LEFT 0x25
#define VK_UP 0x26
#define VK_RIGHT 0x27
#define VK_DOWN 0x28
#define VK_D 0x44
#define VK_LWIN 0x5B
#define VK_LCONTROL 0xA2

// Scroll amount per point of two finger movement, matching the touchpad mode
#define SCROLL_POINT_MULTIPLIER 10

@implementation AbsoluteTouchHandler {
    StreamView* view;

    NSTimer* longPressTimer;
    NSTimer* leftPressTimer;
    UITouch* lastTouchDown;
    CGPoint lastTouchDownLocation;
    UITouch* lastTouchUp;
    CGPoint lastTouchUpLocation;

    BOOL leftPressed;
    BOOL rightHeld;

    // Set once a second finger lands, so what's left of the gesture does nothing else
    BOOL gestureConsumed;
    BOOL twoFingerTapCandidate;
    NSTimeInterval twoFingerStartTime;
    CGPoint twoFingerStartCentroid;
    CGPoint lastCentroid;
    NSTimer* middleClickTimer;
    
    BOOL threeFingerSwipeCandidate;
    CGPoint threeFingerStartCentroid;

#if !TARGET_OS_TV
    UIImpactFeedbackGenerator* hapticGenerator;
#endif
}

- (id)initWithView:(StreamView*)view {
    self = [self init];
    self->view = view;
#if !TARGET_OS_TV
    hapticGenerator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
#endif
    return self;
}

- (void)cancelTimers {
    [longPressTimer invalidate];
    longPressTimer = nil;
    [leftPressTimer invalidate];
    leftPressTimer = nil;
    [middleClickTimer invalidate];
    middleClickTimer = nil;
}

- (void)pressLeftButton {
    if (!leftPressed) {
        LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_LEFT);
        leftPressed = YES;
    }
}

- (void)releaseLeftButton {
    if (leftPressed) {
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_LEFT);
        leftPressed = NO;
    }
}

// Presses and releases a button after a short delay, like a real click
- (void)clickButton:(int)button {
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, button);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(TAP_RELEASE_DELAY * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, button);
    });
}

- (void)onMiddleClickTimer:(NSTimer*)timer {
    middleClickTimer = nil;
    if (!twoFingerTapCandidate) {
        return;
    }
    
    // The fingers have been still for a while, so this is a middle click and not a tap
    twoFingerTapCandidate = NO;
    [view updateCursorLocation:twoFingerStartCentroid isMouse:NO];
    [self clickButton:BUTTON_MIDDLE];
    
    // Ignore the rest of the gesture, including any scrolling
    lastCentroid = CGPointMake(CGFLOAT_MAX, CGFLOAT_MAX);
    
#if !TARGET_OS_TV
    [hapticGenerator impactOccurred];
#endif
}

- (void)onLeftPressTimer:(NSTimer*)timer {
    leftPressTimer = nil;
    [self pressLeftButton];
}

- (void)onLongPressStart:(NSTimer*)timer {
    longPressTimer = nil;

    // Raise the left click and start a right click
    [self releaseLeftButton];
    LiSendMouseButtonEvent(BUTTON_ACTION_PRESS, BUTTON_RIGHT);
    rightHeld = YES;

#if !TARGET_OS_TV
    [hapticGenerator impactOccurred];
#endif
}

- (CGPoint)centroidOfTouches:(NSSet*)touches {
    CGFloat x = 0, y = 0;
    for (UITouch* touch in touches) {
        CGPoint location = [touch locationInView:view];
        x += location.x;
        y += location.y;
    }
    NSUInteger count = MAX(touches.count, 1);
    return CGPointMake(x / count, y / count);
}

// Sends key down for each key in order, then key up in reverse after a short delay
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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(TAP_RELEASE_DELAY * NSEC_PER_SEC)),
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
    
    // Swiping left goes to the next space or desktop, like a trackpad
    if (mac) {
        // Control + arrow: spaces, Mission Control, and App Exposé
        short key = horizontal ? (dx < 0 ? VK_RIGHT : VK_LEFT) : (dy < 0 ? VK_UP : VK_DOWN);
        const short keys[] = { VK_LCONTROL, key };
        [self sendShortcut:keys count:2];
    }
    else if (horizontal) {
        // Control + Windows + arrow: switch virtual desktops
        const short keys[] = { VK_LCONTROL, VK_LWIN, dx < 0 ? VK_RIGHT : VK_LEFT };
        [self sendShortcut:keys count:3];
    }
    else if (dy < 0) {
        // Windows + Tab: Task View
        const short keys[] = { VK_LWIN, VK_TAB };
        [self sendShortcut:keys count:2];
    }
    else {
        // Windows + D: show the desktop
        const short keys[] = { VK_LWIN, VK_D };
        [self sendShortcut:keys count:2];
    }
    
#if !TARGET_OS_TV
    [hapticGenerator impactOccurred];
#endif
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    NSUInteger touchCount = [[event allTouches] count];

    if (touchCount > 2) {
        // Three or more fingers belong to the keyboard gesture and the view's pan gesture
        [self cancelTimers];
        [self releaseLeftButton];
        gestureConsumed = YES;
        twoFingerTapCandidate = NO;
        
        threeFingerSwipeCandidate = touchCount == 3 && self.swipeGestures != 0;
        if (threeFingerSwipeCandidate) {
            threeFingerStartCentroid = [self centroidOfTouches:[event allTouches]];
        }
        return;
    }

    if (touchCount == 2) {
        // A second finger turns this into a right click or a scroll, so undo what the first did
        [self cancelTimers];
        [self releaseLeftButton];
        if (rightHeld) {
            LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
            rightHeld = NO;
        }

        gestureConsumed = YES;
        twoFingerTapCandidate = YES;
        UITouch* firstTouch = [[event allTouches] anyObject];
        twoFingerStartTime = firstTouch.timestamp;
        twoFingerStartCentroid = [self centroidOfTouches:[event allTouches]];
        lastCentroid = twoFingerStartCentroid;
        
        middleClickTimer = [NSTimer scheduledTimerWithTimeInterval:MIDDLE_CLICK_HOLD_DELAY
                                                            target:self
                                                          selector:@selector(onMiddleClickTimer:)
                                                          userInfo:nil
                                                           repeats:NO];
        return;
    }

    UITouch* touch = [touches anyObject];
    CGPoint touchLocation = [touch locationInView:view];

    // Don't reposition for finger down events within the deadzone. This makes double-clicking easier.
    if (touch.timestamp - lastTouchUp.timestamp > DOUBLE_TAP_DEAD_ZONE_DELAY ||
        sqrt(pow((touchLocation.x / view.bounds.size.width) - (lastTouchUpLocation.x / view.bounds.size.width), 2) +
             pow((touchLocation.y / view.bounds.size.height) - (lastTouchUpLocation.y / view.bounds.size.height), 2)) > DOUBLE_TAP_DEAD_ZONE_DELTA) {
        [view updateCursorLocation:touchLocation isMouse:NO];
    }

    // Press the left button soon, unless a second finger shows up first
    [self cancelTimers];
    leftPressTimer = [NSTimer scheduledTimerWithTimeInterval:LEFT_PRESS_DEFER_DELAY
                                                      target:self
                                                    selector:@selector(onLeftPressTimer:)
                                                    userInfo:nil
                                                     repeats:NO];

    // Start the long press timer
    longPressTimer = [NSTimer scheduledTimerWithTimeInterval:LONG_PRESS_ACTIVATION_DELAY
                                                      target:self
                                                    selector:@selector(onLongPressStart:)
                                                    userInfo:nil
                                                     repeats:NO];
#if !TARGET_OS_TV
    [hapticGenerator prepare];
#endif

    lastTouchDown = touch;
    lastTouchDownLocation = touchLocation;
}

- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event {
    NSUInteger touchCount = [[event allTouches] count];

    if (touchCount == 3 && threeFingerSwipeCandidate) {
        CGPoint centroid = [self centroidOfTouches:[event allTouches]];
        CGFloat dx = centroid.x - threeFingerStartCentroid.x;
        CGFloat dy = centroid.y - threeFingerStartCentroid.y;
        if (hypot(dx, dy) >= THREE_FINGER_SWIPE_DISTANCE) {
            threeFingerSwipeCandidate = NO;
            [self performSwipeWithDeltaX:dx deltaY:dy];
        }
        return;
    }
    
    if (touchCount == 2 && gestureConsumed) {
        CGPoint centroid = [self centroidOfTouches:[event allTouches]];
        
        if (lastCentroid.x == CGFLOAT_MAX) {
            // A middle click already happened for this gesture
            return;
        }

        if (twoFingerTapCandidate) {
            if (hypot(centroid.x - twoFingerStartCentroid.x, centroid.y - twoFingerStartCentroid.y) <= TWO_FINGER_TAP_MAX_MOVE) {
                return;
            }

            // This is a drag, so scroll from here
            twoFingerTapCandidate = NO;
            [middleClickTimer invalidate];
            middleClickTimer = nil;
            lastCentroid = centroid;
            return;
        }

        // Dragging down scrolls up, like a touchpad. Dragging right scrolls left.
        int deltaY = (centroid.y - lastCentroid.y) * SCROLL_POINT_MULTIPLIER;
        int deltaX = (lastCentroid.x - centroid.x) * SCROLL_POINT_MULTIPLIER;
        if (deltaY != 0) {
            LiSendHighResScrollEvent(deltaY);
        }
        if (deltaX != 0) {
            LiSendHighResHScrollEvent(deltaX);
        }
        lastCentroid = centroid;
        return;
    }

    // Ignore moves from the leftover finger of a gesture and from three or more fingers
    if (touchCount != 1 || gestureConsumed) {
        return;
    }

    UITouch* touch = [touches anyObject];
    CGPoint touchLocation = [touch locationInView:view];

    if (sqrt(pow((touchLocation.x / view.bounds.size.width) - (lastTouchDownLocation.x / view.bounds.size.width), 2) +
             pow((touchLocation.y / view.bounds.size.height) - (lastTouchDownLocation.y / view.bounds.size.height), 2)) > LONG_PRESS_ACTIVATION_DELTA) {
        // Moved too far since touch down. Cancel the long press timer.
        [longPressTimer invalidate];
        longPressTimer = nil;

        // This is a drag, so press the button now
        if (leftPressTimer != nil) {
            [leftPressTimer invalidate];
            leftPressTimer = nil;
            [self pressLeftButton];
        }
    }

    [view updateCursorLocation:touchLocation isMouse:NO];
}

- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event {
    if (twoFingerTapCandidate) {
        twoFingerTapCandidate = NO;

        UITouch* endedTouch = [touches anyObject];
        if (endedTouch.timestamp - twoFingerStartTime <= TWO_FINGER_TAP_MAX_DURATION) {
            // Right click where the fingers were
            [view updateCursorLocation:twoFingerStartCentroid isMouse:NO];
            [self clickButton:BUTTON_RIGHT];
        }
    }

    // Only fire this logic if all touches have ended
    if ([[event allTouches] count] == [touches count]) {
        BOOL wasConsumed = gestureConsumed;
        gestureConsumed = NO;
        threeFingerSwipeCandidate = NO;

        if (!wasConsumed) {
            if (leftPressTimer != nil) {
                // A quick tap ended before the deferred press fired, so click now
                [self cancelTimers];
                [self clickButton:BUTTON_LEFT];
            }
            else {
                // Left button up on finger up
                [self releaseLeftButton];
            }

            // Raise right button too in case we triggered a long press gesture
            if (rightHeld) {
                LiSendMouseButtonEvent(BUTTON_ACTION_RELEASE, BUTTON_RIGHT);
                rightHeld = NO;
            }
        }

        [self cancelTimers];

        // Remember this last touch for touch-down deadzoning
        lastTouchUp = [touches anyObject];
        lastTouchUpLocation = [lastTouchUp locationInView:view];
    }
}

- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event {
    // A cancelled gesture (like a pinch taking over) is never a tap
    twoFingerTapCandidate = NO;

    // Otherwise treat this as a normal touchesEnded event
    [self touchesEnded:touches withEvent:event];
}

@end
