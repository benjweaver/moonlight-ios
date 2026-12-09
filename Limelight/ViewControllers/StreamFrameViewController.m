//
//  StreamFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/18/14.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//

#import <objc/runtime.h>
#import "StreamFrameViewController.h"
#import "MainFrameViewController.h"
#import "VideoDecoderRenderer.h"
#import "StreamManager.h"
#import "ControllerSupport.h"
#import "DataManager.h"
#import "HttpManager.h"
#import "HttpResponse.h"
#import "Connection.h"

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <Limelight.h>

#if TARGET_OS_TV
#import <AVFoundation/AVDisplayCriteria.h>
#import <AVKit/AVDisplayManager.h>
#import <AVKit/UIWindow.h>
#endif

@interface AVDisplayCriteria()
@property(readonly) int videoDynamicRange;
@property(readonly, nonatomic) float refreshRate;
- (id)initWithRefreshRate:(float)arg1 videoDynamicRange:(int)arg2;
@end

// Controller support keeps its delegate strongly, and the stream screen keeps controller support,
// so it gets this in the screen's place
@interface MLWeakControllerDelegate : NSObject <ControllerSupportDelegate>
@property (nonatomic, weak) id<ControllerSupportDelegate> target;
@end

@implementation MLWeakControllerDelegate
- (void)gamepadPresenceChanged {
    [self.target gamepadPresenceChanged];
}
- (void)mousePresenceChanged {
    [self.target mousePresenceChanged];
}
- (void)streamExitRequested {
    [self.target streamExitRequested];
}
@end

#if DEBUG && !TARGET_OS_TV
// The preview's stand-in for the renderer's video layer: a bright, busy picture filling it, to
// check the overlays stay readable over any picture
@interface MLPreviewVideoLayer : AVSampleBufferDisplayLayer
@end

@implementation MLPreviewVideoLayer {
    CAGradientLayer* _picture;
}

- (instancetype)init {
    self = [super init];
    _picture = [CAGradientLayer layer];
    _picture.colors = @[(id)UIColor.whiteColor.CGColor, (id)UIColor.systemYellowColor.CGColor,
                        (id)UIColor.systemTealColor.CGColor, (id)UIColor.whiteColor.CGColor];
    _picture.startPoint = CGPointMake(0, 0);
    _picture.endPoint = CGPointMake(1, 1);
    [self addSublayer:_picture];
    return self;
}

- (void)layoutSublayers {
    [super layoutSublayers];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _picture.frame = self.bounds;
    [CATransaction commit];
}
@end

@interface StreamFrameViewController ()
// Set by the debug-only preview (-MLStreamPreview <state>): shows the screen in that state
// without connecting to a computer
@property (nonatomic, copy) NSString* previewState;
@end
#endif

@implementation StreamFrameViewController {
    ControllerSupport *_controllerSupport;
    StreamManager *_streamMan;
    TemporarySettings *_settings;
    NSTimer *_inactivityTimer;
    NSTimer *_statsUpdateTimer;
    UITapGestureRecognizer *_menuTapGestureRecognizer;
    UITapGestureRecognizer *_menuDoubleTapGestureRecognizer;
    UITapGestureRecognizer *_playPauseTapGestureRecognizer;
#if TARGET_OS_TV
    UITextView *_overlayView;
    UILabel *_stageLabel;
    UILabel *_tipLabel;
    UIActivityIndicatorView *_spinner;
#else
    StreamStatusController *_statusCard;  // Starting, and what went wrong; nil once the picture shows
    StreamStatsPanel *_statsPanel;        // Statistics, or a slow-connection warning
    StreamHintView *_hintView;
    StreamResizeOverlay *_resizeOverlay;  // While reconnecting at a new size
    BOOL _shownHints;
    BOOL _tornDown;
    BOOL _pictureShown;      // The first frame has arrived
    BOOL _reconnecting;      // Reconnecting at a new size (Automatic resolution)
    BOOL _resizePending;     // The size changed again while that couldn't be acted on
    BOOL _displayMovePending;  // A display was connected or disconnected; the picture has to move
    ExternalDisplayNotice *_externalNotice;  // Shown here while the picture is on a connected display
    NSUInteger _resizeGeneration;  // Cancels a pending size check
    CGRect _pictureArea;     // Where the stream view goes: the screen less pictureInsets
    BOOL _watchingDeviceOrientation;
    BOOL _oscOverlayPresented;
    NSString *_lastOverlayText;
#endif
    BOOL _leaving;           // On the way back to the browsing screens
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
    NSArray<UIButton*> *_hostKeys;   // Most important first
    dispatch_queue_t _shortcutQueue;
    UIImpactFeedbackGenerator *_hostKeyFeedback;
    UIButton *_touchModeKey;
    UIButton *_gameControlsKey;
    UIButton *_rotationLockKey; // Keeps the stream on its side however the device is held
    UIButton *_keyboardHostKey;
    UIButton *_pasteHostKey;
    BOOL _lastTouchModeKeyHidden;
    BOOL _lastGameControlsKeyHidden;
    StreamZoomBadge *_zoomBadge;
    BOOL _zoomPanOverride;
    BOOL _suppressZoomOverrideReset;
    BOOL _lastZoomedForMenus;
    CGFloat _keyboardOverlap;
    CGFloat _rawKeyboardOverlap;
    CGRect _lastKeyboardEndFrameScreen;
    BOOL _hasLastKeyboardFrame;
    BOOL _suspendedForBackground;
    NSDate *_backgroundEnteredAt;
    UIBackgroundTaskIdentifier _backgroundTaskId;
    BOOL _quittingApp;
    BOOL _inSizeTransition;
    BOOL _pendingRotationReconnect;
    BOOL _hostKeyLayoutDirty;
    CGRect _lastHostKeyBounds;
    UIEdgeInsets _lastHostKeySafeArea;
    UIInterfaceOrientation _lastHostKeyOrientation;
    CGRect _lastHostKeyPictureArea;
    CGRect _lastHostKeyPictureRect;
    BOOL _lastHostKeysShown;
    NSString *_lastHostKeyPlacement;
#endif
}

- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    if (self) {
#if !TARGET_OS_TV
        _backgroundTaskId = UIBackgroundTaskInvalid;
#endif
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
#if !TARGET_OS_TV
        _backgroundTaskId = UIBackgroundTaskInvalid;
#endif
    }
    return self;
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
    // Again here: on Retry, the screen this one replaced allows sleep as it goes, which can come
    // after this screen loaded
    if (!_leaving) {
        [UIApplication sharedApplication].idleTimerDisabled = YES;
    }
}

#if !TARGET_OS_TV
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (_leaving && _watchingDeviceOrientation) {
        [self handBackOrientation];
        [UIDevice.currentDevice endGeneratingDeviceOrientationNotifications];
        _watchingDeviceOrientation = NO;
    }
}

// The stream turned the screen on its side; once it's gone, the screen it returns to goes back
// to the way the device is held. The system only turns the screen when the device turns, so a
// phone held upright would otherwise stay on its side.
- (void)handBackOrientation {
    UIWindowScene* scene = self.view.window.windowScene ?: (UIWindowScene*)UIApplication.sharedApplication.connectedScenes.anyObject;
    UIDeviceOrientation device = UIDevice.currentDevice.orientation;
    if (![scene isKindOfClass:[UIWindowScene class]] || !UIDeviceOrientationIsPortrait(device) ||
        !UIInterfaceOrientationIsLandscape(scene.interfaceOrientation)) {
        return;
    }
    UIInterfaceOrientationMask held = device == UIDeviceOrientationPortraitUpsideDown
        ? UIInterfaceOrientationMaskPortraitUpsideDown : UIInterfaceOrientationMaskPortrait;
    // The orientations the system has on record are still the stream's until it asks again
    [scene.keyWindow.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
    dispatch_async(dispatch_get_main_queue(), ^{
        [scene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:held]
                                       errorHandler:^(NSError* error) {
            // The screen it returned to doesn't allow it; it stays as it is
            Log(LOG_I, @"Leaving the screen as it is after the stream: %@", error.localizedDescription);
        }];
    });
}
#endif

#if TARGET_OS_TV
- (void)controllerPauseButtonPressed:(id)sender { }
- (void)controllerPauseButtonDoublePressed:(id)sender {
    Log(LOG_I, @"Menu double-pressed -- backing out of stream");
    [self returnToMainFrame];
}
- (void)controllerPlayPauseButtonPressed:(id)sender {
    Log(LOG_I, @"Play/Pause button pressed -- backing out of stream");
    [self returnToMainFrame];
}
#endif


- (void)viewDidLoad
{
    [super viewDidLoad];
    
    [self.navigationController setNavigationBarHidden:YES animated:YES];
    
    [UIApplication sharedApplication].idleTimerDisabled = YES;
#if !TARGET_OS_TV
    _backgroundTaskId = UIBackgroundTaskInvalid;
    // To know how the device is held when the stream ends (handBackOrientation)
    [UIDevice.currentDevice beginGeneratingDeviceOrientationNotifications];
    _watchingDeviceOrientation = YES;
#endif
    
    _settings = [[[DataManager alloc] init] getSettings];
    
#if DEBUG && !TARGET_OS_TV
    if (self.previewState != nil) {
        // The preview starts in Touchscreen mode unless asked for Touchpad, without saving either
        _settings.absoluteTouchMode = ![[[NSUserDefaults standardUserDefaults] stringForKey:@"MLStreamPreviewTouch"] isEqualToString:@"touchpad"];
    }
#endif
    
#if TARGET_OS_TV
    _stageLabel = [[UILabel alloc] init];
    [_stageLabel setUserInteractionEnabled:NO];
    [_stageLabel setText:[NSString stringWithFormat:@"Starting %@...", self.streamConfig.appName]];
    [_stageLabel sizeToFit];
    _stageLabel.textAlignment = NSTextAlignmentCenter;
    _stageLabel.textColor = [UIColor whiteColor];
    _stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2);
    
    _spinner = [[UIActivityIndicatorView alloc] init];
    [_spinner setUserInteractionEnabled:NO];
    [_spinner setActivityIndicatorViewStyle:UIActivityIndicatorViewStyleLarge];
    _spinner.color = [UIColor whiteColor];
    [_spinner sizeToFit];
    [_spinner startAnimating];
    _spinner.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height / 2 - _stageLabel.frame.size.height - _spinner.frame.size.height);
#else
    // The picture sits on black, and the starting card on a dark background
    self.view.backgroundColor = [UIColor blackColor];
    self.view.multipleTouchEnabled = YES;
#endif
    
    MLWeakControllerDelegate* controllerDelegate = [[MLWeakControllerDelegate alloc] init];
    controllerDelegate.target = self;
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:controllerDelegate];
    _inactivityTimer = nil;
    
    // Sized for real on every layout pass (layoutStreamScreen): this view can still have the
    // size of the screen it was opened from, which may be upright while the stream is on its side
    _streamView = [[StreamView alloc] initWithFrame:self.view.bounds];
    [_streamView setupStreamView:_controllerSupport interactionDelegate:self config:self.streamConfig];
    
#if TARGET_OS_TV
    if (!_menuTapGestureRecognizer || !_menuDoubleTapGestureRecognizer || !_playPauseTapGestureRecognizer) {
        _menuTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonPressed:)];
        _menuTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];

        _playPauseTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPlayPauseButtonPressed:)];
        _playPauseTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypePlayPause)];
        
        _menuDoubleTapGestureRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(controllerPauseButtonDoublePressed:)];
        _menuDoubleTapGestureRecognizer.numberOfTapsRequired = 2;
        [_menuTapGestureRecognizer requireGestureRecognizerToFail:_menuDoubleTapGestureRecognizer];
        _menuDoubleTapGestureRecognizer.allowedPressTypes = @[@(UIPressTypeMenu)];
    }
    
    [self.view addGestureRecognizer:_menuTapGestureRecognizer];
    [self.view addGestureRecognizer:_menuDoubleTapGestureRecognizer];
    [self.view addGestureRecognizer:_playPauseTapGestureRecognizer];

#else
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped:)];
    _exitSwipeRecognizer.edges = UIRectEdgeLeft;
    _exitSwipeRecognizer.delaysTouchesBegan = NO;
    _exitSwipeRecognizer.delaysTouchesEnded = NO;
    
    [self.view addGestureRecognizer:_exitSwipeRecognizer];
#endif
    
#if TARGET_OS_TV
    _tipLabel = [[UILabel alloc] init];
    [_tipLabel setUserInteractionEnabled:NO];
    
    [_tipLabel setText:@"Tip: Tap the Play/Pause button on the Apple TV Remote to disconnect from your PC"];
    
    [_tipLabel sizeToFit];
    _tipLabel.textColor = [UIColor whiteColor];
    _tipLabel.textAlignment = NSTextAlignmentCenter;
    _tipLabel.center = CGPointMake(self.view.frame.size.width / 2, self.view.frame.size.height * 0.9);
#endif
    
#if DEBUG && !TARGET_OS_TV
    if (self.previewState == nil)
#endif
    {
#if !TARGET_OS_TV
        [self useExternalDisplayIfConnected];
        if ([ExternalDisplay isConnected] && (_streamConfig.automaticResolution || _streamConfig.automaticFrameRate)) {
            // Automatic was worked out for this device's screen; the picture is going to the display
            CGSize size = [self automaticPixelSize];
            _streamConfig.width = (int)size.width;
            _streamConfig.height = (int)size.height;
            _streamConfig.frameRate = [self automaticFrameRate];
            _streamConfig.bitRate = [self bitrateForWidth:_streamConfig.width height:_streamConfig.height frameRate:_streamConfig.frameRate];
            [_streamView updateStreamAspectRatio];
        }
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(externalDisplayChanged:)
                                                     name:ExternalDisplay.didChangeNotification
                                                   object:nil];
#endif
        _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                                renderView:_streamView
                                       connectionCallbacks:self];
        NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
        [opQueue addOperation:_streamMan];
    }
    
#if !TARGET_OS_TV
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(deviceOrientationChanged:)
                                                 name:UIDeviceOrientationDidChangeNotification
                                               object:nil];
#endif
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(applicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidBecomeActive:)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(applicationDidEnterBackground:)
                                                 name: UIApplicationDidEnterBackgroundNotification
                                               object: nil];

#if !TARGET_OS_TV
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(keyboardWillChangeFrame:)
                                                 name:UIKeyboardWillChangeFrameNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(keyboardWillHide:)
                                                 name:UIKeyboardWillHideNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(rebuildHostKeys)
                                                 name:HostOverridesStore.hostKeysChangedNotification
                                               object:nil];

    _scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    // Two fingers scroll the host (see AbsoluteTouchHandler), so panning the zoomed view takes three
    // (or two while zoomed via _zoomPanOverride)
    [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:_zoomPanOverride ? 2 : 3];
    // The stream screen keeps the picture clear of the safe area itself. Left to adjust, the
    // scroll view would add the insets it had when it was made (upright, before the screen
    // turned) to its content and push the picture off its area.
    _scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [_scrollView setShowsHorizontalScrollIndicator:NO];
    [_scrollView setShowsVerticalScrollIndicator:NO];
    [_scrollView setDelegate:self];
    [_scrollView setMinimumZoomScale:1.0f];
    [_scrollView setMaximumZoomScale:10.0f];
    _scrollView.bouncesZoom = NO;
    _scrollView.clipsToBounds = YES;
    
    [_scrollView addSubview:_streamView];
    [self.view addSubview:_scrollView];
    [self updateScrollGestures];
#else
    // Add StreamView directly on tvOS
    [self.view addSubview:_streamView];
#endif
    
#if TARGET_OS_TV
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
#else
    // Above the picture, below the host keys and the card
    _statsPanel = [[StreamStatsPanel alloc] initWithFrame:CGRectZero];
    [self.view addSubview:_statsPanel];
    _zoomBadge = [[StreamZoomBadge alloc] initWithFrame:CGRectZero];
    __weak StreamFrameViewController* weakSelf = self;
    _zoomBadge.onReset = ^{
        [weakSelf resetZoom];
    };
    [self.view addSubview:_zoomBadge];
    _hintView = [[StreamHintView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:_hintView];
    [self showStatusCard];
#endif
    
#if DEBUG && !TARGET_OS_TV
    if (self.previewState != nil) {
        // Once the screen is up, as a real stream's callbacks would be
        dispatch_async(dispatch_get_main_queue(), ^{
            [self applyPreviewState];
        });
    }
#endif
}

#if !TARGET_OS_TV
// Windows key codes, which the host maps to its own keys (Command and Option on a Mac)
#define VK_TAB 0x09
#define VK_ESCAPE 0x1B
#define VK_SPACE 0x20
#define VK_UP 0x26
#define VK_DOWN 0x28
#define VK_5 0x35
#define VK_A 0x41
#define VK_C 0x43
#define VK_D 0x44
#define VK_E 0x45
#define VK_S 0x53
#define VK_V 0x56
#define VK_W 0x57
#define VK_Y 0x59
#define VK_Z 0x5A
#define VK_LWIN 0x5B
#define VK_F3 0x72
#define VK_F8 0x77
#define VK_F11 0x7A
#define VK_LSHIFT 0xA0
#define VK_LCONTROL 0xA2
#define VK_LMENU 0xA4

#define HOST_KEY_SIZE 44.0
#define HOST_KEY_GAP 5.0   // Eight keys fit one bar of a phone on its side with corner clearance: 8 x 44 + 7 x 5 = 387 of 388 points
#define HOST_KEY_PITCH (HOST_KEY_SIZE + HOST_KEY_GAP)
#define HOST_KEY_MARGIN 8.0  // From the screen's edge to a row of keys
// Half the length of what cuts into a phone's side when it's held on its side, with a margin.
// Phones with the Dynamic Island (126 points long) have landscape side insets of 59 or more;
// those with a notch (about 210 long) have 44 to 50.
#define HOST_KEY_ISLAND_REACH 70.0
#define HOST_KEY_NOTCH_REACH 112.0
#define HOST_KEY_ISLAND_INSET 55.0
// A phone on its side keeps this much clear at the bottom for the Home indicator; used to work
// out that layout while the phone is upright
#define HOST_KEY_SIDEWAYS_HOME_INSET 21.0

// Where the host keys go (AutoStreamSize.hostKeysPlacement)
#define HOST_KEYS_IN_BARS @"bars"      // In the black bars the picture leaves, if any
#define HOST_KEYS_BOTTOM @"bottom"     // In a bar kept free along the bottom
#define HOST_KEYS_SIDE @"side"         // In a bar kept free down the trailing side

// Which group a key belongs to: system keys go under the left thumb, editing keys the right
#define HOST_KEY_GROUP_APP 0
#define HOST_KEY_GROUP_SYSTEM 1
#define HOST_KEY_GROUP_EDIT 2
#define HOST_KEY_GROUP_GAP 22.0  // Between groups of keys in a row or column
#define HOST_KEY_LEFT 0
#define HOST_KEY_RIGHT 1

// The Touch Mode key shows the mode it's in
#define TOUCHSCREEN_SYMBOL @"hand.point.up.left"
#define TOUCHPAD_SYMBOL @"rectangle.and.hand.point.up.left"

// How long the picture's area has to keep its size before a stream at Automatic resolution
// reconnects at the new size
#define RESIZE_SETTLE_TIME 0.35
#define ROTATION_SETTLE_TIME 0.05

static const char HostKeyCodeKey = 0;
static const char HostKeyModifiersKey = 0;
static const char HostKeySideKey = 0;
static const char HostKeyGroupKey = 0;

// How many keys fit in a line this long
static NSInteger HostKeysFitting(CGFloat length) {
    return length < HOST_KEY_SIZE ? 0 : (NSInteger)floor((length + HOST_KEY_GAP) / HOST_KEY_PITCH);
}

- (BOOL)isMacHost {
    return _streamConfig.hostPlatform != nil && [_streamConfig.hostPlatform caseInsensitiveCompare:@"macos"] == NSOrderedSame;
}

- (BOOL)hostHasKeys {
    return [AutoStreamSize hostHasKeysWithHostPlatform:_streamConfig.hostPlatform];
}

// The host has keys and they aren't hidden
- (BOOL)hostKeysShown {
    return [AutoStreamSize showsHostKeysWithHostPlatform:_streamConfig.hostPlatform
                                                hostUUID:_streamConfig.hostUUID];
}

// How far the picture stays in from each edge: clear of the Dynamic Island, and of a bar kept
// for the keys. The Automatic stream size comes from the same insets, so the two agree.
- (UIEdgeInsets)pictureInsets {
    return [AutoStreamSize pictureInsetsWithViewSize:self.view.bounds.size
                                            safeArea:self.view.safeAreaInsets
                                        hostPlatform:_streamConfig.hostPlatform
                                            hostUUID:_streamConfig.hostUUID];
}

// Where the picture itself is, inside its area, without any zoom
- (CGRect)pictureRect {
    CGSize video = [_streamView getVideoAreaSize];
    return CGRectMake(CGRectGetMidX(_pictureArea) - video.width / 2, CGRectGetMidY(_pictureArea) - video.height / 2,
                      video.width, video.height);
}

// Reference rect for placing host keys in the black bars. While an Automatic-resolution stream is
// rotating or reconnecting, its aspect ratio still reflects the previous orientation until the new
// stream connects, so use _pictureArea directly rather than floating keys over the middle of the screen.
- (CGRect)hostKeyReferencePictureRect {
    if (_streamConfig.automaticResolution && (_inSizeTransition || _pendingRotationReconnect || _reconnecting)) {
        return _pictureArea;
    }
    return [self pictureRect];
}

// Lays out everything on the screen for its current size and safe area. It runs on every layout
// pass: when the screen turns, an iPad window is resized, the safe area changes, or a key bar is
// kept or given back, before the stream starts and while it runs.
- (void)layoutStreamScreen {
    CGRect bounds = self.view.bounds;
    CGRect area = UIEdgeInsetsInsetRect(bounds, [self pictureInsets]);
    if (area.size.width < 1 || area.size.height < 1) {
        area = bounds;
    }
    if (!CGRectEqualToRect(area, _pictureArea)) {
        BOOL resized = !CGRectIsEmpty(_pictureArea) && !CGSizeEqualToSize(area.size, _pictureArea.size);
        _pictureArea = area;
        if (_scrollView != nil) {
            // A zoom can't carry over to a different size
            if (_scrollView.zoomScale != 1.0) {
                _zoomPanOverride = NO;
                _suppressZoomOverrideReset = NO;
                [_scrollView setZoomScale:1.0 animated:NO];
                [_zoomBadge updateWithScale:1.0];
                [self updateScrollGestures];
            }
            if (!CGAffineTransformIsIdentity(_scrollView.transform)) {
                _scrollView.transform = CGAffineTransformIdentity;
            }
            _keyboardOverlap = 0.0;
            _rawKeyboardOverlap = 0.0;
            _scrollView.contentInset = UIEdgeInsetsZero;
            _scrollView.frame = area;
            _streamView.frame = CGRectMake(0, 0, area.size.width, area.size.height);
            _scrollView.contentSize = area.size;
            _scrollView.contentOffset = CGPointZero;
            if (!_inSizeTransition && _hasLastKeyboardFrame) {
                [self applyKeyboardOverlap:[self keyboardOverlapForScreenFrame:_lastKeyboardEndFrameScreen]
                                  duration:0.0
                                   options:0];
            }
            else {
                [self updateScrollGestures];
            }
        }
        else {
            _streamView.frame = area;
        }
        if (resized) {
            [self pictureAreaResized];
        }
    }
    // The stream view also does this when its bounds change; this covers a layer added since
    [_streamView layoutVideoLayers];
    [self layoutHostKeys];
    [self layoutOverlays];
}

- (NSString*)oscLevelDisplayName:(OnScreenControlsLevel)level {
    switch (level) {
        case OnScreenControlsLevelOff:
            return @"Off";
        case OnScreenControlsLevelAuto:
            return @"Automatic";
        case OnScreenControlsLevelSimple:
            return @"Simple";
        case OnScreenControlsLevelFull:
        default:
            return @"Full";
    }
}

- (NSString*)hostKeysPlacementTitle:(NSString*)placement {
    if ([placement isEqualToString:HOST_KEYS_BOTTOM]) {
        return @"Bar Along the Bottom";
    }
    if ([placement isEqualToString:HOST_KEYS_SIDE]) {
        return @"Bar Down the Side";
    }
    return @"In the Black Bars";
}

- (void)updateHostOverrideIfPresentForKey:(NSString*)key value:(id)value {
    NSString* hostUUID = _streamConfig.hostUUID;
    if (hostUUID.length == 0 || key.length == 0 || value == nil) {
        return;
    }
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary* all = [defaults dictionaryForKey:StreamPreferenceKeys.hostProfileOverrides];
    NSDictionary* hostDict = [all[hostUUID] isKindOfClass:[NSDictionary class]] ? all[hostUUID] : nil;
    if (hostDict == nil || hostDict[key] == nil) {
        return;
    }
    NSMutableDictionary* mutableAll = [all mutableCopy];
    NSMutableDictionary* mutableHost = [hostDict mutableCopy];
    mutableHost[key] = value;
    mutableAll[hostUUID] = mutableHost;
    [defaults setObject:mutableAll forKey:StreamPreferenceKeys.hostProfileOverrides];
}

- (UIMenu*)hostKeysPlacementActionsMenu {
    NSString* current = [AutoStreamSize hostKeysPlacementWithHostUUID:_streamConfig.hostUUID];
    __weak StreamFrameViewController* weakSelf = self;
    NSMutableArray<UIAction*>* choices = [NSMutableArray array];
    NSArray<NSArray<NSString*>*>* options = @[
        @[HOST_KEYS_IN_BARS, @"In the Black Bars", @"rectangle.center.inset.filled"],
        @[HOST_KEYS_BOTTOM, @"Bar Along the Bottom", @"rectangle.bottomthird.inset.filled"],
        @[HOST_KEYS_SIDE, @"Bar Down the Side", @"rectangle.righthalf.inset.filled"],
    ];
    for (NSArray<NSString*>* option in options) {
        BOOL selected = [option[0] isEqualToString:current];
        UIAction* action = [UIAction actionWithTitle:option[1] image:[UIImage systemImageNamed:option[2]] identifier:nil
                                             handler:^(UIAction* chosen) {
            [[NSUserDefaults standardUserDefaults] setObject:option[0] forKey:StreamPreferenceKeys.hostKeysPlacement];
            [weakSelf updateHostOverrideIfPresentForKey:@"hostKeysPlacement" value:option[0]];
            [weakSelf hostKeysPlacementChanged];
        }];
        action.state = selected ? UIMenuElementStateOn : UIMenuElementStateOff;
        [choices addObject:action];
    }
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil
                          options:UIMenuOptionsDisplayInline children:choices];
}

- (UIMenu*)hideHostKeysInlineMenu {
    __weak StreamFrameViewController* weakSelf = self;
    // For games: every key goes, and a four-finger tap brings them back
    UIAction* hide = [UIAction actionWithTitle:@"Hide Host Keys" image:[UIImage systemImageNamed:@"eye.slash"]
                                    identifier:nil handler:^(UIAction* chosen) {
        [weakSelf setHostKeysHidden:YES];
    }];
    hide.subtitle = @"Tap with four fingers to show them";
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil
                          options:UIMenuOptionsDisplayInline children:@[hide]];
}

- (UIMenu*)hostKeysPlacementSubmenu {
    UIMenu* hostKeysSubmenu = [UIMenu menuWithTitle:@"Host Keys"
                                              image:[UIImage systemImageNamed:@"keyboard"]
                                         identifier:nil
                                            options:0
                                           children:@[[self hostKeysPlacementActionsMenu], [self hideHostKeysInlineMenu]]];
    hostKeysSubmenu.subtitle = [self hostKeysPlacementTitle:[AutoStreamSize hostKeysPlacementWithHostUUID:_streamConfig.hostUUID]];
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil
                          options:UIMenuOptionsDisplayInline children:@[hostKeysSubmenu]];
}

- (UIMenu*)gameControlsLevelsMenu {
    __weak StreamFrameViewController* weakSelf = self;
    OnScreenControlsLevel configuredLevel = [_streamView getConfiguredOscLevel];
    NSArray<NSNumber*>* oscLevels = @[
        @(OnScreenControlsLevelOff),
        @(OnScreenControlsLevelAuto),
        @(OnScreenControlsLevelSimple),
        @(OnScreenControlsLevelFull),
    ];
    NSMutableArray<UIAction*>* oscLevelActions = [NSMutableArray arrayWithCapacity:oscLevels.count];
    for (NSNumber* levelNumber in oscLevels) {
        OnScreenControlsLevel level = (OnScreenControlsLevel)levelNumber.integerValue;
        UIAction* action = [UIAction actionWithTitle:[self oscLevelDisplayName:level]
                                               image:nil
                                          identifier:nil
                                             handler:^(UIAction* chosen) {
            [weakSelf setOnScreenControlsLevel:level];
        }];
        action.state = (level == configuredLevel) ? UIMenuElementStateOn : UIMenuElementStateOff;
        [oscLevelActions addObject:action];
    }
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil
                          options:UIMenuOptionsDisplayInline children:oscLevelActions];
}

- (UIMenu*)gameControlsActionsMenu {
    __weak StreamFrameViewController* weakSelf = self;
    UIAction* customizeOsc = [UIAction actionWithTitle:@"Customize…"
                                                 image:[UIImage systemImageNamed:@"slider.horizontal.3"]
                                            identifier:nil
                                               handler:^(UIAction* chosen) {
        [weakSelf showOnScreenControlsCustomizer];
    }];
    UIAction* editOscLayout = [UIAction actionWithTitle:@"Edit Layout"
                                                  image:[UIImage systemImageNamed:@"arrow.up.and.down.and.arrow.left.and.right"]
                                             identifier:nil
                                                handler:^(UIAction* chosen) {
        [weakSelf enterOnScreenControlsEditMode];
    }];
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil
                          options:UIMenuOptionsDisplayInline children:@[customizeOsc, editOscLayout]];
}

- (UIMenu*)touchModeActionsMenu {
    __weak StreamFrameViewController* weakSelf = self;
    BOOL absolute = [_streamView isAbsoluteTouchMode];
    UIAction* touchscreen = [UIAction actionWithTitle:@"Touchscreen" image:[UIImage systemImageNamed:TOUCHSCREEN_SYMBOL]
                                           identifier:nil handler:^(UIAction* chosen) {
        [weakSelf setAbsoluteTouchMode:YES];
    }];
    touchscreen.state = absolute ? UIMenuElementStateOn : UIMenuElementStateOff;
    UIAction* touchpad = [UIAction actionWithTitle:@"Touchpad" image:[UIImage systemImageNamed:TOUCHPAD_SYMBOL]
                                        identifier:nil handler:^(UIAction* chosen) {
        [weakSelf setAbsoluteTouchMode:NO];
    }];
    touchpad.state = absolute ? UIMenuElementStateOff : UIMenuElementStateOn;
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil
                          options:UIMenuOptionsDisplayInline children:@[touchscreen, touchpad]];
}

- (UIAction*)zoomMenuAction {
    __weak StreamFrameViewController* weakSelf = self;
    BOOL isZoomed = _scrollView != nil && _scrollView.zoomScale > 1.02;
    if (isZoomed) {
        return [UIAction actionWithTitle:@"Reset Zoom"
                                   image:[UIImage systemImageNamed:@"minus.magnifyingglass"]
                              identifier:nil
                                 handler:^(UIAction* chosen) {
            [weakSelf resetZoom];
        }];
    }
    return [UIAction actionWithTitle:@"Zoom 2×"
                               image:[UIImage systemImageNamed:@"plus.magnifyingglass"]
                          identifier:nil
                             handler:^(UIAction* chosen) {
        StreamFrameViewController* strongSelf = weakSelf;
        if (strongSelf == nil) {
            return;
        }
        CGPoint centerPoint = CGPointMake(CGRectGetMidX(strongSelf->_pictureArea), CGRectGetMidY(strongSelf->_pictureArea));
        if ([strongSelf->_streamView hasLastDirectTouchPoint]) {
            centerPoint = [strongSelf.view convertPoint:[strongSelf->_streamView lastDirectTouchPoint] fromView:strongSelf->_streamView];
        }
        [strongSelf zoomToScale:2.0 centeredAtViewPoint:centerPoint];
    }];
}

- (UIMenu*)sessionSubmenu {
    __weak StreamFrameViewController* weakSelf = self;
    BOOL isMac = [self isMacHost];

    UIAction* pasteAction = [UIAction actionWithTitle:@"Paste from Device"
                                                image:[UIImage systemImageNamed:@"doc.on.clipboard"]
                                           identifier:nil
                                              handler:^(UIAction* chosen) {
        [weakSelf pasteFromDeviceClipboardPressed];
    }];

    NSArray<HostKeySpec*>* macroSpecs = [HostKeyCatalog macroKeysForMac:isMac];
    NSMutableArray<UIAction*>* macroActions = [NSMutableArray arrayWithCapacity:macroSpecs.count];
    for (HostKeySpec* spec in macroSpecs) {
        UIAction* macro = [UIAction actionWithTitle:spec.label
                                              image:[UIImage systemImageNamed:spec.symbol]
                                         identifier:nil
                                            handler:^(UIAction* chosen) {
            [weakSelf sendHostShortcut:spec.vkCode modifiers:spec.modifiers];
        }];
        if (spec.shortcutSummary.length > 0) {
            macro.subtitle = spec.shortcutSummary;
        }
        [macroActions addObject:macro];
    }
    UIMenu* macrosMenu = [UIMenu menuWithTitle:@"Macros & Power"
                                         image:[UIImage systemImageNamed:@"bolt.horizontal"]
                                    identifier:nil
                                       options:0
                                      children:macroActions];
    UIMenu* inputSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                         options:UIMenuOptionsDisplayInline
                                        children:@[pasteAction, macrosMenu]];

    UIAction* zoomAction = [self zoomMenuAction];
    BOOL muted = [Connection isAudioMuted];
    UIAction* muteAction = [UIAction actionWithTitle:(muted ? @"Unmute Audio" : @"Mute Audio")
                                               image:[UIImage systemImageNamed:(muted ? @"speaker.wave.2" : @"speaker.slash")]
                                          identifier:nil
                                             handler:^(UIAction* chosen) {
        BOOL nextMuted = ![Connection isAudioMuted];
        [Connection setAudioMuted:nextMuted];
        [weakSelf refreshHostKeyMenus];
        [weakSelf showHints:@[nextMuted ? @"Stream audio muted" : @"Stream audio unmuted"]
                    symbols:@[nextMuted ? @"speaker.slash" : @"speaker.wave.2"]];
    }];
    BOOL statsOn = _statsUpdateTimer != nil;
    UIAction* statsAction = [UIAction actionWithTitle:(statsOn ? @"Hide Stats" : @"Show Stats")
                                                image:[UIImage systemImageNamed:@"chart.bar"]
                                           identifier:nil
                                              handler:^(UIAction* chosen) {
        [weakSelf toggleStatsOverlay];
    }];
    UIAction* reconnectAction = [UIAction actionWithTitle:@"Reconnect Display"
                                                    image:[UIImage systemImageNamed:@"arrow.clockwise"]
                                               identifier:nil
                                                  handler:^(UIAction* chosen) {
        [weakSelf reconnectDisplayManually];
    }];
    UIMenu* controlsSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                            options:UIMenuOptionsDisplayInline
                                           children:@[zoomAction, muteAction, statsAction, reconnectAction]];

    UIAction* customizeKeysAction = [UIAction actionWithTitle:@"Customize Host Keys…"
                                                        image:[UIImage systemImageNamed:@"slider.horizontal.3"]
                                                   identifier:nil
                                                      handler:^(UIAction* chosen) {
        [weakSelf presentHostKeysEditor];
    }];
    UIMenu* customizeSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                             options:UIMenuOptionsDisplayInline
                                            children:@[customizeKeysAction]];

    UIAction* disconnectAction = [UIAction actionWithTitle:@"Disconnect"
                                                     image:[UIImage systemImageNamed:@"xmark.circle"]
                                                identifier:nil
                                                   handler:^(UIAction* chosen) {
        [weakSelf returnToMainFrame];
    }];
    UIAction* quitAction = [UIAction actionWithTitle:@"Quit App & Disconnect"
                                               image:[UIImage systemImageNamed:@"power"]
                                          identifier:nil
                                             handler:^(UIAction* chosen) {
        [weakSelf confirmQuitAppAndDisconnect];
    }];
    quitAction.attributes = UIMenuElementAttributesDestructive;
    UIMenu* exitSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                        options:UIMenuOptionsDisplayInline
                                       children:@[disconnectAction, quitAction]];

    UIMenu* sessionMenu = [UIMenu menuWithTitle:@"Session"
                                          image:[UIImage systemImageNamed:@"ellipsis.circle"]
                                     identifier:nil
                                        options:0
                                       children:@[inputSection, controlsSection, customizeSection, exitSection]];
    return [UIMenu menuWithTitle:@"" image:nil identifier:nil
                          options:UIMenuOptionsDisplayInline children:@[sessionMenu]];
}

- (UIMenu*)pasteHostKeyMenu {
    __weak StreamFrameViewController* weakSelf = self;
    __weak UIButton* weakPasteKey = _pasteHostKey;
    UIAction* pasteDevice = [UIAction actionWithTitle:@"Paste from Device"
                                                image:[UIImage systemImageNamed:@"doc.on.clipboard"]
                                           identifier:nil
                                              handler:^(UIAction* chosen) {
        [weakSelf pasteFromDeviceClipboardPressed];
    }];
    UIAction* sendHostPaste = [UIAction actionWithTitle:@"Send Host Paste"
                                                  image:[UIImage systemImageNamed:@"keyboard"]
                                             identifier:nil
                                                handler:^(UIAction* chosen) {
        if (weakPasteKey != nil) {
            [weakSelf hostShortcutPressed:weakPasteKey];
        }
    }];
    UIMenu* pasteSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                         options:UIMenuOptionsDisplayInline
                                        children:@[pasteDevice, sendHostPaste]];
    return [UIMenu menuWithTitle:@"Paste"
                        children:@[pasteSection, [self hostKeysPlacementSubmenu], [self sessionSubmenu]]];
}

- (UIMenu*)gameControlsHostKeyMenu {
    __weak StreamFrameViewController* weakSelf = self;
    OnScreenControlsLevel effectiveLevel = [_streamView getCurrentOscState];
    BOOL oscActive = effectiveLevel != OnScreenControlsLevelOff;
    UIAction* toggleOsc = [UIAction actionWithTitle:(oscActive ? @"Hide Game Controls" : @"Show Game Controls")
                                              image:[UIImage systemImageNamed:(oscActive ? @"gamecontroller.fill" : @"gamecontroller")]
                                         identifier:nil
                                            handler:^(UIAction* chosen) {
        [weakSelf gameControlsKeyPressed];
    }];
    UIMenu* toggleSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                          options:UIMenuOptionsDisplayInline children:@[toggleOsc]];
    return [UIMenu menuWithTitle:@"Game Controls"
                        children:@[toggleSection, [self gameControlsLevelsMenu], [self gameControlsActionsMenu], [self hostKeysPlacementSubmenu], [self sessionSubmenu]]];
}

- (UIMenu*)touchModeHostKeyMenu {
    UIMenu* zoomSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                        options:UIMenuOptionsDisplayInline children:@[[self zoomMenuAction]]];
    return [UIMenu menuWithTitle:@"Touch Mode"
                        children:@[[self touchModeActionsMenu], zoomSection, [self hostKeysPlacementSubmenu], [self sessionSubmenu]]];
}

- (BOOL)keyboardShiftsScreenEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:StreamPreferenceKeys.keyboardShiftsScreen];
}

- (void)setKeyboardShiftsScreenEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:StreamPreferenceKeys.keyboardShiftsScreen];
    if (_scrollView != nil) {
        [self applyKeyboardOverlap:_rawKeyboardOverlap
                          duration:0.25
                           options:UIViewAnimationOptionBeginFromCurrentState];
    }
}

- (UIMenu*)keyboardHostKeyMenu {
    __weak StreamFrameViewController* weakSelf = self;
    BOOL shiftEnabled = [self keyboardShiftsScreenEnabled];
    UIImage* shiftIcon = [UIImage systemImageNamed:@"arrow.up.and.down.text.horizontal"]
        ?: [UIImage systemImageNamed:@"arrow.up.square"];
    UIAction* shiftToggle = [UIAction actionWithTitle:@"Shift Screen for Keyboard"
                                                image:shiftIcon
                                           identifier:nil
                                              handler:^(UIAction* chosen) {
        StreamFrameViewController* strongSelf = weakSelf;
        if (strongSelf != nil) {
            [strongSelf setKeyboardShiftsScreenEnabled:![strongSelf keyboardShiftsScreenEnabled]];
        }
    }];
    shiftToggle.state = shiftEnabled ? UIMenuElementStateOn : UIMenuElementStateOff;
    shiftToggle.subtitle = @"Scrolls picture up when typing";

    UIAction* pasteDevice = [UIAction actionWithTitle:@"Paste from Device"
                                                image:[UIImage systemImageNamed:@"doc.on.clipboard"]
                                           identifier:nil
                                              handler:^(UIAction* chosen) {
        [weakSelf pasteFromDeviceClipboardPressed];
    }];
    UIMenu* keyboardSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                            options:UIMenuOptionsDisplayInline children:@[shiftToggle, pasteDevice]];
    return [UIMenu menuWithTitle:@"Keyboard"
                        children:@[keyboardSection, [self hostKeysPlacementSubmenu], [self sessionSubmenu]]];
}

- (UIMenu*)rotationLockHostKeyMenu {
    UIMenu* rotationSection;
    if (_streamConfig.automaticResolution) {
        __weak StreamFrameViewController* weakSelf = self;
        BOOL locked = [self rotationLocked];
        UIAction* followDevice = [UIAction actionWithTitle:@"Follow Device"
                                                     image:[UIImage systemImageNamed:@"lock.rotation.open"]
                                                identifier:nil
                                                   handler:^(UIAction* chosen) {
            [weakSelf setRotationLocked:NO];
        }];
        followDevice.state = locked ? UIMenuElementStateOff : UIMenuElementStateOn;
        UIAction* lockLandscape = [UIAction actionWithTitle:@"Lock to Landscape"
                                                      image:[UIImage systemImageNamed:@"lock.rotation"]
                                                 identifier:nil
                                                    handler:^(UIAction* chosen) {
            [weakSelf setRotationLocked:YES];
        }];
        lockLandscape.state = locked ? UIMenuElementStateOn : UIMenuElementStateOff;
        rotationSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                        options:UIMenuOptionsDisplayInline children:@[followDevice, lockLandscape]];
    }
    else {
        UIAction* fixedAction = [UIAction actionWithTitle:@"Locked to Landscape"
                                                    image:[UIImage systemImageNamed:@"lock.rotation"]
                                               identifier:nil
                                                  handler:^(UIAction* chosen) {}];
        fixedAction.subtitle = @"Fixed resolution stays in landscape";
        fixedAction.attributes = UIMenuElementAttributesDisabled;
        rotationSection = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                        options:UIMenuOptionsDisplayInline children:@[fixedAction]];
    }
    return [UIMenu menuWithTitle:@"Rotation" children:@[rotationSection, [self hostKeysPlacementSubmenu], [self sessionSubmenu]]];
}

- (UIMenu*)hostKeysPlacementMenu {
    NSMutableArray<UIMenuElement*>* sections = [NSMutableArray arrayWithObject:[self hostKeysPlacementActionsMenu]];
    NSMutableArray<UIMenuElement*>* hiddenControls = [NSMutableArray array];
    if (_gameControlsKey == nil || _gameControlsKey.hidden) {
        OnScreenControlsLevel effectiveLevel = [_streamView getCurrentOscState];
        OnScreenControlsLevel configuredLevel = [_streamView getConfiguredOscLevel];
        BOOL oscActive = effectiveLevel != OnScreenControlsLevelOff;
        UIMenu* gameSubmenu = [UIMenu menuWithTitle:@"Game Controls"
                                              image:[UIImage systemImageNamed:(oscActive ? @"gamecontroller.fill" : @"gamecontroller")]
                                         identifier:nil
                                            options:0
                                           children:@[[self gameControlsLevelsMenu], [self gameControlsActionsMenu]]];
        gameSubmenu.subtitle = [self oscLevelDisplayName:configuredLevel];
        [hiddenControls addObject:gameSubmenu];
    }
    if (_touchModeKey == nil || _touchModeKey.hidden) {
        BOOL absolute = [_streamView isAbsoluteTouchMode];
        UIMenu* touchSubmenu = [UIMenu menuWithTitle:@"Touch Mode"
                                               image:[UIImage systemImageNamed:(absolute ? TOUCHSCREEN_SYMBOL : TOUCHPAD_SYMBOL)]
                                          identifier:nil
                                             options:0
                                            children:@[[self touchModeActionsMenu]]];
        touchSubmenu.subtitle = absolute ? @"Touchscreen" : @"Touchpad";
        [hiddenControls addObject:touchSubmenu];
    }
    if (hiddenControls.count > 0) {
        [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil
                                          options:UIMenuOptionsDisplayInline children:hiddenControls]];
    }
    [sections addObject:[self sessionSubmenu]];
    [sections addObject:[self hideHostKeysInlineMenu]];
    return [UIMenu menuWithTitle:@"Host Keys" children:sections];
}

- (UIMenu*)contextMenuForHostKey:(UIButton*)key {
    if (key == _gameControlsKey) {
        return [self gameControlsHostKeyMenu];
    }
    if (key == _touchModeKey) {
        return [self touchModeHostKeyMenu];
    }
    if (key == _rotationLockKey) {
        return [self rotationLockHostKeyMenu];
    }
    if (key == _keyboardHostKey) {
        return [self keyboardHostKeyMenu];
    }
    if (key == _pasteHostKey) {
        return [self pasteHostKeyMenu];
    }
    return [self hostKeysPlacementMenu];
}

- (void)installDeferredMenusOnHostKeys {
    if (_hostKeys == nil) {
        return;
    }
    __weak StreamFrameViewController* weakSelf = self;
    for (UIButton* key in _hostKeys) {
        NSString* title = @"Host Keys";
        if (key == _gameControlsKey) {
            title = @"Game Controls";
        }
        else if (key == _touchModeKey) {
            title = @"Touch Mode";
        }
        else if (key == _rotationLockKey) {
            title = @"Rotation";
        }
        else if (key == _keyboardHostKey) {
            title = @"Keyboard";
        }
        else if (key == _pasteHostKey) {
            title = @"Paste";
        }
        __weak UIButton* weakKey = key;
        UIDeferredMenuElement* element = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement*>*)) {
            StreamFrameViewController* strongSelf = weakSelf;
            UIButton* strongKey = weakKey;
            if (strongSelf == nil || strongKey == nil) {
                completion(@[]);
                return;
            }
            UIMenu* built = [strongSelf contextMenuForHostKey:strongKey];
            completion(built != nil ? built.children : @[]);
        }];
        key.menu = [UIMenu menuWithTitle:title children:@[element]];
    }
    _lastTouchModeKeyHidden = _touchModeKey.hidden;
    _lastGameControlsKeyHidden = _gameControlsKey.hidden;
    _lastZoomedForMenus = (_scrollView != nil && _scrollView.zoomScale > 1.02);
}

// Deferred uncached providers compute fresh menus when opened; keep this method for callers
- (void)refreshHostKeyMenus {
    _lastTouchModeKeyHidden = _touchModeKey.hidden;
    _lastGameControlsKeyHidden = _gameControlsKey.hidden;
    _lastZoomedForMenus = (_scrollView != nil && _scrollView.zoomScale > 1.02);
}

// The picture takes or gives back the keys' bar, and the keys move
- (void)hostKeysPlacementChanged {
    _hostKeyLayoutDirty = YES;
    [self.view setNeedsLayout];
    [UIView animateWithDuration:0.25 animations:^{
        [self.view layoutIfNeeded];
    }];
}

// Hides or shows every host key, and remembers the choice for the next stream. Hidden keys give
// their bar back to the picture.
- (void)setHostKeysHidden:(BOOL)hidden {
    if (![self hostHasKeys]) {
        return;
    }
    Log(LOG_I, @"%@ the host keys", hidden ? @"Hiding" : @"Showing");
    [[NSUserDefaults standardUserDefaults] setBool:hidden forKey:StreamPreferenceKeys.hostKeysHidden];
    [self updateHostOverrideIfPresentForKey:@"hostKeysVisibility" value:(hidden ? @"hide" : @"show")];
    [self hostKeysPlacementChanged];
    if (hidden) {
        [self showHints:@[@"Tap with four fingers to show the keys"] symbols:@[@"hand.tap"]];
    }
    else {
        [_hintView hide];
    }
}

// This app's own rotation lock, apart from the device's: the stream stays on its side however the
// device is held, and follows the device again when it is off. Saved for the next stream.
- (BOOL)rotationLocked {
    return [[NSUserDefaults standardUserDefaults] boolForKey:StreamPreferenceKeys.landscapeLock];
}

- (void)setRotationLocked:(BOOL)locked {
    if (!_streamConfig.automaticResolution) {
        return;
    }
    if (locked == [self rotationLocked]) {
        return;
    }
    Log(LOG_I, @"%@ the stream's rotation", locked ? @"Locking" : @"Unlocking");
    [[NSUserDefaults standardUserDefaults] setBool:locked forKey:StreamPreferenceKeys.landscapeLock];
    [self updateRotationLockKey];
    if (_rotationLockKey != nil) {
        _rotationLockKey.transform = CGAffineTransformMakeScale(0.85, 0.85);
        [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.65 initialSpringVelocity:0.6 options:UIViewAnimationOptionAllowUserInteraction animations:^{
            self->_rotationLockKey.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
    [self refreshHostKeyMenus];
    [self showHints:@[locked ? @"The stream stays on its side" : @"The stream follows the way you hold the device"]
                     symbols:@[locked ? @"lock.rotation" : @"lock.rotation.open"]];
    // The system turns the screen to an orientation that is still allowed, or back to the way
    // the device is held
    [self setNeedsUpdateOfSupportedInterfaceOrientations];
    [self.navigationController setNeedsUpdateOfSupportedInterfaceOrientations];
}

- (void)rotationLockPressed {
    if (!_streamConfig.automaticResolution) {
        // A fixed resolution is always on its side
        [self showHints:@[@"A fixed resolution always stays on its side"] symbols:@[@"lock.rotation"]];
        return;
    }
    [self setRotationLocked:![self rotationLocked]];
}

- (void)updateRotationLockKey {
    if (_rotationLockKey == nil) {
        return;
    }
    BOOL fixedResolution = !_streamConfig.automaticResolution;
    BOOL userLocked = !fixedResolution && [self rotationLocked];
    BOOL locked = fixedResolution || userLocked;

    UIButtonConfiguration* config = _rotationLockKey.configuration ?: [UIButtonConfiguration plainButtonConfiguration];
    UIImageSymbolConfiguration* symCfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightRegular];
    if (locked) {
        config.image = [UIImage systemImageNamed:@"lock.rotation" withConfiguration:symCfg];
        config.baseForegroundColor = fixedResolution
            ? [UIColor colorWithWhite:0.50 alpha:1.0]
            : [UIColor colorWithWhite:0.75 alpha:1.0];
    }
    else {
        config.image = [UIImage systemImageNamed:@"rectangle.portrait.rotate" withConfiguration:symCfg]
            ?: [UIImage systemImageNamed:@"lock.rotation.open" withConfiguration:symCfg];
        config.baseForegroundColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    }
    config.background.backgroundColor = UIColor.clearColor;
    config.background.strokeColor = UIColor.clearColor;
    config.background.strokeWidth = 0.0;

    _rotationLockKey.configuration = config;
    _rotationLockKey.accessibilityValue = locked ? @"On" : @"Off";
    _rotationLockKey.largeContentImage = config.image;
}

// From StreamView: four fingers tapped the screen, and none of it reached the host
- (void)fourFingerTapRecognized {
    if ([self hostHasKeys]) {
        [self setHostKeysHidden:[self hostKeysShown]];
    }
    else {
        [self gameControlsKeyPressed];
    }
}

- (void)gameControlsKeyPressed {
    [_streamView toggleOnScreenControls];
}

- (void)setOnScreenControlsLevel:(OnScreenControlsLevel)level {
    [_streamView setOnScreenControlsLevel:level];
}

- (void)showOnScreenControlsCustomizer {
    [_streamView showOnScreenControlsCustomizer];
}

- (void)enterOnScreenControlsEditMode {
    if ([_streamView getCurrentOscState] == OnScreenControlsLevelOff) {
        [_streamView toggleOnScreenControls];
    }
    [_streamView enterOnScreenControlsEditMode];
}

- (void)onScreenControlsDidChange:(OnScreenControlsLevel)configuredLevel effectiveLevel:(OnScreenControlsLevel)effectiveLevel {
    _settings.onscreenControls = @(configuredLevel);
    [self updateGameControlsKey];
    [self refreshHostKeyMenus];
    [self updateScrollGestures];
    [self layoutOverlays];
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#if DEBUG
    if (self.previewState != nil) {
        return;  // The preview leaves the saved settings alone
    }
#endif
    [self saveSettingsUpdatingTouchMode:nil onscreenControls:@(configuredLevel)];
}

- (void)onScreenControlsOverlayPresented:(BOOL)presented {
    _oscOverlayPresented = presented;
    if (presented) {
        [_statsPanel hide];
        [_hintView hide];
    }
    else {
        if (_lastOverlayText != nil) {
            [_statsPanel showWithText:_lastOverlayText warning:_statsUpdateTimer == nil];
        }
        [self layoutOverlays];
    }
}

- (void)touchModeKeyPressed {
    [self setAbsoluteTouchMode:![_streamView isAbsoluteTouchMode]];
}

// Switches between Touchscreen and Touchpad without leaving the stream, and saves the choice so
// the next stream starts the same way
- (void)setAbsoluteTouchMode:(BOOL)absolute {
    if (absolute == [_streamView isAbsoluteTouchMode]) {
        return;
    }
    [_streamView setAbsoluteTouchMode:absolute];
    _settings.absoluteTouchMode = absolute;
    [self updateScrollGestures];
    [self updateTouchModeKey];
    [self refreshHostKeyMenus];
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#if DEBUG
    if (self.previewState != nil) {
        return;  // The preview leaves the saved settings alone
    }
#endif
    [self saveSettingsUpdatingTouchMode:@(absolute) onscreenControls:nil];
}

// Writes the stored settings back unchanged except for the fields explicitly provided
- (void)saveSettingsUpdatingTouchMode:(nullable NSNumber*)absolute onscreenControls:(nullable NSNumber*)oscLevel {
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* saved = [dataMan getSettings];
    NSInteger nextOsc = oscLevel != nil ? [oscLevel integerValue] : [saved.onscreenControls integerValue];
    BOOL nextAbsolute = absolute != nil ? [absolute boolValue] : saved.absoluteTouchMode;
    if (nextOsc == [saved.onscreenControls integerValue] && nextAbsolute == saved.absoluteTouchMode) {
        return;
    }
    [dataMan saveSettingsWithBitrate:[saved.bitrate integerValue]
                           framerate:[saved.framerate integerValue]
                              height:[saved.height integerValue]
                               width:[saved.width integerValue]
                         audioConfig:[saved.audioConfig integerValue]
                    onscreenControls:nextOsc
                       optimizeGames:saved.optimizeGames
                     multiController:saved.multiController
                     swapABXYButtons:saved.swapABXYButtons
                           audioOnPC:saved.playAudioOnPC
                      preferredCodec:saved.preferredCodec
                      useFramePacing:saved.useFramePacing
                           enableHdr:saved.enableHdr
                      btMouseSupport:saved.btMouseSupport
                   absoluteTouchMode:nextAbsolute
                        statsOverlay:saved.statsOverlay
                         pencilAsPen:saved.pencilAsPen
                       swipeGestures:saved.swipeGestures];
}

// Zooming and panning the picture (absolute mode only, unless _zoomPanOverride or keyboard
// scroll is active) take their own touches, so they're off whenever touches go to the host natively,
// in Touchpad mode, or while on-screen controls are active
- (void)updateScrollGestures {
    if (_scrollView == nil) {
        return;
    }
    BOOL oscOff = [_streamView getCurrentOscState] == OnScreenControlsLevelOff;
    BOOL normalAllow = [_streamView isAbsoluteTouchMode]
        && ![_streamView isNativeTouchActive]
        && oscOff;
    BOOL keyboardPanAllow = (_keyboardOverlap > 1.0) && oscOff;
    BOOL allowPan = normalAllow || _zoomPanOverride || keyboardPanAllow;
    BOOL allowPinch = normalAllow || _zoomPanOverride;
    _scrollView.panGestureRecognizer.minimumNumberOfTouches = (_zoomPanOverride || keyboardPanAllow) ? 2 : 3;
    _scrollView.panGestureRecognizer.enabled = allowPan;
    _scrollView.pinchGestureRecognizer.enabled = allowPinch;
    _scrollView.delaysContentTouches = (_zoomPanOverride || keyboardPanAllow) ? NO : allowPinch;
    if (!allowPinch && _scrollView.zoomScale != 1.0 && !_scrollView.isZooming && !_scrollView.isZoomBouncing) {
        [_scrollView setZoomScale:1.0 animated:YES];
    }
}

- (void)updateTouchModeKey {
    if (_touchModeKey == nil) {
        return;
    }
    BOOL absolute = [_streamView isAbsoluteTouchMode];
    UIButtonConfiguration* config = _touchModeKey.configuration;
    config.image = [UIImage systemImageNamed:absolute ? TOUCHSCREEN_SYMBOL : TOUCHPAD_SYMBOL
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightRegular]];
    _touchModeKey.configuration = config;
    _touchModeKey.accessibilityValue = absolute ? @"Touchscreen" : @"Touchpad";
    _touchModeKey.largeContentImage = config.image;
}

- (void)updateGameControlsKey {
    if (_gameControlsKey == nil) {
        return;
    }
    OnScreenControlsLevel effective = [_streamView getCurrentOscState];
    BOOL active = effective != OnScreenControlsLevelOff;
    UIButtonConfiguration* config = _gameControlsKey.configuration;
    config.image = [UIImage systemImageNamed:(active ? @"gamecontroller.fill" : @"gamecontroller")
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightRegular]];
    _gameControlsKey.configuration = config;
    if (!active) {
        _gameControlsKey.accessibilityValue = @"Off";
    }
    else {
        OnScreenControlsLevel configured = [_streamView getConfiguredOscLevel];
        _gameControlsKey.accessibilityValue = configured == OnScreenControlsLevelOff
            ? @"Full"
            : [self oscLevelDisplayName:configured];
    }
    _gameControlsKey.largeContentImage = config.image;
}

- (UIButton*)hostKeyWithSymbol:(NSString*)symbol label:(NSString*)label key:(short)key modifiers:(NSArray<NSNumber*>*)modifiers side:(int)side group:(int)group {
    UIButton* button = [self hostKeyWithSymbol:symbol label:label action:@selector(hostShortcutPressed:) side:side group:group];
    objc_setAssociatedObject(button, &HostKeyCodeKey, @(key), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, &HostKeyModifiersKey, modifiers, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return button;
}

- (void)hostShortcutPressed:(UIButton*)sender {
    [self sendHostShortcut:[objc_getAssociatedObject(sender, &HostKeyCodeKey) shortValue]
                 modifiers:objc_getAssociatedObject(sender, &HostKeyModifiersKey)];
}

- (UIButton*)hostKeyWithSymbol:(NSString*)symbol label:(NSString*)label action:(SEL)action side:(int)side group:(int)group {
    UIButtonConfiguration* config = [UIButtonConfiguration plainButtonConfiguration];
    config.image = [UIImage systemImageNamed:symbol
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightRegular]];
#if DEBUG
    NSAssert(config.image != nil, @"No SF Symbol named %@", symbol);
#endif
    // Light gray on the black bar: about 10:1 contrast
    config.baseForegroundColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    UIButton* key = [UIButton buttonWithConfiguration:config primaryAction:nil];
    [key addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [key addTarget:self action:@selector(hostKeyTouched) forControlEvents:UIControlEventTouchDown];
    key.accessibilityLabel = label;
    key.showsLargeContentViewer = YES;
    key.largeContentTitle = label;
    [key addInteraction:[[UILargeContentViewerInteraction alloc] init]];
    // Touch and hold any key for its contextual controls and host-key options (populated by refreshHostKeyMenus)
    key.hidden = YES;
    objc_setAssociatedObject(key, &HostKeySideKey, @(side), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(key, &HostKeyGroupKey, @(group), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self.view addSubview:key];
    return key;
}

- (int)hostKeySide:(UIButton*)key {
    return [objc_getAssociatedObject(key, &HostKeySideKey) intValue];
}

// Rebuilds the host keys when customized order/visibility changes in Settings or in-stream editor
- (void)rebuildHostKeys {
    if (_tornDown || ![self hostHasKeys] || _hostKeys == nil) {
        return;
    }
    for (UIButton* key in _hostKeys) {
        [key removeFromSuperview];
    }
    _hostKeys = nil;
    _touchModeKey = nil;
    _gameControlsKey = nil;
    _rotationLockKey = nil;
    _keyboardHostKey = nil;
    _pasteHostKey = nil;
    _hostKeyLayoutDirty = YES;
    [self addHostKeys];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    if (_statusCard != nil) {
        [self.view bringSubviewToFront:_statusCard.viewController.view];
    }
}

// Builds the host keys dynamically from HostKeyCatalog so user reordering and toggling
// apply cleanly across Mac and Windows hosts.
- (void)addHostKeys {
    if (_hostKeys != nil || ![self hostHasKeys]) {
        return;
    }
    if (_shortcutQueue == nil) {
        _shortcutQueue = dispatch_queue_create("com.moonlight.HostShortcuts", DISPATCH_QUEUE_SERIAL);
    }
    if (_hostKeyFeedback == nil) {
        _hostKeyFeedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    }
    BOOL isMac = [self isMacHost];
    NSArray<HostKeySpec*>* specs = [HostKeyCatalog activeKeysForMac:isMac];
    NSMutableArray<UIButton*>* keys = [NSMutableArray arrayWithCapacity:specs.count];

    for (HostKeySpec* spec in specs) {
        int side = (int)spec.side;
        int group = (int)spec.group;
        UIButton* button = nil;
        if ([spec.id isEqualToString:@"rotationLock"]) {
            button = [self hostKeyWithSymbol:spec.symbol label:spec.label action:@selector(rotationLockPressed) side:side group:group];
            _rotationLockKey = button;
            [self updateRotationLockKey];
        }
        else if ([spec.id isEqualToString:@"keyboard"]) {
            button = [self hostKeyWithSymbol:spec.symbol label:spec.label action:@selector(hostKeyboardPressed) side:side group:group];
            _keyboardHostKey = button;
        }
        else if ([spec.id isEqualToString:@"touchMode"]) {
            button = [self hostKeyWithSymbol:spec.symbol label:spec.label action:@selector(touchModeKeyPressed) side:side group:group];
            _touchModeKey = button;
            [self updateTouchModeKey];
        }
        else if ([spec.id isEqualToString:@"gameControls"]) {
            button = [self hostKeyWithSymbol:spec.symbol label:spec.label action:@selector(gameControlsKeyPressed) side:side group:group];
            button.accessibilityHint = @"Toggles on-screen game controls. Touch and hold for options.";
            _gameControlsKey = button;
            [self updateGameControlsKey];
        }
        else {
            button = [self hostKeyWithSymbol:spec.symbol label:spec.label key:spec.vkCode modifiers:spec.modifiers side:side group:group];
            if ([spec.id isEqualToString:@"paste"]) {
                _pasteHostKey = button;
            }
        }
        if (button != nil) {
            [keys addObject:button];
        }
    }

    _hostKeys = [keys copy];
    _hostKeyLayoutDirty = YES;
    [self installDeferredMenusOnHostKeys];
    [self.view setNeedsLayout];
}

// Chooses the most important keys that fit, with `leftSlots` on the left and `rightSlots` on the
// right, each on its own side while that side has room, and hides the rest. Each side's keys come
// back with its own group first, most important first, then any from the other group.
- (NSArray<NSArray<UIButton*>*>*)hostKeysForLeft:(NSInteger)leftSlots right:(NSInteger)rightSlots {
    NSInteger total = MIN((NSInteger)_hostKeys.count, leftSlots + rightSlots);
    NSMutableArray<UIButton*>* left = [NSMutableArray array];
    NSMutableArray<UIButton*>* right = [NSMutableArray array];
    NSMutableArray<UIButton*>* leftGuests = [NSMutableArray array];
    NSMutableArray<UIButton*>* rightGuests = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)_hostKeys.count; i++) {
        UIButton* key = _hostKeys[i];
        if (i >= total) {
            key.hidden = YES;
        }
        else if (rightSlots == 0) {
            [left addObject:key];  // One line: in order of importance
        }
        else if (leftSlots == 0) {
            [right addObject:key];
        }
        else if ([self hostKeySide:key] == HOST_KEY_LEFT) {
            [(left.count + leftGuests.count < (NSUInteger)leftSlots ? left : rightGuests) addObject:key];
        }
        else {
            [(right.count + rightGuests.count < (NSUInteger)rightSlots ? right : leftGuests) addObject:key];
        }
    }
    return @[[left arrayByAddingObjectsFromArray:leftGuests], [right arrayByAddingObjectsFromArray:rightGuests]];
}

- (void)placeHostKey:(UIButton*)key atX:(CGFloat)x y:(CGFloat)y {
    key.hidden = NO;
    key.frame = CGRectMake(x - HOST_KEY_SIZE / 2, y, HOST_KEY_SIZE, HOST_KEY_SIZE);
}

// Places keys in a column centered on `x`, the first ones nearest the thumb at the bottom. With an
// island (islandTop < islandBottom), the keys are shared evenly between a group below it and a
// group above it; with `split`, between a group at the bottom and one at the top, to match a bar
// that has an island. A top group keeps its more important keys lower, nearer the thumb.
- (void)columnHostKeys:(NSArray<UIButton*>*)keys x:(CGFloat)x top:(CGFloat)top bottom:(CGFloat)bottom
             islandTop:(CGFloat)islandTop islandBottom:(CGFloat)islandBottom split:(BOOL)split {
    NSInteger count = keys.count;
    NSInteger below = count;
    NSInteger above = 0;
    if (islandTop < islandBottom) {
        NSInteger perGroup = MIN(HostKeysFitting(bottom - islandBottom), HostKeysFitting(islandTop - top));
        below = MIN(perGroup, (count + 1) / 2);
        above = MIN(perGroup, count - below);
    }
    else if (split) {
        below = (count + 1) / 2;
        above = count - below;
    }
    for (NSInteger i = 0; i < count; i++) {
        if (i < below) {
            [self placeHostKey:keys[i] atX:x y:bottom - HOST_KEY_SIZE - i * HOST_KEY_PITCH];
        }
        else if (i < below + above) {
            NSInteger fromTop = above - 1 - (i - below);
            [self placeHostKey:keys[i] atX:x y:top + fromTop * HOST_KEY_PITCH];
        }
        else {
            keys[i].hidden = YES;
        }
    }
}

// How many keys a column holds, as columnHostKeys lays them out
- (NSInteger)columnCapacityFromTop:(CGFloat)top bottom:(CGFloat)bottom islandTop:(CGFloat)islandTop islandBottom:(CGFloat)islandBottom {
    if (islandTop < islandBottom) {
        return 2 * MIN(HostKeysFitting(bottom - islandBottom), HostKeysFitting(islandTop - top));
    }
    return HostKeysFitting(bottom - top);
}

// Lays keys out in a row centered on `y`: system keys from the left edge, editing keys from the
// right, the most important nearest the edges
// Which of the three groups a key belongs to: this app's own controls, the host's system keys, or
// its editing keys. Keys of a group always sit together.
- (NSInteger)hostKeyGroup:(UIButton*)key {
    NSNumber* group = objc_getAssociatedObject(key, &HostKeyGroupKey);
    if (group != nil) {
        return MAX(HOST_KEY_GROUP_APP, MIN(HOST_KEY_GROUP_EDIT, group.integerValue));
    }
    return [self hostKeySide:key] == HOST_KEY_LEFT ? HOST_KEY_GROUP_APP : HOST_KEY_GROUP_SYSTEM;
}

// The `count` most important keys, sorted into their groups in the order given, each group's keys
// in their own order. The rest are hidden.
- (NSArray<NSArray<UIButton*>*>*)hostKeyGroupsOfFirst:(NSInteger)count {
    NSMutableArray<NSMutableArray<UIButton*>*>* groups = [NSMutableArray arrayWithObjects:[NSMutableArray array], [NSMutableArray array], [NSMutableArray array], nil];
    for (NSInteger i = 0; i < (NSInteger)_hostKeys.count; i++) {
        UIButton* key = _hostKeys[i];
        if (i < count) {
            [groups[[self hostKeyGroup:key]] addObject:key];
        }
        else {
            key.hidden = YES;
        }
    }
    return groups;
}

// One row: this app's controls from the left edge, then at the right the system keys and the
// editing keys, each group together with a wider gap between groups. The first four of each
// group read left to right as they do on a phone; an iPad's extra keys go on a group's outer end.
- (void)rowHostKeysCenteredAtY:(CGFloat)y {
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat left = CGRectGetMinX(bounds) + MAX(safe.left, HOST_KEY_MARGIN);
    CGFloat right = CGRectGetMaxX(bounds) - MAX(safe.right, HOST_KEY_MARGIN);
    NSInteger count = _hostKeys.count;
    NSArray<NSArray<UIButton*>*>* groups = nil;
    // Drop the least important keys until the row fits, groups and gaps included
    for (; count > 0; count--) {
        groups = [self hostKeyGroupsOfFirst:count];
        NSInteger used = 0;
        for (NSArray* group in groups) {
            used += group.count > 0 ? 1 : 0;
        }
        CGFloat width = count * HOST_KEY_SIZE + (count - used) * HOST_KEY_GAP + MAX(used - 1, 0) * HOST_KEY_GROUP_GAP;
        if (width <= right - left) {
            break;
        }
    }
    if (count == 0) {
        return;
    }
    CGFloat top = y - HOST_KEY_SIZE / 2;
    CGFloat x = left + HOST_KEY_SIZE / 2;
    for (UIButton* key in groups[HOST_KEY_GROUP_APP]) {
        [self placeHostKey:key atX:x y:top];
        x += HOST_KEY_PITCH;
    }
    // From the right edge inward: the editing keys, their extras outermost, then the system keys,
    // their extras innermost
    NSArray<UIButton*>* editing = groups[HOST_KEY_GROUP_EDIT];
    NSArray<UIButton*>* system = groups[HOST_KEY_GROUP_SYSTEM];
    NSUInteger systemFirst = MIN((NSUInteger)4, system.count);
    NSArray<UIButton*>* systemRow = [[system subarrayWithRange:NSMakeRange(systemFirst, system.count - systemFirst)]
                                     arrayByAddingObjectsFromArray:[system subarrayWithRange:NSMakeRange(0, systemFirst)]];
    x = right - HOST_KEY_SIZE / 2;
    for (UIButton* key in editing.reverseObjectEnumerator) {
        [self placeHostKey:key atX:x y:top];
        x -= HOST_KEY_PITCH;
    }
    if (editing.count > 0) {
        x -= HOST_KEY_GROUP_GAP - HOST_KEY_GAP;
    }
    for (UIButton* key in systemRow.reverseObjectEnumerator) {
        [self placeHostKey:key atX:x y:top];
        x -= HOST_KEY_PITCH;
    }
}

// Puts the keys in their bar: one kept free along the bottom or down the side, or else the black
// bars the picture leaves (on a phone on its side, the strips at both ends; held upright, a bar
// along the bottom). With no free space, or when hidden, there are none.
// A phone held upright with keys "in the black bars": the picture leaves a strip above it (with
// the island) and one below, tall enough for keys
- (BOOL)hasUprightKeyStrips {
    CGRect bounds = self.view.bounds;
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone
        && bounds.size.height > bounds.size.width
        && [[AutoStreamSize hostKeysPlacementWithHostUUID:_streamConfig.hostUUID] isEqualToString:HOST_KEYS_IN_BARS]
        && CGRectGetMinY(_pictureArea) - CGRectGetMinY(bounds) >= AutoStreamSize.minimumKeyStrip
        && CGRectGetMaxY(bounds) - CGRectGetMaxY(_pictureArea) >= AutoStreamSize.minimumKeyStrip;
}

// Keys on a phone held upright. Every key keeps its place on the device: this is the layout of
// the phone on its side with its top to the left, and each key stays where that puts it, so a
// thumb finds it without looking whichever way the phone is held. Only the symbols turn. The
// strip above the picture, beside the island, is that layout's left bar; the strip below is its
// right bar.
- (void)layoutUprightHostKeys {
    CGRect bounds = self.view.bounds;
    CGFloat strip = CGRectGetMinY(_pictureArea) - CGRectGetMinY(bounds);
    // The phone on its side: as wide as this is tall
    CGFloat sideWidth = bounds.size.height;
    CGFloat sideHeight = bounds.size.width;
    CGFloat reach = strip >= HOST_KEY_ISLAND_INSET ? HOST_KEY_ISLAND_REACH : HOST_KEY_NOTCH_REACH;
    CGFloat columnTop = HOST_KEY_SIDEWAYS_HOME_INSET;
    CGFloat bottom = sideHeight - HOST_KEY_SIDEWAYS_HOME_INSET;
    CGFloat islandTop = sideHeight / 2 - reach;
    CGFloat islandBottom = sideHeight / 2 + reach;

    NSInteger leftSlots = [self columnCapacityFromTop:columnTop bottom:bottom islandTop:islandTop islandBottom:islandBottom];
    NSInteger rightSlots = [self columnCapacityFromTop:columnTop bottom:bottom islandTop:0 islandBottom:0];
    NSArray<NSArray<UIButton*>*>* sides = [self hostKeysForLeft:leftSlots right:rightSlots];
    [self columnHostKeys:sides[0] x:strip / 2 top:columnTop bottom:bottom islandTop:islandTop islandBottom:islandBottom split:NO];
    [self columnHostKeys:sides[1] x:sideWidth - strip / 2 top:columnTop bottom:bottom islandTop:0 islandBottom:0 split:YES];

    // Turn each place a quarter turn: the side layout's left edge is this screen's top, and its
    // top edge is this screen's right
    for (UIButton* key in _hostKeys) {
        if (!key.hidden) {
            CGPoint side = key.center;
            key.center = CGPointMake(CGRectGetMinX(bounds) + sideHeight - side.y, CGRectGetMinY(bounds) + side.x);
        }
    }
}

- (void)layoutHostKeys {
    if (_hostKeys == nil) {
        [_streamView setHostKeysVisible:NO];
        [self layoutOnScreenControlsArea];
        return;
    }
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    UIInterfaceOrientation orientation = self.view.window.windowScene.interfaceOrientation;
    CGRect refPicture = [self hostKeyReferencePictureRect];
    BOOL shown = [self hostKeysShown];
    NSString* placement = [AutoStreamSize hostKeysPlacementWithHostUUID:_streamConfig.hostUUID];
    if (!_hostKeyLayoutDirty &&
        CGRectEqualToRect(bounds, _lastHostKeyBounds) &&
        UIEdgeInsetsEqualToEdgeInsets(safe, _lastHostKeySafeArea) &&
        orientation == _lastHostKeyOrientation &&
        CGRectEqualToRect(_pictureArea, _lastHostKeyPictureArea) &&
        CGRectEqualToRect(refPicture, _lastHostKeyPictureRect) &&
        shown == _lastHostKeysShown &&
        (_lastHostKeyPlacement == placement || [_lastHostKeyPlacement isEqualToString:placement])) {
        return;
    }
    _hostKeyLayoutDirty = NO;
    _lastHostKeyBounds = bounds;
    _lastHostKeySafeArea = safe;
    _lastHostKeyOrientation = orientation;
    _lastHostKeyPictureArea = _pictureArea;
    _lastHostKeyPictureRect = refPicture;
    _lastHostKeysShown = shown;
    _lastHostKeyPlacement = [placement copy];

    BOOL anyKeyVisible = NO;
    if (shown) {
        [self placeShownHostKeys];
        for (UIButton* key in _hostKeys) {
            if (!key.hidden) {
                anyKeyVisible = YES;
                break;
            }
        }
    }
    else {
        for (UIButton* key in _hostKeys) {
            key.hidden = YES;
        }
    }
    [_streamView setHostKeysVisible:anyKeyVisible];
    if (_touchModeKey.hidden != _lastTouchModeKeyHidden || _gameControlsKey.hidden != _lastGameControlsKeyHidden) {
        [self refreshHostKeyMenus];
    }
    [self layoutOnScreenControlsArea];
}

// Keeps the on-screen controls inside the picture area, safe area, and strictly clear of
// every visible host key in all placements (bars, bottom, side) and orientations.
- (void)layoutOnScreenControlsArea {
    if (_streamView == nil || CGRectIsEmpty(_pictureArea)) {
        return;
    }
    CGRect bounds = self.view.bounds;
    CGRect oscArea = _pictureArea;
    CGRect safe = UIEdgeInsetsInsetRect(bounds, self.view.safeAreaInsets);
    CGRect safePicture = CGRectIntersection(oscArea, safe);
    if (!CGRectIsNull(safePicture) && safePicture.size.width >= 200.0 && safePicture.size.height >= 160.0) {
        oscArea = safePicture;
    }

    for (UIButton* key in _hostKeys) {
        if (key.hidden) {
            continue;
        }
        CGRect paddedKey = CGRectInset(key.frame, -6.0, -6.0);
        if (!CGRectIntersectsRect(oscArea, paddedKey)) {
            continue;
        }
        CGFloat leftTrim = CGRectGetMaxX(paddedKey) - CGRectGetMinX(oscArea);
        CGFloat rightTrim = CGRectGetMaxX(oscArea) - CGRectGetMinX(paddedKey);
        CGFloat topTrim = CGRectGetMaxY(paddedKey) - CGRectGetMinY(oscArea);
        CGFloat bottomTrim = CGRectGetMaxY(oscArea) - CGRectGetMinY(paddedKey);

        CGFloat dLeft = CGRectGetMidX(paddedKey) - CGRectGetMinX(bounds);
        CGFloat dRight = CGRectGetMaxX(bounds) - CGRectGetMidX(paddedKey);
        CGFloat dTop = CGRectGetMidY(paddedKey) - CGRectGetMinY(bounds);
        CGFloat dBottom = CGRectGetMaxY(bounds) - CGRectGetMidY(paddedKey);
        CGFloat minEdgeDist = MIN(MIN(dLeft, dRight), MIN(dTop, dBottom));

        if (minEdgeDist == dLeft && leftTrim > 0 && leftTrim < oscArea.size.width - 100.0) {
            oscArea.origin.x += leftTrim;
            oscArea.size.width -= leftTrim;
        } else if (minEdgeDist == dRight && rightTrim > 0 && rightTrim < oscArea.size.width - 100.0) {
            oscArea.size.width -= rightTrim;
        } else if (minEdgeDist == dTop && topTrim > 0 && topTrim < oscArea.size.height - 100.0) {
            oscArea.origin.y += topTrim;
            oscArea.size.height -= topTrim;
        } else if (minEdgeDist == dBottom && bottomTrim > 0 && bottomTrim < oscArea.size.height - 100.0) {
            oscArea.size.height -= bottomTrim;
        }
    }

    CGRect oscInStream = CGRectIntersection([self.view convertRect:oscArea toView:_streamView], _streamView.bounds);
    if (!CGRectIsNull(oscInStream) && !CGRectIsEmpty(oscInStream)) {
        [_streamView setOnScreenControlsArea:oscInStream];
    }
}

// Places the keys as they are when shown
- (void)placeShownHostKeys {
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    NSString* placement = [AutoStreamSize hostKeysPlacementWithHostUUID:_streamConfig.hostUUID];
    CGFloat bottom = CGRectGetMaxY(bounds) - MAX(safe.bottom, HOST_KEY_GAP);
    CGFloat top = CGRectGetMinY(bounds) + MAX(safe.top, HOST_KEY_GAP);

    if ([placement isEqualToString:HOST_KEYS_SIDE]) {
        // One column down the trailing side, from the bottom up
        // This app's controls at the bottom, then the system keys, then the editing keys
        NSInteger count = _hostKeys.count;
        NSArray<NSArray<UIButton*>*>* groups = nil;
        for (; count > 0; count--) {
            groups = [self hostKeyGroupsOfFirst:count];
            NSInteger used = 0;
            for (NSArray* group in groups) {
                used += group.count > 0 ? 1 : 0;
            }
            if (count * HOST_KEY_SIZE + (count - used) * HOST_KEY_GAP + MAX(used - 1, 0) * HOST_KEY_GROUP_GAP <= bottom - top) {
                break;
            }
        }
        CGFloat keyTop = bottom - HOST_KEY_SIZE;
        for (NSArray<UIButton*>* group in (count > 0 ? groups : @[])) {
            for (UIButton* key in group) {
                [self placeHostKey:key atX:CGRectGetMaxX(_pictureArea) + AutoStreamSize.hostKeyBar / 2 y:keyTop];
                keyTop -= HOST_KEY_PITCH;
            }
            if (group.count > 0) {
                keyTop -= HOST_KEY_GROUP_GAP - HOST_KEY_GAP;
            }
        }
        return;
    }
    if ([placement isEqualToString:HOST_KEYS_BOTTOM]) {
        [self rowHostKeysCenteredAtY:CGRectGetMaxY(_pictureArea) + AutoStreamSize.hostKeyBar / 2];
        return;
    }

    if ([self hasUprightKeyStrips]) {
        [self layoutUprightHostKeys];
        return;
    }

    CGRect picture = [self hostKeyReferencePictureRect];
    CGFloat leftBar = CGRectGetMinX(picture) - CGRectGetMinX(bounds);
    CGFloat rightBar = CGRectGetMaxX(bounds) - CGRectGetMaxX(picture);
    CGFloat bottomBar = bottom - CGRectGetMaxY(picture);
    if (MIN(leftBar, rightBar) >= HOST_KEY_SIZE) {
        // A phone on its side has the Dynamic Island or notch at mid-height of one bar; keys there
        // go above and below it. The other bar's keys are grouped the same way, to match.
        BOOL isPhone = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone;
        CGFloat sideInset = MAX(safe.left, safe.right);
        BOOL hasCutout = isPhone && sideInset > 40 && bounds.size.width > bounds.size.height;
        CGFloat reach = sideInset >= HOST_KEY_ISLAND_INSET ? HOST_KEY_ISLAND_REACH : HOST_KEY_NOTCH_REACH;
        // The interface's landscape-right is the device turned so its top is on the left.
        UIInterfaceOrientation orientation = self.view.window.windowScene.interfaceOrientation;
        // Every key keeps its place on the device: the keys are laid out for the island on the
        // left, and turned half way round with the phone when it is on the right.
        BOOL islandLeft = hasCutout;
        BOOL islandRight = NO;
        BOOL turned = hasCutout && orientation == UIInterfaceOrientationLandscapeLeft;
        // Keep outermost keys clear of the rounded display corners on both top and bottom
        CGFloat cornerInset = MAX(safe.bottom, HOST_KEY_SIDEWAYS_HOME_INSET);
        CGFloat columnTop = hasCutout ? CGRectGetMinY(bounds) + cornerInset : MAX(top, CGRectGetMinY(bounds) + safe.bottom);
        CGFloat columnBottom = hasCutout ? CGRectGetMaxY(bounds) - cornerInset : bottom;
        CGFloat islandTop = CGRectGetMidY(bounds) - reach;
        CGFloat islandBottom = CGRectGetMidY(bounds) + reach;

        NSInteger leftSlots = [self columnCapacityFromTop:columnTop bottom:columnBottom
                                                islandTop:islandLeft ? islandTop : 0 islandBottom:islandLeft ? islandBottom : 0];
        NSInteger rightSlots = [self columnCapacityFromTop:columnTop bottom:columnBottom
                                                 islandTop:islandRight ? islandTop : 0 islandBottom:islandRight ? islandBottom : 0];
        NSArray<NSArray<UIButton*>*>* sides = [self hostKeysForLeft:leftSlots right:rightSlots];
        [self columnHostKeys:sides[0] x:CGRectGetMinX(bounds) + leftBar / 2 top:columnTop bottom:columnBottom
                   islandTop:islandLeft ? islandTop : 0 islandBottom:islandLeft ? islandBottom : 0 split:islandRight];
        [self columnHostKeys:sides[1] x:CGRectGetMaxX(bounds) - rightBar / 2 top:columnTop bottom:columnBottom
                   islandTop:islandRight ? islandTop : 0 islandBottom:islandRight ? islandBottom : 0 split:islandLeft];
        if (turned) {
            for (UIButton* key in _hostKeys) {
                if (!key.hidden) {
                    key.center = CGPointMake(CGRectGetMinX(bounds) + CGRectGetMaxX(bounds) - key.center.x,
                                             CGRectGetMinY(bounds) + CGRectGetMaxY(bounds) - key.center.y);
                }
            }
        }
    }
    else if (bottomBar >= HOST_KEY_SIZE) {
        [self rowHostKeysCenteredAtY:CGRectGetMaxY(picture) + bottomBar / 2];
    }
    else {
        for (UIButton* key in _hostKeys) {
            key.hidden = YES;
        }
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutStreamScreen];
}

// A phone flipped from one side straight to the other keeps its size and its safe area, so nothing
// else lays the screen out again, and the island would land on keys placed for the other side.
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    BOOL orientationFlip = (size.width > size.height) != (self.view.bounds.size.width > self.view.bounds.size.height);
    _inSizeTransition = YES;
    _pendingRotationReconnect = orientationFlip;
    _hostKeyLayoutDirty = YES;
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self layoutStreamScreen];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        self->_inSizeTransition = NO;
        self->_hostKeyLayoutDirty = YES;
        [self layoutStreamScreen];
        if (self->_hasLastKeyboardFrame) {
            [self applyKeyboardOverlap:[self keyboardOverlapForScreenFrame:self->_lastKeyboardEndFrameScreen]
                              duration:0.2
                               options:UIViewAnimationOptionBeginFromCurrentState];
        }
        if (self->_pendingRotationReconnect) {
            self->_pendingRotationReconnect = NO;
            if (self->_streamConfig.automaticResolution || self->_displayMovePending) {
                [self scheduleResizeCheckAfter:ROTATION_SETTLE_TIME];
            }
        }
    }];
}

// The same, in case the system turns the screen without a size transition
- (void)deviceOrientationChanged:(NSNotification*)notification {
    if (!UIDeviceOrientationIsValidInterfaceOrientation(UIDevice.currentDevice.orientation)) {
        return;
    }
    UIInterfaceOrientation beforeOrientation = self.view.window.windowScene.interfaceOrientation;
    [self layoutHostKeys];
    __weak StreamFrameViewController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        StreamFrameViewController* strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf->_tornDown) {
            return;
        }
        UIInterfaceOrientation currentOrientation = strongSelf.view.window.windowScene.interfaceOrientation;
        if (currentOrientation != beforeOrientation || currentOrientation != strongSelf->_lastHostKeyOrientation) {
            strongSelf->_hostKeyLayoutDirty = YES;
            [strongSelf layoutHostKeys];
        }
    });
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.view setNeedsLayout];
}

// With Automatic resolution, the stream follows the screen in any orientation; otherwise it's
// in landscape, as the app always has been
- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return _streamConfig.automaticResolution && ![self rotationLocked] ? UIInterfaceOrientationMaskAll : UIInterfaceOrientationMaskLandscape;
}

// The part of the picture inside the safe area, where the overlays go. The host keys are always
// outside the picture (in its black bars or in a bar it was shrunk to leave), so this keeps
// clear of them too.
- (CGRect)overlayArea {
    CGRect safe = UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets);
    CGRect area = CGRectIntersection(safe, [self pictureRect]);
    if (CGRectIsNull(area) || area.size.width < 240 || area.size.height < 120) {
        area = safe;
    }
    return CGRectInset(area, 12, 12);
}

- (void)layoutOverlays {
    CGRect area = [self overlayArea];
    // Statistics sit in the leading corner; a connection warning is centered, as before.
    // When on-screen controls are active, keep the stats panel inside their safe rect.
    CGRect statsArea = area;
    BOOL statsCentered = (_statsUpdateTimer == nil);
    if ([_streamView getCurrentOscState] != OnScreenControlsLevelOff) {
        CGRect oscSafe = [_streamView onScreenControlsSafeOverlayRect];
        if (!CGRectIsEmpty(oscSafe)) {
            CGRect safeInView = [self.view convertRect:oscSafe fromView:_streamView];
            CGRect intersection = CGRectIntersection(area, safeInView);
            if (!CGRectIsNull(intersection) && !CGRectIsEmpty(intersection)) {
                statsArea = intersection;
                statsCentered = YES;
            }
        }
    }
    [_statsPanel placeIn:statsArea centered:statsCentered];
    [_zoomBadge placeIn:area];
    [_hintView placeIn:area];
    [_resizeOverlay placeIn:area];
}

- (void)zoomToScale:(CGFloat)scale centeredAtViewPoint:(CGPoint)point {
    if (_scrollView == nil || _streamView.bounds.size.width <= 0 || _streamView.bounds.size.height <= 0) {
        return;
    }
    CGFloat clampedScale = MAX(_scrollView.minimumZoomScale, MIN(_scrollView.maximumZoomScale, scale));
    if (clampedScale <= 1.02) {
        [self resetZoom];
        return;
    }
    CGPoint targetInStream = [self.view convertPoint:point toView:_streamView];
    targetInStream.x = MAX(0, MIN(_streamView.bounds.size.width, targetInStream.x));
    targetInStream.y = MAX(0, MIN(_streamView.bounds.size.height, targetInStream.y));
    CGFloat width = _scrollView.bounds.size.width / clampedScale;
    CGFloat height = _scrollView.bounds.size.height / clampedScale;
    CGFloat x = MAX(0, MIN(_streamView.bounds.size.width - width, targetInStream.x - width / 2.0));
    CGFloat y = MAX(0, MIN(_streamView.bounds.size.height - height, targetInStream.y - height / 2.0));

    _zoomPanOverride = YES;
    _suppressZoomOverrideReset = YES;
    [self updateScrollGestures];
    [_scrollView zoomToRect:CGRectMake(x, y, width, height) animated:YES];
    [_zoomBadge updateWithScale:clampedScale];
    _lastZoomedForMenus = YES;
    [self refreshHostKeyMenus];
}

- (void)resetZoom {
    if (_scrollView == nil) {
        return;
    }
    _suppressZoomOverrideReset = NO;
    _zoomPanOverride = NO;
    if (_scrollView.zoomScale != 1.0) {
        [_scrollView setZoomScale:1.0 animated:YES];
    }
    [self updateScrollGestures];
    [_zoomBadge updateWithScale:1.0];
    _lastZoomedForMenus = NO;
    [self refreshHostKeyMenus];
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    CGFloat scale = scrollView.zoomScale;
    if (scale > 1.02) {
        _suppressZoomOverrideReset = NO;
        [_zoomBadge updateWithScale:scale];
    }
    else if (!_suppressZoomOverrideReset) {
        [_zoomBadge updateWithScale:scale];
        if (_zoomPanOverride) {
            _zoomPanOverride = NO;
            [self updateScrollGestures];
        }
    }
    [self layoutOverlays];
    BOOL zoomed = scale > 1.02;
    if (zoomed != _lastZoomedForMenus && (!_suppressZoomOverrideReset || zoomed)) {
        _lastZoomedForMenus = zoomed;
        [self refreshHostKeyMenus];
    }
}

- (void)scrollViewDidEndZooming:(UIScrollView *)scrollView withView:(UIView *)view atScale:(CGFloat)scale {
    _suppressZoomOverrideReset = NO;
    [_zoomBadge updateWithScale:scale];
    if (scale <= 1.02 && _zoomPanOverride) {
        _zoomPanOverride = NO;
        [self updateScrollGestures];
    }
    _lastZoomedForMenus = scale > 1.02;
    [self refreshHostKeyMenus];
}

- (void)pasteFromDeviceClipboardPressed {
    [_streamView pasteFromDeviceClipboard];
}

- (void)streamViewDidAttemptClipboardPaste:(BOOL)hadText {
    if (hadText) {
        [self showHints:@[@"Pasted from device clipboard"] symbols:@[@"doc.on.clipboard"]];
    }
    else {
        [self showHints:@[@"Device clipboard has no text to paste"] symbols:@[@"doc.on.clipboard"]];
    }
}

- (void)toggleStatsOverlay {
    if (_statsUpdateTimer != nil) {
        [_statsUpdateTimer invalidate];
        _statsUpdateTimer = nil;
        _settings.statsOverlay = NO;
        [_statsPanel hide];
        _lastOverlayText = nil;
    }
    else {
        _settings.statsOverlay = YES;
#if DEBUG
        if (self.previewState != nil) {
            _statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                               target:self
                                                             selector:@selector(updatePreviewStats)
                                                             userInfo:nil
                                                              repeats:YES];
            [self updatePreviewStats];
        }
        else
#endif
        {
            _statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                               target:self
                                                             selector:@selector(updateStatsOverlay)
                                                             userInfo:nil
                                                              repeats:YES];
            [self updateStatsOverlay];
        }
    }
    [self refreshHostKeyMenus];
}

- (void)reconnectDisplayManually {
    if (_reconnecting || _tornDown || _leaving) {
        return;
    }
    CGSize targetSize = _streamConfig.automaticResolution
        ? [self automaticPixelSize]
        : CGSizeMake(_streamConfig.width, _streamConfig.height);
    [self reconnectAtSize:targetSize withOverlayTitle:@"Reconnecting…"];
}

- (void)presentHostKeysEditor {
    Class editorClass = NSClassFromString(@"HostKeysEditorEntry");
    SEL selector = NSSelectorFromString(@"makeViewControllerWithIsMac:");
    if (editorClass != Nil && [editorClass respondsToSelector:selector]) {
        typedef UIViewController* (*MakeEditorFn)(id, SEL, BOOL);
        MakeEditorFn fn = (MakeEditorFn)[editorClass methodForSelector:selector];
        UIViewController* editorVC = fn(editorClass, selector, [self isMacHost]);
        if (editorVC != nil) {
            [self presentViewController:editorVC animated:YES completion:nil];
        }
    }
}

- (void)confirmQuitAppAndDisconnect {
    if (_quittingApp || _tornDown || _leaving) {
        return;
    }
    NSString* appName = _streamConfig.appName.length > 0 ? _streamConfig.appName : @"App";
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Quit %@?", appName]
                                                                   message:@"Unsaved progress in the running app may be lost."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak StreamFrameViewController* weakSelf = self;
    UIAlertAction* quitAction = [UIAlertAction actionWithTitle:@"Quit & Disconnect"
                                                         style:UIAlertActionStyleDestructive
                                                       handler:^(UIAlertAction* action) {
        [weakSelf quitAppAndDisconnect];
    }];
    [alert addAction:quitAction];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)quitAppAndDisconnect {
    if (_quittingApp || _tornDown || _leaving) {
        return;
    }
    _quittingApp = YES;
    [self showResizeOverlayWithTitle:@"Quitting…"];
#if DEBUG
    if (self.previewState != nil) {
        _quittingApp = NO;
        [self returnToMainFrame];
        return;
    }
#endif
    __weak StreamFrameViewController* weakSelf = self;
    NSString* host = _streamConfig.host;
    unsigned short httpsPort = _streamConfig.httpsPort;
    NSData* serverCert = _streamConfig.serverCert;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        HttpManager* hMan = [[HttpManager alloc] initWithAddress:host httpsPort:httpsPort serverCert:serverCert];
        HttpResponse* quitResponse = [[HttpResponse alloc] init];
        HttpRequest* quitRequest = [HttpRequest requestForResponse:quitResponse withUrlRequest:[hMan newQuitAppRequest]];
        [hMan executeRequestSynchronously:quitRequest];
        dispatch_async(dispatch_get_main_queue(), ^{
            StreamFrameViewController* strongSelf = weakSelf;
            if (strongSelf == nil || strongSelf->_tornDown) {
                return;
            }
            strongSelf->_quittingApp = NO;
            if (quitResponse.statusCode == 200) {
                [strongSelf returnToMainFrame];
            }
            else {
                [strongSelf->_resizeOverlay hide];
                NSString* msg = quitResponse.statusMessage.length > 0
                    ? quitResponse.statusMessage
                    : @"The host did not confirm quitting the app. Disconnect anyway?";
                UIAlertController* err = [UIAlertController alertControllerWithTitle:@"Couldn't Quit App"
                                                                             message:msg
                                                                      preferredStyle:UIAlertControllerStyleAlert];
                [err addAction:[UIAlertAction actionWithTitle:@"Stay Connected" style:UIAlertActionStyleCancel handler:nil]];
                [err addAction:[UIAlertAction actionWithTitle:@"Disconnect" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
                    [strongSelf returnToMainFrame];
                }]];
                [strongSelf presentViewController:err animated:YES completion:nil];
            }
        });
    });
}

- (void)hostKeyTouched {
    [_hostKeyFeedback impactOccurred];
}

// Presses the modifiers, taps the key, and releases them, off the main thread
- (void)sendHostShortcut:(short)key modifiers:(NSArray<NSNumber*>*)modifiers {
    dispatch_async(_shortcutQueue, ^{
        for (NSNumber* modifier in modifiers) {
            LiSendKeyboardEvent(modifier.shortValue, KEY_ACTION_DOWN, 0);
        }
        usleep(20 * 1000);
        LiSendKeyboardEvent(key, KEY_ACTION_DOWN, 0);
        usleep(50 * 1000);
        LiSendKeyboardEvent(key, KEY_ACTION_UP, 0);
        for (NSNumber* modifier in modifiers.reverseObjectEnumerator) {
            LiSendKeyboardEvent(modifier.shortValue, KEY_ACTION_UP, 0);
        }
    });
}

- (void)hostKeyboardPressed {
    [_streamView toggleKeyboard];
}

#pragma mark - Following the screen (Automatic resolution)

// The picture's area changed size. With Automatic resolution, once it has kept its new size for
// a moment, the stream reconnects at that size.
- (void)pictureAreaResized {
    if (!_streamConfig.automaticResolution && !_displayMovePending) {
        return;
    }
    if (_inSizeTransition) {
        return;
    }
    [self scheduleResizeCheck];
}

- (void)scheduleResizeCheck {
    [self scheduleResizeCheckAfter:RESIZE_SETTLE_TIME];
}

- (void)scheduleResizeCheckAfter:(NSTimeInterval)delay {
    NSUInteger generation = ++_resizeGeneration;
    __weak StreamFrameViewController* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        StreamFrameViewController* strongSelf = weakSelf;
        if (strongSelf != nil && generation == strongSelf->_resizeGeneration) {
            [strongSelf reconnectIfSizeChanged];
        }
    });
}

// A display was connected or disconnected. The picture's layers belong to one view, so the stream
// reconnects to move it, at the new display's size and rate when those are Automatic.
- (void)externalDisplayChanged:(NSNotification*)notification {
    if (_tornDown || _leaving) {
        return;
    }
    _displayMovePending = YES;
    [self scheduleResizeCheck];
}

// Sends the next connection's picture to a connected display, or back to this screen
- (void)useExternalDisplayIfConnected {
    UIView* host = [ExternalDisplay pictureView];
    _streamView.videoLayerHost = host;
    if (host == nil) {
        [ExternalDisplay hide];
        [_externalNotice removeFromSuperview];
        _externalNotice = nil;
        return;
    }
    if (_externalNotice == nil) {
        _externalNotice = [[ExternalDisplayNotice alloc] initWithFrame:CGRectZero];
        _externalNotice.translatesAutoresizingMaskIntoConstraints = NO;
        // Just above the stream view (or the scroll view it zooms in), under the keys and overlays
        UIView* below = _streamView;
        while (below.superview != nil && below.superview != self.view) {
            below = below.superview;
        }
        if (below.superview == self.view) {
            [self.view insertSubview:_externalNotice aboveSubview:below];
        }
        else {
            [self.view addSubview:_externalNotice];
        }
        UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [_externalNotice.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
            [_externalNotice.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
            [_externalNotice.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:80],
            [_externalNotice.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:16],
        ]];
    }
}

// The frame rate for the screen the picture is on
- (int)automaticFrameRate {
    if ([ExternalDisplay isConnected]) {
        return (int)[ExternalDisplay frameRate];
    }
    UIScreen* screen = self.view.window.screen ?: UIScreen.mainScreen;
    return (int)[AutoStreamSize frameRateWithStored:0 screen:screen];
}

// The stream's size for the screen as it is now
- (CGSize)automaticPixelSize {
    if ([ExternalDisplay isConnected]) {
        return [ExternalDisplay pixelSize];
    }
    CGFloat scale = self.view.window.screen.scale ?: self.traitCollection.displayScale;
    return [AutoStreamSize pixelSizeWithViewSize:self.view.bounds.size
                                        safeArea:self.view.safeAreaInsets
                                           scale:scale
                                    hostPlatform:_streamConfig.hostPlatform
                                        hostUUID:_streamConfig.hostUUID];
}

- (void)reconnectIfSizeChanged {
    // Only a stream that's showing its picture: while starting, the first frame checks again,
    // and a failure is left for the user to retry or close
    if ((!_streamConfig.automaticResolution && !_displayMovePending) || _tornDown || _leaving || !_pictureShown || _statusCard != nil) {
        return;
    }
    if (_reconnecting || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        // Picked up when the reconnect finishes, or when the app is active again
        _resizePending = YES;
        return;
    }
    CGSize size = _streamConfig.automaticResolution ? [self automaticPixelSize] : CGSizeMake(_streamConfig.width, _streamConfig.height);
    if ((int)size.width == _streamConfig.width && (int)size.height == _streamConfig.height && !_displayMovePending) {
        return;
    }
    [self reconnectAtSize:size];
}

// The bitrate for a stream of this size: the one suggested for it, unless one was set by hand
- (int)bitrateForWidth:(int)width height:(int)height frameRate:(int)frameRate {
    return (int)[SettingsBitrate streamKbpsForWidth:width height:height frameRate:frameRate];
}

// Stops the stream and starts it again as a resume of the same app at a new size, without
// leaving this screen. The last frame stays up under a small "Resizing" (or custom) card until
// the new picture arrives.
- (void)reconnectAtSize:(CGSize)size {
    [self reconnectAtSize:size withOverlayTitle:nil];
}

- (void)reconnectAtSize:(CGSize)size withOverlayTitle:(nullable NSString*)overlayTitle {
    int width = (int)size.width;
    int height = (int)size.height;
    int frameRate = _streamConfig.automaticFrameRate ? [self automaticFrameRate] : _streamConfig.frameRate;
    Log(LOG_I, @"Reconnecting at %dx%d %d FPS to follow the screen (was %dx%d %d FPS)",
        width, height, frameRate, _streamConfig.width, _streamConfig.height, _streamConfig.frameRate);
    _reconnecting = YES;
    _resizePending = NO;
    _displayMovePending = NO;

    // Nothing held down carries over to the new connection
    [_streamView cancelInputForReconnect];
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    [_statsPanel hide];

    _streamConfig.bitRate = [self bitrateForWidth:width height:height frameRate:frameRate];
    _streamConfig.width = width;
    _streamConfig.height = height;
    _streamConfig.frameRate = frameRate;
    [_streamView retireVideoLayers];
    [_streamView updateStreamAspectRatio];
    _hostKeyLayoutDirty = YES;
    [self useExternalDisplayIfConnected];
    [self showResizeOverlayWithTitle:overlayTitle];
    [self.view setNeedsLayout];

#if DEBUG
    if (self.previewState != nil) {
        // No host: show the new size as a new stream would
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            // As the new renderer makes its layer, at the stream view's size now
            [self addPreviewVideoLayer];
            [self videoContentShown];
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(updatePreviewStats)
                                                                     userInfo:nil repeats:YES];
            [self updatePreviewStats];
        });
        return;
    }
#endif

    [Connection beginReconnectAudioReuse];
    StreamManager* previous = _streamMan;
    StreamManager* next = [[StreamManager alloc] initWithConfig:self.streamConfig renderView:_streamView connectionCallbacks:self];
    next.fastReconnect = (_streamConfig.appVersion.length > 0 && _streamConfig.hostPlatform.length > 0);
    _streamMan = next;
    // Start the new stream once the old one is fully down, so the host never sees two at once
    [previous stopStreamWithCompletion:^{
        if (!self->_tornDown && self->_streamMan == next) {
            NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
            [opQueue addOperation:next];
        }
    }];
}

- (void)showResizeOverlay {
    [self showResizeOverlayWithTitle:nil];
}

- (void)showResizeOverlayWithTitle:(nullable NSString*)title {
    if (_resizeOverlay == nil) {
        _resizeOverlay = [[StreamResizeOverlay alloc] initWithFrame:CGRectZero];
        [self.view addSubview:_resizeOverlay];
    }
    [self.view bringSubviewToFront:_resizeOverlay];
    [_resizeOverlay showWithTitle:title];
    [self layoutOverlays];
}

// The new picture is up, or the reconnect failed
- (void)finishReconnect {
    [Connection endReconnectAudioReuse];
    if (!_reconnecting) {
        return;
    }
    _reconnecting = NO;
    _hostKeyLayoutDirty = YES;
    [_resizeOverlay hide];
    [_streamView removeRetiredVideoLayers];
    [self.view setNeedsLayout];
}

#endif

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return _streamView;
}

- (void)willMoveToParentViewController:(UIViewController *)parent {
    // Only cleanup when we're being destroyed
    if (parent == nil) {
        [self tearDownStream];
    }
}

- (void)tearDownStream {
#if !TARGET_OS_TV
    // Leaving from a navigation stack or from a modal presentation can both get here
    if (_tornDown) {
        return;
    }
    _tornDown = YES;
#endif
    {
        _leaving = YES;
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_statsUpdateTimer invalidate];
        _statsUpdateTimer = nil;
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
#if !TARGET_OS_TV
        _suspendedForBackground = NO;
        [self endBackgroundTaskIfNeeded];
        [Connection setAudioMuted:NO];
        [Connection endReconnectAudioReuse];
        _keyboardOverlap = 0.0;
        _rawKeyboardOverlap = 0.0;
        _hasLastKeyboardFrame = NO;
        _lastKeyboardEndFrameScreen = CGRectZero;
        _scrollView.contentInset = UIEdgeInsetsZero;
        _scrollView.contentOffset = CGPointZero;
        _scrollView.transform = CGAffineTransformIdentity;
        _resizeGeneration++;
        _reconnecting = NO;
        [_hintView hide];
        [_streamView tearDown];
        [self stopStreamForGood];
        [ExternalDisplay hide];
#else
        [_streamMan stopStream];
#endif
    }
}

#if !TARGET_OS_TV
- (void)endBackgroundTaskIfNeeded {
    if (_backgroundTaskId != UIBackgroundTaskInvalid) {
        UIBackgroundTaskIdentifier taskId = _backgroundTaskId;
        _backgroundTaskId = UIBackgroundTaskInvalid;
        [[UIApplication sharedApplication] endBackgroundTask:taskId];
    }
}

- (CGFloat)keyboardOverlapForScreenFrame:(CGRect)endFrameScreen {
    if (self.view.window == nil || CGRectIsEmpty(_pictureArea) || CGRectIsEmpty(endFrameScreen)) {
        return 0.0;
    }
    id<UICoordinateSpace> screenSpace = self.view.window.screen.coordinateSpace ?: [UIScreen mainScreen].coordinateSpace;
    CGRect keyboardFrame = [self.view convertRect:endFrameScreen fromCoordinateSpace:screenSpace];
    CGRect intersection = CGRectIntersection(_pictureArea, keyboardFrame);
    CGFloat maxUsefulOverlap = MAX(0.0, _pictureArea.size.height - 44.0);
    return (!CGRectIsNull(intersection) && intersection.size.height > 0)
        ? MAX(0.0, MIN(CGRectGetMaxY(_pictureArea) - CGRectGetMinY(intersection), maxUsefulOverlap))
        : 0.0;
}

- (void)applyKeyboardOverlap:(CGFloat)actualOverlap duration:(NSTimeInterval)duration options:(UIViewAnimationOptions)options {
    if (_scrollView == nil) {
        return;
    }
    _rawKeyboardOverlap = actualOverlap;
    CGFloat targetOverlap = [self keyboardShiftsScreenEnabled] ? actualOverlap : 0.0;

    if (targetOverlap <= 1.0) {
        if (_keyboardOverlap <= 0.0) {
            return;
        }
        _keyboardOverlap = 0.0;
        [self updateScrollGestures];
        CGFloat maxUninsetY = MAX(0.0, _scrollView.contentSize.height - _scrollView.bounds.size.height);
        CGFloat clampedY = MAX(0.0, MIN(_scrollView.contentOffset.y, maxUninsetY));
        if (duration <= 0.0) {
            _scrollView.contentInset = UIEdgeInsetsZero;
            _scrollView.contentOffset = CGPointMake(_scrollView.contentOffset.x, clampedY);
            return;
        }
        [UIView animateWithDuration:duration delay:0 options:options animations:^{
            self->_scrollView.contentOffset = CGPointMake(self->_scrollView.contentOffset.x, clampedY);
        } completion:^(BOOL finished) {
            if (self->_keyboardOverlap <= 0.0) {
                self->_scrollView.contentInset = UIEdgeInsetsZero;
            }
        }];
        return;
    }

    BOOL growing = (targetOverlap > _keyboardOverlap + 0.5);
    if (!growing && fabs(targetOverlap - _keyboardOverlap) < 2.0) {
        return;
    }

    CGFloat maxOffsetY = MAX(0.0, _scrollView.contentSize.height + targetOverlap - _scrollView.bounds.size.height);
    CGFloat targetOffsetY = _scrollView.contentOffset.y;
    if (growing) {
        CGFloat normY = ([_streamView hasLastDirectTouchPoint] && [_streamView lastDirectTouchAge] <= 60.0)
            ? [_streamView lastDirectTouchNormalizedY]
            : 0.85;
        CGFloat anchorContentY = normY * _scrollView.contentSize.height;
        CGFloat visibleHeight = MAX(0.0, _pictureArea.size.height - targetOverlap);
        CGFloat visibleBottomContentY = targetOffsetY + visibleHeight - 40.0;
        if (anchorContentY > visibleBottomContentY) {
            CGFloat desiredY = anchorContentY - (visibleHeight - 40.0);
            targetOffsetY = MAX(0.0, MIN(desiredY, maxOffsetY));
        }
    }
    else {
        targetOffsetY = MAX(0.0, MIN(targetOffsetY, maxOffsetY));
    }

    _keyboardOverlap = targetOverlap;
    [self updateScrollGestures];

    if (duration <= 0.0) {
        _scrollView.contentInset = UIEdgeInsetsMake(0, 0, targetOverlap, 0);
        _scrollView.contentOffset = CGPointMake(_scrollView.contentOffset.x, targetOffsetY);
        return;
    }

    if (growing) {
        _scrollView.contentInset = UIEdgeInsetsMake(0, 0, targetOverlap, 0);
        [UIView animateWithDuration:duration delay:0 options:options animations:^{
            self->_scrollView.contentOffset = CGPointMake(self->_scrollView.contentOffset.x, targetOffsetY);
        } completion:nil];
    }
    else {
        CGFloat nextOverlap = targetOverlap;
        [UIView animateWithDuration:duration delay:0 options:options animations:^{
            self->_scrollView.contentOffset = CGPointMake(self->_scrollView.contentOffset.x, targetOffsetY);
        } completion:^(BOOL finished) {
            if (fabs(self->_keyboardOverlap - nextOverlap) < 0.5) {
                self->_scrollView.contentInset = UIEdgeInsetsMake(0, 0, nextOverlap, 0);
            }
        }];
    }
}

- (void)keyboardWillChangeFrame:(NSNotification *)notification {
    if (_scrollView == nil || _tornDown || _leaving) {
        return;
    }
    CGRect endFrameScreen = [notification.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    _lastKeyboardEndFrameScreen = endFrameScreen;
    _hasLastKeyboardFrame = !CGRectIsEmpty(endFrameScreen);
    if (_inSizeTransition || self.view.window == nil || CGRectIsEmpty(_pictureArea)) {
        return;
    }
    CGFloat actualOverlap = [self keyboardOverlapForScreenFrame:endFrameScreen];
    if (actualOverlap <= 0.0) {
        _hasLastKeyboardFrame = NO;
    }

    NSTimeInterval duration = [notification.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    if (duration <= 0) {
        duration = 0.25;
    }
    UIViewAnimationCurve curve = (UIViewAnimationCurve)[notification.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState | ((UIViewAnimationOptions)curve << 16);
    [self applyKeyboardOverlap:actualOverlap duration:duration options:options];
}

- (void)keyboardWillHide:(NSNotification *)notification {
    if (_scrollView == nil) {
        return;
    }
    _hasLastKeyboardFrame = NO;
    _lastKeyboardEndFrameScreen = CGRectZero;
    NSTimeInterval duration = [notification.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    if (duration <= 0) {
        duration = 0.25;
    }
    UIViewAnimationCurve curve = (UIViewAnimationCurve)[notification.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState | ((UIViewAnimationOptions)curve << 16);
    [self applyKeyboardOverlap:0.0 duration:duration options:options];
}
#endif

- (void)updateStatsOverlay {
    NSString* overlayText = [self->_streamMan getStatsOverlayText];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateOverlayText:overlayText];
    });
}

- (void)updateOverlayText:(NSString*)text {
#if !TARGET_OS_TV
    _lastOverlayText = [text copy];
    if (text != nil) {
        if (_oscOverlayPresented) {
            return;
        }
        // Without the statistics timer, the only text here is a connection warning
        [_statsPanel showWithText:text warning:_statsUpdateTimer == nil];
        [self layoutOverlays];
    }
    else {
        [_statsPanel hide];
    }
#else
    if (_overlayView == nil) {
        _overlayView = [[UITextView alloc] init];
#if !TARGET_OS_TV
        [_overlayView setEditable:NO];
#endif
        [_overlayView setUserInteractionEnabled:NO];
        [_overlayView setSelectable:NO];
        [_overlayView setScrollEnabled:NO];
        
        // HACK: If not using stats overlay, center the text
        if (_statsUpdateTimer == nil) {
            [_overlayView setTextAlignment:NSTextAlignmentCenter];
        }
        
        [_overlayView setTextColor:[UIColor lightGrayColor]];
        [_overlayView setBackgroundColor:[UIColor blackColor]];
#if TARGET_OS_TV
        [_overlayView setFont:[UIFont systemFontOfSize:24]];
#else
        [_overlayView setFont:[UIFont systemFontOfSize:12]];
#endif
        [_overlayView setAlpha:0.5];
        [self.view addSubview:_overlayView];
    }
    
    if (text != nil) {
        // We set our bounds to the maximum width in order to work around a bug where
        // sizeToFit interacts badly with the UITextView's line breaks, causing the
        // width to get smaller and smaller each time as more line breaks are inserted.
        [_overlayView setBounds:CGRectMake(self.view.frame.origin.x,
                                           _overlayView.frame.origin.y,
                                           self.view.frame.size.width,
                                           _overlayView.frame.size.height)];
        [_overlayView setText:text];
        [_overlayView sizeToFit];
        [_overlayView setCenter:CGPointMake(self.view.frame.size.width / 2, _overlayView.frame.size.height / 2)];
        [_overlayView setHidden:NO];
    }
    else {
        [_overlayView setHidden:YES];
    }
#endif
}

- (void) returnToMainFrame {
    // The edge swipe, backgrounding, the end of the stream, and the card's buttons can all ask,
    // sometimes more than once; leave once
    if (_leaving) {
        return;
    }
    _leaving = YES;
#if !TARGET_OS_TV
    _resizeGeneration++;
    // Closing the keyboard lets go of held modifiers while the connection can still send that
    [_streamView closeKeyboard];
    [_streamView cancelAllNativeTouches];
    [_streamView resetOnScreenControls];
#endif
    
    // Reset display mode back to default
    [self updatePreferredDisplayMode:NO];
    
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
#if !TARGET_OS_TV
    if (self.navigationController == nil && self.presentingViewController != nil) {
        // Presented on its own rather than pushed: there's no stack to pop
        [self tearDownStream];
        [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    // Back to the screen the stream was started from: a computer's apps, or Computers for a
    // desktop connected to from there
    NSArray<UIViewController*>* stack = self.navigationController.viewControllers;
    NSUInteger index = [stack indexOfObject:self];
    if (index != NSNotFound && index > 0) {
        [self.navigationController popToViewController:stack[index - 1] animated:YES];
        return;
    }
#endif
    [self.navigationController popToRootViewControllerAnimated:YES];
}

#if !TARGET_OS_TV
// Stops the stream as this screen goes away. A stream still being set up (its computer asked for
// the app) has no connection to stop yet, and makes one once that's done; the connection's first
// callback stops it then (stopIfTornDown). Otherwise the stream manager, which holds this screen,
// is let go so neither is kept alive by the other.
- (void)stopStreamForGood {
    StreamManager* streamMan = _streamMan;
    [streamMan cancel];
    [streamMan stopStream];
    if (streamMan.isFinished) {
        // Its connection may still be waiting to be made on the main queue; stop it after that
        dispatch_async(dispatch_get_main_queue(), ^{
            [streamMan stopStream];
        });
        _streamMan = nil;
    }
}

// For callbacks that arrive after this screen went away. Returns whether it had.
- (BOOL)stopIfTornDown {
    if (!_tornDown) {
        return NO;
    }
    Log(LOG_I, @"Stopping a stream that started after its screen closed");
    [_streamMan stopStream];
    _streamMan = nil;
    return YES;
}

// Starts the same app again on a fresh stream screen, in this one's place, so everything is set
// up exactly as on the first try
- (void)retryStream {
    if (_leaving) {
        return;
    }
    _leaving = YES;
    _resizeGeneration++;
    Log(LOG_I, @"Retrying the stream");
    [_streamView closeKeyboard];
    [_streamView cancelAllNativeTouches];
    [self updatePreferredDisplayMode:NO];
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    
    StreamFrameViewController* fresh = [[StreamFrameViewController alloc] init];
    fresh.streamConfig = self.streamConfig;
#if DEBUG
    fresh.previewState = self.previewState == nil ? nil : @"starting";
#endif
    UINavigationController* navigation = self.navigationController;
    if (navigation != nil && [navigation.viewControllers containsObject:self]) {
        NSMutableArray<UIViewController*>* stack = [navigation.viewControllers mutableCopy];
        stack[[stack indexOfObject:self]] = fresh;
        // Taking this screen off the stack tears its stream down (willMoveToParentViewController)
        [navigation setViewControllers:stack animated:NO];
    }
    else if (self.presentingViewController != nil) {
        UIViewController* presenter = self.presentingViewController;
        [self tearDownStream];
        fresh.modalPresentationStyle = UIModalPresentationFullScreen;
        [presenter dismissViewControllerAnimated:NO completion:^{
            [presenter presentViewController:fresh animated:NO completion:nil];
        }];
    }
}

- (void)showStatusCard {
    if (_statusCard != nil) {
        [self.view bringSubviewToFront:_statusCard.viewController.view];
        return;
    }
    _statusCard = [[StreamStatusController alloc] initWithAppName:self.streamConfig.appName ?: @""];
    __weak StreamFrameViewController* weakSelf = self;
    _statusCard.onClose = ^{
        [weakSelf returnToMainFrame];
    };
    _statusCard.onRetry = ^{
        [weakSelf retryStream];
    };
    _statusCard.onHelp = ^{
        [Utils launchUrl:@"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"];
    };
    
    UIViewController* card = _statusCard.viewController;
    [self addChildViewController:card];
    card.view.frame = self.view.bounds;
    card.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:card.view];
    [card didMoveToParentViewController:self];
}

// Fades the starting card away once the picture shows, unless it's showing a failure
- (void)dismissStatusCard {
    if (_statusCard == nil || _statusCard.isShowingFailure) {
        return;
    }
    UIViewController* card = _statusCard.viewController;
    _statusCard = nil;
    [card willMoveToParentViewController:nil];
    [UIView animateWithDuration:0.3 animations:^{
        card.view.alpha = 0;
    } completion:^(BOOL finished) {
        [card.view removeFromSuperview];
        [card removeFromParentViewController];
    }];
}

- (void)showStage:(NSString*)stage {
    [self showStatusCard];
    [_statusCard showStage:stage];
}

- (void)showFailureWithTitle:(NSString*)title message:(NSString*)message canRetry:(BOOL)canRetry {
    [self finishReconnect];
    [_hintView hide];
    [self showStatusCard];
    [_statusCard showFailureWithTitle:title message:message canRetry:canRetry];
}

// Every hint goes through here, so Settings' Show Hints switch turns all of them off
- (void)showHints:(NSArray<NSString*>*)hints symbols:(NSArray<NSString*>*)symbols {
    if ([[NSUserDefaults standardUserDefaults] boolForKey:StreamPreferenceKeys.hintsHidden]) {
        return;
    }
    [_hintView showWithHints:hints symbols:symbols];
}

- (void)showHints {
    if (_shownHints) {
        return;
    }
    _shownHints = YES;
    [self showHints:@[@"Swipe in from the left edge to end the stream",
                               @"Tap with three fingers to show the keyboard"]
                     symbols:@[@"hand.draw", @"keyboard"]];
}
#else
// The Apple TV keeps its alert: it has no browser for the help link, and focus moves to the alert
- (void)showFailureWithTitle:(NSString*)title message:(NSString*)message canRetry:(BOOL)canRetry {
    // The starting state's spinner and words stay behind the alert otherwise
    [_spinner stopAnimating];
    _stageLabel.hidden = YES;
    _tipLabel.hidden = YES;
    
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    // A cancel action, so the remote's Menu (Back) button closes the alert and the stream too
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:^(UIAlertAction* action){
        [self returnToMainFrame];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
#endif

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    [_streamView cancelAllNativeTouches];
    [_streamView resetOnScreenControls];
#endif
    
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
    }
    
#if !TARGET_OS_TV
    // Terminate the stream if the app is inactive for 60 seconds
    Log(LOG_I, @"Starting inactivity termination timer");
    _inactivityTimer = [NSTimer scheduledTimerWithTimeInterval:60
                                                      target:self
                                                    selector:@selector(inactiveTimerExpired:)
                                                    userInfo:nil
                                                     repeats:NO];
#endif
}

- (void)inactiveTimerExpired:(NSTimer*)timer {
    Log(LOG_I, @"Terminating stream after inactivity");

    [self returnToMainFrame];
    
    _inactivityTimer = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    // Stop the background timer, since we're foregrounded again
    if (_inactivityTimer != nil) {
        Log(LOG_I, @"Stopping inactivity timer after becoming active again");
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
#if !TARGET_OS_TV
    if (_suspendedForBackground) {
        _suspendedForBackground = NO;
        [self endBackgroundTaskIfNeeded];
        NSTimeInterval elapsed = _backgroundEnteredAt != nil ? [[NSDate date] timeIntervalSinceDate:_backgroundEnteredAt] : DBL_MAX;
        _backgroundEnteredAt = nil;
        if (elapsed <= 120.0 && !_tornDown && !_leaving) {
            Log(LOG_I, @"Quick-resuming stream after %.1fs in background", elapsed);
            CGSize targetSize = _streamConfig.automaticResolution
                ? [self automaticPixelSize]
                : CGSizeMake(_streamConfig.width, _streamConfig.height);
            [self reconnectAtSize:targetSize withOverlayTitle:@"Reconnecting…"];
        }
        else {
            Log(LOG_I, @"Background duration (%.1fs) exceeded quick-resume window; closing stream", elapsed);
            [self returnToMainFrame];
        }
        return;
    }
    if (_resizePending && !_reconnecting) {
        _resizePending = NO;
        [self scheduleResizeCheck];
    }
#endif
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
#if !TARGET_OS_TV
    if ([HostOverridesStore quickResumeEnabled] && _pictureShown && !_leaving && !_tornDown && _statusCard == nil) {
        Log(LOG_I, @"Suspending stream for quick resume in background");
        _suspendedForBackground = YES;
        _backgroundEnteredAt = [NSDate date];
        [_streamView cancelInputForReconnect];
        [_statsUpdateTimer invalidate];
        _statsUpdateTimer = nil;
        [_statsPanel hide];
        [_streamView retireVideoLayers];
        [self endBackgroundTaskIfNeeded];
        __weak StreamFrameViewController* weakSelf = self;
        _backgroundTaskId = [application beginBackgroundTaskWithName:@"MoonlightQuickResumeStop" expirationHandler:^{
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf endBackgroundTaskIfNeeded];
            });
        }];
        StreamManager* streamMan = _streamMan;
        if (streamMan != nil) {
            [streamMan stopStreamWithCompletion:^{
                [weakSelf endBackgroundTaskIfNeeded];
            }];
        }
        else {
            [self endBackgroundTaskIfNeeded];
        }
        return;
    }
#endif

    Log(LOG_I, @"Terminating stream immediately for backgrounding");
    [self returnToMainFrame];
}

#if !TARGET_OS_TV
- (void)edgeSwiped:(UIScreenEdgePanGestureRecognizer*)recognizer {
    // The recognizer calls back for every movement of the swipe; leave on the first
    if (recognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }
    Log(LOG_I, @"User swiped to end stream");
    
    [self returnToMainFrame];
}
#endif

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_TV
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
#else
        if ([self stopIfTornDown]) {
            return;
        }
        // The card stays until the first frame of video replaces it; a reconnect at a new size
        // keeps its own smaller card
        if (!self->_reconnecting) {
            [self showStage:@"Waiting for the picture…"];
        }
#endif
        
        [self->_streamView showOnScreenControls];
        
#if !TARGET_OS_TV
        // Native multi-touch needs the raw touches, so the zoom and pan gestures have to go
        [self updateScrollGestures];
        // In either touch mode, for a host that says what system it runs
        if ([self hostHasKeys]) {
            [self addHostKeys];
            // The keys are added on top; keep the cards above them until the picture shows
            if (!self->_reconnecting) {
                [self showStatusCard];
            }
        }
        // The host may only now have said what system it runs, which can give the keys a bar
        self->_hostKeyLayoutDirty = YES;
        [self.view setNeedsLayout];
#endif
        
        [self->_controllerSupport connectionEstablished];
        
        if (self->_settings.statsOverlay && self->_statsUpdateTimer == nil) {
            self->_statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0f
                                                                       target:self
                                                                     selector:@selector(updateStatsOverlay)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
    });
}

- (void)connectionTerminated:(int)errorCode {
    Log(LOG_I, @"Connection terminated: %d", errorCode);
    
    unsigned int portFlags = LiGetPortFlagsFromTerminationErrorCode(errorCode);
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portFlags);
    
    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        if ([self stopIfTornDown] || self->_suspendedForBackground) {
            return;
        }
#endif
        [self showTerminationError:errorCode portFlags:portFlags portTestResults:portTestResults];
    });

    [_streamMan stopStream];
}

// What connectionTerminated shows, on the main thread
- (void)showTerminationError:(int)errorCode portFlags:(unsigned int)portFlags portTestResults:(unsigned int)portTestResults {
    // Allow the display to go to sleep now
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    
    NSString* title;
    NSString* message;
    
    if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
        title = @"Connection Error";
        message = @"Your device's network connection is blocking Moonlight. Streaming may not work while connected to this network.";
    }
    else {
        switch (errorCode) {
            case ML_ERROR_GRACEFUL_TERMINATION:
                [self returnToMainFrame];
                return;
                
            case ML_ERROR_NO_VIDEO_TRAFFIC:
                title = @"Connection Error";
                message = @"No video received from host.";
                if (portFlags != 0) {
                    char failingPorts[256];
                    LiStringifyPortFlags(portFlags, "\n", failingPorts, sizeof(failingPorts));
                    message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
                }
                break;
                
            case ML_ERROR_NO_VIDEO_FRAME:
                title = @"Connection Error";
                message = @"Your network connection isn't performing well. Reduce your video bitrate setting or try a faster connection.";
                break;
                
            case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
            case ML_ERROR_PROTECTED_CONTENT:
                title = @"Connection Error";
                message = @"Something went wrong on your host PC when starting the stream.\n\nMake sure you don't have any DRM-protected content open on your host PC. You can also try restarting your host PC.\n\nIf the issue persists, try reinstalling your GPU drivers and GeForce Experience.";
                break;
                
            case ML_ERROR_FRAME_CONVERSION:
                title = @"Connection Error";
                message = @"The host PC reported a fatal video encoding error.\n\nTry disabling HDR mode, changing the streaming resolution, or changing your host PC's display resolution.";
                break;
                
            default:
            {
                NSString* errorString;
                if (abs(errorCode) > 1000) {
                    // We'll assume large errors are hex values
                    errorString = [NSString stringWithFormat:@"%08X", (uint32_t)errorCode];
                }
                else {
                    // Smaller values will just be printed as decimal (probably errno.h values)
                    errorString = [NSString stringWithFormat:@"%d", errorCode];
                }
                
                title = @"Connection Terminated";
                message = [NSString stringWithFormat: @"The connection was terminated\n\nError code: %@", errorString];
                break;
            }
        }
    }
    
#if !TARGET_OS_TV
    // The statistics stop with the stream
    [_statsUpdateTimer invalidate];
    _statsUpdateTimer = nil;
    [_statsPanel hide];
#endif
    [self showFailureWithTitle:title message:message canRetry:YES];
}

- (void) stageStarting:(const char*)stageName {
    Log(LOG_I, @"Starting %s", stageName);
    dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_TV
        NSString* lowerCase = [NSString stringWithFormat:@"%s in progress...", stageName];
        NSString* titleCase = [[[lowerCase substringToIndex:1] uppercaseString] stringByAppendingString:[lowerCase substringFromIndex:1]];
        [self->_stageLabel setText:titleCase];
        [self->_stageLabel sizeToFit];
        self->_stageLabel.center = CGPointMake(self.view.frame.size.width / 2, self->_stageLabel.center.y);
#else
        if ([self stopIfTornDown] || self->_reconnecting) {
            return;
        }
        [self showStage:[StreamStatusController describeStage:[NSString stringWithUTF8String:stageName]]];
#endif
    });
}

- (void) stageComplete:(const char*)stageName {
}

- (void) stageFailed:(const char*)stageName withError:(int)errorCode portTestFlags:(int)portTestFlags {
    Log(LOG_I, @"Stage %s failed: %d", stageName, errorCode);
    
    unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443, portTestFlags);
    NSString* stage = [NSString stringWithUTF8String:stageName];

    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        if ([self stopIfTornDown]) {
            return;
        }
#endif
        [self showStageFailure:stage error:errorCode portTestFlags:portTestFlags portTestResults:portTestResults];
    });
    
    [_streamMan stopStream];
}

// What stageFailed shows, on the main thread
- (void)showStageFailure:(NSString*)stageName error:(int)errorCode portTestFlags:(int)portTestFlags portTestResults:(unsigned int)portTestResults {
    // Allow the display to go to sleep now
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    
    NSString* message = [NSString stringWithFormat:@"%@ failed with error %d", stageName, errorCode];
    if (portTestFlags != 0) {
        char failingPorts[256];
        LiStringifyPortFlags(portTestFlags, "\n", failingPorts, sizeof(failingPorts));
        message = [message stringByAppendingString:[NSString stringWithFormat:@"\n\nCheck your firewall and port forwarding rules for port(s):\n%s", failingPorts]];
    }
    if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
        message = [message stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
    }
    
    [self showFailureWithTitle:@"Connection Failed" message:message canRetry:YES];
}

- (void) launchFailed:(NSString*)message {
    Log(LOG_I, @"Launch failed: %@", message);
    
    dispatch_async(dispatch_get_main_queue(), ^{
#if !TARGET_OS_TV
        if ([self stopIfTornDown]) {
            return;
        }
#endif
        // Allow the display to go to sleep now
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        
        // Trying again can't help a computer that isn't paired or a GPU that can't encode over 4K
        BOOL canRetry = ![message isEqualToString:@"Device not paired to PC"] &&
                        ![message isEqualToString:@"Your host PC's GPU doesn't support streaming video resolutions over 4K."];
        [self showFailureWithTitle:@"Connection Error" message:message canRetry:canRetry];
    });
}

- (void)rumble:(unsigned short)controllerNumber lowFreqMotor:(unsigned short)lowFreqMotor highFreqMotor:(unsigned short)highFreqMotor {
    Log(LOG_I, @"Rumble on gamepad %d: %04x %04x", controllerNumber, lowFreqMotor, highFreqMotor);
    
    [_controllerSupport rumble:controllerNumber lowFreqMotor:lowFreqMotor highFreqMotor:highFreqMotor];
}

- (void) rumbleTriggers:(uint16_t)controllerNumber leftTrigger:(uint16_t)leftTrigger rightTrigger:(uint16_t)rightTrigger {
    Log(LOG_I, @"Trigger rumble on gamepad %d: %04x %04x", controllerNumber, leftTrigger, rightTrigger);
    
    [_controllerSupport rumbleTriggers:controllerNumber leftTrigger:leftTrigger rightTrigger:rightTrigger];
}

- (void) setMotionEventState:(uint16_t)controllerNumber motionType:(uint8_t)motionType reportRateHz:(uint16_t)reportRateHz {
    Log(LOG_I, @"Set motion state on gamepad %d: %02x %u Hz", controllerNumber, motionType, reportRateHz);
    
    [_controllerSupport setMotionEventState:controllerNumber motionType:motionType reportRateHz:reportRateHz];
}

- (void) setControllerLed:(uint16_t)controllerNumber r:(uint8_t)r g:(uint8_t)g b:(uint8_t)b {
    Log(LOG_I, @"Set controller LED on gamepad %d: l%02x%02x%02x", controllerNumber, r, g, b);
    
    [_controllerSupport setControllerLed:controllerNumber r:r g:g b:b];
}

- (void)connectionStatusUpdate:(int)status {
    Log(LOG_W, @"Connection status update: %d", status);

    // The stats overlay takes precedence over these warnings
    if (_statsUpdateTimer != nil) {
        return;
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (status) {
            case CONN_STATUS_OKAY:
                [self updateOverlayText:nil];
                break;
                
            case CONN_STATUS_POOR:
                if (self->_streamConfig.bitRate > 5000) {
                    [self updateOverlayText:@"Slow connection to PC\nReduce your bitrate"];
                }
                else {
                    [self updateOverlayText:@"Poor connection to PC"];
                }
                break;
        }
    });
}

- (void) updatePreferredDisplayMode:(BOOL)streamActive {
#if TARGET_OS_TV
    if (@available(tvOS 11.2, *)) {
        UIWindow* window = [[[UIApplication sharedApplication] delegate] window];
        AVDisplayManager* displayManager = [window avDisplayManager];
        
        // This logic comes from Kodi and MrMC
        if (streamActive) {
            int dynamicRange;
            
            if (LiGetCurrentHostDisplayHdrMode()) {
                dynamicRange = 2; // HDR10
            }
            else {
                dynamicRange = 0; // SDR
            }
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:(float)self.streamConfig.frameRate
                                                                              videoDynamicRange:dynamicRange];
            displayManager.preferredDisplayCriteria = displayCriteria;
        }
        else {
            // Switch back to the default display mode
            displayManager.preferredDisplayCriteria = nil;
        }
    }
#endif
}

- (void) setHdrMode:(bool)enabled {
    Log(LOG_I, @"HDR is now: %s", enabled ? "active" : "inactive");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updatePreferredDisplayMode:YES];
    });
}

- (void) videoContentShown {
#if TARGET_OS_TV
    [_spinner stopAnimating];
#else
    // Called for every key frame; only the first one of a stream changes anything
    if (_reconnecting) {
        [self finishReconnect];
        if (_resizePending) {
            // The screen changed size again while reconnecting
            _resizePending = NO;
            [self scheduleResizeCheck];
        }
    }
    [self dismissStatusCard];
    if (_statusCard == nil) {
        [self showHints];
        if (!_pictureShown) {
            _pictureShown = YES;
            // The screen may have turned while the stream started
            [self pictureAreaResized];
        }
    }
#endif
    [self.view setBackgroundColor:[UIColor blackColor]];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    // Dispose of any resources that can be recreated.
}

- (void)gamepadPresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)mousePresenceChanged {
#if !TARGET_OS_TV
    if (@available(iOS 14.0, *)) {
        [self setNeedsUpdateOfPrefersPointerLocked];
    }
#endif
}

- (void) streamExitRequested {
    Log(LOG_I, @"Gamepad combo requested stream exit");
    
    [self returnToMainFrame];
}

- (void)userInteractionBegan {
    // Disable hiding home bar when user is interacting.
    // iOS will force it to be shown anyway, but it will
    // also discard our edges deferring system gestures unless
    // we willingly give up home bar hiding preference.
    _userIsInteracting = YES;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

- (void)userInteractionEnded {
    // Enable home bar hiding again if conditions allow
    _userIsInteracting = NO;
#if !TARGET_OS_TV
    if (@available(iOS 11.0, *)) {
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
#endif
}

#if !TARGET_OS_TV
// Require a confirmation when streaming to activate a system gesture
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    return UIRectEdgeAll;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    if ([_controllerSupport getConnectedGamepadCount] > 0 &&
        [_streamView getCurrentOscState] == OnScreenControlsLevelOff &&
        _userIsInteracting == NO) {
        // Autohide the home bar when a gamepad is connected
        // and the on-screen controls are disabled. We can't
        // do this all the time because any touch on the display
        // will cause the home indicator to reappear, and our
        // preferredScreenEdgesDeferringSystemGestures will also
        // be suppressed (leading to possible errant exits of the
        // stream).
        return YES;
    }
    
    return NO;
}

- (BOOL)prefersPointerLocked {
    // Pointer lock breaks the UIKit mouse APIs, which is a problem because
    // GCMouse is horribly broken on iOS 14.0 for certain mice. Only lock
    // the cursor if there is a GCMouse present.
    return [GCMouse mice].count > 0;
}
#endif

#if DEBUG && !TARGET_OS_TV
#pragma mark - Preview (debug builds only)

// Launch with -MLStreamPreview <state> to see this screen without a computer:
//   starting   the starting card at a stage
//   failed     the card after a stream ends with no video (an error that carries guidance)
//   stagefail  the card after a stage of starting fails
//   streaming  a stand-in picture with the statistics panel and the hints
//   warning    the slow-connection warning in place of the statistics
//   keyboard   streaming with the keyboard open and a modifier held
//   switch     streaming, then a switch of touch mode two seconds in
// Options:
//   -MLStreamPreviewHost macos|windows   the host, and with it the host keys (default macos)
//   -MLStreamPreviewTouch touchpad       start in Touchpad mode rather than Touchscreen
//   -MLStreamPreviewPush YES             push onto the navigation stack, as a real stream is,
//                                        rather than presenting over it
//   -MLStreamPreviewAutomatic YES        Automatic resolution: sized to the screen, in any
//                                        orientation, and "reconnecting" when the size changes
//   -MLStreamPreviewTurn YES             turn the screen on its side 3 s in and upright 9 s in
//   -MLStreamPreviewOrientation left|right|portrait   turn the screen that way 1 s in (left
//                                        puts the device's top, and its Dynamic Island, on the right)
//   -MLStreamPreviewCycles <n>           leave 4 s in and come back, n times
//   -MLStreamPreviewKeysHidden YES|NO    hide or show the host keys first (saved, as the menu does)
//   -MLStreamPreviewPlacement bars|bottom|side   choose where the keys go first (saved)
//   -MLStreamPreviewOSC full|simple|settings|off   show on-screen game controls or their customizer
//   -MLStreamPreviewFourFinger YES       act on a four-finger tap 3 s in and again 8 s in
// The preview never saves a touch mode or on-screen controls level.
+ (void)load {
    __block id observer = [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification* note) {
        [[NSNotificationCenter defaultCenter] removeObserver:observer];
        observer = nil;  // The block held it, and it held the block
        NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
        NSString* state = [defaults stringForKey:@"MLStreamPreview"];
        if (state.length > 0) {
            if ([defaults objectForKey:@"MLStreamPreviewKeysHidden"] != nil) {
                [defaults setBool:[defaults boolForKey:@"MLStreamPreviewKeysHidden"] forKey:StreamPreferenceKeys.hostKeysHidden];
            }
            NSString* placement = [defaults stringForKey:@"MLStreamPreviewPlacement"];
            if (placement != nil) {
                [defaults setObject:placement forKey:StreamPreferenceKeys.hostKeysPlacement];
            }
            [self presentPreviewWhenReady:state attempts:40];
        }
    }];
}

// Waits for the first screen to be on screen and settled, then covers it
+ (void)presentPreviewWhenReady:(NSString*)state attempts:(int)attempts {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] && scene.activationState == UISceneActivationStateForegroundActive &&
                ((UIWindowScene*)scene).keyWindow.rootViewController.viewIfLoaded.window != nil &&
                // Not over the computers screen's own loading overlay, whose dismissal would take the preview with it
                ((UIWindowScene*)scene).keyWindow.rootViewController.presentedViewController == nil) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self presentPreview:state inScene:(UIWindowScene*)scene];
                });
                return;
            }
        }
        if (attempts > 0) {
            [self presentPreviewWhenReady:state attempts:attempts - 1];
        }
    });
}

+ (void)presentPreview:(NSString*)state inScene:(UIWindowScene*)scene {
    UIViewController* top = scene.keyWindow.rootViewController;
    while (top.presentedViewController != nil) {
        top = top.presentedViewController;
    }
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSString* host = [defaults stringForKey:@"MLStreamPreviewHost"] ?: @"macos";

    StreamConfiguration* config = [[StreamConfiguration alloc] init];
    config.appName = @"Desktop";
    config.width = 1920;
    config.height = 1080;
    config.frameRate = 60;
    config.bitRate = 20000;
    config.hostPlatform = host;
    if ([defaults boolForKey:@"MLStreamPreviewAutomatic"]) {
        // As the Computers screen resolves Automatic, for the window as it is now
        CGSize size = [AutoStreamSize pixelSizeWithWindow:scene.keyWindow hostPlatform:host];
        config.width = (int)size.width;
        config.height = (int)size.height;
        config.automaticResolution = YES;
    }

    StreamFrameViewController* stream = [[StreamFrameViewController alloc] init];
    stream.streamConfig = config;
    stream.previewState = state;
    stream.modalPresentationStyle = UIModalPresentationFullScreen;
    Log(LOG_I, @"Previewing the stream screen (%@) at %dx%d over %@", state, config.width, config.height, top);
    if ([defaults boolForKey:@"MLStreamPreviewPush"] && [top isKindOfClass:[UINavigationController class]]) {
        [(UINavigationController*)top pushViewController:stream animated:YES];
        return;
    }
    [top presentViewController:stream animated:NO completion:nil];
}

- (void)dealloc {
    Log(LOG_I, @"Stream screen released");
}


- (void)applyPreviewState {
    NSString* state = self.previewState;
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    // StreamView read the saved mode; the preview's own choice wins
    [_streamView setAbsoluteTouchMode:_settings.absoluteTouchMode];
    [self schedulePreviewEvents];
    if ([state isEqualToString:@"starting"]) {
        [self showStage:[StreamStatusController describeStage:@"RTSP handshake"]];
        return;
    }
    if ([state isEqualToString:@"failed"]) {
        [self showTerminationError:ML_ERROR_NO_VIDEO_TRAFFIC
                         portFlags:LiGetPortFlagsFromTerminationErrorCode(ML_ERROR_NO_VIDEO_TRAFFIC)
                   portTestResults:ML_TEST_RESULT_INCONCLUSIVE];
        return;
    }
    if ([state isEqualToString:@"stagefail"]) {
        [self showStageFailure:@"RTSP handshake" error:10060
                 portTestFlags:LiGetPortFlagsFromStage(STAGE_RTSP_HANDSHAKE)
               portTestResults:ML_TEST_RESULT_INCONCLUSIVE];
        return;
    }

    // Everything else streams: a stand-in for the renderer's video layer, made the way the
    // renderer makes its own (at the stream view's size at that moment), with the host keys
    // where they'd be. Only the stream screen's own layout resizes it afterward.
    [self addPreviewVideoLayer];
    NSString* previewOSC = [defaults stringForKey:@"MLStreamPreviewOSC"];
    if (previewOSC.length > 0) {
        [_streamView showOnScreenControls];
        if ([previewOSC isEqualToString:@"off"]) {
            [_streamView setOnScreenControlsLevel:OnScreenControlsLevelOff];
        }
        else if ([previewOSC isEqualToString:@"simple"]) {
            [_streamView setOnScreenControlsLevel:OnScreenControlsLevelSimple];
        }
        else if ([previewOSC isEqualToString:@"full"] || [previewOSC isEqualToString:@"settings"]) {
            [_streamView setOnScreenControlsLevel:OnScreenControlsLevelFull];
        }
    }
    [self updateScrollGestures];
    [self addHostKeys];
    [self videoContentShown];
    [self.view setNeedsLayout];

    if ([previewOSC isEqualToString:@"settings"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.view layoutIfNeeded];
            [self->_streamView showOnScreenControlsCustomizer];
        });
    }

    if ([state isEqualToString:@"switch"]) {
        // Switch modes partway in, as the Touch Mode key does
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self touchModeKeyPressed];
        });
    }

    if ([state isEqualToString:@"warning"]) {
        [self connectionStatusUpdate:CONN_STATUS_POOR];
    }
    else {
        _statsUpdateTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(updatePreviewStats)
                                                           userInfo:nil repeats:YES];
        [self updatePreviewStats];
    }
    if ([state isEqualToString:@"keyboard"]) {
        // Hold Command on a Mac host, the Windows key on a Windows host (the same key code)
        // Once the presentation has settled, so the keyboard can take focus
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self->_streamView previewKeyboardHoldingKeyCode:0x5B];
        });
    }
    if ([defaults boolForKey:@"MLStreamPreviewFourFinger"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self fourFingerTapRecognized];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self fourFingerTapRecognized];
        });
    }
}

// Turning the screen, and leaving and coming back, as asked
- (void)schedulePreviewEvents {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    __weak StreamFrameViewController* weakSelf = self;
    if ([defaults boolForKey:@"MLStreamPreviewTurn"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf requestPreviewOrientations:UIInterfaceOrientationMaskLandscapeRight];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(9.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf requestPreviewOrientations:UIInterfaceOrientationMaskPortrait];
        });
    }
    NSDictionary<NSString*, NSNumber*>* orientations = @{@"left": @(UIInterfaceOrientationMaskLandscapeLeft),
                                                         @"right": @(UIInterfaceOrientationMaskLandscapeRight),
                                                         @"portrait": @(UIInterfaceOrientationMaskPortrait)};
    NSNumber* orientation = orientations[[defaults stringForKey:@"MLStreamPreviewOrientation"] ?: @""];
    if (orientation != nil) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf requestPreviewOrientations:orientation.unsignedIntegerValue];
        });
    }
    static NSInteger cyclesDone;
    if (cyclesDone < [defaults integerForKey:@"MLStreamPreviewCycles"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            StreamFrameViewController* stream = weakSelf;
            UIWindowScene* scene = stream.view.window.windowScene;
            if (stream == nil || scene == nil) {
                return;
            }
            cyclesDone++;
            Log(LOG_I, @"Preview: leaving the stream (%ld)", (long)cyclesDone);
            NSString* state = stream.previewState;
            [stream returnToMainFrame];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                Log(LOG_I, @"Preview: entering again");
                [StreamFrameViewController presentPreview:state inScene:scene];
            });
        });
    }
}

- (void)requestPreviewOrientations:(UIInterfaceOrientationMask)orientations {
    UIWindowScene* scene = self.view.window.windowScene;
    Log(LOG_I, @"Preview: turning the screen");
    [scene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:orientations]
                                   errorHandler:^(NSError* error) {
        Log(LOG_W, @"Preview: the screen didn't turn: %@", error);
    }];
}

- (void)addPreviewVideoLayer {
    AVSampleBufferDisplayLayer* layer = [[MLPreviewVideoLayer alloc] init];
    CGSize video = [_streamView getVideoAreaSize];
    layer.position = CGPointMake(CGRectGetMidX(_streamView.bounds), CGRectGetMidY(_streamView.bounds));
    layer.bounds = CGRectMake(0, 0, video.width, video.height);
    [_streamView.layer addSublayer:layer];
}

- (void)updatePreviewStats {
    static int tick;
    tick++;
    [self updateOverlayText:[NSString stringWithFormat:@"Video stream: %dx%d %.2f FPS (Codec: HEVC)\nFrames dropped by your network connection: 0.%02d%%\nAverage network latency: %d ms (variance: 1 ms)\nHost processing latency min/max/avg: 0.8/2.1/1.2 ms",
                             _streamConfig.width, _streamConfig.height, 59.9 + (tick % 3) * 0.04, tick % 17, 3 + tick % 2]];
}
#endif

@end
