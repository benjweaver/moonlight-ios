//  MainFrameViewController.m
//  Moonlight
//
//  Created by Diego Waxemberg on 1/17/14.
//  Copyright (c) 2014 Moonlight Stream. All rights reserved.
//

@import ImageIO;

#import "MainFrameViewController.h"
#import "AppDelegate.h"
#import "CryptoManager.h"
#import "HttpManager.h"
#import "Connection.h"
#import "StreamManager.h"
#import "Utils.h"
#import "UIComputerView.h"
#import "UIAppView.h"
#import "DataManager.h"
#import "TemporarySettings.h"
#import "WakeOnLanManager.h"
#import "AppListResponse.h"
#import "ServerInfoResponse.h"
#import "StreamFrameViewController.h"
#import "LoadingFrameViewController.h"
#import "ComputerScrollView.h"
#import "TemporaryApp.h"
#import "IdManager.h"
#import "ConnectionHelper.h"

#if !TARGET_OS_TV
// The Computers grid, the Apps screen, and Settings are Swift, which only the iOS target builds.
#import "Moonlight-Swift.h"
#else
#import <sys/utsname.h>
#endif

#import <VideoToolbox/VideoToolbox.h>

#include <Limelight.h>

static NSString* const kGameStreamEndOfServiceURL = @"https://github.com/moonlight-stream/moonlight-docs/wiki/NVIDIA-GameStream-End-Of-Service-Announcement-FAQ";
static NSString* const kTroubleshootingURL = @"https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting";

#if !TARGET_OS_TV
@interface MainFrameViewController () <HostsGridDelegate, AppsViewControllerDelegate, UIGestureRecognizerDelegate>
@end
#endif

@implementation MainFrameViewController {
    NSOperationQueue* _opQueue;
    TemporaryHost* _selectedHost;
    BOOL _showHiddenApps;
    NSString* _uniqueId;
    NSData* _clientCert;
    DiscoveryManager* _discMan;
    AppAssetManager* _appManager;
    StreamConfiguration* _streamConfig;
    UIAlertController* _pairAlert;
    LoadingFrameViewController* _loadingFrame;
    NSArray* _sortedAppList;
    NSCache* _boxArtCache;
    bool _background;
#if TARGET_OS_TV
    UIScrollView* hostScrollView;
    UITapGestureRecognizer* _menuRecognizer;
#else
    HostsGrid* _hostsGrid;
    AppsViewController* _appsController;
    // Whether the Computers or Apps screen is up (rather than the stream), so discovery runs
    BOOL _browsing;
    BOOL _hasAppeared;
    CGSize _sizeWhenHidden;
    // Swiping in from the leading edge opens Settings, as the old slide-out drawer did
    UIScreenEdgePanGestureRecognizer* _settingsSwipe;
    BOOL _settingsSwipeFired;
#endif
#if DEBUG
    BOOL _sampleData;
#if TARGET_OS_TV
    BOOL _openedSampleScreen;
#endif
#endif
}
static NSMutableSet* hostList;

// Sample data fills the screens with made-up computers and apps so their design can be checked
// without a paired computer. It exists only in debug builds.
#if DEBUG
#define ML_SAMPLE_DATA (self->_sampleData)
#else
#define ML_SAMPLE_DATA NO
#endif

- (void)startPairing:(NSString *)PIN {
    // Needs to be synchronous to ensure the alert is shown before any potential
    // failure callback could be invoked.
    dispatch_sync(dispatch_get_main_queue(), ^{
        NSString* name = self->_selectedHost.name ?: @"the computer";
        self->_pairAlert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Pair with %@", name]
                                                               message:[NSString stringWithFormat:@"Enter this PIN on %@:\n\n%@\n\nIn Sunshine, open its web UI and enter the PIN on the PIN page.", name, PIN]
                                                        preferredStyle:UIAlertControllerStyleAlert];
        [self->_pairAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction* action) {
            self->_pairAlert = nil;
            [self->_discMan startDiscovery];
            [self hideLoadingFrame: ^{
                [self showHostSelectionView];
            }];
        }]];
        [[self activeViewController] presentViewController:self->_pairAlert animated:YES completion:nil];
    });
}

- (void)displayPairingFailureDialog:(NSString *)message {
    UIAlertController* failedDialog = [UIAlertController alertControllerWithTitle:@"Pairing failed"
                                                                          message:message
                                                                   preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:failedDialog];
    [failedDialog addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];

    [_discMan startDiscovery];

    [self hideLoadingFrame: ^{
        [self showHostSelectionView];
        [[self activeViewController] presentViewController:failedDialog animated:YES completion:nil];
    }];
}

- (void)pairFailed:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_pairAlert != nil) {
            [self->_pairAlert dismissViewControllerAnimated:YES completion:^{
                [self displayPairingFailureDialog:message];
            }];
            self->_pairAlert = nil;
        }
    });
}

- (void)pairSuccessful:(NSData*)serverCert {
    dispatch_async(dispatch_get_main_queue(), ^{
        // Store the cert from pairing with the host
        self->_selectedHost.serverCert = serverCert;

        [self->_pairAlert dismissViewControllerAnimated:YES completion:nil];
        self->_pairAlert = nil;

        [self->_discMan startDiscovery];
        [self alreadyPaired];
    });
}

- (void)updateTitle {
#if TARGET_OS_TV
    if (_selectedHost != nil) {
        self.title = _selectedHost.name;
    }
    else if ([hostList count] == 0) {
        self.title = @"Searching for PCs on your network...";
    }
    else {
        self.title = @"Select Host";
    }
#else
    // The Apps screen carries the computer's name; this one is always the list of computers
    self.title = @"Computers";
#endif
}

- (void)alreadyPaired {
    BOOL usingCachedAppList = false;

    // Capture the host here because it can change once we
    // leave the main thread
    TemporaryHost* host = _selectedHost;
    if (host == nil) {
        [self hideLoadingFrame: nil];
        return;
    }

    if (ML_SAMPLE_DATA) {
        // Sample computers aren't real, so show the apps they came with and stop there
        dispatch_async(dispatch_get_main_queue(), ^{
            if (host == self->_selectedHost) {
                [self updateAppsForHost:host];
            }
            [self endAppsRefreshing];
            [self hideLoadingFrame:nil];
        });
        return;
    }

    if ([host.appList count] > 0) {
        usingCachedAppList = true;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (host != self->_selectedHost) {
                [self hideLoadingFrame: nil];
                return;
            }

            [self updateAppsForHost:host];
            [self hideLoadingFrame: nil];
        });
    }
    Log(LOG_I, @"Using cached app list: %d", usingCachedAppList);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Exempt this host from discovery while handling the applist query
        [self->_discMan pauseDiscoveryForHost:host];

        AppListResponse* appListResp = [ConnectionHelper getAppListForHost:host];

        [self->_discMan resumeDiscoveryForHost:host];

        if (![appListResp isStatusOk] || [appListResp getAppList] == nil) {
            Log(LOG_W, @"Failed to get applist: %@", appListResp.statusMessage);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self endAppsRefreshing];
                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }
                if ([self isStreaming]) {
                    // A stream started meanwhile (from the cached list); don't pull it out from under it
                    [self hideLoadingFrame:nil];
                    return;
                }

                UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Connection interrupted"
                                                                                      message:appListResp.statusMessage
                                                                               preferredStyle:UIAlertControllerStyleAlert];
                [Utils addHelpOptionToDialog:applistAlert];
                [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [self hideLoadingFrame: ^{
                    [self showHostSelectionView];
                    [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                }];
                host.state = StateOffline;
            });
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self updateApplist:[appListResp getAppList] forHost:host];
                [self endAppsRefreshing];

                if (host != self->_selectedHost) {
                    [self hideLoadingFrame: nil];
                    return;
                }

                [self updateAppsForHost:host];
                [self->_appManager stopRetrieving];
                [self->_appManager retrieveAssetsFromHost:host];
                [self hideLoadingFrame: nil];
            });
        }
    });
}

// Whether the stream screen is up. Work that finishes in the background must not pop or cover it.
- (BOOL)isStreaming {
#if TARGET_OS_TV
    return NO;
#else
    UIViewController* top = self.navigationController.topViewController;
    return top != nil && top != self && ![top isKindOfClass:[AppsViewController class]];
#endif
}

- (void)endAppsRefreshing {
#if !TARGET_OS_TV
    [_appsController endRefreshing];
#endif
}

- (void) updateAppEntry:(TemporaryApp*)app forHost:(TemporaryHost*)host {
    if (ML_SAMPLE_DATA) {
        // Sample apps live only in memory
        return;
    }

    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];

    for (TemporaryApp* savedApp in newHostAppList) {
        if ([app.id isEqualToString:savedApp.id]) {
            savedApp.name = app.name;
            savedApp.hdrSupported = app.hdrSupported;
            savedApp.hidden = app.hidden;

            host.appList = newHostAppList;

            [database updateAppsForExistingHost:host];
            return;
        }
    }
}

- (void) updateApplist:(NSSet*) newList forHost:(TemporaryHost*)host {
    DataManager* database = [[DataManager alloc] init];
    NSMutableSet* newHostAppList = [NSMutableSet setWithSet:host.appList];

    for (TemporaryApp* app in newList) {
        BOOL appAlreadyInList = NO;
        for (TemporaryApp* savedApp in newHostAppList) {
            if ([app.id isEqualToString:savedApp.id]) {
                savedApp.name = app.name;
                savedApp.hdrSupported = app.hdrSupported;
                // Don't propagate hidden, because we want the local data to prevail
                appAlreadyInList = YES;
                break;
            }
        }
        if (!appAlreadyInList) {
            app.host = host;
            [newHostAppList addObject:app];
        }
    }

    BOOL appWasRemoved;
    do {
        appWasRemoved = NO;

        for (TemporaryApp* app in newHostAppList) {
            appWasRemoved = YES;
            for (TemporaryApp* mergedApp in newList) {
                if ([mergedApp.id isEqualToString:app.id]) {
                    appWasRemoved = NO;
                    break;
                }
            }
            if (appWasRemoved) {
                // Removing the app mutates the list we're iterating (which isn't legal).
                // We need to jump out of this loop and restart enumeration.

                [newHostAppList removeObject:app];

                // It's important to remove the app record from the database
                // since we'll have a constraint violation now that appList
                // doesn't have this app in it.
                [database removeApp:app];

                break;
            }
        }

        // Keep looping until the list is no longer being mutated
    } while (appWasRemoved);

    host.appList = newHostAppList;

    [database updateAppsForExistingHost:host];

    // This host may be eligible for a shortcut now that the app list
    // has been populated
    [self updateHostShortcuts];
}

- (void)showHostSelectionView {
    if ([self isStreaming]) {
        // Something that finished in the background wants the Computers screen, but a stream
        // started meanwhile. Leave it, and what it returns to, alone.
        return;
    }
#if TARGET_OS_TV
    // Remove the menu button intercept to allow the app to exit
    // when at the host selection view.
    [self.navigationController.view removeGestureRecognizer:_menuRecognizer];
#endif

    [_appManager stopRetrieving];
    _showHiddenApps = NO;
    _selectedHost = nil;
    _sortedAppList = nil;

    [self updateTitle];

#if TARGET_OS_TV
    [self.collectionView reloadData];
    [self.view addSubview:hostScrollView];
#else
    // Leave the Apps screen, if it's up. Forget it first so its closing doesn't call back here.
    AppsViewController* apps = _appsController;
    _appsController = nil;
    if (apps != nil && [self.navigationController.viewControllers containsObject:apps]) {
        [self.navigationController popToViewController:self animated:YES];
    }
#endif
}

- (void) receivedAssetForApp:(TemporaryApp*)app {
    // Update the box art cache now so we don't have to do it
    // on the main thread
    [self updateBoxArtCacheForApp:app];

    dispatch_async(dispatch_get_main_queue(), ^{
#if TARGET_OS_TV
        [self.collectionView reloadData];
#else
        [self->_appsController reloadApp:app];
#endif
    });
}

- (void)displayDnsFailedDialog {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"Network error"
                                                                   message:@"Moonlight couldn't find the computer at that address."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [Utils addHelpOptionToDialog:alert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

- (void) hostClicked:(TemporaryHost *)host view:(UIView *)view {
#if TARGET_OS_TV
    // Treat clicks on offline hosts to be long clicks
    // This shows the context menu with wake, delete, etc. rather
    // than just hanging for a while and failing as we would in this
    // code path.
    if (host.state != StateOnline && view != nil) {
        [self hostLongClicked:host view:view];
        return;
    }
#else
    // An offline computer can't be opened; offer what can help instead of hanging and failing.
    // A computer still being checked goes on below, which waits until its state is known.
    if (host.state == StateOffline && view != nil) {
        [self showOfflineOptionsForHost:host sourceView:view];
        return;
    }
#endif

    Log(LOG_D, @"Clicked host: %@", host.name);
    _selectedHost = host;
    [self updateTitle];
    [self disableNavigation];

#if TARGET_OS_TV
    // Intercept the menu key to go back to the host page
    [self.navigationController.view addGestureRecognizer:_menuRecognizer];
#endif

    // If we are online, paired, and have a cached app list, skip straight
    // to the app grid without a loading frame. This is the fast path that users
    // should hit most. Check for a valid view because we don't want to hit the fast
    // path after coming back from streaming, since we need to fetch serverinfo too
    // so that our active game data is correct.
    if (host.state == StateOnline && host.pairState == PairStatePaired && host.appList.count > 0 && (view != nil || ML_SAMPLE_DATA)) {
        [self alreadyPaired];
        return;
    }
#if DEBUG
    if (ML_SAMPLE_DATA && host.state == StateOnline && host.pairState == PairStatePaired) {
        // A sample computer without a list yet gets its made-up one, without the network
        host.appList = [self sampleAppListForHost:host];
        [self alreadyPaired];
        return;
    }
#endif

    [self showLoadingFrameWithText:[NSString stringWithFormat:@"Connecting to %@…", host.name] completion:^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            // Wait for the PC's status to be known, but not forever: discovery may have stopped
            // (the app went to the background), and the card would then never go away
            for (int waited = 0; host.state == StateUnknown && waited < 30; waited++) {
                sleep(1);
            }
            if (host.state == StateUnknown) {
                Log(LOG_W, @"Gave up waiting for the state of %@", host.name);
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                    }];
                });
                return;
            }

            // Don't bother polling if the server is already offline
            if (host.state == StateOffline) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideLoadingFrame:^{
                        [self showHostSelectionView];
                    }];
                });
                return;
            }

            HttpManager* hMan = [[HttpManager alloc] initWithHost:host];
            ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];

            // Exempt this host from discovery while handling the serverinfo request
            [self->_discMan pauseDiscoveryForHost:host];
            [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
            [self->_discMan resumeDiscoveryForHost:host];

            if (![serverInfoResp isStatusOk]) {
                Log(LOG_W, @"Failed to get server info: %@", serverInfoResp.statusMessage);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (host != self->_selectedHost) {
                        [self hideLoadingFrame:nil];
                        return;
                    }
                    if ([self isStreaming]) {
                        // A stream started meanwhile (from the cached list); don't pull it out from under it
                        [self hideLoadingFrame:nil];
                        return;
                    }

                    UIAlertController* applistAlert = [UIAlertController alertControllerWithTitle:@"Couldn't connect"
                                                                            message:serverInfoResp.statusMessage
                                                                                   preferredStyle:UIAlertControllerStyleAlert];
                    [Utils addHelpOptionToDialog:applistAlert];
                    [applistAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];

                    // Only display an alert if this was the result of a real
                    // user action, not just passively entering the foreground again
                    [self hideLoadingFrame: ^{
                        [self showHostSelectionView];
                        if (view != nil) {
                            [[self activeViewController] presentViewController:applistAlert animated:YES completion:nil];
                        }
                    }];

                    host.state = StateOffline;
                });
            } else {
                // Update the host object with this data
                [serverInfoResp populateHost:host];
                if (host.pairState == PairStatePaired) {
                    Log(LOG_I, @"Already Paired");
                    [self alreadyPaired];
                }
                // Only pair when this was the result of explicit user action
                else if (view != nil) {
                    Log(LOG_I, @"Trying to pair");
                    // Polling the server while pairing causes the server to screw up
                    [self->_discMan stopDiscoveryBlocking];
                    PairManager* pMan = [[PairManager alloc] initWithManager:hMan clientCert:self->_clientCert callback:self];
                    [self->_opQueue addOperation:pMan];
                }
                else {
                    // Not user action, so just return to host screen
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self hideLoadingFrame:^{
                            [self showHostSelectionView];
                        }];
                    });
                }
            }
        });
    }];
}

- (UIViewController*) activeViewController {
    UIViewController *topController = ((AppDelegate*)[UIApplication sharedApplication].delegate).window.rootViewController;

    while (topController.presentedViewController) {
        topController = topController.presentedViewController;
    }

    return topController;
}

#pragma mark - What a computer's menu does

- (void)wakeHost:(TemporaryHost*)host {
    UIAlertController* wolAlert = [UIAlertController alertControllerWithTitle:@"Wake-on-LAN" message:@"" preferredStyle:UIAlertControllerStyleAlert];
    [wolAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    if (host.mac == nil || [host.mac isEqualToString:@"00:00:00:00:00:00"]) {
        wolAlert.title = [NSString stringWithFormat:@"Can't wake %@", host.name];
        wolAlert.message = @"Moonlight doesn't know this computer's hardware (MAC) address yet. Connect to it once while it's on, then try again.";
    } else if (ML_SAMPLE_DATA) {
        wolAlert.title = @"Wake request not sent";
        wolAlert.message = @"This is a sample computer.";
    } else {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            [WakeOnLanManager wakeHost:host];
        });
        wolAlert.title = @"Wake request sent";
        wolAlert.message = [NSString stringWithFormat:@"It may take a minute for %@ to wake. If it doesn't, make sure Wake-on-LAN is turned on in its settings.", host.name];
    }
    [[self activeViewController] presentViewController:wolAlert animated:YES completion:nil];
}

- (void)testNetwork {
    [self showLoadingFrameWithText:@"Testing your network…" completion:^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            // Perform the network test on a GCD worker thread. It may take a while.
            unsigned int portTestResult = LiTestClientConnectivity(CONN_TEST_SERVER, 443, ML_PORT_FLAG_ALL);
            dispatch_sync(dispatch_get_main_queue(), ^{
                [self hideLoadingFrame:^{
                    NSString* message;

                    if (portTestResult == 0) {
                        message = @"This network does not appear to be blocking Moonlight. If you still have trouble connecting, check your PC's firewall settings.\n\nVisit the Moonlight Setup Guide on GitHub for additional setup help and troubleshooting steps.";
                    }
                    else if (portTestResult == ML_TEST_RESULT_INCONCLUSIVE) {
                        message = @"The network test could not be performed because none of Moonlight's connection testing servers were reachable. Check your Internet connection or try again later.";
                    }
                    else {
                        char blockedPorts[512];
                        LiStringifyPortFlags(portTestResult, "\n", blockedPorts, sizeof(blockedPorts));
                        message = [NSString stringWithFormat:@"Your current network connection seems to be blocking Moonlight. Streaming may not work while connected to this network.\n\nThe following network ports were blocked:\n%s", blockedPorts];
                    }

                    UIAlertController* netTestAlert = [UIAlertController alertControllerWithTitle:@"Network test complete" message:message preferredStyle:UIAlertControllerStyleAlert];
                    [netTestAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    [[self activeViewController] presentViewController:netTestAlert animated:YES completion:nil];
                }];
            });
        });
    }];
}

- (void)removeHost:(TemporaryHost*)host {
    [self->_discMan removeHostFromDiscovery:host];
    if (!ML_SAMPLE_DATA) {
        DataManager* dataMan = [[DataManager alloc] init];
        [dataMan removeHost:host];
    }
    @synchronized(hostList) {
        [hostList removeObject:host];
        [self updateAllHosts:[hostList allObjects]];
    }
}

- (void)showAllAppsForHost:(TemporaryHost*)host view:(UIView*)view {
    _showHiddenApps = YES;
    [self hostClicked:host view:view];
}

- (void)hostLongClicked:(TemporaryHost *)host view:(UIView *)view {
    Log(LOG_D, @"Long clicked host: %@", host.name);
    NSString* message;

    switch (host.state) {
        case StateOffline:
            message = @"Offline";
            break;

        case StateOnline:
            if (host.pairState == PairStatePaired) {
                message = @"Online - Paired";
            }
            else {
                message = @"Online - Not Paired";
            }
            break;

        case StateUnknown:
            message = @"Connecting";
            break;

        default:
            break;
    }

    UIAlertController* longClickAlert = [UIAlertController alertControllerWithTitle:host.name message:message preferredStyle:UIAlertControllerStyleActionSheet];
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Wake PC" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self wakeHost:host];
        }]];
    }
    else if (host.pairState == PairStatePaired) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"View All Apps" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [self showAllAppsForHost:host view:view];
        }]];

#if !TARGET_OS_TV
        if (host.isNvidiaServerSoftware) {
            [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
                [Utils launchUrl:kGameStreamEndOfServiceURL];
            }]];
        }
#endif
    }
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Test Network" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self testNetwork];
    }]];
#if !TARGET_OS_TV
    if (host.state != StateOnline) {
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"NVIDIA GameStream End-of-Service" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:kGameStreamEndOfServiceURL];
        }]];
        [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Connection Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
            [Utils launchUrl:kTroubleshootingURL];
        }]];
    }
#endif
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Remove Host" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self removeHost:host];
    }]];
    [longClickAlert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    // these two lines are required for iPad support of UIAlertSheet
    longClickAlert.popoverPresentationController.sourceView = view;

    longClickAlert.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:longClickAlert animated:YES completion:nil];
}

#if !TARGET_OS_TV
// What the old long press offered, as a context menu
- (UIMenu*)menuForHost:(TemporaryHost*)host sourceView:(UIView*)view {
    NSMutableArray<UIMenuElement*>* primary = [NSMutableArray array];
    NSMutableArray<UIMenuElement*>* help = [NSMutableArray array];

    if (host.state == StateOnline && host.pairState == PairStatePaired) {
        // Both ways in, the one a tap does first
        UIAction* apps = [UIAction actionWithTitle:@"Show Apps" image:[UIImage systemImageNamed:@"square.grid.2x2"] identifier:nil handler:^(__kindof UIAction* action) {
            [self hostClicked:host view:view];
        }];
        UIAction* desktop = [UIAction actionWithTitle:@"Connect to Desktop" image:[UIImage systemImageNamed:@"display"] identifier:nil handler:^(__kindof UIAction* action) {
            [self connectToDesktopOfHost:host view:view];
        }];
        if (HostCardActions.tapActionIsDesktop) {
            [primary addObjectsFromArray:@[desktop, apps]];
        }
        else {
            [primary addObjectsFromArray:@[apps, desktop]];
        }
        [primary addObject:[UIAction actionWithTitle:@"View All Apps" image:[UIImage systemImageNamed:@"eye"] identifier:nil handler:^(__kindof UIAction* action) {
            [self showAllAppsForHost:host view:view];
        }]];
        TemporaryApp* running = [self findRunningApp:host];
        if (host.currentGame != nil && ![host.currentGame isEqualToString:@"0"]) {
            NSString* title = running != nil ? [NSString stringWithFormat:@"Quit %@", running.name] : @"Quit Running App";
            UIAction* quit = [UIAction actionWithTitle:title image:[UIImage systemImageNamed:@"stop.fill"] identifier:nil handler:^(__kindof UIAction* action) {
                [self quitRunningAppOnHost:host];
            }];
            quit.attributes = UIMenuElementAttributesDestructive;
            [primary addObject:quit];
        }
        if (host.isNvidiaServerSoftware) {
            [help addObject:[self gameStreamEndOfServiceAction]];
        }
    }
    else if (host.state == StateOnline) {
        [primary addObject:[UIAction actionWithTitle:@"Pair" image:[UIImage systemImageNamed:@"lock.open"] identifier:nil handler:^(__kindof UIAction* action) {
            [self hostClicked:host view:view];
        }]];
    }
    else {
        [primary addObject:[UIAction actionWithTitle:@"Wake" image:[UIImage systemImageNamed:@"power"] identifier:nil handler:^(__kindof UIAction* action) {
            [self wakeHost:host];
        }]];
    }
    [primary addObject:[UIAction actionWithTitle:@"Test Connection" image:[UIImage systemImageNamed:@"network"] identifier:nil handler:^(__kindof UIAction* action) {
        [self testNetwork];
    }]];

    __weak typeof(self) weakSelf = self;
    UIAction* hostSettings = [UIAction actionWithTitle:@"Host Settings…"
                                                 image:[UIImage systemImageNamed:@"slider.horizontal.3"]
                                            identifier:nil
                                               handler:^(__kindof UIAction* action) {
        UIViewController* settingsVC = [HostSettingsEntry makeViewControllerWithHostUUID:host.uuid
                                                                                hostName:host.name
                                                                            hostPlatform:host.hostPlatform];
        [[weakSelf activeViewController] presentViewController:settingsVC animated:YES completion:nil];
    }];
    if ([HostOverridesStore hasOverridesWithHostUUID:host.uuid]) {
        hostSettings.subtitle = @"Customized";
    }
    [primary addObject:hostSettings];

    if (host.state != StateOnline) {
        [help addObject:[UIAction actionWithTitle:@"Connection Help" image:[UIImage systemImageNamed:@"questionmark.circle"] identifier:nil handler:^(__kindof UIAction* action) {
            [Utils launchUrl:kTroubleshootingURL];
        }]];
        [help addObject:[self gameStreamEndOfServiceAction]];
    }

    UIAction* remove = [UIAction actionWithTitle:@"Remove" image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(__kindof UIAction* action) {
        [self confirmRemoveHost:host sourceView:view];
    }];
    remove.attributes = UIMenuElementAttributesDestructive;

    NSMutableArray<UIMenuElement*>* sections = [NSMutableArray array];
    [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:primary]];
    if (help.count > 0) {
        [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:help]];
    }
    [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[remove]]];

    NSString* title = [NSString stringWithFormat:@"%@ · %@", host.name, [HostsGrid statusTextForHost:host]];
    return [UIMenu menuWithTitle:title children:sections];
}

- (UIAction*)gameStreamEndOfServiceAction {
    return [UIAction actionWithTitle:@"NVIDIA GameStream End-of-Service" image:[UIImage systemImageNamed:@"info.circle"] identifier:nil handler:^(__kindof UIAction* action) {
        [Utils launchUrl:kGameStreamEndOfServiceURL];
    }];
}

- (void)confirmRemoveHost:(TemporaryHost*)host sourceView:(UIView*)view {
    NSString* message = host.pairState == PairStatePaired
        ? @"To stream from it again, you'll need to add it and pair again."
        : @"Moonlight forgets it until it's found on the network again or you add it.";
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Remove %@?", host.name]
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self removeHost:host];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}

// Tapping an offline computer offers what can help, anchored to its card
- (void)showOfflineOptionsForHost:(TemporaryHost*)host sourceView:(UIView*)view {
    UIAlertController* sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ is offline", host.name]
                                                                   message:@"Moonlight can't reach this computer. Wake it, or check that it's on and connected to the same network."
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Wake" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self wakeHost:host];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Test Connection" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self testNetwork];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Connection Help" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [Utils launchUrl:kTroubleshootingURL];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = view;
    sheet.popoverPresentationController.sourceRect = view.bounds;
    [[self activeViewController] presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - Connecting to a computer's desktop

// A computer's desktop is its app named Desktop, which Sunshine sets up by default
- (TemporaryApp*)desktopAppForHost:(TemporaryHost*)host {
    for (TemporaryApp* app in host.appList) {
        NSString* name = [app.name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (name != nil && [name caseInsensitiveCompare:@"Desktop"] == NSOrderedSame) {
            return app;
        }
    }
    return nil;
}

// Streams the computer's desktop without opening its apps. Leaving the stream comes back here,
// because the navigation stack returns to the screen a stream was started from. This doesn't
// select the computer (_selectedHost), so coming back doesn't open its apps either.
- (void)connectToDesktopOfHost:(TemporaryHost*)host view:(UIView*)view {
    if (host.state != StateOnline || host.pairState != PairStatePaired) {
        // Pairing, waking, and waiting for a computer's state work as a tap always has
        [self hostClicked:host view:view];
        return;
    }

    TemporaryApp* desktop = [self desktopAppForHost:host];
    if (desktop != nil) {
        [self startDesktop:desktop view:view];
        return;
    }

    // The list isn't loaded yet, or it was saved before the computer had a Desktop app: ask for it
    [self disableNavigation];
    [self showLoadingFrameWithText:[NSString stringWithFormat:@"Connecting to %@…", host.name] completion:^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            AppListResponse* appListResp = nil;
            NSSet* sampleList = nil;
            if (ML_SAMPLE_DATA) {
#if DEBUG
                // Sample computers take a moment, as a real one would, then answer from memory
                sleep(1);
                sampleList = [self sampleAppListForHost:host];
#endif
            }
            else {
                // Exempt this host from discovery while handling the applist query
                [self->_discMan pauseDiscoveryForHost:host];
                appListResp = [ConnectionHelper getAppListForHost:host];
                [self->_discMan resumeDiscoveryForHost:host];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                if (sampleList != nil) {
                    host.appList = sampleList;
                }
                else if (appListResp == nil || ![appListResp isStatusOk] || [appListResp getAppList] == nil) {
                    Log(LOG_W, @"Failed to get applist for the desktop: %@", appListResp.statusMessage);
                    UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Couldn't connect to %@", host.name]
                                                                                   message:appListResp.statusMessage
                                                                            preferredStyle:UIAlertControllerStyleAlert];
                    [Utils addHelpOptionToDialog:alert];
                    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                    [self hideLoadingFrame:^{
                        [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                    }];
                    return;
                }
                else {
                    [self updateApplist:[appListResp getAppList] forHost:host];
                }

                TemporaryApp* found = [self desktopAppForHost:host];
                [self hideLoadingFrame:^{
                    if (found != nil) {
                        [self startDesktop:found view:view];
                    }
                    else {
                        [self showNoDesktopForHost:host view:view];
                    }
                }];
            });
        });
    }];
}

// Starts the desktop by the rules the app grid uses: resume it if it's running, and ask first if
// another app is running
- (void)startDesktop:(TemporaryApp*)desktop view:(UIView*)view {
    Log(LOG_I, @"Connecting to the desktop of %@", desktop.host.name);
    [self appClicked:desktop view:view];
}

- (void)showNoDesktopForHost:(TemporaryHost*)host view:(UIView*)view {
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ has no desktop to connect to", host.name]
                                                                   message:@"Moonlight connects to a computer's desktop through its app named Desktop, and this computer doesn't share one. Add it in Sunshine, or choose one of the apps it does share."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* apps = [UIAlertAction actionWithTitle:@"Show Apps" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self hostClicked:host view:view];
    }];
    [alert addAction:apps];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    alert.preferredAction = apps;
    [[self activeViewController] presentViewController:alert animated:YES completion:nil];
}
#endif

- (void) addHostClicked {
    Log(LOG_D, @"Clicked add host");
    UIAlertController* alertController = [UIAlertController alertControllerWithTitle:@"Add Computer"
                                                                             message:@"If Moonlight doesn't find your computer on its own, enter its IP address or host name."
                                                                      preferredStyle:UIAlertControllerStyleAlert];
    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    UIAlertAction* addAction = [UIAlertAction actionWithTitle:@"Add" style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        NSString* hostAddress = [((UITextField*)[[alertController textFields] objectAtIndex:0]).text trim];
        if (hostAddress.length == 0) {
            return;
        }
        [self showLoadingFrameWithText:[NSString stringWithFormat:@"Looking for %@…", hostAddress] completion:^{
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                [self->_discMan discoverHost:hostAddress withCallback:^(TemporaryHost* host, NSString* error){
                    if (host != nil) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                @synchronized(hostList) {
                                    [hostList addObject:host];
                                }
                                [self updateHosts];
                            }];
                        });
                    } else {
                        unsigned int portTestResults = LiTestClientConnectivity(CONN_TEST_SERVER, 443,
                                                                                ML_PORT_FLAG_TCP_47984 | ML_PORT_FLAG_TCP_47989);
                        if (portTestResults != ML_TEST_RESULT_INCONCLUSIVE && portTestResults != 0) {
                            error = [error stringByAppendingString:@"\n\nYour device's network connection is blocking Moonlight. Streaming may not work while connected to this network."];
                        }

                        UIAlertController* hostNotFoundAlert = [UIAlertController alertControllerWithTitle:@"Couldn't add the computer" message:error preferredStyle:UIAlertControllerStyleAlert];
                        [Utils addHelpOptionToDialog:hostNotFoundAlert];
                        [hostNotFoundAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideLoadingFrame:^{
                                [[self activeViewController] presentViewController:hostNotFoundAlert animated:YES completion:nil];
                            }];
                        });
                    }
                }];
            });
        }];
    }];
#if !TARGET_OS_TV
    // tvOS edits the text on its own keyboard screen and may not report each change, so Add
    // stays on there (an empty address is ignored)
    addAction.enabled = NO;
#endif
    [alertController addAction:addAction];
    alertController.preferredAction = addAction;
    [alertController addTextFieldWithConfigurationHandler:^(UITextField* textField) {
        textField.placeholder = @"IP address or host name";
        textField.keyboardType = UIKeyboardTypeURL;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.spellCheckingType = UITextSpellCheckingTypeNo;
        textField.returnKeyType = UIReturnKeyDone;
        // Add stays off until there's something to look for
        [textField addAction:[UIAction actionWithHandler:^(__kindof UIAction* action) {
            addAction.enabled = [textField.text trim].length > 0;
        }] forControlEvents:UIControlEventEditingChanged];
    }];
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

- (void) prepareToStreamApp:(TemporaryApp *)app {
    _streamConfig = [[StreamConfiguration alloc] init];
    _streamConfig.host = app.host.activeAddress;
    _streamConfig.hostUUID = app.host.uuid;
    _streamConfig.hostName = app.host.name;
    _streamConfig.httpsPort = app.host.httpsPort;
    _streamConfig.appID = app.id;
    _streamConfig.appName = app.name;
    _streamConfig.serverCert = app.host.serverCert;

    DataManager* dataMan = [[DataManager alloc] init];
    TemporarySettings* streamSettings = [dataMan getSettings];

    // Stored settings mark Automatic with zero. Turn those into real values here, for the window
    // the stream will fill as it's held now, so nothing after this sees a zero.
    int storedFrameRate = [streamSettings.framerate intValue];
    int storedWidth = [streamSettings.width intValue];
    int storedHeight = [streamSettings.height intValue];
    BOOL automaticSize = storedWidth <= 0 || storedHeight <= 0;
    BOOL automaticFrameRate = storedFrameRate <= 0;
#if DEBUG
    if (ML_SAMPLE_DATA && [[[NSUserDefaults standardUserDefaults] stringForKey:@"MLSampleResolution"] isEqualToString:@"automatic"]) {
        // Check Automatic without changing the saved settings
        storedWidth = storedHeight = storedFrameRate = 0;
        automaticSize = automaticFrameRate = YES;
    }
#endif
#if TARGET_OS_TV
    UIScreen* screen = [UIScreen mainScreen];
    _streamConfig.frameRate = automaticFrameRate ? (int)MAX(30, screen.maximumFramesPerSecond) : storedFrameRate;
    if (automaticSize) {
        // Automatic on the Apple TV is the size of the display mode it's in now
        _streamConfig.width = (int)MAX(screen.nativeBounds.size.width, screen.nativeBounds.size.height);
        _streamConfig.height = (int)MIN(screen.nativeBounds.size.width, screen.nativeBounds.size.height);
    }
    else {
        _streamConfig.width = storedWidth;
        _streamConfig.height = storedHeight;
    }
#else
    CGSize resolutionOverride = [HostOverridesStore effectiveResolutionOverrideWithHostUUID:app.host.uuid];
    if (resolutionOverride.width < 0 || resolutionOverride.height < 0) {
        automaticSize = YES;
    }
    else if (resolutionOverride.width > 0 && resolutionOverride.height > 0) {
        storedWidth = (int)resolutionOverride.width;
        storedHeight = (int)resolutionOverride.height;
        automaticSize = NO;
    }

    UIWindow* window = [self streamWindow];
    UIScreen* screen = window.windowScene.screen;
    if (screen != nil) {
        _streamConfig.frameRate = (int)[AutoStreamSize frameRateWithStored:storedFrameRate screen:screen];
    }
    else {
        _streamConfig.frameRate = automaticFrameRate ? 60 : storedFrameRate;
    }
    if (automaticSize && window != nil) {
        BOOL landscapeLock = [[NSUserDefaults standardUserDefaults] boolForKey:StreamPreferenceKeys.landscapeLock];
        CGSize size = [AutoStreamSize pixelSizeWithWindow:window
                                             hostPlatform:app.host.hostPlatform
                                                 hostUUID:app.host.uuid
                                                landscape:landscapeLock];
        _streamConfig.width = (int)size.width;
        _streamConfig.height = (int)size.height;
    }
    else if (automaticSize) {
        // No window to measure (shouldn't happen): the old default
        _streamConfig.width = 1280;
        _streamConfig.height = 720;
    }
    else {
        _streamConfig.width = storedWidth;
        _streamConfig.height = storedHeight;
    }
#endif
    _streamConfig.automaticResolution = automaticSize;
    _streamConfig.automaticFrameRate = automaticFrameRate;

    // Don't stream more FPS than the display can show
    if (_streamConfig.frameRate > screen.maximumFramesPerSecond && screen.maximumFramesPerSecond > 0) {
        _streamConfig.frameRate = (int)screen.maximumFramesPerSecond;
        Log(LOG_W, @"Clamping FPS to maximum refresh rate: %d", _streamConfig.frameRate);
    }
    Log(LOG_I, @"Streaming at %dx%d, %d FPS%@%@", _streamConfig.width, _streamConfig.height, _streamConfig.frameRate,
        automaticSize ? @" (Automatic size)" : @"", automaticFrameRate ? @" (Automatic frame rate)" : @"");
#if TARGET_OS_TV
    // Don't allow streaming 4K on the Apple TV HD
    struct utsname systemInfo;
    uname(&systemInfo);
    if (strcmp(systemInfo.machine, "AppleTV5,3") == 0 && _streamConfig.height >= 2160) {
        Log(LOG_W, @"4K streaming not supported on Apple TV HD");
        _streamConfig.width = 1920;
        _streamConfig.height = 1080;
    }
#endif

    _streamConfig.bitRate = [streamSettings.bitrate intValue];
    _streamConfig.optimizeGameSettings = streamSettings.optimizeGames;
    _streamConfig.playAudioOnPC = streamSettings.playAudioOnPC;
#if !TARGET_OS_TV
    NSInteger bitrateOverride = [HostOverridesStore effectiveBitrateKbpsWithHostUUID:app.host.uuid];
    if (bitrateOverride > 0) {
        _streamConfig.bitRate = (int)bitrateOverride;
    }
    else {
        // Automatic unless set by hand: the bitrate suggested for the size and rate the stream really has
        _streamConfig.bitRate = (int)[SettingsBitrate streamKbpsForWidth:_streamConfig.width
                                                                  height:_streamConfig.height
                                                               frameRate:_streamConfig.frameRate];
    }
    _streamConfig.playAudioOnPC = [HostOverridesStore effectivePlayAudioOnPCWithHostUUID:app.host.uuid
                                                                           globalDefault:streamSettings.playAudioOnPC];
#endif
    _streamConfig.useFramePacing = streamSettings.useFramePacing;
    _streamConfig.swapABXYButtons = streamSettings.swapABXYButtons;

    // multiController must be set before calling getConnectedGamepadMask
    _streamConfig.multiController = streamSettings.multiController;
    _streamConfig.gamepadMask = [ControllerSupport getConnectedGamepadMask:_streamConfig];

    // Probe for supported channel configurations
    int physicalOutputChannels = (int)[AVAudioSession sharedInstance].maximumOutputNumberOfChannels;
    Log(LOG_I, @"Audio device supports %d channels", physicalOutputChannels);

    int numberOfChannels = MIN([streamSettings.audioConfig intValue], physicalOutputChannels);
    Log(LOG_I, @"Selected number of audio channels %d", numberOfChannels);
    if (numberOfChannels >= 8) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_71_SURROUND;
    }
    else if (numberOfChannels >= 6) {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_51_SURROUND;
    }
    else {
        _streamConfig.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    }

    _streamConfig.serverCodecModeSupport = app.host.serverCodecModeSupport;
    // Known before the stream starts, so the stream screen can leave room for the host's keys
    _streamConfig.hostPlatform = app.host.hostPlatform;

    switch (streamSettings.preferredCodec) {
        case CODEC_PREF_AV1:
#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN8;
            }
#endif
            // Fall-through

        case CODEC_PREF_AUTO:
        case CODEC_PREF_HEVC:
            if (VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
                _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;
            }
            // Fall-through

        case CODEC_PREF_H264:
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H264;
            break;
    }

    // HEVC is supported if the user wants it (or it's required by the chosen resolution) and the SoC supports it
    if ((_streamConfig.width > 4096 || _streamConfig.height > 4096 || streamSettings.enableHdr) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265;

        // HEVC Main10 is supported if the user wants it and the display supports it
        if (streamSettings.enableHdr && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
            _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10;
        }
    }

#if defined(__IPHONE_16_0) || defined(__TVOS_16_0)
    // Add the AV1 Main10 format if AV1 and HDR are both enabled and supported
    if ((_streamConfig.supportedVideoFormats & VIDEO_FORMAT_MASK_AV1) && streamSettings.enableHdr &&
        VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) && (AVPlayer.availableHDRModes & AVPlayerHDRModeHDR10) != 0) {
        _streamConfig.supportedVideoFormats |= VIDEO_FORMAT_AV1_MAIN10;
    }
#endif
}

#if !TARGET_OS_TV
// The window the stream will fill: this screen's, or the app's when this one isn't showing
- (UIWindow*)streamWindow {
    UIWindow* window = self.view.window ?: self.navigationController.view.window;
    if (window == nil) {
        window = ((AppDelegate*)[UIApplication sharedApplication].delegate).window;
    }
    return window;
}
#endif

#pragma mark - What an app's menu does

// Starts a stream of the app, or resumes it if it's the one running
- (void)streamApp:(TemporaryApp*)app {
#if DEBUG
    if (ML_SAMPLE_DATA) {
        [self showSampleStreamForApp:app];
        return;
    }
#endif
    [_appManager stopRetrieving];
    Log(LOG_I, @"Streaming application: %@", app.name);
    [self prepareToStreamApp:app];
    [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
}

// Quits the app running on the computer, then starts app unless app is the one that was running
- (void)quitRunningApp:(TemporaryApp*)currentApp thenStartApp:(TemporaryApp*)app {
    Log(LOG_I, @"Quitting application: %@", currentApp.name);
#if DEBUG
    if (ML_SAMPLE_DATA) {
        // Sample computers quit at once, without the network
        app.host.currentGame = @"0";
        if ([app.id isEqualToString:currentApp.id]) {
            [self updateAppsForHost:app.host];
        }
        else {
            [self showSampleStreamForApp:app];
        }
        return;
    }
#endif
    [_appManager stopRetrieving];
    [self showLoadingFrameWithText:[NSString stringWithFormat:@"Quitting %@…", currentApp.name] completion:^{
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            HttpManager* hMan = [[HttpManager alloc] initWithHost:app.host];
            HttpResponse* quitResponse = [[HttpResponse alloc] init];
            HttpRequest* quitRequest = [HttpRequest requestForResponse: quitResponse withUrlRequest:[hMan newQuitAppRequest]];

            // Exempt this host from discovery while handling the quit operation
            [self->_discMan pauseDiscoveryForHost:app.host];
            [hMan executeRequestSynchronously:quitRequest];
            if (quitResponse.statusCode == 200) {
                ServerInfoResponse* serverInfoResp = [[ServerInfoResponse alloc] init];
                [hMan executeRequestSynchronously:[HttpRequest requestForResponse:serverInfoResp withUrlRequest:[hMan newServerInfoRequest:false]
                                                                    fallbackError:401 fallbackRequest:[hMan newHttpServerInfoRequest]]];
                if (![serverInfoResp isStatusOk] || [[serverInfoResp getStringTag:@"state"] hasSuffix:@"_SERVER_BUSY"]) {
                    // On newer GFE versions, the quit request succeeds even though the app doesn't
                    // really quit if another client tries to kill your app. We'll patch the response
                    // to look like the old error in that case, so the UI behaves.
                    quitResponse.statusCode = 599;
                }
                else if ([serverInfoResp isStatusOk]) {
                    // Update the host object with this info
                    [serverInfoResp populateHost:app.host];
                }
            }
            [self->_discMan resumeDiscoveryForHost:app.host];

            // If it fails, display an error and stop the current operation
            if (quitResponse.statusCode != 200) {
                UIAlertController* alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Couldn't quit %@", currentApp.name]
                                                                               message:@"If another device started it, quit it from that device."
                                                                        preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self updateAppsForHost:app.host];
                    [self hideLoadingFrame: ^{
                        [[self activeViewController] presentViewController:alert animated:YES completion:nil];
                    }];
                });
            }
            else {
                app.host.currentGame = @"0";
                dispatch_async(dispatch_get_main_queue(), ^{
                    // If it succeeds and we're to start streaming, segue to the stream
                    if (![app.id isEqualToString:currentApp.id]) {
                        [self prepareToStreamApp:app];
                        [self hideLoadingFrame: ^{
                            [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
                        }];
                    }
                    else {
                        // Otherwise, just hide the loading icon
                        [self updateAppsForHost:app.host];
                        [self hideLoadingFrame:nil];
                    }
                });
            }
        });
    }];
}

- (void)toggleHiddenForApp:(TemporaryApp*)app {
    app.hidden = !app.hidden;
    [self updateAppEntry:app forHost:app.host];

    // Don't call updateAppsForHost because that will nuke this
    // app immediately if we're not showing hidden apps.
#if !TARGET_OS_TV
    [_appsController reloadApp:app];
#endif
}

- (void)appLongClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Long clicked app: %@", app.name);

    [_appManager stopRetrieving];

    TemporaryApp* currentApp = [self findRunningApp:app.host];

    NSString* message;

    if (currentApp == nil || [app.id isEqualToString:currentApp.id]) {
        if (app.hidden) {
            message = @"Hidden";
        }
        else {
            message = @"";
        }
    }
    else {
        message = [NSString stringWithFormat:@"%@ is currently running", currentApp.name];
    }

    UIAlertController* alertController = [UIAlertController
                                          alertControllerWithTitle: app.name
                                          message:message
                                          preferredStyle:UIAlertControllerStyleActionSheet];

    [alertController addAction:[UIAlertAction
                                actionWithTitle:currentApp == nil ? @"Launch App" : ([app.id isEqualToString:currentApp.id] ? @"Resume App" : @"Resume Running App") style:UIAlertActionStyleDefault handler:^(UIAlertAction* action){
        [self streamApp:currentApp != nil ? currentApp : app];
    }]];

    if (currentApp != nil) {
        [alertController addAction:[UIAlertAction actionWithTitle:
                                    [app.id isEqualToString:currentApp.id] ? @"Quit App" : @"Quit Running App and Start" style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action){
            [self quitRunningApp:currentApp thenStartApp:app];
        }]];
    }

    if (currentApp == nil || ![app.id isEqualToString:currentApp.id] || app.hidden) {
        [alertController addAction:[UIAlertAction actionWithTitle:app.hidden ? @"Show App" : @"Hide App"
                                                            style:app.hidden ? UIAlertActionStyleDefault : UIAlertActionStyleDestructive
                                                          handler:^(UIAlertAction* action) {
            [self toggleHiddenForApp:app];
        }]];
    }

    [alertController addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    // these two lines are required for iPad support of UIAlertSheet
    alertController.popoverPresentationController.sourceView = view;

    alertController.popoverPresentationController.sourceRect = CGRectMake(view.bounds.size.width / 2.0, view.bounds.size.height / 2.0, 1.0, 1.0); // center of the view
    [[self activeViewController] presentViewController:alertController animated:YES completion:nil];
}

#if !TARGET_OS_TV
- (UIMenu*)menuForApp:(TemporaryApp*)app {
    TemporaryApp* currentApp = [self findRunningApp:app.host];
    BOOL isCurrent = currentApp != nil && [app.id isEqualToString:currentApp.id];
    NSMutableArray<UIMenuElement*>* stream = [NSMutableArray array];

    if (currentApp == nil) {
        [stream addObject:[UIAction actionWithTitle:@"Start" image:[UIImage systemImageNamed:@"play.fill"] identifier:nil handler:^(__kindof UIAction* action) {
            [self streamApp:app];
        }]];
    }
    else {
        NSString* resumeTitle = isCurrent ? @"Resume" : [NSString stringWithFormat:@"Resume %@", currentApp.name];
        [stream addObject:[UIAction actionWithTitle:resumeTitle image:[UIImage systemImageNamed:@"play.fill"] identifier:nil handler:^(__kindof UIAction* action) {
            [self streamApp:currentApp];
        }]];
        NSString* quitTitle = isCurrent ? @"Quit" : [NSString stringWithFormat:@"Quit %@ and Start", currentApp.name];
        UIAction* quit = [UIAction actionWithTitle:quitTitle image:[UIImage systemImageNamed:@"xmark.circle"] identifier:nil handler:^(__kindof UIAction* action) {
            [self quitRunningApp:currentApp thenStartApp:app];
        }];
        quit.attributes = UIMenuElementAttributesDestructive;
        [stream addObject:quit];
    }

    NSMutableArray<UIMenuElement*>* sections = [NSMutableArray array];
    [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:stream]];

    // The running app can't be hidden, as before
    if (!isCurrent || app.hidden) {
        UIAction* hide = [UIAction actionWithTitle:app.hidden ? @"Show App" : @"Hide App"
                                             image:[UIImage systemImageNamed:app.hidden ? @"eye" : @"eye.slash"]
                                        identifier:nil handler:^(__kindof UIAction* action) {
            [self toggleHiddenForApp:app];
        }];
        [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[hide]]];
    }

    NSString* title = app.name;
    if (isCurrent) {
        title = [NSString stringWithFormat:@"%@ · Running", app.name];
    }
    else if (currentApp != nil) {
        title = [NSString stringWithFormat:@"%@ · %@ is running", app.name, currentApp.name];
    }
    else if (app.hidden) {
        title = [NSString stringWithFormat:@"%@ · Hidden", app.name];
    }
    return [UIMenu menuWithTitle:title children:sections];
}

// Another app is running: it has to quit before this one can start, so ask
- (void)confirmReplacingRunningApp:(TemporaryApp*)currentApp withApp:(TemporaryApp*)app sourceView:(UIView*)view {
    UIAlertController* sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@ is running", currentApp.name]
                                                                   message:[NSString stringWithFormat:@"Quit it to start %@, or go back to it.", app.name]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"Resume %@", currentApp.name] style:UIAlertActionStyleDefault handler:^(UIAlertAction* action) {
        [self streamApp:currentApp];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"Quit %@ and Start", currentApp.name] style:UIAlertActionStyleDestructive handler:^(UIAlertAction* action) {
        [self quitRunningApp:currentApp thenStartApp:app];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = view;
    sheet.popoverPresentationController.sourceRect = view.bounds;
    [[self activeViewController] presentViewController:sheet animated:YES completion:nil];
}
#endif

- (void) appClicked:(TemporaryApp *)app view:(UIView *)view {
    Log(LOG_D, @"Clicked app: %@", app.name);

    TemporaryApp* currentApp = [self findRunningApp:app.host];
#if TARGET_OS_TV
    if (currentApp != nil) {
        // If there's a running app, display a menu
        [self appLongClicked:app view:view];
        return;
    }
#else
    if (currentApp != nil && [currentApp.id isEqualToString:app.id]) {
        // Tapping the running app goes back to it
        [self streamApp:currentApp];
        return;
    }
    if (currentApp != nil) {
        [self confirmReplacingRunningApp:currentApp withApp:app sourceView:view];
        return;
    }
#endif
    [self streamApp:app];
}

- (TemporaryApp*) findRunningApp:(TemporaryHost*)host {
    for (TemporaryApp* app in host.appList) {
        if ([app.id isEqualToString:host.currentGame]) {
            return app;
        }
    }
    return nil;
}

#if TARGET_OS_TV
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [self appClicked:_sortedAppList[indexPath.row] view:nil];
}
#endif

- (void)prepareForSegue:(UIStoryboardSegue *)segue sender:(id)sender {
    if ([segue.destinationViewController isKindOfClass:[StreamFrameViewController class]]) {
        StreamFrameViewController* streamFrame = segue.destinationViewController;
        streamFrame.streamConfig = _streamConfig;
#if !TARGET_OS_TV
        // The stream takes over: stop looking for computers until we're back
        [self stopBrowsing];
#endif
    }
}

- (void) showLoadingFrame:(void (^)(void))completion {
    [self showLoadingFrameWithText:nil completion:completion];
}

- (void) showLoadingFrameWithText:(NSString*)text completion:(void (^)(void))completion {
    if (!_loadingFrame.isShown) {
        _loadingFrame.statusText = text;
    }
    [_loadingFrame showLoadingFrame:completion];
}

- (void) hideLoadingFrame:(void (^)(void))completion {
    [self enableNavigation];
    [_loadingFrame dismissLoadingFrame:completion];
}

#if TARGET_OS_TV
- (void)adjustScrollViewForSafeArea:(UIScrollView*)view {
    if (self.view.safeAreaInsets.left >= 20 || self.view.safeAreaInsets.right >= 20) {
        view.contentInset = UIEdgeInsetsMake(0, 20, 0, 20);
    }
}

// Adjust the subviews for the safe area on the iPhone X.
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];

    [self adjustScrollViewForSafeArea:self.collectionView];
    [self adjustScrollViewForSafeArea:self->hostScrollView];
}
#endif

- (void)viewDidLoad
{
    [super viewDidLoad];

#if DEBUG
    NSString* sampleMode = [[NSUserDefaults standardUserDefaults] stringForKey:@"MLSampleData"];
    _sampleData = sampleMode != nil && ![sampleMode isEqualToString:@"NO"];
#endif

#if !TARGET_OS_TV
    [self setUpNavigationBar];
    _hostsGrid = [[HostsGrid alloc] initWithViewController:self delegate:self];
#else
    // The settings button will direct the user into the Settings app on tvOS
    [_settingsButton setTarget:self];
    [_settingsButton setAction:@selector(openTvSettings:)];

    // Restore focus on the selected app on view controller pop navigation
    self.restoresFocusAfterTransition = NO;
    self.collectionView.remembersLastFocusedIndexPath = YES;

    _menuRecognizer = [[UITapGestureRecognizer alloc] init];
    [_menuRecognizer addTarget:self action: @selector(showHostSelectionView)];
    _menuRecognizer.allowedPressTypes = [[NSArray alloc] initWithObjects:[NSNumber numberWithLong:UIPressTypeMenu], nil];

    self.navigationController.navigationBar.titleTextAttributes = [NSDictionary dictionaryWithObject:[UIColor whiteColor] forKey:NSForegroundColorAttributeName];
#endif

    _loadingFrame = [self.storyboard instantiateViewControllerWithIdentifier:@"loadingFrame"];

    // Set up crypto
    [CryptoManager generateKeyPairUsingSSL];
    _uniqueId = [IdManager getUniqueId];
    _clientCert = [CryptoManager readCertFromFile];

    _appManager = [[AppAssetManager alloc] initWithCallback:self];
    _opQueue = [[NSOperationQueue alloc] init];

    // Only initialize the host picker list once
    if (hostList == nil) {
        hostList = [[NSMutableSet alloc] init];
    }

    _boxArtCache = [[NSCache alloc] init];

#if TARGET_OS_TV
    hostScrollView = [[ComputerScrollView alloc] init];
    hostScrollView.frame = CGRectMake(0, self.navigationController.navigationBar.frame.origin.y + self.navigationController.navigationBar.frame.size.height, self.view.frame.size.width, self.view.frame.size.height / 2);
    [hostScrollView setShowsHorizontalScrollIndicator:NO];
    hostScrollView.delaysContentTouches = NO;

    self.collectionView.delaysContentTouches = NO;
    self.collectionView.allowsMultipleSelection = NO;
    // This is the only way to get long press events on a UICollectionViewCell :(
    UILongPressGestureRecognizer* cellLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleCollectionViewLongPress:)];
    cellLongPress.delaysTouchesBegan = YES;
    [self.collectionView addGestureRecognizer:cellLongPress];
#endif

#if DEBUG
    if (_sampleData) {
        // Made-up computers, held only in memory. Discovery stays off so nothing goes on the network.
        if (![sampleMode isEqualToString:@"empty"]) {
            [hostList addObjectsFromArray:[self makeSampleHosts]];
        }
        [self updateHosts];
#if TARGET_OS_TV
        [self.view addSubview:hostScrollView];
#endif
        return;
    }
#endif

    [self retrieveSavedHosts];
    _discMan = [[DiscoveryManager alloc] initWithHosts:[hostList allObjects] andCallback:self];

#if TARGET_OS_TV
    if ([hostList count] == 1) {
        [self hostClicked:[hostList anyObject] view:nil];
    }
    else {
        [self updateTitle];
        [self.view addSubview:hostScrollView];
    }
#else
    // With one computer, opening it waits until the screen is up (viewDidAppear)
    [self updateTitle];
#endif
}

#if !TARGET_OS_TV
- (void)setUpNavigationBar {
    [self updateTitle];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;

    UIBarButtonItem* add = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"]
                                                            style:UIBarButtonItemStylePlain
                                                           target:self
                                                           action:@selector(addHostClicked)];
    add.accessibilityLabel = @"Add Computer";
    UIBarButtonItem* settings = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(showSettings)];
    settings.accessibilityLabel = @"Settings";
    self.navigationItem.rightBarButtonItems = @[add, settings];

    // Swiping in from the leading edge opens Settings. Only this screen has the gesture: on the
    // Apps screen that edge is the swipe back.
    _settingsSwipe = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(handleSettingsSwipe:)];
    _settingsSwipe.delegate = self;
    [self updateSettingsSwipeEdge];
    [self.view addGestureRecognizer:_settingsSwipe];
    // A swipe from the edge is the swipe, not the start of a scroll
    [self.collectionView.panGestureRecognizer requireGestureRecognizerToFail:_settingsSwipe];
    [self registerForTraitChanges:@[UITraitLayoutDirection.class] withAction:@selector(updateSettingsSwipeEdge)];
}

- (void)updateSettingsSwipeEdge {
    BOOL rightToLeft = self.traitCollection.layoutDirection == UITraitEnvironmentLayoutDirectionRightToLeft;
    _settingsSwipe.edges = rightToLeft ? UIRectEdgeRight : UIRectEdgeLeft;
}

// Opens Settings once the swipe has clearly started across the screen, rather than at the first
// touch near the edge
- (void)handleSettingsSwipe:(UIScreenEdgePanGestureRecognizer*)swipe {
    switch (swipe.state) {
        case UIGestureRecognizerStateBegan:
            _settingsSwipeFired = NO;
            break;
        case UIGestureRecognizerStateChanged:
        case UIGestureRecognizerStateEnded: {
            if (_settingsSwipeFired) {
                break;
            }
            CGFloat direction = swipe.edges == UIRectEdgeRight ? -1 : 1;
            CGFloat distance = [swipe translationInView:self.view].x * direction;
            CGFloat speed = [swipe velocityInView:self.view].x * direction;
            if (distance > 48 || (distance > 16 && speed > 500)) {
                _settingsSwipeFired = YES;
                [self showSettings];
            }
            break;
        }
        default:
            break;
    }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer == _settingsSwipe) {
        // Not while something covers this screen, such as the waiting card or an alert
        return self.navigationController.topViewController == self && self.presentedViewController == nil
            && self.navigationController.presentedViewController == nil && !_loadingFrame.isShown;
    }
    return YES;
}

- (void)showSettings {
    if (self.navigationController.presentedViewController != nil || self.presentedViewController != nil) {
        // Already showing (the gear, the swipe, and Command-comma can all ask), or something else is up
        return;
    }
    UIViewController* settings = [ModernSettings makeViewController];
    settings.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.lastObject;
    [self presentViewController:settings animated:YES completion:nil];
}

- (void)refreshDiscovery {
    // Start over, so computers that were found before (or removed) are looked for again
    [_discMan stopDiscovery];
    [_discMan resetDiscoveryState];
    [_discMan startDiscovery];
}

- (NSArray<UIKeyCommand*>*)keyCommands {
    UIKeyCommand* add = [UIKeyCommand commandWithTitle:@"Add Computer" image:nil action:@selector(addHostClicked) input:@"n" modifierFlags:UIKeyModifierCommand propertyList:nil];
    UIKeyCommand* settings = [UIKeyCommand commandWithTitle:@"Settings" image:nil action:@selector(showSettings) input:@"," modifierFlags:UIKeyModifierCommand propertyList:nil];
    UIKeyCommand* refresh = [UIKeyCommand commandWithTitle:@"Look for Computers Again" image:nil action:@selector(refreshDiscovery) input:@"r" modifierFlags:UIKeyModifierCommand propertyList:nil];
    return @[add, settings, refresh];
}

#pragma mark - HostsGridDelegate

- (void)hostsGrid:(HostsGrid *)grid didSelectHost:(TemporaryHost *)host sourceView:(UIView *)sourceView {
    // Only an online, paired computer can go straight to its desktop; the rest pair, wake, or
    // wait for their state as before
    if (HostCardActions.tapActionIsDesktop && host.state == StateOnline && host.pairState == PairStatePaired) {
        [self connectToDesktopOfHost:host view:sourceView];
    }
    else {
        [self hostClicked:host view:sourceView];
    }
}

- (void)hostsGrid:(HostsGrid *)grid didChooseAction:(HostCardAction)action forHost:(TemporaryHost *)host sourceView:(UIView *)sourceView {
    if (action == HostCardActionDesktop) {
        [self connectToDesktopOfHost:host view:sourceView];
    }
    else {
        [self hostClicked:host view:sourceView];
    }
}

- (UIMenu *)hostsGrid:(HostsGrid *)grid menuForHost:(TemporaryHost *)host sourceView:(UIView *)sourceView {
    return [self menuForHost:host sourceView:sourceView];
}

- (void)hostsGrid:(HostsGrid *)grid didChooseQuitForHost:(TemporaryHost *)host sourceView:(UIView *)sourceView {
    [self quitRunningAppOnHost:host];
}

// Quits whatever the computer is running, from the Computers screen
- (void)quitRunningAppOnHost:(TemporaryHost*)host {
    NSString* current = host.currentGame;
    if (current == nil || [current isEqualToString:@"0"]) {
        return;
    }
    TemporaryApp* app = [self findRunningApp:host];
    if (app == nil) {
        // Its app list hasn't been fetched yet; the computer only needs to be told to quit
        app = [[TemporaryApp alloc] init];
        app.id = current;
        app.name = @"the running app";
        app.host = host;
    }
    [self quitRunningApp:app thenStartApp:app];
}

- (void)hostsGridDidPullToRefresh:(HostsGrid *)grid {
    [self refreshDiscovery];
}

- (void)hostsGridDidTapAddComputer:(HostsGrid *)grid {
    [self addHostClicked];
}

#pragma mark - AppsViewControllerDelegate

- (void)appsViewController:(AppsViewController *)controller didSelectApp:(TemporaryApp *)app sourceView:(UIView *)sourceView {
    [self appClicked:app view:sourceView];
}

- (UIMenu *)appsViewController:(AppsViewController *)controller menuForApp:(TemporaryApp *)app sourceView:(UIView *)sourceView {
    return [self menuForApp:app];
}

- (UIImage *)appsViewController:(AppsViewController *)controller boxArtForApp:(TemporaryApp *)app {
    UIImage* image = [_boxArtCache objectForKey:app];
#if DEBUG
    if (image == nil && _sampleData) {
        image = [self makeSampleArtForApp:app];
        if (image != nil) {
            [_boxArtCache setObject:image forKey:app];
        }
    }
#endif
    if (image == nil) {
        // Decode it off the main thread, then show it
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            [self updateBoxArtCacheForApp:app];
            if ([self->_boxArtCache objectForKey:app] != nil) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [controller reloadApp:app];
                });
            }
        });
        return nil;
    }

    // Hosts send a blank image of these sizes for apps without art; show the placeholder instead
    if ((image.size.width == 130.f && image.size.height == 180.f) || // GFE 2.0
        (image.size.width == 628.f && image.size.height == 888.f)) { // GFE 3.0
        return nil;
    }
    return image;
}

- (void)appsViewControllerDidPullToRefresh:(AppsViewController *)controller {
    if (controller.host == _selectedHost) {
        [self alreadyPaired];
    }
    else {
        [controller endRefreshing];
    }
}

- (void)appsViewControllerWillAppear:(AppsViewController *)controller {
    [self startBrowsing];
}

- (void)appsViewControllerDidClose:(AppsViewController *)controller {
    if (controller == _appsController) {
        [self showHostSelectionView];
    }
}

#pragma mark - Browsing and streaming

// The Computers or Apps screen came up: look for computers and refresh what's showing
- (void)startBrowsing {
    if (_browsing) {
        return;
    }
    _browsing = YES;

    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleReturnToForeground)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];

    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleEnterBackground)
                                                 name: UIApplicationWillResignActiveNotification
                                               object: nil];

    // We can get here on home press while streaming since the stream view pops back to us
    // just before entering the background, or via an error dialog from the stream view, so
    // we won't always get a return to active notification.
    [self beginForegroundRefresh];
}

// A stream is starting: stop discovery and free the box art until we're back
- (void)stopBrowsing {
    if (!_browsing) {
        return;
    }
    _browsing = NO;

    // when discovery stops, we must create a new instance because
    // you cannot restart an NSOperation when it is finished
    [_discMan stopDiscovery];

    // Purge the box art cache
    [_boxArtCache removeAllObjects];

    // Remove our lifetime observers to avoid triggering them
    // while streaming
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:UIApplicationWillResignActiveNotification object:nil];
}
#endif

#if TARGET_OS_TV
-(void)handleCollectionViewLongPress:(UILongPressGestureRecognizer *)gestureRecognizer
{
    // FIXME: Something is delaying touches so we only get to the Begin state
    // before we actually want to signal the long press.
    if (gestureRecognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }

    CGPoint point = [gestureRecognizer locationInView:self.collectionView];
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:point];
    if (indexPath != nil) {
        [self appLongClicked:_sortedAppList[indexPath.row] view:nil];
    }
}

- (void)openTvSettings:(id)sender
{
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
}
#endif

-(void)beginForegroundRefresh
{
    if (!_background) {
        // This will kick off box art caching
        [self updateHosts];

        if (ML_SAMPLE_DATA) {
            return;
        }

        // Reset state first so we can rediscover hosts that were deleted before
        [_discMan resetDiscoveryState];
        [_discMan startDiscovery];

        // This will refresh the applist when a paired host is selected
        if (_selectedHost != nil && _selectedHost.pairState == PairStatePaired) {
            [self hostClicked:_selectedHost view:nil];
        }
    }
}

-(void)handlePendingShortcutAction
{
    // Check if we have a pending shortcut action
    AppDelegate* delegate = (AppDelegate*)[UIApplication sharedApplication].delegate;
    if (delegate.pcUuidToLoad != nil) {
        // Find the host it corresponds to
        TemporaryHost* matchingHost = nil;
        for (TemporaryHost* host in hostList) {
            if ([host.uuid isEqualToString:delegate.pcUuidToLoad]) {
                matchingHost = host;
                break;
            }
        }

        // Clear the pending shortcut action
        delegate.pcUuidToLoad = nil;

        // Complete the request
        if (delegate.shortcutCompletionHandler != nil) {
            delegate.shortcutCompletionHandler(matchingHost != nil);
            delegate.shortcutCompletionHandler = nil;
        }

        if (matchingHost != nil && _selectedHost != matchingHost) {
            // Navigate to the host page
            [self hostClicked:matchingHost view:nil];
        }
    }
}

-(void)handleReturnToForeground
{
    _background = NO;

    [self beginForegroundRefresh];

    // Check for a pending shortcut action when returning to foreground
    [self handlePendingShortcutAction];
}

-(void)handleEnterBackground
{
    _background = YES;

    [_discMan stopDiscovery];
}

#if !TARGET_OS_TV
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        [self->_hostsGrid settleAfterTurn];
    }];
}
#endif

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
#if !TARGET_OS_TV
    // Back from a stream, the header has only now reached its height for the way the device is held
    [_hostsGrid settleAfterTurn];
#endif

#if TARGET_OS_TV
    [self.navigationController setNavigationBarHidden:NO animated:YES];

    // Hide 1px border line
    UIImage* fakeImage = [[UIImage alloc] init];
    [self.navigationController.navigationBar setShadowImage:fakeImage];
    [self.navigationController.navigationBar setBackgroundImage:fakeImage forBarPosition:UIBarPositionAny barMetrics:UIBarMetricsDefault];
#endif

    // Check for a pending shortcut action when appearing
    [self handlePendingShortcutAction];

#if TARGET_OS_TV
#if DEBUG
    if (_sampleData && !_openedSampleScreen) {
        _openedSampleScreen = YES;
        [self openSampleScreenOnTv];
    }
#endif
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleReturnToForeground)
                                                 name: UIApplicationDidBecomeActiveNotification
                                               object: nil];

    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(handleEnterBackground)
                                                 name: UIApplicationWillResignActiveNotification
                                               object: nil];
#else
    if (!_hasAppeared) {
        _hasAppeared = YES;
        [self openFirstHostIfOnlyOne];
    }
#endif
}

#if !TARGET_OS_TV
// With just one computer, go straight to it, as the app always has. This waits until the screen
// is up so anything it shows has somewhere to appear.
- (void)openFirstHostIfOnlyOne {
#if DEBUG
    if (_sampleData) {
        NSString* screen = [[NSUserDefaults standardUserDefaults] stringForKey:@"MLSampleScreen"];
        if ([screen isEqualToString:@"apps"]) {
            // The computer with box art and a running app
            for (TemporaryHost* host in hostList) {
                if ([host.uuid isEqualToString:@"sample-living-room"]) {
                    [self hostClicked:host view:nil];
                    break;
                }
            }
        }
        else if ([screen isEqualToString:@"loading"]) {
            [self showLoadingFrameWithText:@"Connecting to Living Room PC…" completion:nil];
        }
        return;
    }
#endif
    if (_selectedHost == nil && [hostList count] == 1) {
        [self hostClicked:[hostList anyObject] view:nil];
    }
}
#endif

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];

#if TARGET_OS_TV
    // We can get here on home press while streaming
    // since the stream view segues to us just before
    // entering the background. We can't check the app
    // state here (since it's in transition), so we have
    // to use this function that will use our internal
    // state here to determine whether we're foreground.
    //
    // Note that this is neccessary here as we may enter
    // this view via an error dialog from the stream
    // view, so we won't get a return to active notification
    // for that which would normally fire beginForegroundRefresh.
    [self beginForegroundRefresh];
#else
    // The stream screen hides the bar; bring it back when the stream ends
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    if (!CGSizeEqualToSize(_sizeWhenHidden, CGSizeZero) && !CGSizeEqualToSize(_sizeWhenHidden, self.view.bounds.size)) {
        // Turned while the Apps screen covered this one
        [_hostsGrid relayOutAfterResize];
    }
    [self startBrowsing];
    [_hostsGrid startWatchingStates];
#endif
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];

#if TARGET_OS_TV
    // when discovery stops, we must create a new instance because
    // you cannot restart an NSOperation when it is finished
    [_discMan stopDiscovery];

    // Purge the box art cache
    [_boxArtCache removeAllObjects];

    // Remove our lifetime observers to avoid triggering them
    // while streaming
    [[NSNotificationCenter defaultCenter] removeObserver:self];
#else
    // Discovery keeps going under the Apps screen; it stops when a stream starts
    [_hostsGrid stopWatchingStates];
    _sizeWhenHidden = self.view.bounds.size;
#endif
}

- (void) retrieveSavedHosts {
    DataManager* dataMan = [[DataManager alloc] init];
    NSArray* hosts = [dataMan getHosts];
    @synchronized(hostList) {
        [hostList addObjectsFromArray:hosts];

        // Initialize the non-persistent host state
        for (TemporaryHost* host in hostList) {
            if (host.activeAddress == nil) {
                host.activeAddress = host.localAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.externalAddress;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.address;
            }
            if (host.activeAddress == nil) {
                host.activeAddress = host.ipv6Address;
            }
        }
    }
}

- (void) updateAllHosts:(NSArray *)hosts {
    // We must copy the array here because it could be modified
    // before our main thread dispatch happens.
    NSArray* hostsCopy = [NSArray arrayWithArray:hosts];
    dispatch_async(dispatch_get_main_queue(), ^{
        Log(LOG_D, @"New host list:");
        for (TemporaryHost* host in hostsCopy) {
            Log(LOG_D, @"Host: \n{\n\t name:%@ \n\t address:%@ \n\t localAddress:%@ \n\t externalAddress:%@ \n\t ipv6Address:%@ \n\t uuid:%@ \n\t mac:%@ \n\t pairState:%d \n\t online:%d \n\t activeAddress:%@ \n}", host.name, host.address, host.localAddress, host.externalAddress, host.ipv6Address, host.uuid, host.mac, host.pairState, host.state, host.activeAddress);
        }
        @synchronized(hostList) {
            [hostList removeAllObjects];
            [hostList addObjectsFromArray:hostsCopy];
        }
        [self updateHosts];
    });
}

- (void)updateHostShortcuts {
#if !TARGET_OS_TV
    if (ML_SAMPLE_DATA) {
        // Home Screen quick actions outlive the app; keep sample computers out of them
        return;
    }

    NSMutableArray* quickActions = [[NSMutableArray alloc] init];

    @synchronized (hostList) {
        for (TemporaryHost* host in hostList) {
            // Pair state may be unknown if we haven't polled it yet, but the app list
            // count will persist from paired PCs
            if ([host.appList count] > 0) {
                UIApplicationShortcutItem* shortcut = [[UIApplicationShortcutItem alloc]
                                                       initWithType:@"PC"
                                                       localizedTitle:host.name
                                                       localizedSubtitle:nil
                                                       icon:[UIApplicationShortcutIcon iconWithType:UIApplicationShortcutIconTypePlay]
                                                       userInfo:[NSDictionary dictionaryWithObject:host.uuid forKey:@"UUID"]];
                [quickActions addObject: shortcut];
            }
        }
    }

    [UIApplication sharedApplication].shortcutItems = quickActions;
#endif
}

- (void)updateHosts {
    Log(LOG_I, @"Updating hosts...");
#if TARGET_OS_TV
    [[hostScrollView subviews] makeObjectsPerformSelector:@selector(removeFromSuperview)];
    UIComputerView* addComp = [[UIComputerView alloc] initForAddWithCallback:self];
    UIComputerView* compView;
    float prevEdge = -1;
#endif
    @synchronized (hostList) {
        // Sort the host list in alphabetical order
        NSArray* sortedHostList = [[hostList allObjects] sortedArrayUsingSelector:@selector(compareName:)];
#if !TARGET_OS_TV
        [_hostsGrid setHosts:sortedHostList];
#endif
        for (TemporaryHost* comp in sortedHostList) {
#if TARGET_OS_TV
            compView = [[UIComputerView alloc] initWithComputer:comp andCallback:self];
            compView.center = CGPointMake([self getCompViewX:compView addComp:addComp prevEdge:prevEdge], hostScrollView.frame.size.height / 2);
            prevEdge = compView.frame.origin.x + compView.frame.size.width;
            [hostScrollView addSubview:compView];
#endif

            // Start jobs to decode the box art in advance
            for (TemporaryApp* app in comp.appList) {
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                    [self updateBoxArtCacheForApp:app];
                });
            }
        }
    }

    // Create or delete host shortcuts as needed
    [self updateHostShortcuts];

    // Update the title in case we now have a PC
    [self updateTitle];

#if TARGET_OS_TV
    prevEdge = [self getCompViewX:addComp addComp:addComp prevEdge:prevEdge];
    addComp.center = CGPointMake(prevEdge, hostScrollView.frame.size.height / 2);

    [hostScrollView addSubview:addComp];
    [hostScrollView setContentSize:CGSizeMake(prevEdge + addComp.frame.size.width, hostScrollView.frame.size.height)];
#endif
}

#if TARGET_OS_TV
- (float) getCompViewX:(UIComputerView*)comp addComp:(UIComputerView*)addComp prevEdge:(float)prevEdge {
    float padding = 100;

    if (prevEdge == -1) {
        return hostScrollView.frame.origin.x + comp.frame.size.width / 2 + padding;
    } else {
        return prevEdge + comp.frame.size.width / 2 + padding;
    }
}
#endif

// This function forces immediate decoding of the UIImage, rather
// than the default lazy decoding that results in janky scrolling.
+ (UIImage*) loadBoxArtForCaching:(TemporaryApp*)app {
    UIImage* boxArt;

    NSData* imageData = [NSData dataWithContentsOfFile:[AppAssetManager boxArtPathForApp:app]];
    if (imageData == nil) {
        // No box art on disk
        return nil;
    }

    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)imageData, NULL);
    if (source == NULL) {
        return nil;
    }
    CGImageRef cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil);
    if (cgImage == NULL) {
        // Not an image we can read
        CFRelease(source);
        return nil;
    }

    size_t width = CGImageGetWidth(cgImage);
    size_t height = CGImageGetHeight(cgImage);

    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef imageContext =  CGBitmapContextCreate(NULL, width, height, 8, width * 4, colorSpace,
                                                       (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(colorSpace);

    CGContextDrawImage(imageContext, CGRectMake(0, 0, width, height), cgImage);

    CGImageRef outputImage = CGBitmapContextCreateImage(imageContext);

    boxArt = [UIImage imageWithCGImage:outputImage];

    CGImageRelease(outputImage);
    CGContextRelease(imageContext);

    CGImageRelease(cgImage);
    CFRelease(source);

    return boxArt;
}

- (void) updateBoxArtCacheForApp:(TemporaryApp*)app {
    if ([_boxArtCache objectForKey:app] == nil) {
        UIImage* image = [MainFrameViewController loadBoxArtForCaching:app];
        if (image != nil) {
            // Add the image to our cache if it was present
            [_boxArtCache setObject:image forKey:app];
        }
    }
}

- (void) updateAppsForHost:(TemporaryHost*)host {
    if (host != _selectedHost) {
        Log(LOG_W, @"Mismatched host during app update");
        return;
    }

    _sortedAppList = [host.appList allObjects];
    _sortedAppList = [_sortedAppList sortedArrayUsingSelector:@selector(compareName:)];

    if (!_showHiddenApps) {
        NSMutableArray* visibleAppList = [NSMutableArray array];
        for (TemporaryApp* app in _sortedAppList) {
            if (!app.hidden) {
                [visibleAppList addObject:app];
            }
        }
        _sortedAppList = visibleAppList;
    }

#if TARGET_OS_TV
    [hostScrollView removeFromSuperview];
    [self.collectionView reloadData];
#else
    [self showApps:_sortedAppList forHost:host];
#endif
}

#if !TARGET_OS_TV
// Pushes the computer's Apps screen, or updates it if it's already up
- (void)showApps:(NSArray<TemporaryApp*>*)apps forHost:(TemporaryHost*)host {
    if (_appsController != nil && _appsController.host != host) {
        // Another computer's apps are up (such as after a Home Screen quick action)
        _appsController = nil;
        [self.navigationController popToViewController:self animated:NO];
    }

    if (_appsController == nil) {
        _appsController = [[AppsViewController alloc] initWithHost:host showsHiddenApps:_showHiddenApps delegate:self];
        [_appsController setApps:apps];
        [self.navigationController pushViewController:_appsController animated:YES];
    }
    else {
        [_appsController setApps:apps];
    }
}
#endif

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppCell" forIndexPath:indexPath];

    TemporaryApp* app = _sortedAppList[indexPath.row];
    UIAppView* appView = [[UIAppView alloc] initWithApp:app cache:_boxArtCache andCallback:self];

    if (appView.bounds.size.width > 10.0) {
        CGFloat scale = cell.bounds.size.width / appView.bounds.size.width;
        [appView setCenter:CGPointMake(appView.bounds.size.width / 2 * scale, appView.bounds.size.height / 2 * scale)];
        appView.transform = CGAffineTransformMakeScale(scale, scale);
    }

    [cell.subviews.firstObject removeFromSuperview]; // Remove a view that was previously added
    [cell addSubview:appView];

    // Shadow opacity is controlled inside UIAppView based on whether the app
    // is hidden or not during the update cycle.
    UIBezierPath *shadowPath = [UIBezierPath bezierPathWithRect:cell.bounds];
    cell.layer.masksToBounds = NO;
    cell.layer.shadowColor = [UIColor blackColor].CGColor;
    cell.layer.shadowOffset = CGSizeMake(1.0f, 5.0f);
    cell.layer.shadowPath = shadowPath.CGPath;

#if !TARGET_OS_TV
    cell.layer.borderWidth = 1;
    cell.layer.borderColor = [[UIColor colorWithRed:0 green:0 blue:0 alpha:0.3f] CGColor];
    cell.exclusiveTouch = YES;
#endif

    return cell;
}

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    return 1; // App collection only
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    if (_selectedHost != nil && _sortedAppList != nil) {
        return _sortedAppList.count;
    }
    else {
        return 0;
    }
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];

    // Purge the box art cache on low memory
    [_boxArtCache removeAllObjects];
}

- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event {
    [self.view endEditing:YES];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void) disableNavigation {
#if TARGET_OS_TV
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = NO;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = NO;
#else
    for (UIBarButtonItem* item in self.navigationItem.rightBarButtonItems) {
        item.enabled = NO;
    }
#endif
}

- (void) enableNavigation {
#if TARGET_OS_TV
    self.navigationController.navigationBar.topItem.rightBarButtonItem.enabled = YES;
    self.navigationController.navigationBar.topItem.leftBarButtonItem.enabled = YES;
#else
    for (UIBarButtonItem* item in self.navigationItem.rightBarButtonItems) {
        item.enabled = YES;
    }
#endif
}

#if TARGET_OS_TV
- (BOOL)canBecomeFocused {
    return YES;
}
#endif

#pragma mark - Sample data

#if DEBUG
// Launch with -MLSampleData YES to see made-up computers in every state, or -MLSampleData empty
// to see the empty screen. Add -MLSampleScreen apps to open a computer's apps, or
// -MLSampleScreen loading to see the loading card. Starting an app pushes a stand-in stream
// screen (HostsSampleStream.swift) that leaves the way the real one does; -MLSampleResolution
// automatic streams as if the stored resolution and frame rate were Automatic, and
// -MLSampleStream fixed or automatic picks which orientations it allows. Nothing is saved, and
// discovery stays off.
- (NSArray<TemporaryHost*>*)makeSampleHosts {
    NSMutableArray<TemporaryHost*>* hosts = [NSMutableArray array];

    TemporaryHost* (^makeHost)(NSString*, NSString*, State, PairState) = ^TemporaryHost*(NSString* name, NSString* uuid, State state, PairState pairState) {
        TemporaryHost* host = [[TemporaryHost alloc] init];
        host.name = name;
        host.uuid = uuid;
        host.state = state;
        host.pairState = pairState;
        host.mac = @"02:00:00:00:00:01";
        // Documentation address, which goes nowhere. Only the Apple TV's sample stream tries it.
        host.activeAddress = @"192.0.2.1";
        [hosts addObject:host];
        return host;
    };

    TemporaryHost* paired = makeHost(@"Living Room PC", @"sample-living-room", StateOnline, PairStatePaired);
    paired.hostPlatform = @"windows";
    makeHost(@"Studio Mac", @"sample-studio", StateOnline, PairStateUnpaired).hostPlatform = @"macos";
    makeHost(@"Office Workstation in the Back Room", @"sample-office", StateOffline, PairStatePaired);
    makeHost(@"Basement Server", @"sample-basement", StateUnknown, PairStateUnknown);
    TemporaryHost* laptop = makeHost(@"Den Laptop", @"sample-den", StateOffline, PairStateUnpaired);
    laptop.mac = nil;

    paired.appList = [self sampleAppListForHost:paired];
    paired.currentGame = @"4"; // Star Pilot is running

    // Paired computers for the desktop: one without a Desktop app, one whose list isn't loaded yet
    TemporaryHost* gameRoom = makeHost(@"Game Room PC", @"sample-game-room", StateOnline, PairStatePaired);
    gameRoom.hostPlatform = @"windows";
    gameRoom.appList = [self sampleAppListForHost:gameRoom];
    gameRoom.currentGame = @"0";
    TemporaryHost* attic = makeHost(@"Attic PC", @"sample-attic", StateOnline, PairStatePaired);
    attic.hostPlatform = @"linux";
    attic.currentGame = @"0";

    return hosts;
}

#if TARGET_OS_TV
// The Apple TV's remote can't be driven from outside the Simulator, so -MLSampleScreen opens a
// screen directly: apps (a paired computer's apps), add (the Add Computer dialog), menu (an
// offline computer's menu), or stream (starts the first app, reaching the stream screen).
- (void)openSampleScreenOnTv {
    NSString* screen = [[NSUserDefaults standardUserDefaults] stringForKey:@"MLSampleScreen"];
    TemporaryHost* livingRoom = nil;
    TemporaryHost* office = nil;
    for (TemporaryHost* host in hostList) {
        if ([host.uuid isEqualToString:@"sample-living-room"]) {
            livingRoom = host;
        }
        else if ([host.uuid isEqualToString:@"sample-office"]) {
            office = host;
        }
    }
    if ([screen isEqualToString:@"apps"] && livingRoom != nil) {
        [self hostClicked:livingRoom view:nil];
    }
    else if ([screen isEqualToString:@"add"]) {
        [self addHostClicked];
    }
    else if ([screen isEqualToString:@"menu"] && office != nil) {
        [self hostLongClicked:office view:self.view];
    }
    else if ([screen isEqualToString:@"stream"] && livingRoom != nil) {
        livingRoom.currentGame = @"0";
        [self hostClicked:livingRoom view:nil];
        // The app list arrives on the main queue, after this
        dispatch_async(dispatch_get_main_queue(), ^{
            TemporaryApp* first = self->_sortedAppList.firstObject;
            if (first != nil) {
                [self streamApp:first];
            }
        });
    }
}
#endif

// Sample computers' app lists. Living Room PC has a Desktop app; Game Room PC doesn't; Attic PC
// starts with no list, so connecting to its desktop has to load one first.
- (NSSet*)sampleAppListForHost:(TemporaryHost*)host {
    NSArray<NSString*>* names;
    if ([host.uuid isEqualToString:@"sample-living-room"]) {
        names = @[@"Desktop", @"Big Picture", @"Racing Circuit", @"Star Pilot", @"Puzzle Garden",
                  @"Harvest Valley", @"Platform Hero Deluxe Edition", @"Empires of the Ancient Sea",
                  @"Night Drive", @"Tower Builder"];
    }
    else if ([host.uuid isEqualToString:@"sample-game-room"]) {
        names = @[@"Big Picture", @"Racing Circuit", @"Night Drive"];
    }
    else if ([host.uuid isEqualToString:@"sample-attic"]) {
        names = @[@" desktop ", @"Steam"];
    }
    else {
        return [NSSet set];
    }
    NSMutableSet* apps = [NSMutableSet set];
    for (NSUInteger i = 0; i < names.count; i++) {
        TemporaryApp* app = [[TemporaryApp alloc] init];
        app.id = [NSString stringWithFormat:@"%lu", (unsigned long)(i + 1)];
        app.name = names[i];
        app.host = host;
        app.hidden = [app.name isEqualToString:@"Tower Builder"];
        [apps addObject:app];
    }
    return apps;
}

// A stand-in stream screen, pushed the way the real one is, so going in and out of a stream can be
// checked without a computer. -MLSampleStream fixed makes it a fixed-resolution (landscape-only)
// stream; otherwise it follows the stored resolution, like the real one.
- (void)showSampleStreamForApp:(TemporaryApp*)app {
#if TARGET_OS_TV
    // The Apple TV has no stand-in: it opens the real stream screen, which shows its starting
    // state and then fails, since a sample computer's documentation address goes nowhere
    [_appManager stopRetrieving];
    [self prepareToStreamApp:app];
    [self performSegueWithIdentifier:@"createStreamFrame" sender:nil];
#else
    [self prepareToStreamApp:app];
    NSString* kind = [[NSUserDefaults standardUserDefaults] stringForKey:@"MLSampleStream"];
    BOOL follows = _streamConfig.automaticResolution && ![kind isEqualToString:@"fixed"];
    if ([kind isEqualToString:@"automatic"]) {
        follows = YES;
    }
    Log(LOG_I, @"Sample stream of %@ at %dx%d, %d FPS, %d kbps", app.name, _streamConfig.width, _streamConfig.height,
        _streamConfig.frameRate, _streamConfig.bitRate);
    // The computer now reports this app running, as a real one would after the stream
    app.host.currentGame = app.id;
    [self stopBrowsing];
    UIViewController* stream = [HostsSampleStreamViewController makeWithAppName:app.name
                                                                     streamSize:CGSizeMake(_streamConfig.width, _streamConfig.height)
                                                                 followsDisplay:follows];
    [self.navigationController pushViewController:stream animated:YES];
#endif
}

// Made-up box art: a gradient with a few shapes, so the grid shows art next to placeholders
- (UIImage*)makeSampleArtForApp:(TemporaryApp*)app {
    NSInteger index = app.id.integerValue;
    // Desktop, Big Picture, and Night Drive have no art, to show the placeholder
    if (index == 1 || index == 2 || index == 9) {
        return nil;
    }
    CGFloat hue = fmod(index * 0.13, 1.0);
    UIColor* top = [UIColor colorWithHue:hue saturation:0.7 brightness:0.9 alpha:1];
    UIColor* bottom = [UIColor colorWithHue:fmod(hue + 0.15, 1.0) saturation:0.8 brightness:0.35 alpha:1];
    CGSize size = CGSizeMake(300, 400);
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        NSArray* colors = @[(__bridge id)top.CGColor, (__bridge id)bottom.CGColor];
        CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(context.CGContext, gradient, CGPointZero, CGPointMake(0, size.height), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);

        [[UIColor colorWithWhite:1 alpha:0.25] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(40 + index * 7, 90, 220, 220)] fill];
        [[UIColor colorWithWhite:0 alpha:0.2] setFill];
        [[UIBezierPath bezierPathWithRect:CGRectMake(0, 300, size.width, 100)] fill];
    }];
}
#endif

@end
