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

#if DEBUG && !TARGET_OS_TV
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
    BOOL _shownHints;
    BOOL _tornDown;
#endif
    StreamView *_streamView;
    UIScrollView *_scrollView;
    BOOL _userIsInteracting;
    CGSize _keyboardSize;
    
#if !TARGET_OS_TV
    UIScreenEdgePanGestureRecognizer *_exitSwipeRecognizer;
    NSArray<UIButton*> *_leftHostKeys;   // Nearest the thumb first
    NSArray<UIButton*> *_rightHostKeys;
    dispatch_queue_t _shortcutQueue;
    UIImpactFeedbackGenerator *_hostKeyFeedback;
    BOOL _managesStreamFrame;  // The picture was shrunk to leave a bar for the host keys
    UIButton *_touchModeKey;
#endif
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    
#if !TARGET_OS_TV
    [[self revealViewController] setPrimaryViewController:self];
#endif
}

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
    
    _controllerSupport = [[ControllerSupport alloc] initWithConfig:self.streamConfig delegate:self];
    _inactivityTimer = nil;
    
    _streamView = [[StreamView alloc] initWithFrame:self.view.frame];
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
    _exitSwipeRecognizer = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped)];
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
        _streamMan = [[StreamManager alloc] initWithConfig:self.streamConfig
                                                renderView:_streamView
                                       connectionCallbacks:self];
        NSOperationQueue* opQueue = [[NSOperationQueue alloc] init];
        [opQueue addOperation:_streamMan];
    }
    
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

#if 0
    // FIXME: This doesn't work reliably on iPad for some reason. Showing and hiding the keyboard
    // several times in a row will not correctly restore the state of the UIScrollView.
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillShow:)
                                                 name: UIKeyboardWillShowNotification
                                               object: nil];
    
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(keyboardWillHide:)
                                                 name: UIKeyboardWillHideNotification
                                               object: nil];
#endif
    
    // Only enable scroll and zoom in absolute touch mode
    if (_settings.absoluteTouchMode) {
        _scrollView = [[UIScrollView alloc] initWithFrame:self.view.frame];
#if !TARGET_OS_TV
        // Two fingers scroll the host (see AbsoluteTouchHandler), so panning the zoomed view takes three
        [_scrollView.panGestureRecognizer setMinimumNumberOfTouches:3];
#endif
        [_scrollView setShowsHorizontalScrollIndicator:NO];
        [_scrollView setShowsVerticalScrollIndicator:NO];
        [_scrollView setDelegate:self];
        [_scrollView setMaximumZoomScale:10.0f];
        
        // Add StreamView inside a UIScrollView for absolute mode
        [_scrollView addSubview:_streamView];
        [self.view addSubview:_scrollView];
    }
    else {
        // Add StreamView directly in relative mode
        [self.view addSubview:_streamView];
    }
    
#if TARGET_OS_TV
    [self.view addSubview:_stageLabel];
    [self.view addSubview:_spinner];
    [self.view addSubview:_tipLabel];
#else
    // Above the picture, below the host keys and the card
    _statsPanel = [[StreamStatsPanel alloc] initWithFrame:CGRectZero];
    [self.view addSubview:_statsPanel];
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
#define VK_C 0x43
#define VK_D 0x44
#define VK_S 0x53
#define VK_V 0x56
#define VK_Z 0x5A
#define VK_LWIN 0x5B
#define VK_F3 0x72
#define VK_F8 0x77
#define VK_LCONTROL 0xA2

#define HOST_KEY_SIZE 44.0
#define HOST_KEY_GAP 6.0   // Eight keys fit one bar of a phone on its side: 8 x 44 + 7 x 6 = 394 of 403 points
#define HOST_KEY_ISLAND_REACH 70.0  // Half the Dynamic Island's length along the edge, with a margin
#define HOST_KEY_BAR (HOST_KEY_SIZE + HOST_KEY_GAP)

// Where the host keys go, kept in the user defaults
#define HOST_KEYS_PLACEMENT_KEY @"hostKeysPlacement"
#define HOST_KEYS_IN_BARS @"bars"      // In the black bars the picture leaves, if any
#define HOST_KEYS_BOTTOM @"bottom"     // In a bar kept free along the bottom
#define HOST_KEYS_SIDE @"side"         // In a bar kept free down the trailing side

// The Touch Mode key shows the mode it's in
#define TOUCHSCREEN_SYMBOL @"hand.point.up.left"
#define TOUCHPAD_SYMBOL @"rectangle.and.hand.point.up.left"

- (BOOL)hostHasKeys {
    // Each host system has its own shortcuts, so a host that doesn't say what it is gets no keys.
    // Both touch modes get them: the Touch Mode key is the way back from either one.
    NSString* platform = _streamConfig.hostPlatform;
    return [platform isEqualToString:@"macos"] || [platform isEqualToString:@"windows"];
}

- (NSString*)hostKeysPlacement {
    NSString* saved = [[NSUserDefaults standardUserDefaults] stringForKey:HOST_KEYS_PLACEMENT_KEY];
    if ([@[HOST_KEYS_IN_BARS, HOST_KEYS_BOTTOM, HOST_KEYS_SIDE] containsObject:saved]) {
        return saved;
    }
    // An iPad's picture usually fills its screen, so it gets a bar; a phone's leaves bars beside it
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? HOST_KEYS_BOTTOM : HOST_KEYS_IN_BARS;
}

// The edge of the screen kept free of the picture for the keys
- (UIEdgeInsets)hostKeyBarInsets {
    if (![self hostHasKeys]) {
        return UIEdgeInsetsZero;
    }
    UIEdgeInsets safe = self.view.safeAreaInsets;
    NSString* placement = [self hostKeysPlacement];
    if ([placement isEqualToString:HOST_KEYS_BOTTOM]) {
        return UIEdgeInsetsMake(0, 0, HOST_KEY_BAR + safe.bottom, 0);
    }
    if ([placement isEqualToString:HOST_KEYS_SIDE]) {
        return UIEdgeInsetsMake(0, 0, 0, HOST_KEY_BAR + safe.right);
    }
    return UIEdgeInsetsZero;
}

// Sizes the video layer to the stream view, as the renderer does when it creates it
- (void)layoutVideoLayer {
    CGSize video = [_streamView getVideoAreaSize];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer* layer in _streamView.layer.sublayers) {
        if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]]) {
            layer.position = CGPointMake(CGRectGetMidX(_streamView.bounds), CGRectGetMidY(_streamView.bounds));
            layer.bounds = CGRectMake(0, 0, video.width, video.height);
        }
    }
    [CATransaction commit];
}

// Shrinks the picture to leave the keys' bar free, or gives the space back, then places the keys
- (void)applyHostKeysPlacement {
    UIEdgeInsets insets = [self hostKeyBarInsets];
    BOOL reserve = !UIEdgeInsetsEqualToEdgeInsets(insets, UIEdgeInsetsZero);
    if ((reserve || _managesStreamFrame) && (_scrollView == nil || _scrollView.zoomScale == 1.0)) {
        _managesStreamFrame = reserve;
        CGRect frame = UIEdgeInsetsInsetRect(self.view.bounds, insets);
        if (_scrollView != nil) {
            _scrollView.frame = frame;
            _streamView.frame = CGRectMake(0, 0, frame.size.width, frame.size.height);
        }
        else {
            _streamView.frame = frame;
        }
        [self layoutVideoLayer];
    }
    [self layoutHostKeys];
}

- (UIMenu*)hostKeysPlacementMenu {
    NSString* current = [self hostKeysPlacement];
    __weak StreamFrameViewController* weakSelf = self;
    
    // The touch modes come first, so switching is in reach even when the Touch Mode key isn't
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
    UIMenu* modes = [UIMenu menuWithTitle:@"Touch Mode" image:nil identifier:nil
                                  options:UIMenuOptionsDisplayInline children:@[touchscreen, touchpad]];
    
    NSMutableArray<UIAction*>* choices = [NSMutableArray array];
    NSArray<NSArray<NSString*>*>* options = @[
        @[HOST_KEYS_IN_BARS, @"In the Black Bars", @"rectangle.center.inset.filled"],
        @[HOST_KEYS_BOTTOM, @"Bar Along the Bottom", @"rectangle.bottomthird.inset.filled"],
        @[HOST_KEYS_SIDE, @"Bar Down the Side", @"rectangle.righthalf.inset.filled"],
    ];
    for (NSArray<NSString*>* option in options) {
        UIAction* action = [UIAction actionWithTitle:option[1] image:[UIImage systemImageNamed:option[2]] identifier:nil
                                             handler:^(UIAction* chosen) {
            [[NSUserDefaults standardUserDefaults] setObject:option[0] forKey:HOST_KEYS_PLACEMENT_KEY];
            [weakSelf hostKeysPlacementChanged];
        }];
        action.state = [option[0] isEqualToString:current] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [choices addObject:action];
    }
    UIMenu* placements = [UIMenu menuWithTitle:@"" image:nil identifier:nil
                                       options:UIMenuOptionsDisplayInline children:choices];
    return [UIMenu menuWithTitle:@"Host Keys" children:@[modes, placements]];
}

- (void)refreshHostKeyMenus {
    UIMenu* menu = [self hostKeysPlacementMenu];
    for (UIButton* key in [_leftHostKeys arrayByAddingObjectsFromArray:_rightHostKeys]) {
        key.menu = menu;
    }
}

- (void)hostKeysPlacementChanged {
    [self refreshHostKeyMenus];
    [self applyHostKeysPlacement];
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
#if DEBUG
    if (self.previewState != nil) {
        return;  // The preview leaves the saved settings alone
    }
#endif
    [self saveTouchMode:absolute];
}

// Writes the stored settings back unchanged except for the touch mode
- (void)saveTouchMode:(BOOL)absolute {
    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* saved = [dataMan getSettings];
    [dataMan saveSettingsWithBitrate:[saved.bitrate integerValue]
                           framerate:[saved.framerate integerValue]
                              height:[saved.height integerValue]
                               width:[saved.width integerValue]
                         audioConfig:[saved.audioConfig integerValue]
                    onscreenControls:[saved.onscreenControls integerValue]
                       optimizeGames:saved.optimizeGames
                     multiController:saved.multiController
                     swapABXYButtons:saved.swapABXYButtons
                           audioOnPC:saved.playAudioOnPC
                      preferredCodec:saved.preferredCodec
                      useFramePacing:saved.useFramePacing
                           enableHdr:saved.enableHdr
                      btMouseSupport:saved.btMouseSupport
                   absoluteTouchMode:absolute
                        statsOverlay:saved.statsOverlay
                         pencilAsPen:saved.pencilAsPen
                       swipeGestures:saved.swipeGestures];
}

// Zooming and panning the picture (absolute mode only) take their own touches, so they're off
// whenever touches go to the host natively, and in Touchpad mode, where every finger moves the
// pointer
- (void)updateScrollGestures {
    if (_scrollView == nil) {
        return;
    }
    BOOL allow = [_streamView isAbsoluteTouchMode] && ![_streamView isNativeTouchActive];
    _scrollView.panGestureRecognizer.enabled = allow;
    _scrollView.pinchGestureRecognizer.enabled = allow;
    _scrollView.delaysContentTouches = allow;
    if (!allow && _scrollView.zoomScale != 1.0) {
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

- (UIButton*)hostKeyWithSymbol:(NSString*)symbol label:(NSString*)label key:(short)key modifiers:(NSArray<NSNumber*>*)modifiers {
    UIButton* button = [self hostKeyWithSymbol:symbol label:label action:@selector(hostShortcutPressed:)];
    objc_setAssociatedObject(button, "key", @(key), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, "modifiers", modifiers, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return button;
}

- (void)hostShortcutPressed:(UIButton*)sender {
    [self sendHostShortcut:[objc_getAssociatedObject(sender, "key") shortValue]
                 modifiers:objc_getAssociatedObject(sender, "modifiers")];
}

- (UIButton*)hostKeyWithSymbol:(NSString*)symbol label:(NSString*)label action:(SEL)action {
    UIButtonConfiguration* config = [UIButtonConfiguration plainButtonConfiguration];
    config.image = [UIImage systemImageNamed:symbol
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightRegular]];
    // Light gray on the black bar: about 10:1 contrast
    config.baseForegroundColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    UIButton* key = [UIButton buttonWithConfiguration:config primaryAction:nil];
    [key addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [key addTarget:self action:@selector(hostKeyTouched) forControlEvents:UIControlEventTouchDown];
    key.accessibilityLabel = label;
    key.showsLargeContentViewer = YES;
    key.largeContentTitle = label;
    [key addInteraction:[[UILargeContentViewerInteraction alloc] init]];
    // Touch and hold any key to choose where the keys go
    key.menu = [self hostKeysPlacementMenu];
    key.hidden = YES;
    [self.view addSubview:key];
    return key;
}

// A touchscreen can't bring up the host's hidden Dock or menu bar (macOS has no touch gesture for
// either yet), and system shortcuts need a keyboard. So the black bars around the picture hold
// keys for them, in two groups, one under each thumb.
- (void)addHostKeys {
    if (_leftHostKeys != nil || ![self hostHasKeys]) {
        return;
    }
    _shortcutQueue = dispatch_queue_create("com.moonlight.HostShortcuts", DISPATCH_QUEUE_SERIAL);
    _hostKeyFeedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    UIButton* keyboard = [self hostKeyWithSymbol:@"keyboard" label:@"Keyboard" action:@selector(hostKeyboardPressed)];
    _touchModeKey = [self hostKeyWithSymbol:TOUCHSCREEN_SYMBOL label:@"Touch Mode" action:@selector(touchModeKeyPressed)];
    [self updateTouchModeKey];
    NSArray<NSNumber*>* command = @[@(VK_LWIN)];  // The Windows key is Command on a Mac host
    NSArray<NSNumber*>* control = @[@(VK_LCONTROL)];
    UIButton* escape = [self hostKeyWithSymbol:@"escape" label:@"Escape" key:VK_ESCAPE modifiers:@[]];
    if ([_streamConfig.hostPlatform isEqualToString:@"macos"]) {
        // System keys under the left thumb, most used nearest it. Ten keys in all: a phone on its
        // side fits eight in one bar and two below the Dynamic Island in the other.
        _leftHostKeys = @[
            // Control-F3 moves focus to the Dock, which shows it when hidden and in full-screen
            // apps. The focus highlights an icon; Escape puts the Dock away again.
            [self hostKeyWithSymbol:@"dock.rectangle" label:@"Dock" key:VK_F3 modifiers:control],
            // Control-F8 moves focus to the status menus, which shows the menu bar in a full-screen
            // app. Control-F2 (focus the menu bar) is left to the front app and often does nothing.
            [self hostKeyWithSymbol:@"menubar.rectangle" label:@"Menu Bar" key:VK_F8 modifiers:control],
            keyboard,
            _touchModeKey,
            [self hostKeyWithSymbol:@"rectangle.3.group" label:@"Mission Control" key:VK_UP modifiers:control],
            [self hostKeyWithSymbol:@"magnifyingglass" label:@"Spotlight" key:VK_SPACE modifiers:command],
        ];
        // Editing keys under the right thumb
        _rightHostKeys = @[
            [self hostKeyWithSymbol:@"arrow.uturn.backward" label:@"Undo" key:VK_Z modifiers:command],
            escape,
            [self hostKeyWithSymbol:@"doc.on.doc" label:@"Copy" key:VK_C modifiers:command],
            [self hostKeyWithSymbol:@"doc.on.clipboard" label:@"Paste" key:VK_V modifiers:command],
        ];
    }
    else {
        _leftHostKeys = @[
            [self hostKeyWithSymbol:@"square.grid.2x2" label:@"Start" key:VK_LWIN modifiers:@[]],
            [self hostKeyWithSymbol:@"rectangle.on.rectangle" label:@"Task View" key:VK_TAB modifiers:command],
            keyboard,
            _touchModeKey,
            [self hostKeyWithSymbol:@"magnifyingglass" label:@"Search" key:VK_S modifiers:command],
            [self hostKeyWithSymbol:@"desktopcomputer" label:@"Show Desktop" key:VK_D modifiers:command],
        ];
        _rightHostKeys = @[
            [self hostKeyWithSymbol:@"arrow.uturn.backward" label:@"Undo" key:VK_Z modifiers:control],
            escape,
            [self hostKeyWithSymbol:@"doc.on.doc" label:@"Copy" key:VK_C modifiers:control],
            [self hostKeyWithSymbol:@"doc.on.clipboard" label:@"Paste" key:VK_V modifiers:control],
        ];
    }
    [self applyHostKeysPlacement];
}

// Stacks keys upward from the bottom of a side bar, as many as fit under `top`, and returns the
// ones that didn't fit
- (NSArray<UIButton*>*)stackHostKeys:(NSArray<UIButton*>*)keys centeredAtX:(CGFloat)x fromBottom:(CGFloat)bottom downTo:(CGFloat)top {
    NSMutableArray<UIButton*>* leftOver = [NSMutableArray array];
    CGFloat y = bottom - HOST_KEY_SIZE;
    for (UIButton* key in keys) {
        if (y < top) {
            key.hidden = YES;
            [leftOver addObject:key];
            continue;
        }
        key.hidden = NO;
        key.frame = CGRectMake(x - HOST_KEY_SIZE / 2, y, HOST_KEY_SIZE, HOST_KEY_SIZE);
        y -= HOST_KEY_SIZE + HOST_KEY_GAP;
    }
    return leftOver;
}

// Lays keys out along the bottom bar, away from `fromX` in the direction of `step`
- (void)rowHostKeys:(NSArray<UIButton*>*)keys fromX:(CGFloat)fromX step:(CGFloat)step centeredAtY:(CGFloat)y limit:(CGFloat)limit {
    CGFloat x = fromX;
    for (UIButton* key in keys) {
        CGFloat left = step > 0 ? x : x - HOST_KEY_SIZE;
        key.hidden = step > 0 ? left + HOST_KEY_SIZE > limit : left < limit;
        key.frame = CGRectMake(left, y - HOST_KEY_SIZE / 2, HOST_KEY_SIZE, HOST_KEY_SIZE);
        x += step * (HOST_KEY_SIZE + HOST_KEY_GAP);
    }
}

// Puts the keys in their bar: one kept free along the bottom or down the side, or else the black
// bars the picture leaves. With no free space they are hidden.
- (void)layoutHostKeys {
    if (_leftHostKeys == nil) {
        return;
    }
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    NSArray<UIButton*>* allKeys = [_leftHostKeys arrayByAddingObjectsFromArray:_rightHostKeys];
    NSString* placement = [self hostKeysPlacement];
    CGFloat bottom = CGRectGetMaxY(bounds) - MAX(safe.bottom, HOST_KEY_GAP);
    CGFloat top = CGRectGetMinY(bounds) + MAX(safe.top, HOST_KEY_GAP);
    CGFloat middle = CGRectGetMidX(bounds);
    
    if (_managesStreamFrame && [placement isEqualToString:HOST_KEYS_SIDE]) {
        // One column down the trailing side, from the bottom up
        [self stackHostKeys:allKeys centeredAtX:CGRectGetMaxX(bounds) - safe.right - HOST_KEY_BAR / 2
                 fromBottom:bottom downTo:top];
        return;
    }
    if (_managesStreamFrame && [placement isEqualToString:HOST_KEYS_BOTTOM]) {
        // One row along the bottom: system keys from the left, editing keys from the right
        CGFloat y = CGRectGetMaxY(bounds) - safe.bottom - HOST_KEY_BAR / 2;
        [self rowHostKeys:_leftHostKeys fromX:CGRectGetMinX(bounds) + MAX(safe.left, HOST_KEY_GAP) step:1
              centeredAtY:y limit:middle - HOST_KEY_GAP];
        [self rowHostKeys:_rightHostKeys fromX:CGRectGetMaxX(bounds) - MAX(safe.right, HOST_KEY_GAP) step:-1
              centeredAtY:y limit:middle + HOST_KEY_GAP];
        return;
    }
    
    // The black bars the picture leaves beside or below itself
    CGSize video = [_streamView getVideoAreaSize];
    CGFloat sideBar = (bounds.size.width - video.width) / 2;
    CGFloat bottomBar = (bounds.size.height - video.height) / 2;
    if (sideBar >= HOST_KEY_BAR) {
        // One group at the bottom of each side bar. On a phone on its side, one bar has the
        // Dynamic Island or notch at mid-height; keys there stay below it.
        CGFloat belowIsland = CGRectGetMidY(bounds) + HOST_KEY_ISLAND_REACH;
        UIInterfaceOrientation orientation = self.view.window.windowScene.interfaceOrientation;
        BOOL hasIsland = MAX(safe.left, safe.right) > 40;
        // The interface's landscape-right is the device turned so its top is on the left
        BOOL islandLeft = hasIsland && orientation == UIInterfaceOrientationLandscapeRight;
        BOOL islandRight = hasIsland && orientation == UIInterfaceOrientationLandscapeLeft;
        // The short side places what fits first; the rest go above the other side's own keys
        CGFloat leftX = CGRectGetMinX(bounds) + sideBar / 2;
        CGFloat rightX = CGRectGetMaxX(bounds) - sideBar / 2;
        if (islandRight) {
            NSArray<UIButton*>* extra = [self stackHostKeys:_rightHostKeys centeredAtX:rightX fromBottom:bottom downTo:belowIsland];
            [self stackHostKeys:[_leftHostKeys arrayByAddingObjectsFromArray:extra] centeredAtX:leftX fromBottom:bottom downTo:top];
        }
        else {
            NSArray<UIButton*>* extra = [self stackHostKeys:_leftHostKeys centeredAtX:leftX fromBottom:bottom
                                                     downTo:islandLeft ? belowIsland : top];
            [self stackHostKeys:[_rightHostKeys arrayByAddingObjectsFromArray:extra] centeredAtX:rightX fromBottom:bottom downTo:top];
        }
    }
    else if (bottomBar - safe.bottom >= HOST_KEY_BAR) {
        CGFloat y = CGRectGetMaxY(bounds) - bottomBar + (bottomBar - safe.bottom) / 2;
        [self rowHostKeys:_leftHostKeys fromX:CGRectGetMinX(bounds) + MAX(safe.left, HOST_KEY_GAP) step:1
              centeredAtY:y limit:middle - HOST_KEY_GAP];
        [self rowHostKeys:_rightHostKeys fromX:CGRectGetMaxX(bounds) - MAX(safe.right, HOST_KEY_GAP) step:-1
              centeredAtY:y limit:middle + HOST_KEY_GAP];
    }
    else {
        for (UIButton* key in allKeys) {
            key.hidden = YES;
        }
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Before the stream starts too, so the video layer is created at its final size
    [self applyHostKeysPlacement];
#if DEBUG
    [self layoutPreviewPicture];
#endif
    [self layoutOverlays];
}

// The part of the picture inside the safe area, where the overlays go. The host keys are always
// outside the picture (in its black bars or in a bar it was shrunk to leave), so this keeps
// clear of them too.
- (CGRect)overlayArea {
    CGRect safe = UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets);
    CGSize video = [_streamView getVideoAreaSize];
    CGRect picture = CGRectMake(CGRectGetMidX(_streamView.bounds) - video.width / 2,
                                CGRectGetMidY(_streamView.bounds) - video.height / 2,
                                video.width, video.height);
    CGRect area = CGRectIntersection(safe, [_streamView convertRect:picture toView:self.view]);
    if (CGRectIsNull(area) || area.size.width < 240 || area.size.height < 120) {
        area = safe;
    }
    return CGRectInset(area, 12, 12);
}

- (void)layoutOverlays {
    CGRect area = [self overlayArea];
    // Statistics sit in the leading corner; a connection warning is centered, as before
    [_statsPanel placeIn:area centered:_statsUpdateTimer == nil];
    [_hintView placeIn:area];
}

- (void)scrollViewDidZoom:(UIScrollView *)scrollView {
    [self layoutOverlays];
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
        [_controllerSupport cleanup];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
        [_streamMan stopStream];
        if (_inactivityTimer != nil) {
            [_inactivityTimer invalidate];
            _inactivityTimer = nil;
        }
        [[NSNotificationCenter defaultCenter] removeObserver:self];
    }
}

#if 0
- (void)keyboardWillShow:(NSNotification *)notification {
    _keyboardSize = [[[notification userInfo] objectForKey:UIKeyboardFrameBeginUserInfoKey] CGRectValue].size;

    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height -= self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
}

-(void)keyboardWillHide:(NSNotification *)notification {
    // NOTE: UIKeyboardFrameEndUserInfoKey returns a different keyboard size
    // than UIKeyboardFrameBeginUserInfoKey, so it's unsuitable for use here
    // to undo the changes made by keyboardWillShow.
    
    [UIView animateWithDuration:0.3 animations:^{
        CGRect frame = self->_scrollView.frame;
        frame.size.height += self->_keyboardSize.height;
        self->_scrollView.frame = frame;
    }];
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
    if (text != nil) {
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
#if !TARGET_OS_TV
    [_streamView cancelAllNativeTouches];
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
#endif
    [self.navigationController popToRootViewControllerAnimated:YES];
}

#if !TARGET_OS_TV
// Starts the same app again on a fresh stream screen, in this one's place, so everything is set
// up exactly as on the first try
- (void)retryStream {
    Log(LOG_I, @"Retrying the stream");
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
    [_hintView hide];
    [self showStatusCard];
    [_statusCard showFailureWithTitle:title message:message canRetry:canRetry];
}

- (void)showHints {
    if (_shownHints) {
        return;
    }
    _shownHints = YES;
    [_hintView showWithHints:@[@"Swipe in from the left edge to end the stream",
                               @"Tap with three fingers to show the keyboard"]
                     symbols:@[@"hand.draw", @"keyboard"]];
}
#else
// The Apple TV keeps its alert: it has no browser for the help link, and focus moves to the alert
- (void)showFailureWithTitle:(NSString*)title message:(NSString*)message canRetry:(BOOL)canRetry {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [self returnToMainFrame];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
#endif

// This will fire if the user opens control center or gets a low battery message
- (void)applicationWillResignActive:(NSNotification *)notification {
#if !TARGET_OS_TV
    [_streamView cancelAllNativeTouches];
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
}

// This fires when the home button is pressed
- (void)applicationDidEnterBackground:(UIApplication *)application {
    Log(LOG_I, @"Terminating stream immediately for backgrounding");

    if (_inactivityTimer != nil) {
        [_inactivityTimer invalidate];
        _inactivityTimer = nil;
    }
    
    [self returnToMainFrame];
}

- (void)edgeSwiped {
    Log(LOG_I, @"User swiped to end stream");
    
    [self returnToMainFrame];
}

- (void) connectionStarted {
    Log(LOG_I, @"Connection started");
    dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_TV
        // Leave the spinner spinning until it's obscured by
        // the first frame of video.
        self->_stageLabel.hidden = YES;
        self->_tipLabel.hidden = YES;
#else
        // The card stays until the first frame of video replaces it
        [self showStage:@"Waiting for the picture…"];
#endif
        
        [self->_streamView showOnScreenControls];
        
#if !TARGET_OS_TV
        // Native multi-touch needs the raw touches, so the zoom and pan gestures have to go
        [self updateScrollGestures];
        // In either touch mode, for a host that says what system it runs
        if ([self hostHasKeys]) {
            [self addHostKeys];
            // The keys are added on top; keep the card above them until the picture shows
            [self showStatusCard];
        }
#endif
        
        [self->_controllerSupport connectionEstablished];
        
        if (self->_settings.statsOverlay) {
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
            
            AVDisplayCriteria* displayCriteria = [[AVDisplayCriteria alloc] initWithRefreshRate:[_settings.framerate floatValue]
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
    // Called for every key frame; only the first one changes anything
    [self dismissStatusCard];
    if (_statusCard == nil) {
        [self showHints];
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
// -MLStreamPreviewHost macos or windows picks the host (and with it the host keys and the
// keyboard bar's keys); the default is macos. -MLStreamPreviewTouch touchpad starts in Touchpad
// mode rather than Touchscreen. The preview never saves a touch mode.
+ (void)load {
    __block id observer = [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification* note) {
        [[NSNotificationCenter defaultCenter] removeObserver:observer];
        NSString* state = [[NSUserDefaults standardUserDefaults] stringForKey:@"MLStreamPreview"];
        if (state.length > 0) {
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
    NSString* host = [[NSUserDefaults standardUserDefaults] stringForKey:@"MLStreamPreviewHost"] ?: @"macos";
    
    StreamConfiguration* config = [[StreamConfiguration alloc] init];
    config.appName = @"Desktop";
    config.width = 1920;
    config.height = 1080;
    config.frameRate = 60;
    config.bitRate = 20000;
    config.hostPlatform = host;
    
    StreamFrameViewController* stream = [[StreamFrameViewController alloc] init];
    stream.streamConfig = config;
    stream.previewState = state;
    stream.modalPresentationStyle = UIModalPresentationFullScreen;
    Log(LOG_I, @"Previewing the stream screen (%@) over %@", state, top);
    [top presentViewController:stream animated:NO completion:nil];
}

- (void)applyPreviewState {
    NSString* state = self.previewState;
    // StreamView read the saved mode; the preview's own choice wins
    [_streamView setAbsoluteTouchMode:_settings.absoluteTouchMode];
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
    
    // Everything else streams: a stand-in picture, with the host keys where they'd be
    CAGradientLayer* picture = [CAGradientLayer layer];
    picture.name = @"MLPreviewPicture";
    // Bright and busy on purpose, to check the overlays stay readable over any picture
    picture.colors = @[(id)UIColor.whiteColor.CGColor, (id)UIColor.systemYellowColor.CGColor,
                       (id)UIColor.systemTealColor.CGColor, (id)UIColor.whiteColor.CGColor];
    picture.startPoint = CGPointMake(0, 0);
    picture.endPoint = CGPointMake(1, 1);
    [_streamView.layer addSublayer:picture];
    [self updateScrollGestures];
    [self addHostKeys];
    [self videoContentShown];
    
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
}

- (void)updatePreviewStats {
    static int tick;
    tick++;
    [self updateOverlayText:[NSString stringWithFormat:@"Video stream: 1920x1080 %.2f FPS (Codec: HEVC)\nFrames dropped by your network connection: 0.%02d%%\nAverage network latency: %d ms (variance: 1 ms)\nHost processing latency min/max/avg: 0.8/2.1/1.2 ms",
                             59.9 + (tick % 3) * 0.04, tick % 17, 3 + tick % 2]];
}

- (void)layoutPreviewPicture {
    CGSize video = [_streamView getVideoAreaSize];
    for (CALayer* layer in _streamView.layer.sublayers) {
        if ([layer.name isEqualToString:@"MLPreviewPicture"]) {
            layer.frame = CGRectMake(CGRectGetMidX(_streamView.bounds) - video.width / 2,
                                     CGRectGetMidY(_streamView.bounds) - video.height / 2,
                                     video.width, video.height);
        }
    }
}
#endif

@end
