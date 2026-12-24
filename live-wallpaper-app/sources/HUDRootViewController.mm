//
//  HUDRootViewController.mm
//  LiveWallpaperLoop
//
//  Invisible root daemon. It draws nothing and passes all touches
//  through; its only job is the wallpaper loop: while loopEnabled
//  and the screen is on (brightness > 0.1), kill PhotosPosterProvider
//  at the configured interval (default 5.3s, slider 4.6-6.0s) so
//  the Live Photo wallpaper video restarts. The interval is
//  re-read from settings every tick and a monotonic-clock guard
//  prevents kills closer together than the interval, because the
//  device report showed irregular ~3-5s seams. The lock screen IS
//  the locked state, so locking must not stop the loop; only a
//  dark screen does. Deliberately no keep-awake: dimming around
//  5s is most likely auto-lock dimming, and fighting it would
//  cost battery.
//
//  New code for LiveWallpaperLoop on the TrollSpeed (MIT) HUD base.
//

#import <notify.h>
#import <signal.h>
#import <time.h>
#import <unistd.h>

#import "HUDRootViewController.h"
#import "COStore.h"
#import "LWPoster.h"

static NSTimeInterval LWMonotonicNow(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

@implementation HUDRootViewController {
    NSTimer *_loopTimer;
    NSTimeInterval _lastKillAt; // monotonic; 0 = never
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

    [self writeHeartbeat];
    [self resetLoopTimer];
}

- (void)writeHeartbeat
{
    NSMutableDictionary *settings = COLoadSettings();
    settings[COSettingsKeyDaemonHeartbeatAt] = @([[NSDate date] timeIntervalSince1970]);
    settings[COSettingsKeyDaemonPid] = @(getpid());
    COSaveSettings(settings, NULL);
}

- (void)resetLoopTimer
{
    [_loopTimer invalidate];
    _loopTimer = nil;
    NSDictionary *settings = COLoadSettings();
    if (![settings[COSettingsKeyLoopEnabled] boolValue]) return;
    [self scheduleNextTickAfter:COEffectiveLoopInterval(settings)];
}

- (void)scheduleNextTickAfter:(NSTimeInterval)delay
{
    [_loopTimer invalidate];
    _loopTimer = [NSTimer scheduledTimerWithTimeInterval:MAX(0.1, delay)
                                                  target:self
                                                selector:@selector(loopTimerFired)
                                                userInfo:nil
                                                 repeats:NO];
    _loopTimer.tolerance = 0.02; // keep the seam timing tight
}

- (void)stopLoopTimer
{
    [_loopTimer invalidate];
    _loopTimer = nil;
}

- (void)loopTimerFired
{
    // Re-read settings each tick: a missed notification must not
    // keep the loop running after it was turned off, and slider
    // changes apply from the next tick.
    NSDictionary *settings = COLoadSettings();
    if (![settings[COSettingsKeyLoopEnabled] boolValue]) {
        [self stopLoopTimer];
        return;
    }
    [self writeHeartbeat];
    NSTimeInterval interval = COEffectiveLoopInterval(settings);
    if ([UIScreen mainScreen].brightness <= 0.1) {
        // Screen off (or auto-lock dimming): skip this kill and
        // check again after one interval. No keep-awake.
        [self scheduleNextTickAfter:interval];
        return;
    }
    NSTimeInterval now = LWMonotonicNow();
    NSTimeInterval sinceKill = _lastKillAt > 0 ? now - _lastKillAt : interval;
    if (sinceKill < interval - 0.05) {
        // Guard against double/early kills (timer coalescing,
        // reload races): wait out the remainder of the interval.
        [self scheduleNextTickAfter:interval - sinceKill];
        return;
    }
    [LWPoster killProcessesNamed:@"PhotosPosterProvider" signal:SIGKILL];
    _lastKillAt = now;
    NSMutableDictionary *status = COLoadSettings();
    status[COSettingsKeyLastKillAt] = @([[NSDate date] timeIntervalSince1970]);
    status[COSettingsKeyDaemonHeartbeatAt] = @([[NSDate date] timeIntervalSince1970]);
    status[COSettingsKeyDaemonPid] = @(getpid());
    COSaveSettings(status, NULL);
    [self scheduleNextTickAfter:interval];
}

@end
