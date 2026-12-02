//
//  OnScreenControls.h
//  Moonlight
//
//  Created by Diego Waxemberg on 12/28/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class ControllerSupport;
@class StreamConfiguration;

@interface OnScreenControls : NSObject

typedef NS_ENUM(NSInteger, OnScreenControlsLevel) {
    OnScreenControlsLevelOff,
    OnScreenControlsLevelAuto,
    OnScreenControlsLevelSimple,
    OnScreenControlsLevelFull,
    
    // Internal levels selected by ControllerSupport
    OnScreenControlsLevelAutoGCGamepad,
    OnScreenControlsLevelAutoGCExtendedGamepad,
    OnScreenControlsLevelAutoGCExtendedGamepadWithStickButtons
};

- (id) initWithView:(UIView*)view controllerSup:(ControllerSupport*)controllerSupport streamConfig:(StreamConfiguration*)streamConfig;
- (NSSet<UITouch *> *) handleTouchDownEvent:(NSSet<UITouch *> *)touches;
- (NSSet<UITouch *> *) handleTouchMovedEvent:(NSSet<UITouch *> *)touches;
- (NSSet<UITouch *> *) handleTouchUpEvent:(NSSet<UITouch *> *)touches;
- (NSSet<UITouch *> *) handleTouchCancelledEvent:(NSSet<UITouch *> *)touches;
- (void) setLevel:(OnScreenControlsLevel)level;
- (OnScreenControlsLevel) getLevel;
- (void) show;
- (void) setControlBounds:(CGRect)controlBounds;
- (void) updateLayout;
- (void) resetAllInputs;
- (void) tearDown;
- (BOOL) hasActiveTouches;

@end
