//
//  HUDRootViewController.mm
//  LiveWallpaperLoop
//
//  Invisible root daemon. It draws nothing and passes all touches
//  through; its only job is the wallpaper loop: while loopEnabled
//  and the screen is on (brightness > 0.1), kill PhotosPosterProvider
//  every 5.3 seconds so the Live Photo wallpaper video restarts.
//  The lock screen IS the locked state, so locking must not stop
//  the loop; only a dark screen does.
//
//  New code for LiveWallpaperLoop on the TrollSpeed (MIT) HUD base.
//

#import <notify.h>
#import <signal.h>

#import "HUDRootViewController.h"
#import "COStore.h"
#import "LWPoster.h"

static const NSTimeInterval LWLoopInterval = 5.3;

@implementation HUDRootViewController {
    NSTimer *_loopTimer;
}

+ (BOOL)passthroughMode
{
    return YES; // never intercept touches
}

- (void)loadView
{
    UIView *view = [[UIView alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    view.backgroundColor = [UIColor clearColor];
    view.userInteractionEnabled = NO;
    self.view = view;
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    __weak typeof(self) weakSelf = self;
    int reloadToken = 0;
    notify_register_dispatch(NOTIFY_RELOAD_HUD, &reloadToken,
                             dispatch_get_main_queue(), ^(int t) {
        [weakSelf resetLoopTimer];
    });
    int respringToken = 0;
    notify_register_dispatch(LW_NOTIFY_RESPRING, &respringToken,
                             dispatch_get_main_queue(), ^(int t) {
        // Running as root: this is the privileged path.
        [LWPoster killProcessesNamed:@"PosterBoard" signal:SIGKILL];
        [LWPoster killProcessesNamed:@"SpringBoard" signal:SIGTERM];
    });

    [self resetLoopTimer];
}

- (void)resetLoopTimer
{
    [_loopTimer invalidate];
    _loopTimer = nil;
    NSDictionary *settings = COLoadSettings();
    if (![settings[COSettingsKeyLoopEnabled] boolValue]) return;
    _loopTimer = [NSTimer scheduledTimerWithTimeInterval:LWLoopInterval
                                                  target:self
                                                selector:@selector(loopTimerFired)
                                                userInfo:nil
                                                 repeats:YES];
}

- (void)stopLoopTimer
{
    [_loopTimer invalidate];
    _loopTimer = nil;
}

- (void)loopTimerFired
{
    // Re-check the setting each tick so a missed notification
    // cannot keep the loop running after it was turned off.
    NSDictionary *settings = COLoadSettings();
    if (![settings[COSettingsKeyLoopEnabled] boolValue]) {
        [self stopLoopTimer];
        return;
    }
    if ([UIScreen mainScreen].brightness <= 0.1) return; // screen off
    [LWPoster killProcessesNamed:@"PhotosPosterProvider" signal:SIGKILL];
}

@end
