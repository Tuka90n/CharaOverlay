//
//  HUDRootViewController.mm
//  CharaOverlay
//
//  Character overlay content for the HUD process. The resident-window
//  mechanism (root HUD process, accessibility window hosting, HID touch
//  injection, orientation observation, lock-state and app-deletion
//  handling) follows TrollSpeed by Lessica (MIT License); the speed
//  label content is replaced with a transparent-PNG character view.
//

#import <notify.h>
#import <objc/runtime.h>
#import <ImageIO/ImageIO.h>

#import "COStore.h"
#import "HUDRootViewController.h"

#import "FBSOrientationUpdate.h"
#import "FBSOrientationObserver.h"
#import "UIApplication+Private.h"
#import "LSApplicationProxy.h"
#import "LSApplicationWorkspace.h"
#import "SpringBoardServices.h"

#define NOTIFY_UI_LOCKSTATE    "com.apple.springboard.lockstate"
#define NOTIFY_LS_APP_CHANGED  "com.apple.LaunchServices.ApplicationsChanged"

static BOOL COCachedTouchThrough = NO;

static void LaunchServicesApplicationStateChanged
(CFNotificationCenterRef center,
 void *observer,
 CFStringRef name,
 const void *object,
 CFDictionaryRef userInfo)
{
    /* Application installed or uninstalled: exit if we were deleted. */
    BOOL isAppInstalled = NO;
    for (LSApplicationProxy *app in [[objc_getClass("LSApplicationWorkspace") defaultWorkspace] allApplications])
    {
        if ([app.applicationIdentifier isEqualToString:@"app.charaoverlay.troll"])
        {
            isAppInstalled = YES;
            break;
        }
    }
    if (!isAppInstalled)
    {
        [[UIApplication sharedApplication] terminateWithSuccess];
    }
}

@interface HUDRootViewController ()
- (void)applyLockState:(BOOL)isLocked;
- (BOOL)querySystemLockState:(BOOL *)outLocked;
- (void)refreshLockStateFromSystem;
@end

static void SpringBoardLockStatusChanged
(CFNotificationCenterRef center,
 void *observer,
 CFStringRef name,
 const void *object,
 CFDictionaryRef userInfo)
{
    HUDRootViewController *rootViewController = (__bridge HUDRootViewController *)observer;
    mach_port_t sbsPort = SBSSpringBoardServerPort();
    if (sbsPort == MACH_PORT_NULL)
        return;
    BOOL isLocked;
    BOOL isPasscodeSet;
    SBGetScreenLockStatus(sbsPort, &isLocked, &isPasscodeSet);
    dispatch_async(dispatch_get_main_queue(), ^{
        [rootViewController applyLockState:isLocked];
    });
}

/// One resident character (static PNG or animated GIF).
@interface COCharacterView : UIView
@property (nonatomic, copy) NSString *characterID;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, assign) CGFloat imageAspect; // height / width
@property (nonatomic, strong) NSDate *loadedImageModified;
@property (nonatomic, copy) NSString *loadedKind;
- (void)loadImageAtPath:(NSString *)path kind:(NSString *)kind;
- (void)setGIFSpeed:(double)speed loopWait:(double)loopWait waitFirstFrame:(BOOL)waitFirstFrame;

- (void)setAnimationRunning:(BOOL)running;
- (void)stopAnimation;
@end

@implementation COCharacterView {
    NSArray<UIImage *> *_frames;
    NSArray<NSNumber *> *_frameDelays;
    NSUInteger _frameIndex;
    NSTimer *_frameTimer;
    BOOL _animationRunning;
    double _gifSpeed;
    double _gifLoopWait;
    BOOL _gifLoopWaitFirstFrame;
    BOOL _waitingAtFirstFrame;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _imageAspect = 1.0;
        _gifSpeed = 1.0;
        _gifLoopWait = 0;
        _gifLoopWaitFirstFrame = NO;
        _waitingAtFirstFrame = NO;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.userInteractionEnabled = YES;
        _imageView = [[UIImageView alloc] initWithFrame:self.bounds];
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        _imageView.backgroundColor = [UIColor clearColor];
        _imageView.opaque = NO;
        _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_imageView];
    }
    return self;
}

- (void)dealloc
{
    [_frameTimer invalidate];
}

- (void)loadImageAtPath:(NSString *)path kind:(NSString *)kind
{
    [self stopAnimation];
    _waitingAtFirstFrame = NO;
    _frames = nil;
    _frameDelays = nil;
    _frameIndex = 0;
    _loadedKind = [kind copy];
    if (path == nil) {
        _imageView.image = nil;
        return;
    }
    if ([kind isEqualToString:@"gif"]) {
        [self loadGIFAtPath:path];
    } else {
        UIImage *image = COLoadImageAtPath(path, 1024);
        _imageView.image = image;
        if (image != nil && image.size.width > 0) {
            _imageAspect = image.size.height / image.size.width;
        }
    }
}

// Decode GIF frames via ImageIO, downscaled to <=512px on the long
// edge and capped in count so the resident process stays small.
// Frame delays are clamped to >= 0.05s (~20fps max) for battery.
- (void)loadGIFAtPath:(NSString *)path
{
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (source == NULL) {
        _imageView.image = nil;
        return;
    }
    size_t count = CGImageSourceGetCount(source);
    const size_t maxFrames = 240;
    if (count > maxFrames) {
        count = maxFrames;
    }
    NSDictionary *options = @{
        (NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (NSString *)kCGImageSourceThumbnailMaxPixelSize: @512,
        (NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
    };
    NSMutableArray<UIImage *> *frames = [NSMutableArray array];
    NSMutableArray<NSNumber *> *delays = [NSMutableArray array];
    for (size_t i = 0; i < count; i++) {
        CGImageRef cgImage = CGImageSourceCreateThumbnailAtIndex(source, i, (__bridge CFDictionaryRef)options);
        if (cgImage == NULL) {
            continue;
        }
        UIImage *frame = [UIImage imageWithCGImage:cgImage];
        CGImageRelease(cgImage);
        if (frame == nil) {
            continue;
        }
        NSTimeInterval delay = 0.1;
        CFDictionaryRef properties = CGImageSourceCopyPropertiesAtIndex(source, i, NULL);
        if (properties != NULL) {
            NSDictionary *props = (__bridge NSDictionary *)properties;
            NSDictionary *gif = props[(NSString *)kCGImagePropertyGIFDictionary];
            NSNumber *unclamped = gif[(NSString *)kCGImagePropertyGIFUnclampedDelayTime];
            NSNumber *clamped = gif[(NSString *)kCGImagePropertyGIFDelayTime];
            if (unclamped != nil && unclamped.doubleValue > 0) {
                delay = unclamped.doubleValue;
            } else if (clamped != nil && clamped.doubleValue > 0) {
                delay = clamped.doubleValue;
            }
            CFRelease(properties);
        }
        if (delay < 0.05) {
            delay = 0.05; // cap at ~20fps
        }
        [frames addObject:frame];
        [delays addObject:@(delay)];
    }
    CFRelease(source);
    if (frames.count == 0) {
        _imageView.image = nil;
        return;
    }
    _frames = [frames copy];
    _frameDelays = [delays copy];
    _frameIndex = 0;
    _imageView.image = frames.firstObject;
    if (frames.firstObject.size.width > 0) {
        _imageAspect = frames.firstObject.size.height / frames.firstObject.size.width;
    }
}

- (void)setGIFSpeed:(double)speed loopWait:(double)loopWait waitFirstFrame:(BOOL)waitFirstFrame
{
    speed = MAX(0.25, MIN(3.0, speed > 0 ? speed : 1.0));
    loopWait = MAX(0.0, MIN(10.0, loopWait));
    if (fabs(speed - _gifSpeed) < 0.001 && fabs(loopWait - _gifLoopWait) < 0.001 &&
        waitFirstFrame == _gifLoopWaitFirstFrame) {
        return;
    }
    _gifSpeed = speed;
    _gifLoopWait = loopWait;
    _gifLoopWaitFirstFrame = waitFirstFrame;
    // Restart the pending frame timer so the new timing applies now
    // (e.g. while dragging the settings sliders).
    if (_animationRunning && _frames.count > 1) {
        [_frameTimer invalidate];
        _frameTimer = nil;
        [self scheduleNextFrame];
    }
}

- (void)setAnimationRunning:(BOOL)running
{
    if (running == _animationRunning && (!running || _frameTimer != nil || _frames.count <= 1)) {
        return; // avoid resetting the frame timer on every reload
    }
    _animationRunning = running;
    [_frameTimer invalidate];
    _frameTimer = nil;
    if (running && _frames.count > 1) {
        [self scheduleNextFrame];
    }
}

- (void)stopAnimation
{
    _animationRunning = NO;
    [_frameTimer invalidate];
    _frameTimer = nil;
}

- (void)scheduleNextFrame
{
    if (!_animationRunning || _frames.count <= 1) {
        return;
    }
    // Loop-wait state machine:
    // - Default: hold the last frame for _gifLoopWait, then loop.
    // - _gifLoopWaitFirstFrame: after the last frame's own delay, jump
    //   to frame 0 immediately, hold it for _gifLoopWait, then continue
    //   from frame 1 (frame 0 is not shown twice).
    BOOL waiting = _waitingAtFirstFrame;
    NSTimeInterval delay;
    if (waiting) {
        // Currently holding frame 0. If the setting was just turned off
        // or the wait removed, resume almost immediately.
        delay = (_gifLoopWaitFirstFrame && _gifLoopWait > 0) ? _gifLoopWait : 0.02;
    } else {
        delay = _frameDelays[_frameIndex].doubleValue / _gifSpeed;
        if (delay < 0.02) {
            delay = 0.02;
        }
        if (_frameIndex == _frames.count - 1 && !_gifLoopWaitFirstFrame) {
            delay += _gifLoopWait; // hold the last frame before looping
        }
    }
    __weak COCharacterView *weakSelf = self;
    _frameTimer = [NSTimer scheduledTimerWithTimeInterval:delay
                                                  repeats:NO
                                                    block:^(NSTimer *timer) {
        COCharacterView *strongSelf = weakSelf;
        if (strongSelf == nil || !strongSelf->_animationRunning) {
            return;
        }
        if (strongSelf->_waitingAtFirstFrame) {
            // Wait finished: continue from frame 1.
            strongSelf->_waitingAtFirstFrame = NO;
            strongSelf->_frameIndex = 1 % strongSelf->_frames.count;
        } else if (strongSelf->_frameIndex == strongSelf->_frames.count - 1 &&
                   strongSelf->_gifLoopWaitFirstFrame && strongSelf->_gifLoopWait > 0) {
            // Enter loop wait holding frame 0.
            strongSelf->_frameIndex = 0;
            strongSelf->_waitingAtFirstFrame = YES;
        } else {
            strongSelf->_frameIndex = (strongSelf->_frameIndex + 1) % strongSelf->_frames.count;
        }
        strongSelf->_imageView.image = strongSelf->_frames[strongSelf->_frameIndex];
        [strongSelf scheduleNextFrame];
    }];
}

@end

/// Root view: only character rects receive touches (topmost first);
/// everything else falls through to the app underneath.
@interface COHUDRootView : UIView
@property (nonatomic, assign) BOOL touchThrough;
@end

@implementation COHUDRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    if (self.touchThrough) {
        return nil;
    }
    for (UIView *subview in [self.subviews reverseObjectEnumerator]) {
        if (![subview isKindOfClass:[COCharacterView class]] || subview.hidden) {
            continue;
        }
        CGPoint inCharacter = [self convertPoint:point toView:subview];
        if (CGRectContainsPoint(subview.bounds, inCharacter)) {
            return subview;
        }
    }
    return nil;
}
@end

@implementation HUDRootViewController {
    COHUDRootView *_rootView;
    NSMutableDictionary<NSString *, COCharacterView *> *_characterViews;
    UILabel *_placeholderLabel;
    FBSOrientationObserver *_orientationObserver;
    UIInterfaceOrientation _orientation;
    NSDictionary *_settings;
    BOOL _isLocked;
    NSTimer *_lockRecheckTimer;
    NSString *_draggingCharacterID;
}

+ (BOOL)passthroughMode
{
    // Read the shared settings file directly (upstream TrollSpeed does
    // the same): _ignoresHitTest may be queried outside the reload
    // notification path, and a stale cached value breaks touch-through.
    static NSDate *lastModified = nil;
    static BOOL cached = NO;
    NSString *path = COSettingsFilePath();
    NSDate *modified = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileModificationDate];
    if (modified != nil && ![modified isEqualToDate:lastModified ?: [NSDate distantPast]]) {
        lastModified = modified;
        NSDictionary *settings = [NSDictionary dictionaryWithContentsOfFile:path];
        cached = [settings[COSettingsKeyTouchThrough] boolValue];
        COCachedTouchThrough = cached;
    }
    return cached;
}

- (void)resetLoopTimer
{
    // Static characters are event-driven; GIF characters animate via
    // per-frame timers in COCharacterView (paused while hidden/locked).
}

- (void)stopLoopTimer
{
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _orientation = UIInterfaceOrientationPortrait;
        [self registerNotifications];
        _orientationObserver = [[objc_getClass("FBSOrientationObserver") alloc] init];
        __weak HUDRootViewController *weakSelf = self;
        [_orientationObserver setHandler:^(FBSOrientationUpdate *orientationUpdate) {
            HUDRootViewController *strongSelf = weakSelf;
            dispatch_async(dispatch_get_main_queue(), ^{
                [strongSelf updateOrientation:(UIInterfaceOrientation)orientationUpdate.orientation
                        animateWithDuration:orientationUpdate.duration];
            });
        }];
    }
    return self;
}

- (void)dealloc
{
    [_lockRecheckTimer invalidate];
    for (COCharacterView *view in _characterViews.allValues) {
        [view stopAnimation];
    }
    [_orientationObserver invalidate];
    CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                            (__bridge const void *)self);
}

- (void)registerNotifications
{
    int token;
    __weak HUDRootViewController *weakSelf = self;
    notify_register_dispatch(NOTIFY_RELOAD_HUD, &token, dispatch_get_main_queue(), ^(int t) {
        [weakSelf reloadSettings];
    });

    CFNotificationCenterRef darwinCenter = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(darwinCenter,
                                    (__bridge const void *)self,
                                    LaunchServicesApplicationStateChanged,
                                    CFSTR(NOTIFY_LS_APP_CHANGED),
                                    NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
    CFNotificationCenterAddObserver(darwinCenter,
                                    (__bridge const void *)self,
                                    SpringBoardLockStatusChanged,
                                    CFSTR(NOTIFY_UI_LOCKSTATE),
                                    NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
}

- (void)loadView
{
    _rootView = [[COHUDRootView alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    _rootView.backgroundColor = [UIColor clearColor];
    _rootView.opaque = NO;
    self.view = _rootView;
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    _characterViews = [NSMutableDictionary dictionary];

    _placeholderLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 180, 120)];
    _placeholderLabel.text = @"キャラ未登録\n設定アプリで\nPNG/GIFを登録してね";
    _placeholderLabel.numberOfLines = 0;
    _placeholderLabel.textAlignment = NSTextAlignmentCenter;
    _placeholderLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    _placeholderLabel.textColor = [UIColor whiteColor];
    _placeholderLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    _placeholderLabel.layer.cornerRadius = 16;
    _placeholderLabel.layer.masksToBounds = YES;
    _placeholderLabel.userInteractionEnabled = NO;
    [_rootView addSubview:_placeholderLabel];

    [self reloadSettings];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    notify_post(NOTIFY_LAUNCHED_HUD);
}

#pragma mark - Settings

- (void)reloadSettings
{
    // Self-heal: never trust a cached lock flag across a settings
    // reload. If the unlock notification was missed/coalesced or raced
    // SBGetScreenLockStatus, _isLocked could stay YES forever and every
    // character stayed hidden until the HUD process restarted
    // (position reset included). Re-query the real state here.
    [self refreshLockStateFromSystem];
    // Likewise, nothing in the reload path used to undo a stuck
    // hidden root view/window (e.g. orientation animation interrupted
    // while the screen was off). Force them visible on every reload;
    // per-character visibility is re-applied in applyLayout below.
    if (_rootView != nil) {
        _rootView.hidden = NO;
        _rootView.alpha = 1.0;
        UIWindow *window = _rootView.window;
        if (window != nil) {
            window.hidden = NO;
            window.alpha = 1.0;
        }
    }

    _settings = COLoadSettings();

    BOOL touchThrough = [_settings[COSettingsKeyTouchThrough] boolValue];
    COCachedTouchThrough = touchThrough;
    _rootView.touchThrough = touchThrough;

    NSArray *characters = _settings[COSettingsKeyCharacters];
    NSMutableSet<NSString *> *seenIDs = [NSMutableSet set];

    for (NSDictionary *character in characters) {
        NSString *characterID = character[@"id"];
        if (![characterID isKindOfClass:[NSString class]] || characterID.length == 0) {
            continue;
        }
        [seenIDs addObject:characterID];
        COCharacterView *view = _characterViews[characterID];
        if (view == nil) {
            view = [[COCharacterView alloc] initWithFrame:CGRectMake(0, 0, 180, 180)];
            view.characterID = characterID;
            UIPanGestureRecognizer *pan =
                [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                        action:@selector(panGestureRecognized:)];
            pan.minimumNumberOfTouches = 1;
            pan.maximumNumberOfTouches = 1;
            [view addGestureRecognizer:pan];
            _characterViews[characterID] = view;
            [_rootView addSubview:view];
        }
        // Reload the image only when its file changed, so slider drags
        // in the settings app stay cheap in this process.
        NSString *imagePath = COImagePathForCharacter(character);
        NSString *kind = COCharacterKind(character);
        NSDate *modified = nil;
        if (imagePath != nil) {
            modified = [[NSFileManager defaultManager] attributesOfItemAtPath:imagePath error:nil][NSFileModificationDate];
        }
        BOOL needsLoad = view.imageView.image == nil ||
            ![kind isEqualToString:view.loadedKind ?: @""] ||
            (modified != nil && ![modified isEqualToDate:view.loadedImageModified ?: [NSDate distantPast]]);
        if (needsLoad) {
            view.loadedImageModified = modified;
            [view loadImageAtPath:imagePath kind:kind];
        }
        [view setGIFSpeed:[character[@"gifSpeed"] doubleValue]
                 loopWait:[character[@"gifLoopWait"] doubleValue]
           waitFirstFrame:[character[@"gifLoopWaitFirstFrame"] boolValue]];
        // Keep z-order following the character list order.
        [_rootView bringSubviewToFront:view];
    }

    // Remove views for deleted characters.
    for (NSString *characterID in [_characterViews.allKeys copy]) {
        if (![seenIDs containsObject:characterID]) {
            COCharacterView *view = _characterViews[characterID];
            [view stopAnimation];
            [view removeFromSuperview];
            [_characterViews removeObjectForKey:characterID];
        }
    }

    [self applyLayout];

    // Keep the locked-state recheck timer in sync with the state we
    // just re-queried (e.g. HUD started while locked, or a reload
    // discovered the unlock that the notification missed).
    if (_isLocked && _lockRecheckTimer == nil) {
        [self applyLockState:YES];
    } else if (!_isLocked && _lockRecheckTimer != nil) {
        [_lockRecheckTimer invalidate];
        _lockRecheckTimer = nil;
    }
}

- (void)applyLayout
{
    if (_rootView == nil) {
        return;
    }
    BOOL masterVisible = [_settings[COSettingsKeyVisible] boolValue];
    CGRect bounds = self.view.bounds;
    NSArray *characters = _settings[COSettingsKeyCharacters];

    _placeholderLabel.hidden = characters.count > 0 || !masterVisible || _isLocked;
    if (!_placeholderLabel.hidden) {
        _placeholderLabel.center = CGPointMake(CGRectGetWidth(bounds) * 0.5,
                                               CGRectGetHeight(bounds) * 0.65);
    }

    for (NSDictionary *character in characters) {
        COCharacterView *view = _characterViews[character[@"id"] ?: @""];
        if (view == nil) {
            continue;
        }
        BOOL visible = masterVisible && !_isLocked && [character[@"visible"] boolValue];
        view.hidden = !visible;
        view.imageView.hidden = NO;
        view.imageView.alpha = 1.0;
        [view setAnimationRunning:visible];

        CGFloat width = MAX(40, MIN(600, [character[@"sizePoints"] doubleValue]));
        CGFloat height = width * (view.imageAspect > 0 ? view.imageAspect : 1.0);
        view.alpha = MAX(0.1, MIN(1.0, [character[@"opacity"] doubleValue]));

        if (![character[@"id"] isEqualToString:_draggingCharacterID]) {
            CGFloat centerX = [character[@"centerXRatio"] doubleValue] * CGRectGetWidth(bounds);
            CGFloat centerY = [character[@"centerYRatio"] doubleValue] * CGRectGetHeight(bounds);
            view.bounds = CGRectMake(0, 0, width, height);
            view.center = CGPointMake(centerX, centerY);
        } else {
            CGPoint center = view.center;
            view.bounds = CGRectMake(0, 0, width, height);
            view.center = center;
        }
    }
}

- (BOOL)querySystemLockState:(BOOL *)outLocked
{
    mach_port_t sbsPort = SBSSpringBoardServerPort();
    if (sbsPort == MACH_PORT_NULL) {
        return NO;
    }
    BOOL isLocked = NO;
    BOOL isPasscodeSet = NO;
    SBGetScreenLockStatus(sbsPort, &isLocked, &isPasscodeSet);
    if (outLocked != NULL) {
        *outLocked = isLocked;
    }
    return YES;
}

- (void)refreshLockStateFromSystem
{
    BOOL isLocked = NO;
    if ([self querySystemLockState:&isLocked]) {
        _isLocked = isLocked;
    }
}

- (void)applyLockState:(BOOL)isLocked
{
    _isLocked = isLocked;
    [self applyLayout];
    // While we believe the screen is locked, re-check the real state
    // periodically (cheap SBS query, only in the hidden state). This
    // recovers from a missed/coalesced unlock notification or a
    // lock-status query that raced the actual unlock, either of which
    // previously left all characters hidden until HUD restart.
    [_lockRecheckTimer invalidate];
    _lockRecheckTimer = nil;
    if (isLocked) {
        __weak HUDRootViewController *weakSelf = self;
        _lockRecheckTimer = [NSTimer scheduledTimerWithTimeInterval:5.0
                                                             repeats:YES
                                                               block:^(NSTimer *timer) {
            HUDRootViewController *strongSelf = weakSelf;
            if (strongSelf == nil) {
                [timer invalidate];
                return;
            }
            BOOL nowLocked = YES;
            if ([strongSelf querySystemLockState:&nowLocked] && !nowLocked) {
                [strongSelf applyLockState:NO];
            }
        }];
        // Also catch the short unlock race without waiting 5s.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            HUDRootViewController *strongSelf = weakSelf;
            if (strongSelf != nil && strongSelf->_isLocked) {
                BOOL nowLocked = YES;
                if ([strongSelf querySystemLockState:&nowLocked] && !nowLocked) {
                    [strongSelf applyLockState:NO];
                }
            }
        });
    }
}

#pragma mark - Drag

- (void)panGestureRecognized:(UIPanGestureRecognizer *)sender
{
    COCharacterView *view = (COCharacterView *)sender.view;
    if (![view isKindOfClass:[COCharacterView class]]) {
        return;
    }
    CGPoint translation = [sender translationInView:self.view];
    if (sender.state == UIGestureRecognizerStateBegan) {
        _draggingCharacterID = view.characterID;
        [_rootView bringSubviewToFront:view];
    } else if (sender.state == UIGestureRecognizerStateChanged) {
        CGPoint center = view.center;
        center.x += translation.x;
        center.y += translation.y;
        CGRect bounds = self.view.bounds;
        center.x = MAX(0, MIN(CGRectGetWidth(bounds), center.x));
        center.y = MAX(0, MIN(CGRectGetHeight(bounds), center.y));
        view.center = center;
        [sender setTranslation:CGPointZero inView:self.view];
    } else if (sender.state == UIGestureRecognizerStateEnded ||
               sender.state == UIGestureRecognizerStateCancelled ||
               sender.state == UIGestureRecognizerStateFailed) {
        _draggingCharacterID = nil;
        CGRect bounds = self.view.bounds;
        if (CGRectGetWidth(bounds) > 0 && CGRectGetHeight(bounds) > 0) {
            NSMutableDictionary *settings = COLoadSettings();
            for (NSMutableDictionary *character in settings[COSettingsKeyCharacters]) {
                if ([character[@"id"] isEqualToString:view.characterID]) {
                    character[@"centerXRatio"] = @(view.center.x / CGRectGetWidth(bounds));
                    character[@"centerYRatio"] = @(view.center.y / CGRectGetHeight(bounds));
                    break;
                }
            }
            _settings = [settings copy];
            COSaveSettings(settings, NOTIFY_RELOAD_APP);
        }
    }
}

#pragma mark - Orientation (adapted from TrollSpeed)

static inline CGFloat COOrientationAngle(UIInterfaceOrientation orientation)
{
    switch (orientation) {
        case UIInterfaceOrientationPortraitUpsideDown:
            return M_PI;
        case UIInterfaceOrientationLandscapeLeft:
            return -M_PI_2;
        case UIInterfaceOrientationLandscapeRight:
            return M_PI_2;
        default:
            return 0;
    }
}

static inline CGRect COOrientationBounds(UIInterfaceOrientation orientation, CGRect bounds)
{
    switch (orientation) {
        case UIInterfaceOrientationLandscapeLeft:
        case UIInterfaceOrientationLandscapeRight:
            return CGRectMake(0, 0, bounds.size.height, bounds.size.width);
        default:
            return bounds;
    }
}

- (void)updateOrientation:(UIInterfaceOrientation)orientation animateWithDuration:(NSTimeInterval)duration
{
    if (orientation == UIInterfaceOrientationUnknown || orientation == _orientation) {
        return;
    }
    _orientation = orientation;

    CGRect bounds = COOrientationBounds(orientation, [UIScreen mainScreen].bounds);
    [self.view setHidden:YES];
    [self.view setBounds:bounds];
    [self applyLayout];

    __weak HUDRootViewController *weakSelf = self;
    [UIView animateWithDuration:duration animations:^{
        [weakSelf.view setTransform:CGAffineTransformMakeRotation(COOrientationAngle(orientation))];
    } completion:^(BOOL finished) {
        [weakSelf.view setHidden:NO];
    }];
    // Safeguard: if the animation never completes (screen off /
    // interrupted), do not leave the root view hidden forever.
    NSTimeInterval safeguardDelay = MAX(duration, 0) + 0.5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(safeguardDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf.view setHidden:NO];
    });
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
    return UIInterfaceOrientationMaskPortrait;
}

@end
