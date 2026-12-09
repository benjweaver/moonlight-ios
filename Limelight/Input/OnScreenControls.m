//
//  OnScreenControls.m
//  Moonlight
//
//  Created by Diego Waxemberg on 12/28/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

#import "OnScreenControls.h"
#import "StreamView.h"
#import "ControllerSupport.h"
#import "Controller.h"
#import <QuartzCore/QuartzCore.h>
#include "Limelight.h"
#include <math.h>

typedef NS_ENUM(NSInteger, OSCGroupID) {
    OSCGroupDPad = 0,
    OSCGroupABXY,
    OSCGroupLeftStick,
    OSCGroupRightStick,
    OSCGroupL1,
    OSCGroupL2,
    OSCGroupL3,
    OSCGroupR1,
    OSCGroupR2,
    OSCGroupR3,
    OSCGroupCenterBar,
    OSCGroupCount
};

static NSString *const kOSCOpacityKey = @"OSC_Opacity";
static NSString *const kOSCScaleKey = @"OSC_Scale";
static NSString *const kOSCHapticsKey = @"OSC_HapticsEnabled";
static NSString *const kOSCCustomOffsetsKey = @"OSC_CustomOffsets";

static const float kDefaultOpacity = 0.65f;
static const float kMinOpacity = 0.15f;
static const float kMaxOpacity = 1.00f;

static const float kDefaultScale = 1.00f;
static const float kMinScale = 0.70f;
static const float kMaxScale = 1.40f;

static const double kStickClickRateMs = 250.0;
static const float kStickDeadZone = 0.08f;
static const CGFloat kDeadZonePadding = 14.0;
static const CGFloat kButtonHitSlop = 6.0;
static const CGFloat kStickHitSlop = 10.0;
static const CGFloat kDPadHitSlop = 8.0;

@interface OSCButtonLayer : CAShapeLayer
@property (nonatomic, strong) CATextLayer *labelLayer;
@property (nonatomic, strong) CAShapeLayer *iconLayer;
@property (nonatomic, strong) UIColor *accentColor;
@property (nonatomic, assign) BOOL isCircle;
@property (nonatomic, assign) CGSize lastLayoutSize;
@property (nonatomic, assign) CGFloat lastDisplayScale;
@property (nonatomic, assign) CGFloat lastFontSize;
@property (nonatomic, assign) CGFloat lastFontLineHeight;
@end

@implementation OSCButtonLayer
@end

#if !TARGET_OS_TV
@interface OSCMenuButton : UIButton
@end

@implementation OSCMenuButton

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat dx = MAX(0.0, (44.0 - self.bounds.size.width) * 0.5);
    CGFloat dy = MAX(0.0, (44.0 - self.bounds.size.height) * 0.5);
    return CGRectContainsPoint(CGRectInset(self.bounds, -dx, -dy), point);
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (highlighted) {
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.32];
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.95].CGColor;
        self.layer.borderWidth = 2.0;
        self.transform = CGAffineTransformMakeScale(0.93, 0.93);
    } else {
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.48];
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.38].CGColor;
        self.layer.borderWidth = 1.5;
        self.transform = CGAffineTransformIdentity;
    }
}

@end

@interface OnScreenControls () <UIGestureRecognizerDelegate>
@end
#endif

@implementation OnScreenControls {
    CALayer *_containerLayer;

    OSCButtonLayer *_aButton;
    OSCButtonLayer *_bButton;
    OSCButtonLayer *_xButton;
    OSCButtonLayer *_yButton;

    CAShapeLayer *_dpadDishLayer;
    CAShapeLayer *_upButton;
    CAShapeLayer *_downButton;
    CAShapeLayer *_leftButton;
    CAShapeLayer *_rightButton;
    CAShapeLayer *_upChevron;
    CAShapeLayer *_downChevron;
    CAShapeLayer *_leftChevron;
    CAShapeLayer *_rightChevron;

    CAShapeLayer *_leftStickBackground;
    CAShapeLayer *_leftStick;
    CAShapeLayer *_leftStickInnerRim;
    CAShapeLayer *_rightStickBackground;
    CAShapeLayer *_rightStick;
    CAShapeLayer *_rightStickInnerRim;

    OSCButtonLayer *_startButton;
    OSCButtonLayer *_selectButton;
    OSCButtonLayer *_homeButton;
    OSCButtonLayer *_r1Button;
    OSCButtonLayer *_r2Button;
    OSCButtonLayer *_r3Button;
    OSCButtonLayer *_l1Button;
    OSCButtonLayer *_l2Button;
    OSCButtonLayer *_l3Button;

    UITouch *_aTouch;
    UITouch *_bTouch;
    UITouch *_xTouch;
    UITouch *_yTouch;
    UITouch *_dpadTouch;
    UITouch *_lsTouch;
    UITouch *_rsTouch;
    UITouch *_startTouch;
    UITouch *_selectTouch;
    UITouch *_homeTouch;
    UITouch *_r1Touch;
    UITouch *_r2Touch;
    UITouch *_r3Touch;
    UITouch *_l1Touch;
    UITouch *_l2Touch;
    UITouch *_l3Touch;

    int _currentDpadFlags;
    NSDate *_l3TouchStart;
    NSDate *_r3TouchStart;

    BOOL _l3Set;
    BOOL _r3Set;

    BOOL _iPad;
    __weak UIView *_view;
    OnScreenControlsLevel _level;
    OnScreenControlsLevel _configuredLevel;
    OnScreenControlsLevel _lastActiveLevel;
    BOOL _visible;
    BOOL _hostKeysVisible;
    BOOL _suppressDelegateNotifications;
    BOOL _inSetConfiguredLevel;

    ControllerSupport *_controllerSupport;
    Controller *_controller;
    NSMutableSet<UITouch *> *_deadTouches;
    BOOL _swapABXY;

    // Layout metrics (computed in updateLayout)
    CGRect _customControlBounds;
    CGRect _clampedArea;
    CGRect _safeAreaRect;
    CGFloat _activeScale;
    CGFloat _btnDiameter;
    CGFloat _dpadRadius;
    CGFloat _stickOuterDiameter;
    CGFloat _stickInnerDiameter;
    CGPoint _dpadCenter;
    CGPoint _lsCenter;
    CGPoint _rsCenter;
    CGRect _groupFrames[OSCGroupCount];
    BOOL _groupVisible[OSCGroupCount];
    CGPoint _groupOffsets[OSCGroupCount]; // Normalized to _safeAreaRect size

    // Layout cache to avoid redundant path/font rebuilds on repeated layout passes
    BOOL _layoutDirty;
    CGRect _lastLayoutBounds;
    UIEdgeInsets _lastLayoutSafeInsets;
    CGRect _lastLayoutCustomBounds;
    float _lastLayoutUserScale;
    CGFloat _lastLayoutDisplayScale;
    OnScreenControlsLevel _lastLayoutLevel;
    CGSize _lastCenterBarIconSize;
    CGFloat _lastCenterBarIconScale;
    CGFloat _lastDPadRadius;
    CGFloat _lastDPadScale;
    CGFloat _lastMenuButtonScale;

    // Persisted user customization
    float _userOpacity;
    float _userScale;
    BOOL _hapticsEnabled;

#if !TARGET_OS_TV
    UIImpactFeedbackGenerator *_lightHaptic;
    UIImpactFeedbackGenerator *_mediumHaptic;

    UIButton *_menuButton;
    UIView *_settingsBackdropView;
    UITapGestureRecognizer *_settingsBackdropTapGesture;
    id _contentSizeObserver;
    UIVisualEffectView *_settingsCardView;
    UISegmentedControl *_modeSegmentedControl;
    UISlider *_opacitySlider;
    UILabel *_opacityValueLabel;
    UISlider *_scaleSlider;
    UILabel *_scaleValueLabel;
    UISwitch *_hapticsSwitch;
    UIStackView *_settingsActionRow;

    UIView *_editOverlayView;
    NSMutableArray<CAShapeLayer *> *_editOutlineLayers;
    OSCGroupID _draggingGroup;
    CGPoint _dragLastPoint;
#endif
}

- (instancetype)initWithView:(UIView *)view
               controllerSup:(ControllerSupport *)controllerSupport
                streamConfig:(StreamConfiguration *)streamConfig {
    self = [super init];
    if (self) {
        _view = view;
        _controllerSupport = controllerSupport;
        _controller = [controllerSupport getOscController];
        _deadTouches = [[NSMutableSet alloc] init];
        _swapABXY = streamConfig.swapABXYButtons;
        _iPad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
        _configuredLevel = OnScreenControlsLevelOff;
        _lastActiveLevel = OnScreenControlsLevelFull;
        _level = OnScreenControlsLevelOff;

        [self loadPreferences];

        _containerLayer = [CALayer layer];
        _containerLayer.zPosition = 1000.0;
        _containerLayer.opacity = _userOpacity;
        _customControlBounds = CGRectZero;
        _clampedArea = CGRectZero;
        _layoutDirty = YES;

        [self createControlLayers];

#if !TARGET_OS_TV
        _draggingGroup = OSCGroupCount;
        _lightHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        _mediumHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        _editOutlineLayers = [[NSMutableArray alloc] init];
#endif
    }
    return self;
}

- (void)dealloc {
    [self teardownOverlays];
    [_containerLayer removeFromSuperlayer];
}

#pragma mark - Preferences

+ (NSString *)keyForGroup:(OSCGroupID)group {
    switch (group) {
        case OSCGroupDPad: return @"dpad";
        case OSCGroupABXY: return @"abxy";
        case OSCGroupLeftStick: return @"leftStick";
        case OSCGroupRightStick: return @"rightStick";
        case OSCGroupL1: return @"l1";
        case OSCGroupL2: return @"l2";
        case OSCGroupL3: return @"l3";
        case OSCGroupR1: return @"r1";
        case OSCGroupR2: return @"r2";
        case OSCGroupR3: return @"r3";
        case OSCGroupCenterBar: return @"centerBar";
        default: return @"";
    }
}

- (void)loadPreferences {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    if ([defaults objectForKey:kOSCOpacityKey] != nil) {
        _userOpacity = fminf(fmaxf([defaults floatForKey:kOSCOpacityKey], kMinOpacity), kMaxOpacity);
    } else {
        _userOpacity = kDefaultOpacity;
    }

    if ([defaults objectForKey:kOSCScaleKey] != nil) {
        _userScale = fminf(fmaxf([defaults floatForKey:kOSCScaleKey], kMinScale), kMaxScale);
    } else {
        _userScale = kDefaultScale;
    }

    if ([defaults objectForKey:kOSCHapticsKey] != nil) {
        _hapticsEnabled = [defaults boolForKey:kOSCHapticsKey];
    } else {
        _hapticsEnabled = YES;
    }

    for (NSInteger i = 0; i < OSCGroupCount; i++) {
        _groupOffsets[i] = CGPointZero;
    }
    NSDictionary *savedOffsets = [defaults dictionaryForKey:kOSCCustomOffsetsKey];
    if ([savedOffsets isKindOfClass:[NSDictionary class]]) {
        for (NSInteger i = 0; i < OSCGroupCount; i++) {
            NSString *key = [OnScreenControls keyForGroup:(OSCGroupID)i];
            NSArray *pair = savedOffsets[key];
            if ([pair isKindOfClass:[NSArray class]] && pair.count == 2) {
                _groupOffsets[i] = CGPointMake([pair[0] doubleValue], [pair[1] doubleValue]);
            }
        }
    }
}

- (void)savePreferences {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setFloat:_userOpacity forKey:kOSCOpacityKey];
    [defaults setFloat:_userScale forKey:kOSCScaleKey];
    [defaults setBool:_hapticsEnabled forKey:kOSCHapticsKey];

    NSMutableDictionary *offsets = [NSMutableDictionary dictionary];
    for (NSInteger i = 0; i < OSCGroupCount; i++) {
        if (fabs(_groupOffsets[i].x) > 0.0001 || fabs(_groupOffsets[i].y) > 0.0001) {
            NSString *key = [OnScreenControls keyForGroup:(OSCGroupID)i];
            offsets[key] = @[@(_groupOffsets[i].x), @(_groupOffsets[i].y)];
        }
    }
    if (offsets.count > 0) {
        [defaults setObject:offsets forKey:kOSCCustomOffsetsKey];
    } else {
        [defaults removeObjectForKey:kOSCCustomOffsetsKey];
    }
}

#pragma mark - Layer Construction & Styling

- (CGFloat)displayScale {
    UIView *view = _view;
    if (view != nil && view.traitCollection.displayScale > 0.0) {
        return view.traitCollection.displayScale;
    }
    return 2.0;
}

- (void)configureShadowOnLayer:(CALayer *)layer {
    layer.shadowColor = [UIColor blackColor].CGColor;
    layer.shadowOpacity = 0.45f;
    layer.shadowRadius = 2.5;
    layer.shadowOffset = CGSizeZero;
}

- (OSCButtonLayer *)makeButtonWithLabel:(NSString *)label
                               isCircle:(BOOL)isCircle
                            accentColor:(UIColor *)accentColor {
    OSCButtonLayer *layer = [OSCButtonLayer layer];
    layer.isCircle = isCircle;
    layer.accentColor = accentColor;
    layer.lineWidth = 1.5;
    layer.contentsScale = [self displayScale];
    [self configureShadowOnLayer:layer];

    if (label != nil) {
        CATextLayer *textLayer = [CATextLayer layer];
        textLayer.string = label;
        textLayer.alignmentMode = kCAAlignmentCenter;
        textLayer.contentsScale = [self displayScale];
        textLayer.foregroundColor = (accentColor != nil
                                     ? [accentColor colorWithAlphaComponent:0.95].CGColor
                                     : [UIColor colorWithWhite:1.0 alpha:0.92].CGColor);
        [layer addSublayer:textLayer];
        layer.labelLayer = textLayer;
    } else {
        CAShapeLayer *iconLayer = [CAShapeLayer layer];
        iconLayer.contentsScale = [self displayScale];
        iconLayer.lineCap = kCALineCapRound;
        iconLayer.lineJoin = kCALineJoinRound;
        [layer addSublayer:iconLayer];
        layer.iconLayer = iconLayer;
    }

    [self applyButtonStyle:layer pressed:NO active:NO];
    return layer;
}

- (void)applyButtonStyle:(OSCButtonLayer *)button pressed:(BOOL)pressed active:(BOOL)active {
    if (active) {
        UIColor *activeColor = [UIColor colorWithRed:46.f/255.f green:213.f/255.f blue:115.f/255.f alpha:1.0f];
        button.fillColor = [activeColor colorWithAlphaComponent:pressed ? 0.45f : 0.28f].CGColor;
        button.strokeColor = activeColor.CGColor;
        button.lineWidth = 2.2;
        button.labelLayer.foregroundColor = [UIColor whiteColor].CGColor;
    } else if (pressed) {
        if (button.accentColor != nil) {
            button.fillColor = [button.accentColor colorWithAlphaComponent:0.45f].CGColor;
        } else {
            button.fillColor = [UIColor colorWithWhite:1.0 alpha:0.32].CGColor;
        }
        button.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.95].CGColor;
        button.lineWidth = 2.0;
        button.labelLayer.foregroundColor = [UIColor whiteColor].CGColor;
    } else {
        button.fillColor = [UIColor colorWithWhite:0.08 alpha:0.48].CGColor;
        if (button.accentColor != nil) {
            button.strokeColor = [button.accentColor colorWithAlphaComponent:0.55].CGColor;
            button.labelLayer.foregroundColor = [button.accentColor colorWithAlphaComponent:0.95].CGColor;
        } else {
            button.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.38].CGColor;
            button.labelLayer.foregroundColor = [UIColor colorWithWhite:1.0 alpha:0.92].CGColor;
        }
        button.lineWidth = 1.5;
    }

    button.transform = pressed ? CATransform3DMakeScale(0.93, 0.93, 1.0) : CATransform3DIdentity;
}

- (CAShapeLayer *)makeDPadArmWithChevron:(CAShapeLayer * __strong *)outChevron {
    CAShapeLayer *arm = [CAShapeLayer layer];
    arm.contentsScale = [self displayScale];
    arm.lineWidth = 1.4;
    arm.lineJoin = kCALineJoinRound;

    CAShapeLayer *chevron = [CAShapeLayer layer];
    chevron.contentsScale = [self displayScale];
    chevron.fillColor = [UIColor clearColor].CGColor;
    chevron.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.88].CGColor;
    chevron.lineWidth = 2.0;
    chevron.lineCap = kCALineCapRound;
    chevron.lineJoin = kCALineJoinRound;
    [arm addSublayer:chevron];

    *outChevron = chevron;
    [self applyDPadArmStyle:arm chevron:chevron pressed:NO];
    return arm;
}

- (void)applyDPadArmStyle:(CAShapeLayer *)arm chevron:(CAShapeLayer *)chevron pressed:(BOOL)pressed {
    if (pressed) {
        arm.fillColor = [UIColor colorWithWhite:1.0 alpha:0.34].CGColor;
        arm.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.95].CGColor;
        chevron.strokeColor = [UIColor whiteColor].CGColor;
    } else {
        arm.fillColor = [UIColor colorWithWhite:0.12 alpha:0.46].CGColor;
        arm.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
        chevron.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
    }
}

- (void)applyStickStyle:(CAShapeLayer *)knob
               innerRim:(CAShapeLayer *)rim
                pressed:(BOOL)pressed {
    if (pressed) {
        knob.fillColor = [UIColor colorWithWhite:0.26 alpha:0.78].CGColor;
        knob.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.95].CGColor;
        knob.lineWidth = 2.0;
        rim.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    } else {
        knob.fillColor = [UIColor colorWithWhite:0.12 alpha:0.65].CGColor;
        knob.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.52].CGColor;
        knob.lineWidth = 1.6;
        rim.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
    }
}

- (void)createControlLayers {
    UIColor *aColor = [UIColor colorWithRed:46.f/255.f green:204.f/255.f blue:113.f/255.f alpha:1.f];
    UIColor *bColor = [UIColor colorWithRed:235.f/255.f green:87.f/255.f blue:87.f/255.f alpha:1.f];
    UIColor *xColor = [UIColor colorWithRed:56.f/255.f green:163.f/255.f blue:241.f/255.f alpha:1.f];
    UIColor *yColor = [UIColor colorWithRed:242.f/255.f green:185.f/255.f blue:65.f/255.f alpha:1.f];

    _aButton = [self makeButtonWithLabel:@"A" isCircle:YES accentColor:aColor];
    _bButton = [self makeButtonWithLabel:@"B" isCircle:YES accentColor:bColor];
    _xButton = [self makeButtonWithLabel:@"X" isCircle:YES accentColor:xColor];
    _yButton = [self makeButtonWithLabel:@"Y" isCircle:YES accentColor:yColor];

    _dpadDishLayer = [CAShapeLayer layer];
    _dpadDishLayer.contentsScale = [self displayScale];
    _dpadDishLayer.fillColor = [UIColor colorWithWhite:0.06 alpha:0.32].CGColor;
    _dpadDishLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    _dpadDishLayer.lineWidth = 1.25;
    [self configureShadowOnLayer:_dpadDishLayer];

    _upButton = [self makeDPadArmWithChevron:&_upChevron];
    _downButton = [self makeDPadArmWithChevron:&_downChevron];
    _leftButton = [self makeDPadArmWithChevron:&_leftChevron];
    _rightButton = [self makeDPadArmWithChevron:&_rightChevron];

    _l1Button = [self makeButtonWithLabel:@"L1" isCircle:NO accentColor:nil];
    _r1Button = [self makeButtonWithLabel:@"R1" isCircle:NO accentColor:nil];
    _l2Button = [self makeButtonWithLabel:@"L2" isCircle:NO accentColor:nil];
    _r2Button = [self makeButtonWithLabel:@"R2" isCircle:NO accentColor:nil];
    _l3Button = [self makeButtonWithLabel:@"L3" isCircle:YES accentColor:nil];
    _r3Button = [self makeButtonWithLabel:@"R3" isCircle:YES accentColor:nil];

    _selectButton = [self makeButtonWithLabel:nil isCircle:NO accentColor:nil];
    _homeButton = [self makeButtonWithLabel:nil isCircle:NO accentColor:nil];
    _startButton = [self makeButtonWithLabel:nil isCircle:NO accentColor:nil];

    _leftStickBackground = [CAShapeLayer layer];
    _leftStickBackground.contentsScale = [self displayScale];
    _leftStickBackground.fillColor = [UIColor colorWithWhite:0.06 alpha:0.30].CGColor;
    _leftStickBackground.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    _leftStickBackground.lineWidth = 1.5;
    [self configureShadowOnLayer:_leftStickBackground];

    _rightStickBackground = [CAShapeLayer layer];
    _rightStickBackground.contentsScale = [self displayScale];
    _rightStickBackground.fillColor = [UIColor colorWithWhite:0.06 alpha:0.30].CGColor;
    _rightStickBackground.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    _rightStickBackground.lineWidth = 1.5;
    [self configureShadowOnLayer:_rightStickBackground];

    _leftStick = [CAShapeLayer layer];
    _leftStick.contentsScale = [self displayScale];
    [self configureShadowOnLayer:_leftStick];
    _leftStickInnerRim = [CAShapeLayer layer];
    _leftStickInnerRim.contentsScale = [self displayScale];
    _leftStickInnerRim.fillColor = [UIColor clearColor].CGColor;
    _leftStickInnerRim.lineWidth = 1.2;
    [_leftStick addSublayer:_leftStickInnerRim];
    [self applyStickStyle:_leftStick innerRim:_leftStickInnerRim pressed:NO];

    _rightStick = [CAShapeLayer layer];
    _rightStick.contentsScale = [self displayScale];
    [self configureShadowOnLayer:_rightStick];
    _rightStickInnerRim = [CAShapeLayer layer];
    _rightStickInnerRim.contentsScale = [self displayScale];
    _rightStickInnerRim.fillColor = [UIColor clearColor].CGColor;
    _rightStickInnerRim.lineWidth = 1.2;
    [_rightStick addSublayer:_rightStickInnerRim];
    [self applyStickStyle:_rightStick innerRim:_rightStickInnerRim pressed:NO];
}

#pragma mark - Visibility & Level Management

- (void)notifyDelegate {
    if (_suppressDelegateNotifications) {
        return;
    }
    id<OnScreenControlsDelegate> delegate = self.delegate;
    if ([delegate respondsToSelector:@selector(onScreenControlsDidChangeConfiguredLevel:effectiveLevel:)]) {
        [delegate onScreenControlsDidChangeConfiguredLevel:_configuredLevel effectiveLevel:_level];
    }
}

- (OnScreenControlsLevel)normalizedConfiguredLevel:(OnScreenControlsLevel)level {
    switch (level) {
        case OnScreenControlsLevelOff:
        case OnScreenControlsLevelAuto:
        case OnScreenControlsLevelSimple:
        case OnScreenControlsLevelFull:
            return level;
        case OnScreenControlsLevelAutoGCGamepad:
        case OnScreenControlsLevelAutoGCExtendedGamepad:
        case OnScreenControlsLevelAutoGCExtendedGamepadWithStickButtons:
            return OnScreenControlsLevelAuto;
        default:
            return OnScreenControlsLevelFull;
    }
}

- (void)initializeWithConfiguredLevel:(OnScreenControlsLevel)configuredLevel {
    _suppressDelegateNotifications = YES;
    [self setConfiguredLevel:configuredLevel];
    _suppressDelegateNotifications = NO;
}

- (void)setConfiguredLevel:(OnScreenControlsLevel)configuredLevel {
    configuredLevel = [self normalizedConfiguredLevel:configuredLevel];
    OnScreenControlsLevel oldConfigured = _configuredLevel;
    OnScreenControlsLevel oldEffective = _level;

    if (configuredLevel == OnScreenControlsLevelOff && _configuredLevel != OnScreenControlsLevelOff) {
        _lastActiveLevel = _configuredLevel;
    }
    _configuredLevel = configuredLevel;
    if (configuredLevel != OnScreenControlsLevelOff) {
        _lastActiveLevel = configuredLevel;
    }

    _inSetConfiguredLevel = YES;
    if (configuredLevel == OnScreenControlsLevelAuto) {
        [_controllerSupport initAutoOnScreenControlMode:self];
    } else {
        [_controllerSupport disableAutoOnScreenControlMode];
        [self setLevel:configuredLevel];
    }
    _inSetConfiguredLevel = NO;

#if !TARGET_OS_TV
    [self syncSettingsCardModeSelection];
    [self updateMenuButtonVisibility];
#endif

    if (oldConfigured != _configuredLevel || oldEffective != _level) {
        [self notifyDelegate];
    }
}

- (OnScreenControlsLevel)getConfiguredLevel {
    return _configuredLevel;
}

- (void)toggleVisibility {
    if (_level != OnScreenControlsLevelOff) {
        if (_configuredLevel != OnScreenControlsLevelOff) {
            _lastActiveLevel = _configuredLevel;
        }
        [self setConfiguredLevel:OnScreenControlsLevelOff];
        return;
    }

    OnScreenControlsLevel target = (_lastActiveLevel != OnScreenControlsLevelOff)
        ? _lastActiveLevel
        : OnScreenControlsLevelFull;
    if (_configuredLevel == OnScreenControlsLevelAuto) {
        // Auto resolved to Off (keyboard/mouse/gamepad connected); force Full so controls visibly appear.
        target = OnScreenControlsLevelFull;
    }

    OnScreenControlsLevel oldConfigured = _configuredLevel;
    OnScreenControlsLevel oldEffective = _level;
    BOOL prevSuppress = _suppressDelegateNotifications;
    _suppressDelegateNotifications = YES;
    [self setConfiguredLevel:target];
    if (_level == OnScreenControlsLevelOff) {
        [self setConfiguredLevel:OnScreenControlsLevelFull];
    }
    _suppressDelegateNotifications = prevSuppress;

    if (oldConfigured != _configuredLevel || oldEffective != _level) {
        [self notifyDelegate];
    }
}

- (void)show {
    _visible = YES;
    [self updateControls];
}

- (void)setLevel:(OnScreenControlsLevel)level {
    OnScreenControlsLevel previousLevel = _level;
    [_controllerSupport setOscEnabled:(level != OnScreenControlsLevelOff)];
    if (previousLevel != level) {
        [self resetAllInputs];
    }
    _level = level;
    if (_visible) {
        [self updateControls];
    }
#if !TARGET_OS_TV
    [self syncSettingsCardModeSelection];
    if (_level == OnScreenControlsLevelOff) {
        [self exitEditMode];
    }
#endif
    if (!_inSetConfiguredLevel && previousLevel != level) {
        [self notifyDelegate];
    }
}

- (OnScreenControlsLevel)getLevel {
    return _level;
}

- (void)setLayer:(CALayer *)layer visible:(BOOL)visible {
    if (visible) {
        if (layer.superlayer != _containerLayer) {
            [_containerLayer addSublayer:layer];
        }
    } else {
        [layer removeFromSuperlayer];
    }
}

- (void)updateControls {
    if (!_visible) {
        return;
    }

    UIView *view = _view;
    if (view == nil) {
        return;
    }

    if (_containerLayer.superlayer != view.layer) {
        [view.layer addSublayer:_containerLayer];
    }

    OnScreenControlsLevel effectiveLevel = _level;

    BOOL showButtons = NO;
    BOOL showBumpers = NO;
    BOOL showTriggers = NO;
    BOOL showStartSelect = NO;
    BOOL showSticks = NO;
    BOOL showL3R3 = NO;

    switch (effectiveLevel) {
        case OnScreenControlsLevelOff:
            break;
        case OnScreenControlsLevelAutoGCGamepad:
            showTriggers = YES;
            showStartSelect = YES;
            showSticks = YES;
            break;
        case OnScreenControlsLevelAutoGCExtendedGamepad:
            showStartSelect = YES;
            showL3R3 = YES;
            break;
        case OnScreenControlsLevelAutoGCExtendedGamepadWithStickButtons:
            showStartSelect = YES;
            break;
        case OnScreenControlsLevelSimple:
            showButtons = YES;
            showStartSelect = YES;
            break;
        case OnScreenControlsLevelFull:
            showButtons = YES;
            showBumpers = YES;
            showTriggers = YES;
            showStartSelect = YES;
            showSticks = YES;
            showL3R3 = YES;
            break;
        default:
            Log(LOG_W, @"Unknown on-screen controls level: %d", (int)effectiveLevel);
            break;
    }

    _groupVisible[OSCGroupDPad] = showButtons;
    _groupVisible[OSCGroupABXY] = showButtons;
    _groupVisible[OSCGroupLeftStick] = showSticks;
    _groupVisible[OSCGroupRightStick] = showSticks;
    _groupVisible[OSCGroupL1] = showBumpers;
    _groupVisible[OSCGroupR1] = showBumpers;
    _groupVisible[OSCGroupL2] = showTriggers;
    _groupVisible[OSCGroupR2] = showTriggers;
    _groupVisible[OSCGroupL3] = showL3R3;
    _groupVisible[OSCGroupR3] = showL3R3;
    _groupVisible[OSCGroupCenterBar] = showStartSelect;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    [self setLayer:_aButton visible:showButtons];
    [self setLayer:_bButton visible:showButtons];
    [self setLayer:_xButton visible:showButtons];
    [self setLayer:_yButton visible:showButtons];
    [self setLayer:_dpadDishLayer visible:showButtons];
    [self setLayer:_upButton visible:showButtons];
    [self setLayer:_downButton visible:showButtons];
    [self setLayer:_leftButton visible:showButtons];
    [self setLayer:_rightButton visible:showButtons];

    [self setLayer:_l1Button visible:showBumpers];
    [self setLayer:_r1Button visible:showBumpers];

    [self setLayer:_l2Button visible:showTriggers];
    [self setLayer:_r2Button visible:showTriggers];

    [self setLayer:_selectButton visible:showStartSelect];
    [self setLayer:_homeButton visible:showStartSelect];
    [self setLayer:_startButton visible:showStartSelect];

    [self setLayer:_leftStickBackground visible:showSticks];
    [self setLayer:_leftStick visible:showSticks];
    [self setLayer:_rightStickBackground visible:showSticks];
    [self setLayer:_rightStick visible:showSticks];

    [self setLayer:_l3Button visible:showL3R3];
    [self setLayer:_r3Button visible:showL3R3];

    _containerLayer.opacity = _userOpacity;
    [CATransaction commit];

    _layoutDirty = YES;
    [self updateLayout];
    [self updateMenuButtonVisibility];
}

#pragma mark - Layout & Path Geometry

- (void)layoutButtonLayer:(OSCButtonLayer *)button
                   center:(CGPoint)center
                     size:(CGSize)size
                 fontSize:(CGFloat)fontSize {
    CGFloat scale = [self displayScale];
    BOOL scaleChanged = (button.lastDisplayScale != scale);
    BOOL sizeChanged = !CGSizeEqualToSize(button.lastLayoutSize, size);

    if (scaleChanged) {
        button.contentsScale = scale;
        button.lastDisplayScale = scale;
    }
    if (!CATransform3DIsIdentity(button.transform)) {
        button.transform = CATransform3DIdentity;
    }
    button.frame = CGRectMake(center.x - size.width * 0.5,
                              center.y - size.height * 0.5,
                              size.width,
                              size.height);

    CGRect bounds = button.bounds;
    if (sizeChanged || button.path == NULL) {
        button.lastLayoutSize = size;
        if (button.isCircle) {
            button.path = [UIBezierPath bezierPathWithOvalInRect:bounds].CGPath;
        } else {
            CGFloat radius = MIN(bounds.size.width, bounds.size.height) * 0.42;
            button.path = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius].CGPath;
        }
    }

    if (button.labelLayer != nil) {
        if (button.lastFontSize != fontSize || button.lastFontLineHeight <= 0.0) {
            UIFont *font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightSemibold];
            CGSize textSize = [@"W" sizeWithAttributes:@{NSFontAttributeName: font}];
            button.labelLayer.font = (__bridge CFTypeRef)font;
            button.labelLayer.fontSize = fontSize;
            button.lastFontSize = fontSize;
            button.lastFontLineHeight = ceil(textSize.height);
        }
        if (scaleChanged) {
            button.labelLayer.contentsScale = scale;
        }
        button.labelLayer.bounds = CGRectMake(0, 0, bounds.size.width, button.lastFontLineHeight);
        button.labelLayer.position = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    }
}

- (void)layoutCenterBarIcons:(CGSize)pillSize {
    CGFloat scale = [self displayScale];
    if (CGSizeEqualToSize(_lastCenterBarIconSize, pillSize) && _lastCenterBarIconScale == scale &&
        _selectButton.iconLayer.path != NULL && _homeButton.iconLayer.path != NULL && _startButton.iconLayer.path != NULL) {
        return;
    }
    _lastCenterBarIconSize = pillSize;
    _lastCenterBarIconScale = scale;
    CGFloat cx = pillSize.width * 0.5;
    CGFloat cy = pillSize.height * 0.5;

    // Select icon: two overlapping rectangles
    {
        CGFloat w = pillSize.height * 0.36;
        CGFloat h = pillSize.height * 0.32;
        CGFloat off = pillSize.height * 0.10;
        UIBezierPath *p = [UIBezierPath bezierPath];
        [p appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - w * 0.5 - off, cy - h * 0.5 - off, w, h) cornerRadius:1.2]];
        [p moveToPoint:CGPointMake(cx - w * 0.5 + off, cy - h * 0.5 + off)];
        [p appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(cx - w * 0.5 + off, cy - h * 0.5 + off, w, h) cornerRadius:1.2]];
        _selectButton.iconLayer.frame = _selectButton.bounds;
        _selectButton.iconLayer.contentsScale = scale;
        _selectButton.iconLayer.path = p.CGPath;
        _selectButton.iconLayer.fillColor = [UIColor clearColor].CGColor;
        _selectButton.iconLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.90].CGColor;
        _selectButton.iconLayer.lineWidth = 1.4;
    }

    // Home / Guide icon: circle with stylized center house/dot
    {
        CGFloat r = pillSize.height * 0.31;
        UIBezierPath *p = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(cx - r, cy - r, r * 2, r * 2)];
        // House roof & base inside circle
        CGFloat hw = r * 0.56;
        [p moveToPoint:CGPointMake(cx - hw, cy - r * 0.05)];
        [p addLineToPoint:CGPointMake(cx, cy - r * 0.52)];
        [p addLineToPoint:CGPointMake(cx + hw, cy - r * 0.05)];
        [p moveToPoint:CGPointMake(cx - hw * 0.72, cy + r * 0.04)];
        [p addLineToPoint:CGPointMake(cx - hw * 0.72, cy + r * 0.48)];
        [p addLineToPoint:CGPointMake(cx + hw * 0.72, cy + r * 0.48)];
        [p addLineToPoint:CGPointMake(cx + hw * 0.72, cy + r * 0.04)];
        _homeButton.iconLayer.frame = _homeButton.bounds;
        _homeButton.iconLayer.contentsScale = scale;
        _homeButton.iconLayer.path = p.CGPath;
        _homeButton.iconLayer.fillColor = [UIColor clearColor].CGColor;
        _homeButton.iconLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.92].CGColor;
        _homeButton.iconLayer.lineWidth = 1.4;
    }

    // Start icon: three horizontal menu bars
    {
        CGFloat bw = pillSize.width * 0.36;
        CGFloat dy = pillSize.height * 0.19;
        UIBezierPath *p = [UIBezierPath bezierPath];
        for (int i = -1; i <= 1; i++) {
            [p moveToPoint:CGPointMake(cx - bw * 0.5, cy + i * dy)];
            [p addLineToPoint:CGPointMake(cx + bw * 0.5, cy + i * dy)];
        }
        _startButton.iconLayer.frame = _startButton.bounds;
        _startButton.iconLayer.contentsScale = scale;
        _startButton.iconLayer.path = p.CGPath;
        _startButton.iconLayer.fillColor = [UIColor clearColor].CGColor;
        _startButton.iconLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.90].CGColor;
        _startButton.iconLayer.lineWidth = 1.6;
    }
}

- (void)layoutDPadAtCenter:(CGPoint)center radius:(CGFloat)radius {
    CGFloat scale = [self displayScale];
    BOOL geometryChanged = (_lastDPadRadius != radius || _lastDPadScale != scale || _dpadDishLayer.path == NULL);
    _lastDPadRadius = radius;
    _lastDPadScale = scale;

    CGRect dishFrame = CGRectMake(center.x - radius, center.y - radius, radius * 2.0, radius * 2.0);
    _dpadDishLayer.frame = dishFrame;

    CGFloat armW = radius * 0.56;
    CGFloat armH = radius * 0.62;
    CGFloat innerGap = radius * 0.28;
    CGFloat corner = armW * 0.24;

    _upButton.frame = CGRectMake(center.x - armW * 0.5, center.y - innerGap - armH, armW, armH);
    _downButton.frame = CGRectMake(center.x - armW * 0.5, center.y + innerGap, armW, armH);
    _leftButton.frame = CGRectMake(center.x - innerGap - armH, center.y - armW * 0.5, armH, armW);
    _rightButton.frame = CGRectMake(center.x + innerGap, center.y - armW * 0.5, armH, armW);

    if (geometryChanged) {
        _dpadDishLayer.contentsScale = scale;
        _dpadDishLayer.path = [UIBezierPath bezierPathWithOvalInRect:_dpadDishLayer.bounds].CGPath;

        _upButton.path = [UIBezierPath bezierPathWithRoundedRect:_upButton.bounds cornerRadius:corner].CGPath;
        _upButton.contentsScale = scale;
        [self updateChevron:_upChevron inBounds:_upButton.bounds direction:0];

        _downButton.path = [UIBezierPath bezierPathWithRoundedRect:_downButton.bounds cornerRadius:corner].CGPath;
        _downButton.contentsScale = scale;
        [self updateChevron:_downChevron inBounds:_downButton.bounds direction:1];

        _leftButton.path = [UIBezierPath bezierPathWithRoundedRect:_leftButton.bounds cornerRadius:corner].CGPath;
        _leftButton.contentsScale = scale;
        [self updateChevron:_leftChevron inBounds:_leftButton.bounds direction:2];

        _rightButton.path = [UIBezierPath bezierPathWithRoundedRect:_rightButton.bounds cornerRadius:corner].CGPath;
        _rightButton.contentsScale = scale;
        [self updateChevron:_rightChevron inBounds:_rightButton.bounds direction:3];
    }
}

- (void)updateChevron:(CAShapeLayer *)chevron inBounds:(CGRect)bounds direction:(int)dir {
    chevron.frame = bounds;
    chevron.contentsScale = [self displayScale];
    CGFloat cx = CGRectGetMidX(bounds);
    CGFloat cy = CGRectGetMidY(bounds);
    CGFloat s = MIN(bounds.size.width, bounds.size.height) * 0.22;
    UIBezierPath *p = [UIBezierPath bezierPath];

    switch (dir) {
        case 0: // Up
            [p moveToPoint:CGPointMake(cx - s, cy + s * 0.5)];
            [p addLineToPoint:CGPointMake(cx, cy - s * 0.5)];
            [p addLineToPoint:CGPointMake(cx + s, cy + s * 0.5)];
            break;
        case 1: // Down
            [p moveToPoint:CGPointMake(cx - s, cy - s * 0.5)];
            [p addLineToPoint:CGPointMake(cx, cy + s * 0.5)];
            [p addLineToPoint:CGPointMake(cx + s, cy - s * 0.5)];
            break;
        case 2: // Left
            [p moveToPoint:CGPointMake(cx + s * 0.5, cy - s)];
            [p addLineToPoint:CGPointMake(cx - s * 0.5, cy)];
            [p addLineToPoint:CGPointMake(cx + s * 0.5, cy + s)];
            break;
        case 3: // Right
            [p moveToPoint:CGPointMake(cx - s * 0.5, cy - s)];
            [p addLineToPoint:CGPointMake(cx + s * 0.5, cy)];
            [p addLineToPoint:CGPointMake(cx - s * 0.5, cy + s)];
            break;
    }
    chevron.path = p.CGPath;
}

- (void)layoutStickBackground:(CAShapeLayer *)bg
                         knob:(CAShapeLayer *)knob
                     innerRim:(CAShapeLayer *)rim
                       center:(CGPoint)center
                outerDiameter:(CGFloat)outerD
                innerDiameter:(CGFloat)innerD {
    CGFloat scale = [self displayScale];
    BOOL bgChanged = (!CGSizeEqualToSize(bg.bounds.size, CGSizeMake(outerD, outerD)) || bg.contentsScale != scale || bg.path == NULL);
    BOOL knobChanged = (!CGSizeEqualToSize(knob.bounds.size, CGSizeMake(innerD, innerD)) || knob.contentsScale != scale || knob.path == NULL);

    bg.frame = CGRectMake(center.x - outerD * 0.5, center.y - outerD * 0.5, outerD, outerD);
    if (bgChanged) {
        bg.contentsScale = scale;
        UIBezierPath *bgPath = [UIBezierPath bezierPathWithOvalInRect:bg.bounds];
        CGFloat r = outerD * 0.5;
        CGFloat tick = 5.0;
        // Subtle cardinal ticks inside outer track
        [bgPath moveToPoint:CGPointMake(r, 2.0)];
        [bgPath addLineToPoint:CGPointMake(r, 2.0 + tick)];
        [bgPath moveToPoint:CGPointMake(r, outerD - 2.0)];
        [bgPath addLineToPoint:CGPointMake(r, outerD - 2.0 - tick)];
        [bgPath moveToPoint:CGPointMake(2.0, r)];
        [bgPath addLineToPoint:CGPointMake(2.0 + tick, r)];
        [bgPath moveToPoint:CGPointMake(outerD - 2.0, r)];
        [bgPath addLineToPoint:CGPointMake(outerD - 2.0 - tick, r)];
        bg.path = bgPath.CGPath;
    }

    knob.frame = CGRectMake(center.x - innerD * 0.5, center.y - innerD * 0.5, innerD, innerD);
    if (knobChanged) {
        knob.contentsScale = scale;
        knob.path = [UIBezierPath bezierPathWithOvalInRect:knob.bounds].CGPath;

        rim.contentsScale = scale;
        rim.frame = knob.bounds;
        CGRect rimRect = CGRectInset(knob.bounds, innerD * 0.18, innerD * 0.18);
        rim.path = [UIBezierPath bezierPathWithOvalInRect:rimRect].CGPath;
    }
}

- (CGPoint)resolvedCenterForGroup:(OSCGroupID)group
                    defaultCenter:(CGPoint)defaultCenter
                             size:(CGSize)size
                           bounds:(CGRect)bounds {
    CGPoint center = CGPointMake(defaultCenter.x + _groupOffsets[group].x * _safeAreaRect.size.width,
                                 defaultCenter.y + _groupOffsets[group].y * _safeAreaRect.size.height);

    CGFloat margin = 2.0;
    CGFloat minX = CGRectGetMinX(bounds) + size.width * 0.5 + margin;
    CGFloat maxX = CGRectGetMaxX(bounds) - size.width * 0.5 - margin;
    CGFloat minY = CGRectGetMinY(bounds) + size.height * 0.5 + margin;
    CGFloat maxY = CGRectGetMaxY(bounds) - size.height * 0.5 - margin;

    if (minX <= maxX) {
        center.x = fmin(fmax(center.x, minX), maxX);
    }
    if (minY <= maxY) {
        center.y = fmin(fmax(center.y, minY), maxY);
    }

    _groupFrames[group] = CGRectMake(center.x - size.width * 0.5,
                                     center.y - size.height * 0.5,
                                     size.width,
                                     size.height);
    return center;
}

- (void)setControlBounds:(CGRect)controlBounds {
    if (!CGRectEqualToRect(_customControlBounds, controlBounds)) {
        _customControlBounds = controlBounds;
        _layoutDirty = YES;
        [self updateLayout];
    }
}

- (void)updateLayout {
    UIView *view = _view;
    if (view == nil) {
        return;
    }

    if (!_visible || _level == OnScreenControlsLevelOff) {
#if !TARGET_OS_TV
        [self layoutMenuButton];
#endif
        return;
    }

    CGRect bounds = view.bounds;
    if (bounds.size.width <= 0.0 || bounds.size.height <= 0.0) {
        return;
    }

    UIEdgeInsets safeInsets = view.safeAreaInsets;
    CGFloat displayScale = [self displayScale];
    if (!_layoutDirty &&
        CGRectEqualToRect(_lastLayoutBounds, bounds) &&
        UIEdgeInsetsEqualToEdgeInsets(_lastLayoutSafeInsets, safeInsets) &&
        CGRectEqualToRect(_lastLayoutCustomBounds, _customControlBounds) &&
        _lastLayoutUserScale == _userScale &&
        _lastLayoutDisplayScale == displayScale &&
        _lastLayoutLevel == _level) {
        return;
    }
    _layoutDirty = NO;
    _lastLayoutBounds = bounds;
    _lastLayoutSafeInsets = safeInsets;
    _lastLayoutCustomBounds = _customControlBounds;
    _lastLayoutUserScale = _userScale;
    _lastLayoutDisplayScale = displayScale;
    _lastLayoutLevel = _level;

    CGRect baseArea = !CGRectIsEmpty(_customControlBounds)
        ? CGRectIntersection(_customControlBounds, bounds)
        : UIEdgeInsetsInsetRect(bounds, safeInsets);
    if (CGRectIsNull(baseArea) || baseArea.size.width < 100.0 || baseArea.size.height < 100.0) {
        baseArea = bounds;
    }
    _clampedArea = baseArea;

    CGRect safe = CGRectInset(baseArea, 8.0, 6.0);
    if (safe.size.width < 100.0 || safe.size.height < 100.0) {
        return;
    }
    _safeAreaRect = safe;

    CGFloat safeW = safe.size.width;
    CGFloat safeH = safe.size.height;
    BOOL isPortrait = safeH > safeW;
    CGFloat baseScale = MIN(safeW / 720.0, safeH / 360.0);
    CGFloat maxBase = _iPad ? 1.22 : 1.05;
    baseScale = MIN(MAX(baseScale, 0.72), maxBase);
    CGFloat rawScale = baseScale * _userScale;

    CGFloat bandH = isPortrait
        ? MIN(safeH * 0.52, 360.0 * rawScale)
        : (_iPad ? MIN(safeH * 0.56, 420.0 * rawScale) : safeH);

    // Ensure vertical stack (L2 + L1 + ABXY + R3) and horizontal bottom row (DPad + LS + RS + ABXY) never overlap
    CGFloat maxFitV = MAX(0.50, (bandH - 12.0) / 290.0);
    CGFloat maxFitH = MAX(0.50, (safeW - 12.0) / 540.0);
    CGFloat scale = MIN(rawScale, MIN(maxFitV, maxFitH));

    bandH = isPortrait
        ? MIN(safeH * 0.54, 360.0 * scale)
        : (_iPad ? MIN(safeH * 0.58, 420.0 * scale) : safeH);
    scale = MIN(scale, MAX(0.50, (bandH - 12.0) / 290.0));
    _activeScale = scale;

    _btnDiameter = 48.0 * scale;
    CGFloat abxyRadius = 46.0 * scale;
    CGFloat abxyExtent = abxyRadius + _btnDiameter * 0.5;
    _dpadRadius = 64.0 * scale;
    _stickOuterDiameter = 112.0 * scale;
    _stickInnerDiameter = 50.0 * scale;
    CGSize shoulderSize = CGSizeMake(68.0 * scale, 34.0 * scale);
    CGSize triggerSize = CGSizeMake(68.0 * scale, 38.0 * scale);
    CGFloat l3r3Diameter = 38.0 * scale;
    CGSize centerPillSize = CGSizeMake(44.0 * scale, 26.0 * scale);
    CGFloat centerSpacing = 8.0 * scale;

    CGFloat bandTop = CGRectGetMaxY(safe) - bandH;
    CGFloat bandBottom = CGRectGetMaxY(safe);
    CGFloat minX = CGRectGetMinX(safe);
    CGFloat maxX = CGRectGetMaxX(safe);
    CGFloat midX = CGRectGetMidX(safe);

    // Default centers inside the host-key-safe area
    CGPoint defL2 = CGPointMake(minX + triggerSize.width * 0.5 + 6.0 * scale,
                                bandTop + triggerSize.height * 0.5 + 6.0 * scale);
    CGPoint defL1 = CGPointMake(minX + shoulderSize.width * 0.5 + 6.0 * scale,
                                defL2.y + triggerSize.height * 0.5 + shoulderSize.height * 0.5 + 8.0 * scale);
    CGPoint defR2 = CGPointMake(maxX - triggerSize.width * 0.5 - 6.0 * scale,
                                bandTop + triggerSize.height * 0.5 + 6.0 * scale);
    CGPoint defR1 = CGPointMake(maxX - shoulderSize.width * 0.5 - 6.0 * scale,
                                defR2.y + triggerSize.height * 0.5 + shoulderSize.height * 0.5 + 8.0 * scale);

    CGPoint defL3 = CGPointMake(minX + _dpadRadius + 6.0 * scale,
                                bandBottom - l3r3Diameter * 0.5 - 6.0 * scale);
    CGPoint defR3 = CGPointMake(maxX - abxyExtent - 6.0 * scale,
                                bandBottom - l3r3Diameter * 0.5 - 6.0 * scale);

    CGFloat midLeftY = ((defL1.y + shoulderSize.height * 0.5) + (defL3.y - l3r3Diameter * 0.5)) * 0.5;
    CGFloat midRightY = ((defR1.y + shoulderSize.height * 0.5) + (defR3.y - l3r3Diameter * 0.5)) * 0.5;
    CGPoint defDPad = CGPointMake(minX + _dpadRadius + 6.0 * scale, midLeftY);
    CGPoint defABXY = CGPointMake(maxX - abxyExtent - 6.0 * scale, midRightY);

    CGPoint defLS = CGPointMake(MIN(defDPad.x + _dpadRadius + _stickOuterDiameter * 0.5 + 10.0 * scale,
                                    midX - _stickOuterDiameter * 0.5 - 8.0 * scale),
                                bandBottom - _stickOuterDiameter * 0.5 - 6.0 * scale);
    CGPoint defRS = CGPointMake(MAX(defABXY.x - abxyExtent - _stickOuterDiameter * 0.5 - 10.0 * scale,
                                    midX + _stickOuterDiameter * 0.5 + 8.0 * scale),
                                bandBottom - _stickOuterDiameter * 0.5 - 6.0 * scale);

    CGFloat centerBarW = centerPillSize.width * 3.0 + centerSpacing * 2.0;
    CGPoint defCenterBar = CGPointMake(midX,
                                       CGRectGetMinY(safe) + centerPillSize.height * 0.5 + 4.0 * scale);

    // Resolve centers with custom offsets & clamping inside _clampedArea
    CGPoint l2Center = [self resolvedCenterForGroup:OSCGroupL2 defaultCenter:defL2 size:triggerSize bounds:_clampedArea];
    CGPoint l1Center = [self resolvedCenterForGroup:OSCGroupL1 defaultCenter:defL1 size:shoulderSize bounds:_clampedArea];
    CGPoint r2Center = [self resolvedCenterForGroup:OSCGroupR2 defaultCenter:defR2 size:triggerSize bounds:_clampedArea];
    CGPoint r1Center = [self resolvedCenterForGroup:OSCGroupR1 defaultCenter:defR1 size:shoulderSize bounds:_clampedArea];

    _dpadCenter = [self resolvedCenterForGroup:OSCGroupDPad
                                 defaultCenter:defDPad
                                          size:CGSizeMake(_dpadRadius * 2.0, _dpadRadius * 2.0)
                                        bounds:_clampedArea];
    CGPoint abxyCenter = [self resolvedCenterForGroup:OSCGroupABXY
                                        defaultCenter:defABXY
                                                 size:CGSizeMake(abxyExtent * 2.0, abxyExtent * 2.0)
                                               bounds:_clampedArea];

    _lsCenter = [self resolvedCenterForGroup:OSCGroupLeftStick
                               defaultCenter:defLS
                                        size:CGSizeMake(_stickOuterDiameter, _stickOuterDiameter)
                                      bounds:_clampedArea];
    _rsCenter = [self resolvedCenterForGroup:OSCGroupRightStick
                               defaultCenter:defRS
                                        size:CGSizeMake(_stickOuterDiameter, _stickOuterDiameter)
                                      bounds:_clampedArea];

    CGPoint l3Center = [self resolvedCenterForGroup:OSCGroupL3
                                      defaultCenter:defL3
                                               size:CGSizeMake(l3r3Diameter, l3r3Diameter)
                                             bounds:_clampedArea];
    CGPoint r3Center = [self resolvedCenterForGroup:OSCGroupR3
                                      defaultCenter:defR3
                                               size:CGSizeMake(l3r3Diameter, l3r3Diameter)
                                             bounds:_clampedArea];

    CGPoint centerBarCenter = [self resolvedCenterForGroup:OSCGroupCenterBar
                                             defaultCenter:defCenterBar
                                                      size:CGSizeMake(centerBarW, centerPillSize.height)
                                                    bounds:_clampedArea];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    _containerLayer.frame = bounds;

    // Face buttons
    if (_groupVisible[OSCGroupABXY]) {
        CGSize faceSize = CGSizeMake(_btnDiameter, _btnDiameter);
        CGFloat faceFont = 19.0 * scale;
        CGPoint aPos = CGPointMake(abxyCenter.x, abxyCenter.y + abxyRadius);
        CGPoint bPos = CGPointMake(abxyCenter.x + abxyRadius, abxyCenter.y);
        CGPoint xPos = CGPointMake(abxyCenter.x - abxyRadius, abxyCenter.y);
        CGPoint yPos = CGPointMake(abxyCenter.x, abxyCenter.y - abxyRadius);

        [self layoutButtonLayer:_aButton center:(_swapABXY ? bPos : aPos) size:faceSize fontSize:faceFont];
        [self layoutButtonLayer:_bButton center:(_swapABXY ? aPos : bPos) size:faceSize fontSize:faceFont];
        [self layoutButtonLayer:_xButton center:(_swapABXY ? yPos : xPos) size:faceSize fontSize:faceFont];
        [self layoutButtonLayer:_yButton center:(_swapABXY ? xPos : yPos) size:faceSize fontSize:faceFont];
    }

    // D-Pad
    if (_groupVisible[OSCGroupDPad]) {
        [self layoutDPadAtCenter:_dpadCenter radius:_dpadRadius];
    }

    // Bumpers & Triggers
    CGFloat shoulderFont = 14.0 * scale;
    if (_groupVisible[OSCGroupL2]) {
        [self layoutButtonLayer:_l2Button center:l2Center size:triggerSize fontSize:shoulderFont];
    }
    if (_groupVisible[OSCGroupR2]) {
        [self layoutButtonLayer:_r2Button center:r2Center size:triggerSize fontSize:shoulderFont];
    }
    if (_groupVisible[OSCGroupL1]) {
        [self layoutButtonLayer:_l1Button center:l1Center size:shoulderSize fontSize:shoulderFont];
    }
    if (_groupVisible[OSCGroupR1]) {
        [self layoutButtonLayer:_r1Button center:r1Center size:shoulderSize fontSize:shoulderFont];
    }

    // L3 / R3
    CGFloat l3r3Font = 13.0 * scale;
    if (_groupVisible[OSCGroupL3]) {
        [self layoutButtonLayer:_l3Button center:l3Center size:CGSizeMake(l3r3Diameter, l3r3Diameter) fontSize:l3r3Font];
        [self applyButtonStyle:_l3Button pressed:(_l3Touch != nil) active:[self isL3ActiveStyle]];
    }
    if (_groupVisible[OSCGroupR3]) {
        [self layoutButtonLayer:_r3Button center:r3Center size:CGSizeMake(l3r3Diameter, l3r3Diameter) fontSize:l3r3Font];
        [self applyButtonStyle:_r3Button pressed:(_r3Touch != nil) active:[self isR3ActiveStyle]];
    }

    // Center Bar
    if (_groupVisible[OSCGroupCenterBar]) {
        CGFloat step = centerPillSize.width + centerSpacing;
        [self layoutButtonLayer:_selectButton center:CGPointMake(centerBarCenter.x - step, centerBarCenter.y) size:centerPillSize fontSize:12.0];
        [self layoutButtonLayer:_homeButton center:centerBarCenter size:centerPillSize fontSize:12.0];
        [self layoutButtonLayer:_startButton center:CGPointMake(centerBarCenter.x + step, centerBarCenter.y) size:centerPillSize fontSize:12.0];
        [self layoutCenterBarIcons:centerPillSize];
    }

    // Sticks
    if (_groupVisible[OSCGroupLeftStick]) {
        [self layoutStickBackground:_leftStickBackground
                               knob:_leftStick
                           innerRim:_leftStickInnerRim
                             center:_lsCenter
                      outerDiameter:_stickOuterDiameter
                      innerDiameter:_stickInnerDiameter];
        if (_lsTouch != nil) {
            [self updateStickVisual:_leftStick center:_lsCenter touchLocation:[_lsTouch locationInView:view]];
        }
    }
    if (_groupVisible[OSCGroupRightStick]) {
        [self layoutStickBackground:_rightStickBackground
                               knob:_rightStick
                           innerRim:_rightStickInnerRim
                             center:_rsCenter
                      outerDiameter:_stickOuterDiameter
                      innerDiameter:_stickInnerDiameter];
        if (_rsTouch != nil) {
            [self updateStickVisual:_rightStick center:_rsCenter touchLocation:[_rsTouch locationInView:view]];
        }
    }

    [CATransaction commit];

#if !TARGET_OS_TV
    [self layoutMenuButton];
    if (_editOverlayView != nil) {
        [self refreshEditOutlines];
    }
#endif
}

- (BOOL)isL3ToggleMode {
    return (_level == OnScreenControlsLevelAutoGCExtendedGamepad);
}

- (BOOL)isL3ActiveStyle {
    return [self isL3ToggleMode] && _l3Set;
}

- (BOOL)isR3ActiveStyle {
    return [self isL3ToggleMode] && _r3Set;
}

#pragma mark - Touch Handling

- (BOOL)hasActiveTouches {
#if !TARGET_OS_TV
    if (_settingsBackdropView != nil || _editOverlayView != nil) {
        return YES;
    }
#endif
    return (_aTouch != nil || _bTouch != nil || _xTouch != nil || _yTouch != nil ||
            _dpadTouch != nil || _lsTouch != nil || _rsTouch != nil ||
            _startTouch != nil || _selectTouch != nil || _homeTouch != nil ||
            _l1Touch != nil || _l2Touch != nil || _l3Touch != nil ||
            _r1Touch != nil || _r2Touch != nil || _r3Touch != nil ||
            _deadTouches.count > 0);
}

- (void)triggerHapticMedium:(BOOL)medium {
#if !TARGET_OS_TV
    if (!_hapticsEnabled) {
        return;
    }
    if (medium) {
        [_mediumHaptic impactOccurred];
    } else {
        [_lightHaptic impactOccurred];
    }
#endif
}

- (BOOL)isPoint:(CGPoint)point insideCircleLayer:(CALayer *)layer slop:(CGFloat)slop {
    if (layer.superlayer == nil) {
        return NO;
    }
    CGRect frame = layer.frame;
    CGFloat dx = point.x - CGRectGetMidX(frame);
    CGFloat dy = point.y - CGRectGetMidY(frame);
    CGFloat radius = MAX(frame.size.width, frame.size.height) * 0.5 + slop;
    return (dx * dx + dy * dy) <= (radius * radius);
}

- (BOOL)isPoint:(CGPoint)point insidePillLayer:(CALayer *)layer slop:(CGFloat)slop {
    if (layer.superlayer == nil) {
        return NO;
    }
    return CGRectContainsPoint(CGRectInset(layer.frame, -slop, -slop), point);
}

- (int)dpadFlagsForLocation:(CGPoint)location {
    CGFloat dx = location.x - _dpadCenter.x;
    CGFloat dy = location.y - _dpadCenter.y;
    CGFloat dist = hypot(dx, dy);

    if (dist < _dpadRadius * 0.18) {
        return 0;
    }

    // Angle in degrees [-180, 180], 0 = East (Right), +90 = South (Down)
    CGFloat angle = atan2(dy, dx) * (180.0 / M_PI);
    if (angle < -157.5 || angle >= 157.5) {
        return LEFT_FLAG;
    } else if (angle >= -157.5 && angle < -112.5) {
        return LEFT_FLAG | UP_FLAG;
    } else if (angle >= -112.5 && angle < -67.5) {
        return UP_FLAG;
    } else if (angle >= -67.5 && angle < -22.5) {
        return UP_FLAG | RIGHT_FLAG;
    } else if (angle >= -22.5 && angle < 22.5) {
        return RIGHT_FLAG;
    } else if (angle >= 22.5 && angle < 67.5) {
        return RIGHT_FLAG | DOWN_FLAG;
    } else if (angle >= 67.5 && angle < 112.5) {
        return DOWN_FLAG;
    } else {
        return DOWN_FLAG | LEFT_FLAG;
    }
}

- (void)updateDPadVisualsForFlags:(int)flags {
    [self applyDPadArmStyle:_upButton chevron:_upChevron pressed:(flags & UP_FLAG) != 0];
    [self applyDPadArmStyle:_downButton chevron:_downChevron pressed:(flags & DOWN_FLAG) != 0];
    [self applyDPadArmStyle:_leftButton chevron:_leftChevron pressed:(flags & LEFT_FLAG) != 0];
    [self applyDPadArmStyle:_rightButton chevron:_rightChevron pressed:(flags & RIGHT_FLAG) != 0];
}

- (CGPoint)clampedStickVectorForCenter:(CGPoint)center touchLocation:(CGPoint)location {
    CGFloat maxTravel = (_stickOuterDiameter - _stickInnerDiameter) * 0.5 + _stickInnerDiameter * 0.15;
    if (maxTravel <= 0.0) {
        return CGPointZero;
    }
    CGFloat dx = location.x - center.x;
    CGFloat dy = location.y - center.y;
    CGFloat dist = hypot(dx, dy);
    if (dist > maxTravel) {
        CGFloat scale = maxTravel / dist;
        dx *= scale;
        dy *= scale;
    }
    return CGPointMake(dx, dy);
}

- (void)updateStickVisual:(CAShapeLayer *)knob center:(CGPoint)center touchLocation:(CGPoint)location {
    CGPoint vec = [self clampedStickVectorForCenter:center touchLocation:location];
    knob.frame = CGRectMake(center.x + vec.x - _stickInnerDiameter * 0.5,
                            center.y + vec.y - _stickInnerDiameter * 0.5,
                            _stickInnerDiameter,
                            _stickInnerDiameter);
}

- (void)sendStickValueForLeft:(BOOL)isLeft center:(CGPoint)center touchLocation:(CGPoint)location {
    CGFloat maxTravel = (_stickOuterDiameter - _stickInnerDiameter) * 0.5 + _stickInnerDiameter * 0.15;
    if (maxTravel <= 0.0) {
        return;
    }
    CGPoint vec = [self clampedStickVectorForCenter:center touchLocation:location];
    float nx = (float)(vec.x / maxTravel);
    float ny = (float)(vec.y / maxTravel);
    float mag = hypotf(nx, ny);

    if (mag < kStickDeadZone) {
        nx = 0.0f;
        ny = 0.0f;
    } else {
        float rescaled = (mag - kStickDeadZone) / (1.0f - kStickDeadZone);
        if (rescaled > 1.0f) {
            rescaled = 1.0f;
        }
        float scale = rescaled / mag;
        nx *= scale;
        ny *= scale;
    }

    short sx = (short)lroundf(0x7FFE * nx);
    short sy = (short)lroundf(0x7FFE * -ny);

    if (isLeft) {
        [_controllerSupport updateLeftStick:_controller x:sx y:sy];
    } else {
        [_controllerSupport updateRightStick:_controller x:sx y:sy];
    }
}

- (NSSet<UITouch *> *)handleTouchDownEvent:(NSSet<UITouch *> *)touches {
    UIView *view = _view;
    if (view == nil) {
        return touches;
    }

#if !TARGET_OS_TV
    if (_settingsBackdropView != nil || _editOverlayView != nil) {
        return [NSSet set];
    }
#endif

    NSMutableSet<UITouch *> *remaining = [touches mutableCopy];
    BOOL updated = NO;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    for (UITouch *touch in touches) {
        CGPoint loc = [touch locationInView:view];
        BOOL claimed = NO;

        if (_aTouch == nil && [self isPoint:loc insideCircleLayer:_aButton slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:A_FLAG];
            [self applyButtonStyle:_aButton pressed:YES active:NO];
            [self triggerHapticMedium:NO];
            _aTouch = touch;
            updated = YES;
            claimed = YES;
        } else if (_bTouch == nil && [self isPoint:loc insideCircleLayer:_bButton slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:B_FLAG];
            [self applyButtonStyle:_bButton pressed:YES active:NO];
            [self triggerHapticMedium:NO];
            _bTouch = touch;
            updated = YES;
            claimed = YES;
        } else if (_xTouch == nil && [self isPoint:loc insideCircleLayer:_xButton slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:X_FLAG];
            [self applyButtonStyle:_xButton pressed:YES active:NO];
            [self triggerHapticMedium:NO];
            _xTouch = touch;
            updated = YES;
            claimed = YES;
        } else if (_yTouch == nil && [self isPoint:loc insideCircleLayer:_yButton slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:Y_FLAG];
            [self applyButtonStyle:_yButton pressed:YES active:NO];
            [self triggerHapticMedium:NO];
            _yTouch = touch;
            updated = YES;
            claimed = YES;
        } else if (_dpadTouch == nil && _dpadDishLayer.superlayer != nil &&
                   ((loc.x - _dpadCenter.x) * (loc.x - _dpadCenter.x) +
                    (loc.y - _dpadCenter.y) * (loc.y - _dpadCenter.y)) <= (_dpadRadius + kDPadHitSlop) * (_dpadRadius + kDPadHitSlop)) {
            int flags = [self dpadFlagsForLocation:loc];
            _currentDpadFlags = flags;
            if (flags != 0) {
                [_controllerSupport setButtonFlag:_controller flags:flags];
                updated = YES;
            }
            [self updateDPadVisualsForFlags:flags];
            [self triggerHapticMedium:NO];
            _dpadTouch = touch;
            claimed = YES;
        } else if (_startTouch == nil && [self isPoint:loc insidePillLayer:_startButton slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:PLAY_FLAG];
            [self applyButtonStyle:_startButton pressed:YES active:NO];
            [self triggerHapticMedium:NO];
            _startTouch = touch;
            updated = YES;
            claimed = YES;
        } else if (_selectTouch == nil && [self isPoint:loc insidePillLayer:_selectButton slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:BACK_FLAG];
            [self applyButtonStyle:_selectButton pressed:YES active:NO];
            [self triggerHapticMedium:NO];
            _selectTouch = touch;
            updated = YES;
            claimed = YES;
        } else if (_homeTouch == nil && [self isPoint:loc insidePillLayer:_homeButton slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:SPECIAL_FLAG];
            [self applyButtonStyle:_homeButton pressed:YES active:NO];
            [self triggerHapticMedium:YES];
            _homeTouch = touch;
            updated = YES;
            claimed = YES;
        } else if (_l1Touch == nil && [self isPoint:loc insidePillLayer:_l1Button slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:LB_FLAG];
            [self applyButtonStyle:_l1Button pressed:YES active:NO];
            [self triggerHapticMedium:NO];
            _l1Touch = touch;
            updated = YES;
            claimed = YES;
        } else if (_r1Touch == nil && [self isPoint:loc insidePillLayer:_r1Button slop:kButtonHitSlop]) {
            [_controllerSupport setButtonFlag:_controller flags:RB_FLAG];
            [self applyButtonStyle:_r1Button pressed:YES active:NO];
            [self triggerHapticMedium:NO];
            _r1Touch = touch;
            updated = YES;
            claimed = YES;
        } else if (_l2Touch == nil && [self isPoint:loc insidePillLayer:_l2Button slop:kButtonHitSlop]) {
            [_controllerSupport updateLeftTrigger:_controller left:0xFF];
            [self applyButtonStyle:_l2Button pressed:YES active:NO];
            [self triggerHapticMedium:YES];
            _l2Touch = touch;
            updated = YES;
            claimed = YES;
        } else if (_r2Touch == nil && [self isPoint:loc insidePillLayer:_r2Button slop:kButtonHitSlop]) {
            [_controllerSupport updateRightTrigger:_controller right:0xFF];
            [self applyButtonStyle:_r2Button pressed:YES active:NO];
            [self triggerHapticMedium:YES];
            _r2Touch = touch;
            updated = YES;
            claimed = YES;
        } else if (_l3Touch == nil && [self isPoint:loc insideCircleLayer:_l3Button slop:kButtonHitSlop]) {
            if ([self isL3ToggleMode]) {
                if (_l3Set) {
                    [_controllerSupport clearButtonFlag:_controller flags:LS_CLK_FLAG];
                } else {
                    [_controllerSupport setButtonFlag:_controller flags:LS_CLK_FLAG];
                }
                _l3Set = !_l3Set;
                [self applyButtonStyle:_l3Button pressed:YES active:_l3Set];
            } else {
                [_controllerSupport setButtonFlag:_controller flags:LS_CLK_FLAG];
                [self applyButtonStyle:_l3Button pressed:YES active:NO];
            }
            [self triggerHapticMedium:YES];
            _l3Touch = touch;
            updated = YES;
            claimed = YES;
        } else if (_r3Touch == nil && [self isPoint:loc insideCircleLayer:_r3Button slop:kButtonHitSlop]) {
            if ([self isL3ToggleMode]) {
                if (_r3Set) {
                    [_controllerSupport clearButtonFlag:_controller flags:RS_CLK_FLAG];
                } else {
                    [_controllerSupport setButtonFlag:_controller flags:RS_CLK_FLAG];
                }
                _r3Set = !_r3Set;
                [self applyButtonStyle:_r3Button pressed:YES active:_r3Set];
            } else {
                [_controllerSupport setButtonFlag:_controller flags:RS_CLK_FLAG];
                [self applyButtonStyle:_r3Button pressed:YES active:NO];
            }
            [self triggerHapticMedium:YES];
            _r3Touch = touch;
            updated = YES;
            claimed = YES;
        } else if (_lsTouch == nil && _leftStickBackground.superlayer != nil &&
                   ((loc.x - _lsCenter.x) * (loc.x - _lsCenter.x) +
                    (loc.y - _lsCenter.y) * (loc.y - _lsCenter.y)) <= (_stickOuterDiameter * 0.5 + kStickHitSlop) * (_stickOuterDiameter * 0.5 + kStickHitSlop)) {
            if (_l3TouchStart != nil) {
                double elapsedMs = [_l3TouchStart timeIntervalSinceNow] * -1000.0;
                if (elapsedMs < kStickClickRateMs) {
                    [_controllerSupport setButtonFlag:_controller flags:LS_CLK_FLAG];
                }
            }
            _lsTouch = touch;
            [self applyStickStyle:_leftStick innerRim:_leftStickInnerRim pressed:YES];
            [self updateStickVisual:_leftStick center:_lsCenter touchLocation:loc];
            [self sendStickValueForLeft:YES center:_lsCenter touchLocation:loc];
            updated = YES;
            claimed = YES;
        } else if (_rsTouch == nil && _rightStickBackground.superlayer != nil &&
                   ((loc.x - _rsCenter.x) * (loc.x - _rsCenter.x) +
                    (loc.y - _rsCenter.y) * (loc.y - _rsCenter.y)) <= (_stickOuterDiameter * 0.5 + kStickHitSlop) * (_stickOuterDiameter * 0.5 + kStickHitSlop)) {
            if (_r3TouchStart != nil) {
                double elapsedMs = [_r3TouchStart timeIntervalSinceNow] * -1000.0;
                if (elapsedMs < kStickClickRateMs) {
                    [_controllerSupport setButtonFlag:_controller flags:RS_CLK_FLAG];
                }
            }
            _rsTouch = touch;
            [self applyStickStyle:_rightStick innerRim:_rightStickInnerRim pressed:YES];
            [self updateStickVisual:_rightStick center:_rsCenter touchLocation:loc];
            [self sendStickValueForLeft:NO center:_rsCenter touchLocation:loc];
            updated = YES;
            claimed = YES;
        } else if ([self isInDeadZone:loc]) {
            [_deadTouches addObject:touch];
            claimed = YES;
        }

        if (claimed) {
            [remaining removeObject:touch];
        }
    }

    [CATransaction commit];

    if (updated) {
        [_controllerSupport updateFinished:_controller];
    }
    return remaining;
}

- (NSSet<UITouch *> *)handleTouchMovedEvent:(NSSet<UITouch *> *)touches {
    UIView *view = _view;
    if (view == nil) {
        return touches;
    }

    NSMutableSet<UITouch *> *remaining = [touches mutableCopy];
    BOOL updated = NO;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    for (UITouch *touch in touches) {
        CGPoint loc = [touch locationInView:view];
        BOOL claimed = NO;

        if (touch == _lsTouch) {
            [self updateStickVisual:_leftStick center:_lsCenter touchLocation:loc];
            [self sendStickValueForLeft:YES center:_lsCenter touchLocation:loc];
            updated = YES;
            claimed = YES;
        } else if (touch == _rsTouch) {
            [self updateStickVisual:_rightStick center:_rsCenter touchLocation:loc];
            [self sendStickValueForLeft:NO center:_rsCenter touchLocation:loc];
            updated = YES;
            claimed = YES;
        } else if (touch == _dpadTouch) {
            int newFlags = [self dpadFlagsForLocation:loc];
            if (newFlags != _currentDpadFlags) {
                [_controllerSupport clearButtonFlag:_controller
                                              flags:UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG];
                if (newFlags != 0) {
                    [_controllerSupport setButtonFlag:_controller flags:newFlags];
                }
                _currentDpadFlags = newFlags;
                [self updateDPadVisualsForFlags:newFlags];
                updated = YES;
            }
            claimed = YES;
        } else if (touch == _aTouch || touch == _bTouch || touch == _xTouch || touch == _yTouch ||
                   touch == _startTouch || touch == _selectTouch || touch == _homeTouch ||
                   touch == _l1Touch || touch == _r1Touch || touch == _l2Touch || touch == _r2Touch ||
                   touch == _l3Touch || touch == _r3Touch || [_deadTouches containsObject:touch]) {
            claimed = YES;
        }

        if (claimed) {
            [remaining removeObject:touch];
        }
    }

    [CATransaction commit];

    if (updated) {
        [_controllerSupport updateFinished:_controller];
    }
    return remaining;
}

- (NSSet<UITouch *> *)releaseTouches:(NSSet<UITouch *> *)touches isCancel:(BOOL)isCancel {
    NSMutableSet<UITouch *> *remaining = [touches mutableCopy];
    BOOL updated = NO;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    for (UITouch *touch in touches) {
        BOOL claimed = NO;

        if (touch == _aTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:A_FLAG];
            [self applyButtonStyle:_aButton pressed:NO active:NO];
            _aTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _bTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:B_FLAG];
            [self applyButtonStyle:_bButton pressed:NO active:NO];
            _bTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _xTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:X_FLAG];
            [self applyButtonStyle:_xButton pressed:NO active:NO];
            _xTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _yTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:Y_FLAG];
            [self applyButtonStyle:_yButton pressed:NO active:NO];
            _yTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _dpadTouch) {
            [_controllerSupport clearButtonFlag:_controller
                                          flags:UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG];
            _currentDpadFlags = 0;
            [self updateDPadVisualsForFlags:0];
            _dpadTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _startTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:PLAY_FLAG];
            [self applyButtonStyle:_startButton pressed:NO active:NO];
            _startTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _selectTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:BACK_FLAG];
            [self applyButtonStyle:_selectButton pressed:NO active:NO];
            _selectTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _homeTouch) {
            [_controllerSupport clearButtonFlag:_controller flags:SPECIAL_FLAG];
            [self applyButtonStyle:_homeButton pressed:NO active:NO];
            _homeTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _l1Touch) {
            [_controllerSupport clearButtonFlag:_controller flags:LB_FLAG];
            [self applyButtonStyle:_l1Button pressed:NO active:NO];
            _l1Touch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _r1Touch) {
            [_controllerSupport clearButtonFlag:_controller flags:RB_FLAG];
            [self applyButtonStyle:_r1Button pressed:NO active:NO];
            _r1Touch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _l2Touch) {
            [_controllerSupport updateLeftTrigger:_controller left:0];
            [self applyButtonStyle:_l2Button pressed:NO active:NO];
            _l2Touch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _r2Touch) {
            [_controllerSupport updateRightTrigger:_controller right:0];
            [self applyButtonStyle:_r2Button pressed:NO active:NO];
            _r2Touch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _lsTouch) {
            _leftStick.frame = CGRectMake(_lsCenter.x - _stickInnerDiameter * 0.5,
                                          _lsCenter.y - _stickInnerDiameter * 0.5,
                                          _stickInnerDiameter,
                                          _stickInnerDiameter);
            [self applyStickStyle:_leftStick innerRim:_leftStickInnerRim pressed:NO];
            [_controllerSupport updateLeftStick:_controller x:0 y:0];
            [_controllerSupport clearButtonFlag:_controller flags:LS_CLK_FLAG];
            _l3TouchStart = isCancel ? nil : [NSDate date];
            _lsTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _rsTouch) {
            _rightStick.frame = CGRectMake(_rsCenter.x - _stickInnerDiameter * 0.5,
                                           _rsCenter.y - _stickInnerDiameter * 0.5,
                                           _stickInnerDiameter,
                                           _stickInnerDiameter);
            [self applyStickStyle:_rightStick innerRim:_rightStickInnerRim pressed:NO];
            [_controllerSupport updateRightStick:_controller x:0 y:0];
            [_controllerSupport clearButtonFlag:_controller flags:RS_CLK_FLAG];
            _r3TouchStart = isCancel ? nil : [NSDate date];
            _rsTouch = nil;
            updated = YES;
            claimed = YES;
        } else if (touch == _l3Touch) {
            if (![self isL3ToggleMode]) {
                [_controllerSupport clearButtonFlag:_controller flags:LS_CLK_FLAG];
                updated = YES;
            }
            [self applyButtonStyle:_l3Button pressed:NO active:[self isL3ActiveStyle]];
            _l3Touch = nil;
            claimed = YES;
        } else if (touch == _r3Touch) {
            if (![self isL3ToggleMode]) {
                [_controllerSupport clearButtonFlag:_controller flags:RS_CLK_FLAG];
                updated = YES;
            }
            [self applyButtonStyle:_r3Button pressed:NO active:[self isR3ActiveStyle]];
            _r3Touch = nil;
            claimed = YES;
        } else if ([_deadTouches containsObject:touch]) {
            [_deadTouches removeObject:touch];
            claimed = YES;
        }

        if (claimed) {
            [remaining removeObject:touch];
        }
    }

    [CATransaction commit];

    if (updated) {
        [_controllerSupport updateFinished:_controller];
    }
    return remaining;
}

- (NSSet<UITouch *> *)handleTouchUpEvent:(NSSet<UITouch *> *)touches {
    return [self releaseTouches:touches isCancel:NO];
}

- (NSSet<UITouch *> *)handleTouchCancelledEvent:(NSSet<UITouch *> *)touches {
    return [self releaseTouches:touches isCancel:YES];
}

- (void)resetAllInputs {
    _aTouch = nil;
    _bTouch = nil;
    _xTouch = nil;
    _yTouch = nil;
    _dpadTouch = nil;
    _lsTouch = nil;
    _rsTouch = nil;
    _startTouch = nil;
    _selectTouch = nil;
    _homeTouch = nil;
    _l1Touch = nil;
    _l2Touch = nil;
    _l3Touch = nil;
    _r1Touch = nil;
    _r2Touch = nil;
    _r3Touch = nil;
    _currentDpadFlags = 0;
    _l3TouchStart = nil;
    _r3TouchStart = nil;
    _l3Set = NO;
    _r3Set = NO;
    [_deadTouches removeAllObjects];

    [_controllerSupport clearButtonFlag:_controller
                                  flags:A_FLAG | B_FLAG | X_FLAG | Y_FLAG |
                                        UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG |
                                        PLAY_FLAG | BACK_FLAG | SPECIAL_FLAG |
                                        LB_FLAG | RB_FLAG | LS_CLK_FLAG | RS_CLK_FLAG];
    [_controllerSupport updateTriggers:_controller left:0 right:0];
    [_controllerSupport updateLeftStick:_controller x:0 y:0];
    [_controllerSupport updateRightStick:_controller x:0 y:0];
    [_controllerSupport updateFinished:_controller];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    [self applyButtonStyle:_aButton pressed:NO active:NO];
    [self applyButtonStyle:_bButton pressed:NO active:NO];
    [self applyButtonStyle:_xButton pressed:NO active:NO];
    [self applyButtonStyle:_yButton pressed:NO active:NO];
    [self applyButtonStyle:_startButton pressed:NO active:NO];
    [self applyButtonStyle:_selectButton pressed:NO active:NO];
    [self applyButtonStyle:_homeButton pressed:NO active:NO];
    [self applyButtonStyle:_l1Button pressed:NO active:NO];
    [self applyButtonStyle:_r1Button pressed:NO active:NO];
    [self applyButtonStyle:_l2Button pressed:NO active:NO];
    [self applyButtonStyle:_r2Button pressed:NO active:NO];
    [self applyButtonStyle:_l3Button pressed:NO active:NO];
    [self applyButtonStyle:_r3Button pressed:NO active:NO];
    [self updateDPadVisualsForFlags:0];

    _leftStick.frame = CGRectMake(_lsCenter.x - _stickInnerDiameter * 0.5,
                                  _lsCenter.y - _stickInnerDiameter * 0.5,
                                  _stickInnerDiameter,
                                  _stickInnerDiameter);
    [self applyStickStyle:_leftStick innerRim:_leftStickInnerRim pressed:NO];

    _rightStick.frame = CGRectMake(_rsCenter.x - _stickInnerDiameter * 0.5,
                                   _rsCenter.y - _stickInnerDiameter * 0.5,
                                   _stickInnerDiameter,
                                   _stickInnerDiameter);
    [self applyStickStyle:_rightStick innerRim:_rightStickInnerRim pressed:NO];

    [CATransaction commit];
}

- (BOOL)isInDeadZone:(CGPoint)location {
    for (NSInteger i = 0; i < OSCGroupCount; i++) {
        if (!_groupVisible[i]) {
            continue;
        }
        CGRect padded = CGRectInset(_groupFrames[i], -kDeadZonePadding, -kDeadZonePadding);
        if (CGRectContainsPoint(padded, location)) {
            return YES;
        }
    }
    return NO;
}

#pragma mark - In-Stream Quick Controls & Layout Editor (iOS)

- (void)tearDown {
    [_controllerSupport disableAutoOnScreenControlMode];
    [self resetAllInputs];
    [self teardownOverlays];
    [_containerLayer removeFromSuperlayer];
    _visible = NO;
    _controllerSupport = nil;
    _controller = nil;
}

- (void)teardownOverlays {
#if !TARGET_OS_TV
    BOOL wasOverlayPresented = (_settingsBackdropView != nil || _editOverlayView != nil);
    if (_contentSizeObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:_contentSizeObserver];
        _contentSizeObserver = nil;
    }
    [_settingsBackdropView removeFromSuperview];
    _settingsBackdropView = nil;
    _settingsBackdropTapGesture = nil;
    _settingsCardView = nil;
    _modeSegmentedControl = nil;
    _opacitySlider = nil;
    _opacityValueLabel = nil;
    _scaleSlider = nil;
    _scaleValueLabel = nil;
    _hapticsSwitch = nil;
    _settingsActionRow = nil;

    [_editOverlayView removeFromSuperview];
    _editOverlayView = nil;
    [_editOutlineLayers removeAllObjects];

    [_menuButton removeFromSuperview];
    _menuButton = nil;
    if (wasOverlayPresented) {
        [self notifyOverlayPresented:NO];
    }
#endif
}

#if !TARGET_OS_TV
- (void)notifyOverlayPresented:(BOOL)presented {
    id<OnScreenControlsDelegate> delegate = self.delegate;
    if ([delegate respondsToSelector:@selector(onScreenControlsOverlayPresented:)]) {
        [delegate onScreenControlsOverlayPresented:presented];
    }
}
#endif

- (void)updateMenuButtonVisibility {
#if !TARGET_OS_TV
    UIView *view = _view;
    if (view == nil) {
        return;
    }

    // Host keys include Game Controls (long-press opens Customize & options), so only show the
    // fallback pill when host keys are off/hidden and on-screen controls are visible.
    BOOL shouldShowMenu = _visible && (_level != OnScreenControlsLevelOff) && !_hostKeysVisible;
    if (!shouldShowMenu) {
        [_menuButton removeFromSuperview];
        return;
    }

    if (_menuButton == nil) {
        OSCMenuButton *btn = [OSCMenuButton buttonWithType:UIButtonTypeCustom];
        btn.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        btn.tintColor = [UIColor colorWithWhite:1.0 alpha:0.90];
        btn.layer.cornerCurve = kCACornerCurveContinuous;
        btn.layer.zPosition = 1500.0;
        btn.clipsToBounds = NO;
        [self configureShadowOnLayer:btn.layer];
        btn.highlighted = NO;
        btn.accessibilityLabel = @"Game controls settings";
        btn.accessibilityHint = @"Opens opacity, size, haptics, and layout options";
        [btn addTarget:self action:@selector(menuButtonTapped) forControlEvents:UIControlEventTouchUpInside];
        _menuButton = btn;
    }

    _menuButton.alpha = _userOpacity;
    _menuButton.hidden = (_settingsBackdropView != nil);

    if (_menuButton.superview != view) {
        [view addSubview:_menuButton];
    }
    [self layoutMenuButton];
#endif
}

#if !TARGET_OS_TV

- (void)setHostKeysVisible:(BOOL)visible {
    if (_hostKeysVisible == visible) {
        return;
    }
    _hostKeysVisible = visible;
    [self updateMenuButtonVisibility];
}

- (void)layoutMenuButton {
    UIView *view = _view;
    if (_menuButton == nil || view == nil || _menuButton.superview != view) {
        return;
    }
    CGRect bounds = view.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) {
        return;
    }

    CGFloat scale = _activeScale > 0.0 ? _activeScale : 1.0;
    CGSize pillSize = CGSizeMake(36.0 * scale, 26.0 * scale);
    CGFloat centerSpacing = 8.0 * scale;
    CGRect menuSafe = !CGRectIsEmpty(_clampedArea) ? _clampedArea : UIEdgeInsetsInsetRect(bounds, view.safeAreaInsets);
    CGPoint pos;
    if (_groupVisible[OSCGroupCenterBar]) {
        pos = CGPointMake(CGRectGetMaxX(_groupFrames[OSCGroupCenterBar]) + centerSpacing + pillSize.width * 0.5,
                          CGRectGetMidY(_groupFrames[OSCGroupCenterBar]));
    } else {
        pos = CGPointMake(CGRectGetMidX(menuSafe), CGRectGetMinY(menuSafe) + pillSize.height * 0.5 + 8.0);
    }

    CGFloat minX = CGRectGetMinX(menuSafe) + pillSize.width * 0.5 + 6.0;
    CGFloat maxX = CGRectGetMaxX(menuSafe) - pillSize.width * 0.5 - 6.0;
    CGFloat minY = CGRectGetMinY(menuSafe) + pillSize.height * 0.5 + 6.0;
    CGFloat maxY = CGRectGetMaxY(menuSafe) - pillSize.height * 0.5 - 6.0;
    if (minX <= maxX) pos.x = fmin(fmax(pos.x, minX), maxX);
    if (minY <= maxY) pos.y = fmin(fmax(pos.y, minY), maxY);

    if (_lastMenuButtonScale != scale) {
        _lastMenuButtonScale = scale;
        UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:MAX(11.0, 13.0 * scale)
                                                                                             weight:UIImageSymbolWeightMedium];
        UIImage *gear = [[UIImage systemImageNamed:@"gearshape" withConfiguration:symCfg]
                         imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        [_menuButton setImage:gear forState:UIControlStateNormal];
    }

    _menuButton.layer.cornerRadius = pillSize.height * 0.42;
    _menuButton.transform = CGAffineTransformIdentity;
    _menuButton.bounds = CGRectMake(0, 0, pillSize.width, pillSize.height);
    _menuButton.center = pos;
}

- (void)menuButtonTapped {
    if (_settingsBackdropView != nil) {
        [self dismissSettingsCard];
        return;
    }
    [self presentSettingsCard];
}

- (void)syncSettingsCardModeSelection {
    if (_modeSegmentedControl == nil) {
        return;
    }
    switch (_configuredLevel) {
        case OnScreenControlsLevelOff:
            _modeSegmentedControl.selectedSegmentIndex = 0;
            break;
        case OnScreenControlsLevelAuto:
            _modeSegmentedControl.selectedSegmentIndex = 1;
            break;
        case OnScreenControlsLevelSimple:
            _modeSegmentedControl.selectedSegmentIndex = 2;
            break;
        case OnScreenControlsLevelFull:
            _modeSegmentedControl.selectedSegmentIndex = 3;
            break;
        default:
            _modeSegmentedControl.selectedSegmentIndex = UISegmentedControlNoSegment;
            break;
    }
}

- (void)applyActionRowAxisForTraits:(UITraitCollection *)traits {
    if (_settingsActionRow == nil) {
        return;
    }
    BOOL isAX = UIContentSizeCategoryIsAccessibilityCategory(traits.preferredContentSizeCategory);
    _settingsActionRow.axis = isAX ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _settingsActionRow.distribution = isAX ? UIStackViewDistributionFill : UIStackViewDistributionFillProportionally;
}

- (void)presentSettingsCard {
    UIView *view = _view;
    if (view == nil) {
        return;
    }
    if (_settingsBackdropView != nil) {
        [view bringSubviewToFront:_settingsBackdropView];
        return;
    }
    [self exitEditMode];
    [self resetAllInputs];

    UIView *backdrop = [[UIView alloc] initWithFrame:view.bounds];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    backdrop.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    backdrop.accessibilityViewIsModal = YES;
    backdrop.layer.zPosition = 2000.0;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(settingsBackdropTapped:)];
    tap.delegate = self;
    [backdrop addGestureRecognizer:tap];
    _settingsBackdropTapGesture = tap;

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark];
    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:blur];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    card.layer.cornerRadius = 16.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.masksToBounds = YES;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor.labelColor colorWithAlphaComponent:0.20].CGColor;
    [backdrop addSubview:card];

    UIScrollView *scrollView = [[UIScrollView alloc] init];
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    scrollView.alwaysBounceVertical = NO;
    scrollView.showsVerticalScrollIndicator = YES;
    [card.contentView addSubview:scrollView];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 6.0;
    [scrollView addSubview:stack];

    // Title
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = @"On-Screen Controls";
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.textColor = UIColor.labelColor;
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.numberOfLines = 0;
    [stack addArrangedSubview:titleLabel];

    // Mode segmented control (Off | Auto | Simple | Full)
    __weak OnScreenControls *weakSelf = self;
    UIAction *offAction = [UIAction actionWithTitle:@"Off" image:nil identifier:nil handler:^(__kindof UIAction *action) {
        [weakSelf resetAllInputs];
        [weakSelf setConfiguredLevel:OnScreenControlsLevelOff];
    }];
    UIAction *autoAction = [UIAction actionWithTitle:@"Auto" image:nil identifier:nil handler:^(__kindof UIAction *action) {
        [weakSelf resetAllInputs];
        [weakSelf setConfiguredLevel:OnScreenControlsLevelAuto];
    }];
    autoAction.accessibilityLabel = @"Automatic";
    UIAction *simpleAction = [UIAction actionWithTitle:@"Simple" image:nil identifier:nil handler:^(__kindof UIAction *action) {
        [weakSelf resetAllInputs];
        [weakSelf setConfiguredLevel:OnScreenControlsLevelSimple];
    }];
    UIAction *fullAction = [UIAction actionWithTitle:@"Full" image:nil identifier:nil handler:^(__kindof UIAction *action) {
        [weakSelf resetAllInputs];
        [weakSelf setConfiguredLevel:OnScreenControlsLevelFull];
    }];

    UISegmentedControl *modeControl = [[UISegmentedControl alloc] initWithFrame:CGRectZero actions:@[offAction, autoAction, simpleAction, fullAction]];
    modeControl.apportionsSegmentWidthsByContent = YES;
    modeControl.accessibilityLabel = @"On-screen controls mode";
    [modeControl.heightAnchor constraintGreaterThanOrEqualToConstant:36.0].active = YES;
    [stack addArrangedSubview:modeControl];
    _modeSegmentedControl = modeControl;
    [self syncSettingsCardModeSelection];

    // Opacity slider
    _opacityValueLabel = [self makeMonospacedReadoutLabel];
    _opacityValueLabel.text = [NSString stringWithFormat:@"%d%%", (int)lroundf(_userOpacity * 100.0f)];

    _opacitySlider = [[UISlider alloc] init];
    _opacitySlider.minimumValue = kMinOpacity;
    _opacitySlider.maximumValue = kMaxOpacity;
    _opacitySlider.value = _userOpacity;
    _opacitySlider.accessibilityLabel = @"Opacity";
    _opacitySlider.accessibilityValue = [NSString stringWithFormat:@"%d percent", (int)lroundf(_userOpacity * 100.0f)];
    [_opacitySlider.heightAnchor constraintGreaterThanOrEqualToConstant:36.0].active = YES;
    [_opacitySlider addTarget:self action:@selector(opacitySliderChanged:) forControlEvents:UIControlEventValueChanged];
    [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Opacity" valueLabel:_opacityValueLabel slider:_opacitySlider]];

    // Size slider
    _scaleValueLabel = [self makeMonospacedReadoutLabel];
    _scaleValueLabel.text = [NSString stringWithFormat:@"%d%%", (int)lroundf(_userScale * 100.0f)];

    _scaleSlider = [[UISlider alloc] init];
    _scaleSlider.minimumValue = kMinScale;
    _scaleSlider.maximumValue = kMaxScale;
    _scaleSlider.value = _userScale;
    _scaleSlider.accessibilityLabel = @"Size";
    _scaleSlider.accessibilityValue = [NSString stringWithFormat:@"%d percent", (int)lroundf(_userScale * 100.0f)];
    [_scaleSlider.heightAnchor constraintGreaterThanOrEqualToConstant:36.0].active = YES;
    [_scaleSlider addTarget:self action:@selector(scaleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [stack addArrangedSubview:[self makeSliderRowWithTitle:@"Size" valueLabel:_scaleValueLabel slider:_scaleSlider]];

    // Haptics switch
    UILabel *hapticsLabel = [[UILabel alloc] init];
    hapticsLabel.text = @"Haptics";
    hapticsLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    hapticsLabel.adjustsFontForContentSizeCategory = YES;
    hapticsLabel.textColor = UIColor.labelColor;
    hapticsLabel.numberOfLines = 0;

    _hapticsSwitch = [[UISwitch alloc] init];
    _hapticsSwitch.on = _hapticsEnabled;
    _hapticsSwitch.accessibilityLabel = @"Haptics";
    [_hapticsSwitch addTarget:self action:@selector(hapticsSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    UIStackView *hapticsRow = [[UIStackView alloc] initWithArrangedSubviews:@[hapticsLabel, _hapticsSwitch]];
    hapticsRow.axis = UILayoutConstraintAxisHorizontal;
    hapticsRow.alignment = UIStackViewAlignmentCenter;
    hapticsRow.spacing = 8.0;
    [hapticsRow.heightAnchor constraintGreaterThanOrEqualToConstant:36.0].active = YES;
    [stack addArrangedSubview:hapticsRow];

    // Action buttons
    UIButton *editBtn = [self makePanelButtonWithTitle:@"Edit Layout" filled:NO action:@selector(enterEditModeTapped)];
    editBtn.accessibilityLabel = @"Edit layout";
    UIButton *resetBtn = [self makePanelButtonWithTitle:@"Reset" filled:NO action:@selector(resetSettingsTapped)];
    resetBtn.accessibilityLabel = @"Reset";
    UIButton *doneBtn = [self makePanelButtonWithTitle:@"Done" filled:YES action:@selector(dismissSettingsCard)];
    doneBtn.accessibilityLabel = @"Done";

    UIStackView *actionRow = [[UIStackView alloc] initWithArrangedSubviews:@[editBtn, resetBtn, doneBtn]];
    actionRow.spacing = 8.0;
    _settingsActionRow = actionRow;
    [self applyActionRowAxisForTraits:view.traitCollection];
    [stack addArrangedSubview:actionRow];

    if (@available(iOS 17.0, *)) {
        [backdrop registerForTraitChanges:@[[UITraitPreferredContentSizeCategory class]]
                              withHandler:^(__kindof id<UITraitEnvironment> traitEnvironment, UITraitCollection *previousTraitCollection) {
            [weakSelf applyActionRowAxisForTraits:traitEnvironment.traitCollection];
        }];
    } else {
        _contentSizeObserver = [[NSNotificationCenter defaultCenter] addObserverForName:UIContentSizeCategoryDidChangeNotification
                                                                                 object:nil
                                                                                  queue:[NSOperationQueue mainQueue]
                                                                             usingBlock:^(NSNotification *note) {
            OnScreenControls *strongSelf = weakSelf;
            if (strongSelf != nil && strongSelf->_settingsBackdropView != nil) {
                [strongSelf applyActionRowAxisForTraits:strongSelf->_settingsBackdropView.traitCollection];
            }
        }];
    }

    NSLayoutConstraint *prefWidth = [card.widthAnchor constraintEqualToConstant:340.0];
    prefWidth.priority = UILayoutPriorityDefaultHigh;
    NSLayoutConstraint *prefHeight = [card.heightAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.heightAnchor];
    prefHeight.priority = UILayoutPriorityDefaultHigh;

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:backdrop.safeAreaLayoutGuide.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:backdrop.safeAreaLayoutGuide.centerYAnchor],
        [card.topAnchor constraintGreaterThanOrEqualToAnchor:backdrop.safeAreaLayoutGuide.topAnchor constant:12.0],
        [card.bottomAnchor constraintLessThanOrEqualToAnchor:backdrop.safeAreaLayoutGuide.bottomAnchor constant:-12.0],
        [card.leadingAnchor constraintGreaterThanOrEqualToAnchor:backdrop.safeAreaLayoutGuide.leadingAnchor constant:12.0],
        [card.trailingAnchor constraintLessThanOrEqualToAnchor:backdrop.safeAreaLayoutGuide.trailingAnchor constant:-12.0],
        [card.widthAnchor constraintLessThanOrEqualToAnchor:backdrop.safeAreaLayoutGuide.widthAnchor constant:-24.0],
        prefWidth,
        prefHeight,

        [scrollView.topAnchor constraintEqualToAnchor:card.contentView.topAnchor],
        [scrollView.bottomAnchor constraintEqualToAnchor:card.contentView.bottomAnchor],
        [scrollView.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor],
        [scrollView.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor],

        [stack.topAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.topAnchor constant:12.0],
        [stack.bottomAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.bottomAnchor constant:-12.0],
        [stack.leadingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.leadingAnchor constant:16.0],
        [stack.trailingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.trailingAnchor constant:-16.0],
        [stack.widthAnchor constraintEqualToAnchor:scrollView.frameLayoutGuide.widthAnchor constant:-32.0],
    ]];

    [view addSubview:backdrop];
    [backdrop layoutIfNeeded];
    [scrollView setContentOffset:CGPointZero animated:NO];
    _settingsBackdropView = backdrop;
    _settingsCardView = card;
    _menuButton.hidden = YES;
    [self notifyOverlayPresented:YES];
}

- (UILabel *)makeMonospacedReadoutLabel {
    UILabel *label = [[UILabel alloc] init];
    UIFont *monoBase = [UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightMedium];
    label.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:monoBase maximumPointSize:24.0];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = UIColor.labelColor;
    label.textAlignment = NSTextAlignmentRight;
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    return label;
}

- (UIView *)makeSliderRowWithTitle:(NSString *)title
                        valueLabel:(UILabel *)valueLabel
                            slider:(UISlider *)slider {
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = title;
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.textColor = UIColor.labelColor;
    titleLabel.numberOfLines = 0;

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, valueLabel]];
    header.axis = UILayoutConstraintAxisHorizontal;
    header.alignment = UIStackViewAlignmentFirstBaseline;
    header.spacing = 8.0;

    UIStackView *container = [[UIStackView alloc] initWithArrangedSubviews:@[header, slider]];
    container.axis = UILayoutConstraintAxisVertical;
    container.spacing = 2.0;
    return container;
}

- (UIButton *)makePanelButtonWithTitle:(NSString *)title filled:(BOOL)filled action:(SEL)action {
    UIButtonConfiguration *config = filled
        ? [UIButtonConfiguration filledButtonConfiguration]
        : [UIButtonConfiguration grayButtonConfiguration];
    config.title = title;
    if (!filled) {
        config.baseForegroundColor = UIColor.labelColor;
    }
    config.contentInsets = NSDirectionalEdgeInsetsMake(10.0, 12.0, 10.0, 12.0);
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 10.0;
    config.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey,id> *(NSDictionary<NSAttributedStringKey,id> *incoming) {
        NSMutableDictionary *attrs = [incoming mutableCopy];
        UIFontDescriptor *desc = [[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline] fontDescriptor];
        UIFontDescriptor *boldDesc = [desc fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold];
        attrs[NSFontAttributeName] = [UIFont fontWithDescriptor:(boldDesc ?: desc) size:0.0];
        return attrs;
    };
    UIButton *btn = [UIButton buttonWithConfiguration:config primaryAction:nil];
    btn.layer.cornerCurve = kCACornerCurveContinuous;
    btn.titleLabel.adjustsFontForContentSizeCategory = YES;
    btn.titleLabel.numberOfLines = 0;
    btn.titleLabel.textAlignment = NSTextAlignmentCenter;
    [btn.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == _settingsBackdropTapGesture && _settingsCardView != nil) {
        CGPoint pt = [touch locationInView:_settingsCardView];
        return ![_settingsCardView pointInside:pt withEvent:nil];
    }
    return YES;
}

- (void)settingsBackdropTapped:(UITapGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateEnded) {
        [self dismissSettingsCard];
    }
}

- (void)dismissSettingsCard {
    BOOL wasPresented = (_settingsBackdropView != nil);
    if (_contentSizeObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:_contentSizeObserver];
        _contentSizeObserver = nil;
    }
    [_settingsBackdropView removeFromSuperview];
    _settingsBackdropView = nil;
    _settingsBackdropTapGesture = nil;
    _settingsCardView = nil;
    _modeSegmentedControl = nil;
    _opacitySlider = nil;
    _opacityValueLabel = nil;
    _scaleSlider = nil;
    _scaleValueLabel = nil;
    _hapticsSwitch = nil;
    _settingsActionRow = nil;
    [self updateMenuButtonVisibility];
    if (wasPresented) {
        [self notifyOverlayPresented:NO];
    }
}

- (void)opacitySliderChanged:(UISlider *)sender {
    _userOpacity = sender.value;
    int percent = (int)lroundf(_userOpacity * 100.0f);
    _opacityValueLabel.text = [NSString stringWithFormat:@"%d%%", percent];
    _opacitySlider.accessibilityValue = [NSString stringWithFormat:@"%d percent", percent];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _containerLayer.opacity = _userOpacity;
    [CATransaction commit];
    _menuButton.alpha = _userOpacity;
    [self savePreferences];
}

- (void)scaleSliderChanged:(UISlider *)sender {
    _userScale = sender.value;
    int percent = (int)lroundf(_userScale * 100.0f);
    _scaleValueLabel.text = [NSString stringWithFormat:@"%d%%", percent];
    _scaleSlider.accessibilityValue = [NSString stringWithFormat:@"%d percent", percent];
    _layoutDirty = YES;
    [self updateLayout];
    [self savePreferences];
}

- (void)hapticsSwitchChanged:(UISwitch *)sender {
    _hapticsEnabled = sender.isOn;
    [self savePreferences];
}

- (void)resetSettingsTapped {
    _userOpacity = kDefaultOpacity;
    _userScale = kDefaultScale;
    _hapticsEnabled = YES;
    for (NSInteger i = 0; i < OSCGroupCount; i++) {
        _groupOffsets[i] = CGPointZero;
    }
    [self savePreferences];

    int opacityPercent = (int)lroundf(_userOpacity * 100.0f);
    _opacitySlider.value = _userOpacity;
    _opacityValueLabel.text = [NSString stringWithFormat:@"%d%%", opacityPercent];
    _opacitySlider.accessibilityValue = [NSString stringWithFormat:@"%d percent", opacityPercent];

    int scalePercent = (int)lroundf(_userScale * 100.0f);
    _scaleSlider.value = _userScale;
    _scaleValueLabel.text = [NSString stringWithFormat:@"%d%%", scalePercent];
    _scaleSlider.accessibilityValue = [NSString stringWithFormat:@"%d percent", scalePercent];

    _hapticsSwitch.on = _hapticsEnabled;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _containerLayer.opacity = _userOpacity;
    [CATransaction commit];
    _menuButton.alpha = _userOpacity;
    _layoutDirty = YES;
    [self updateLayout];
}

#pragma mark - Drag-to-Reposition Layout Editor

- (void)enterEditModeTapped {
    [self dismissSettingsCard];
    [self enterEditMode];
}

- (void)enterEditMode {
    UIView *view = _view;
    if (view == nil) {
        return;
    }
    [self dismissSettingsCard];
    if (_level == OnScreenControlsLevelOff) {
        [self toggleVisibility];
    }
    if (_editOverlayView != nil) {
        return;
    }
    [self resetAllInputs];

    UIView *overlay = [[UIView alloc] initWithFrame:view.bounds];
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.20];
    overlay.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    overlay.accessibilityViewIsModal = YES;
    overlay.layer.zPosition = 2000.0;

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleEditPan:)];
    [overlay addGestureRecognizer:pan];

    // Top instruction bar
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark];
    UIVisualEffectView *bar = [[UIVisualEffectView alloc] initWithEffect:blur];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    bar.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    bar.layer.cornerRadius = 12.0;
    bar.layer.cornerCurve = kCACornerCurveContinuous;
    bar.layer.masksToBounds = YES;
    bar.layer.borderWidth = 1.0;
    bar.layer.borderColor = [UIColor.labelColor colorWithAlphaComponent:0.20].CGColor;
    [overlay addSubview:bar];

    UILabel *hintLabel = [[UILabel alloc] init];
    hintLabel.text = @"Drag controls to move";
    hintLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    hintLabel.adjustsFontForContentSizeCategory = YES;
    hintLabel.textColor = UIColor.labelColor;
    hintLabel.numberOfLines = 0;
    [hintLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UIButton *resetBtn = [self makePanelButtonWithTitle:@"Reset" filled:NO action:@selector(resetEditLayoutTapped)];
    resetBtn.accessibilityLabel = @"Reset layout";
    [resetBtn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIButton *doneBtn = [self makePanelButtonWithTitle:@"Done" filled:YES action:@selector(exitEditMode)];
    doneBtn.accessibilityLabel = @"Done editing layout";
    [doneBtn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *barStack = [[UIStackView alloc] initWithArrangedSubviews:@[hintLabel, resetBtn, doneBtn]];
    barStack.translatesAutoresizingMaskIntoConstraints = NO;
    barStack.axis = UILayoutConstraintAxisHorizontal;
    barStack.alignment = UIStackViewAlignmentCenter;
    barStack.spacing = 10.0;
    [bar.contentView addSubview:barStack];

    [NSLayoutConstraint activateConstraints:@[
        [bar.centerXAnchor constraintEqualToAnchor:overlay.safeAreaLayoutGuide.centerXAnchor],
        [bar.topAnchor constraintEqualToAnchor:overlay.safeAreaLayoutGuide.topAnchor constant:12.0],
        [bar.leadingAnchor constraintGreaterThanOrEqualToAnchor:overlay.safeAreaLayoutGuide.leadingAnchor constant:12.0],
        [bar.trailingAnchor constraintLessThanOrEqualToAnchor:overlay.safeAreaLayoutGuide.trailingAnchor constant:-12.0],
        [barStack.topAnchor constraintEqualToAnchor:bar.contentView.topAnchor constant:8.0],
        [barStack.bottomAnchor constraintEqualToAnchor:bar.contentView.bottomAnchor constant:-8.0],
        [barStack.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor constant:14.0],
        [barStack.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor constant:-10.0],
    ]];

    [view addSubview:overlay];
    _editOverlayView = overlay;
    [self refreshEditOutlines];
    [self notifyOverlayPresented:YES];
}

- (void)refreshEditOutlines {
    if (_editOverlayView == nil) {
        return;
    }

    NSUInteger layerIndex = 0;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSInteger i = 0; i < OSCGroupCount; i++) {
        if (!_groupVisible[i]) {
            continue;
        }
        CGRect rect = CGRectInset(_groupFrames[i], -6.0, -6.0);
        CAShapeLayer *outline;
        if (layerIndex < _editOutlineLayers.count) {
            outline = _editOutlineLayers[layerIndex];
        } else {
            outline = [CAShapeLayer layer];
            outline.fillColor = [UIColor clearColor].CGColor;
            outline.lineDashPattern = @[@5, @4];
            [_editOverlayView.layer addSublayer:outline];
            [_editOutlineLayers addObject:outline];
        }
        layerIndex++;

        BOOL sizeChanged = !CGSizeEqualToSize(outline.bounds.size, rect.size);
        outline.frame = rect;
        if (sizeChanged || outline.path == NULL) {
            outline.path = [UIBezierPath bezierPathWithRoundedRect:outline.bounds cornerRadius:12.0].CGPath;
        }
        outline.strokeColor = (i == _draggingGroup)
            ? [UIColor systemYellowColor].CGColor
            : [UIColor.labelColor colorWithAlphaComponent:0.65].CGColor;
        outline.lineWidth = (i == _draggingGroup) ? 2.0 : 1.25;
    }

    while (_editOutlineLayers.count > layerIndex) {
        CAShapeLayer *extra = _editOutlineLayers.lastObject;
        [extra removeFromSuperlayer];
        [_editOutlineLayers removeLastObject];
    }
    [CATransaction commit];
}

- (void)handleEditPan:(UIPanGestureRecognizer *)pan {
    CGPoint pt = [pan locationInView:_editOverlayView];

    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            _draggingGroup = OSCGroupCount;
            CGFloat bestArea = CGFLOAT_MAX;
            for (NSInteger i = 0; i < OSCGroupCount; i++) {
                if (!_groupVisible[i]) {
                    continue;
                }
                CGRect hitRect = CGRectInset(_groupFrames[i], -12.0, -12.0);
                if (CGRectContainsPoint(hitRect, pt)) {
                    CGFloat area = hitRect.size.width * hitRect.size.height;
                    if (area < bestArea) {
                        bestArea = area;
                        _draggingGroup = (OSCGroupID)i;
                    }
                }
            }
            _dragLastPoint = pt;
            [self refreshEditOutlines];
            break;
        }
        case UIGestureRecognizerStateChanged: {
            if (_draggingGroup < OSCGroupCount && _safeAreaRect.size.width > 0 && _safeAreaRect.size.height > 0) {
                CGFloat dx = pt.x - _dragLastPoint.x;
                CGFloat dy = pt.y - _dragLastPoint.y;
                _dragLastPoint = pt;

                _groupOffsets[_draggingGroup].x += dx / _safeAreaRect.size.width;
                _groupOffsets[_draggingGroup].y += dy / _safeAreaRect.size.height;
                _layoutDirty = YES;
                [self updateLayout];
            }
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
            if (_draggingGroup < OSCGroupCount) {
                [self savePreferences];
            }
            _draggingGroup = OSCGroupCount;
            [self refreshEditOutlines];
            break;
        default:
            break;
    }
}

- (void)resetEditLayoutTapped {
    for (NSInteger i = 0; i < OSCGroupCount; i++) {
        _groupOffsets[i] = CGPointZero;
    }
    _userOpacity = kDefaultOpacity;
    _userScale = kDefaultScale;
    [self savePreferences];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _containerLayer.opacity = _userOpacity;
    [CATransaction commit];
    _menuButton.alpha = _userOpacity;
    _layoutDirty = YES;
    [self updateLayout];
}

- (void)exitEditMode {
    BOOL wasPresented = (_editOverlayView != nil);
    [_editOverlayView removeFromSuperview];
    _editOverlayView = nil;
    [_editOutlineLayers removeAllObjects];
    _draggingGroup = OSCGroupCount;
    if (wasPresented) {
        [self notifyOverlayPresented:NO];
    }
}

- (CGRect)safeStatsOverlayRect {
    if (_level == OnScreenControlsLevelOff || _view == nil) {
        return CGRectZero;
    }

    CGRect base = !CGRectIsEmpty(_clampedArea) ? _clampedArea : _view.bounds;
    CGFloat top = CGRectGetMinY(base);
    CGFloat left = CGRectGetMinX(base);
    CGFloat right = CGRectGetMaxX(base);
    CGFloat bottom = CGRectGetMaxY(base);

    if (_groupVisible[OSCGroupCenterBar]) {
        top = MAX(top, CGRectGetMaxY(_groupFrames[OSCGroupCenterBar]) + 8.0);
    }
    if (_menuButton != nil && _menuButton.superview == _view) {
        top = MAX(top, CGRectGetMaxY(_menuButton.frame) + 8.0);
    }

    if (_groupVisible[OSCGroupL1] && CGRectGetMaxY(_groupFrames[OSCGroupL1]) > top) {
        left = MAX(left, CGRectGetMaxX(_groupFrames[OSCGroupL1]) + 8.0);
    }
    if (_groupVisible[OSCGroupL2] && CGRectGetMaxY(_groupFrames[OSCGroupL2]) > top) {
        left = MAX(left, CGRectGetMaxX(_groupFrames[OSCGroupL2]) + 8.0);
    }

    if (_groupVisible[OSCGroupR1] && CGRectGetMaxY(_groupFrames[OSCGroupR1]) > top) {
        right = MIN(right, CGRectGetMinX(_groupFrames[OSCGroupR1]) - 8.0);
    }
    if (_groupVisible[OSCGroupR2] && CGRectGetMaxY(_groupFrames[OSCGroupR2]) > top) {
        right = MIN(right, CGRectGetMinX(_groupFrames[OSCGroupR2]) - 8.0);
    }

    CGFloat minBottomControlY = bottom;
    OSCGroupID bottomGroups[] = {OSCGroupLeftStick, OSCGroupRightStick, OSCGroupDPad, OSCGroupABXY};
    for (size_t i = 0; i < sizeof(bottomGroups) / sizeof(bottomGroups[0]); i++) {
        OSCGroupID g = bottomGroups[i];
        if (_groupVisible[g]) {
            minBottomControlY = MIN(minBottomControlY, CGRectGetMinY(_groupFrames[g]));
        }
    }
    if (minBottomControlY - 8.0 - top >= 60.0) {
        bottom = MIN(bottom, minBottomControlY - 8.0);
    }

    if (right <= left || bottom <= top) {
        return CGRectZero;
    }
    return CGRectMake(left, top, right - left, bottom - top);
}

#endif

@end
