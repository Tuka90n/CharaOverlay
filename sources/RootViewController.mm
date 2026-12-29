//
//  RootViewController.mm
//  CharaOverlay2
//
//  Japanese settings UI (new code). Talks to the HUD process through
//  the shared settings plist + Darwin notifications (COStore), and
//  starts/stops it via TrollSpeed's HUDHelper (SetHUDEnabled).
//

#import <notify.h>
#import <Photos/Photos.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import "COStore.h"
#import "COCharacterArchive.h"
#import "HUDHelper.h"
#import "MainApplication.h"
#import "RootViewController.h"
#import "COImagePreparation.inc"
#import <math.h>
#import "CODashboardUI.inc"
#import "COMotionRender.inc"
#import "COMotionEditor.inc"
#import "COSceneEditor.inc"

static BOOL COShouldToggleHUDAfterLaunch = NO;

typedef NS_ENUM(NSInteger, COSection) {
    COSectionStatus = 0,
    COSectionCharacters,
    COSectionDisplay,
    COSectionSelected,
    COSectionTools,
    COSectionDanger,
    COSectionAbout,
    COSectionCount,
};

@interface RootViewController () <UITableViewDataSource, UITableViewDelegate,
                                  PHPickerViewControllerDelegate,
                                  UIDocumentPickerDelegate, UISearchBarDelegate>
- (void)pickCharacterBackup;
- (void)exportSelectedCharacterBackup;
@end

@implementation RootViewController {
    UITableView *_tableView;
    UISegmentedControl *_studioTabs;
    UISearchBar *_studioSearch;
    UIStackView *_studioSearchRow;
    UIButton *_quickVisibility, *_studioSortButton;
    NSInteger _studioSortMode, _studioCachedSort;
    NSArray *_studioCachedRows;
    NSDictionary *_studioCachedSettings;
    NSString *_studioCachedQuery;
    UIView *_studioHero, *_studioSide;
    UIStackView *_studioBody;
    BOOL _studioWide;
    UIImageView *_studioHeroImage;
    UILabel *_studioHeroTitle, *_studioHeroStatus;
    NSString *_studioHeroPath;
    __weak UIDocumentPickerViewController *_backupPicker;
    NSMutableDictionary *_settings;
    BOOL _hudRunning;
    BOOL _hudStatusKnown;
    UISwitch *_visibleSwitch;
    UISwitch *_touchThroughSwitch;
    UISlider *_sizeSlider;
    UISlider *_opacitySlider;
    UISlider *_gifSpeedSlider;
    UISlider *_gifLoopWaitSlider;
    UISwitch *_gifLoopWaitFirstFrameSwitch;
    NSCache<NSString *,UIImage *> *_smallThumbs;
    NSOperationQueue *_thumbQueue;
    NSMutableSet<NSString *> *_pendingThumbs;
    NSMutableDictionary *_pendingSliderFields;
    BOOL _importBusy;
    BOOL _sliderFlushScheduled;
    UILabel *_sizeValueLabel;
    UILabel *_opacityValueLabel;
    UILabel *_gifSpeedValueLabel;
    UILabel *_gifLoopWaitValueLabel;
}

#include "CODashboardMethods.inc"

+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag
{
    COShouldToggleHUDAfterLaunch = flag;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"キャラ常駐2";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    _settings = COLoadSettings();

    [self installStudioLayout];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(flushSliderWhenInactive:)
                                                 name:UIApplicationWillResignActiveNotification object:nil];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(toggleAfterLaunchNotification:)
                                                 name:kToggleHUDAfterLaunchNotificationName
                                               object:nil];

    int token;
    __weak RootViewController *weakSelf = self;
    notify_register_dispatch(NOTIFY_RELOAD_APP, &token, dispatch_get_main_queue(), ^(int t) {
        [weakSelf reloadSettingsFromDisk];
    });
    notify_register_dispatch(NOTIFY_LAUNCHED_HUD, &token, dispatch_get_main_queue(), ^(int t) {
        [weakSelf reloadMainButtonState];
    });
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self reloadSettingsFromDisk];
    [self reloadMainButtonState];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (COShouldToggleHUDAfterLaunch) {
        COShouldToggleHUDAfterLaunch = NO;
        [self toggleHUD];
    }
}

- (void)toggleAfterLaunchNotification:(NSNotification *)notification
{
    NSString *action = notification.userInfo[kToggleHUDAfterLaunchNotificationActionKey];
    if ([action isEqualToString:kToggleHUDAfterLaunchNotificationActionToggleOn]) {
        if (!IsHUDEnabled()) {
            SetHUDEnabled(YES);
        }
    } else if ([action isEqualToString:kToggleHUDAfterLaunchNotificationActionToggleOff]) {
        if (IsHUDEnabled()) {
            SetHUDEnabled(NO);
        }
    } else {
        [self toggleHUD];
    }
    [self reloadMainButtonState];
}

- (void)reloadSettingsFromDisk
{
    [self flushSliderChanges];
    _settings = COLoadSettings();
    [self refreshStudioUI];
    [_tableView reloadData];
}

- (void)saveSettingsAndNotifyHUD
{
    COSaveSettings(_settings, NOTIFY_RELOAD_HUD);
}

- (void)reloadMainButtonState
{
    // IsHUDEnabled spawns a helper process; keep it off the main thread.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL running = IsHUDEnabled();
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_hudRunning = running;
            self->_hudStatusKnown = YES;
            [self refreshStudioUI];
            [self->_tableView reloadSections:[NSIndexSet indexSetWithIndex:COSectionStatus]
                             withRowAnimation:UITableViewRowAnimationNone];
        });
    });
}

- (void)toggleHUD
{
    BOOL enable = !IsHUDEnabled();
    SetHUDEnabled(enable);
    [self reloadMainButtonState];
    // The HUD needs a moment to write its pid file; refresh again.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self reloadMainButtonState];
    });
}

#pragma mark - Character import

- (void)pickFromPhotos
{
    if (_importBusy || self.presentedViewController) return;
    PHPickerConfiguration *configuration =
        [[PHPickerConfiguration alloc] initWithPhotoLibrary:[PHPhotoLibrary sharedPhotoLibrary]];
    configuration.selectionLimit = 1;
    configuration.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;
    configuration.filter = [PHPickerFilter imagesFilter];
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (BOOL)beginImageImport {
    if (_importBusy) return NO;
    _importBusy = YES;
    self.navigationItem.prompt = @"画像を確認中…";
    return YES;
}

- (void)endImageImport {
    _importBusy = NO;
    self.navigationItem.prompt = nil;
}

- (dispatch_queue_t)imageWorkQueue {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("character.images.import", DISPATCH_QUEUE_SERIAL); });
    return q;
}

- (void)prepareImageData:(NSData *)input suggestedName:(NSString *)suggestion readError:(NSString *)priorError {
    [self prepareImageData:input suggestedName:suggestion readError:priorError metadata:nil];
}
- (void)prepareImageData:(NSData *)input suggestedName:(NSString *)suggestion readError:(NSString *)priorError metadata:(NSDictionary *)metadata {
    dispatch_async([self imageWorkQueue], ^{
        @autoreleasepool {
            NSString *why = priorError;
            BOOL gif = NO;
            NSData *stored = why ? nil : COPrepareSelectedImage(input, &gif, &why);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self endImageImport];
                if (!stored) {
                    [self showAlertWithTitle:@"登録しませんでした" message:why ?: @"画像を読み込めませんでした。"];
                    return;
                }
                [self nameAndRegisterImage:stored gif:gif suggestion:suggestion metadata:metadata];
            });
        }
    });
}

// Only the system-selected PhotoKit asset is read; no Photos library scan or network request.
- (void)loadSelectedAsset:(NSString *)identifier suggestion:(NSString *)suggestion fallbackError:(NSString *)failure {
    if (!identifier.length) { [self prepareImageData:nil suggestedName:nil readError:failure]; return; }
    dispatch_async([self imageWorkQueue], ^{
        PHAsset *asset = [PHAsset fetchAssetsWithLocalIdentifiers:@[identifier] options:nil].firstObject;
        PHAssetResource *resource = nil;
        for (PHAssetResource *r in (asset ? [PHAssetResource assetResourcesForAsset:asset] : @[])) {
            if (r.type == PHAssetResourceTypePhoto || r.type == PHAssetResourceTypeFullSizePhoto) { resource = r; break; }
        }
        if (!resource) { [self prepareImageData:nil suggestedName:nil readError:failure]; return; }
        PHAssetResourceManager *manager = [PHAssetResourceManager defaultManager];
        PHAssetResourceRequestOptions *options = [PHAssetResourceRequestOptions new];
        options.networkAccessAllowed = NO;
        NSMutableData *bytes = [NSMutableData data];
        __block BOOL exceeded = NO;
        __block PHAssetResourceDataRequestID request = PHInvalidAssetResourceDataRequestID;
        PHAssetResourceDataRequestID assigned = [manager requestDataForAssetResource:resource options:options
            dataReceivedHandler:^(NSData *chunk) {
                PHAssetResourceDataRequestID cancel = PHInvalidAssetResourceDataRequestID;
                @synchronized (bytes) {
                    if (exceeded) return;
                    if (chunk.length > CO_IMPORT_MAX_BYTES - bytes.length) { exceeded = YES; cancel = request; }
                    else [bytes appendData:chunk];
                }
                if (cancel != PHInvalidAssetResourceDataRequestID) [manager cancelDataRequest:cancel];
            } completionHandler:^(NSError *error) {
                BOOL tooLarge;
                @synchronized (bytes) { tooLarge = exceeded; }
                NSString *why = tooLarge ? @"画像は24 MiB以下にしてください。" :
                    (error ? @"写真を読み出せませんでした。『ファイル』に保存した画像からも登録できます。" : nil);
                [self prepareImageData:why ? nil : bytes suggestedName:suggestion readError:why];
            }];
        BOOL cancel;
        @synchronized (bytes) { request = assigned; cancel = exceeded; }
        if (cancel) [manager cancelDataRequest:assigned];
    });
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results
{
    PHPickerResult *result = results.firstObject;
    [picker dismissViewControllerAnimated:YES completion:^{
        if (!result || ![self beginImageImport]) return;
        NSItemProvider *provider = result.itemProvider;
        NSArray *registered = provider.registeredTypeIdentifiers;
        NSString *uti = nil;
        for (UTType *candidate in @[UTTypeGIF, UTTypePNG, UTTypeJPEG, UTTypeHEIC, UTTypeHEIF]) {
            if ([registered containsObject:candidate.identifier]) { uti = candidate.identifier; break; }
        }
        if (!uti) {
            for (NSString *candidate in registered) {
                if ([[UTType typeWithIdentifier:candidate] conformsToType:UTTypeImage]) { uti = candidate; break; }
            }
        }
        NSString *name = provider.suggestedName.stringByDeletingPathExtension;
        if (!uti) {
            [self loadSelectedAsset:result.assetIdentifier suggestion:name fallbackError:@"写真の形式に対応していません。"];
            return;
        }
        [provider loadFileRepresentationForTypeIdentifier:uti completionHandler:^(NSURL *url, NSError *error) {
            @autoreleasepool {
                // This provider URL expires when its callback returns. Consume it here, under the byte cap.
                NSString *why = nil;
                NSData *bytes = url ? COReadSelectedImageFile(url, &why) : nil;
                if (url) { [self prepareImageData:bytes suggestedName:name readError:why]; return; }
                [self loadSelectedAsset:result.assetIdentifier suggestion:name
                          fallbackError:@"写真を読み出せませんでした。ファイルに保存してから登録してください。"];
            }
        }];
    }];
}

#include "COCharacterBackupUI.inc"

- (void)pickFromFiles
{
    if (_importBusy || self.presentedViewController) return;
    // Don't depend on file extension; after selection validate the image's actual content.
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (controller == _backupPicker) {
        _backupPicker = nil;
        [self importSelectedCharacterBackup:urls.firstObject];
        return;
    }
    NSURL *url = urls.firstObject;
    if (!url || ![self beginImageImport]) return;
    dispatch_async([self imageWorkQueue], ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        NSError *coordError = nil;
        __block NSData *bytes = nil;
        __block NSString *why = nil;
        [coordinator coordinateReadingItemAtURL:url options:0 error:&coordError byAccessor:^(NSURL *readURL) {
            NSString *localFailure = nil;
            bytes = COReadSelectedImageFile(readURL, &localFailure);
            why = localFailure;
        }];
        if (scoped) [url stopAccessingSecurityScopedResource];
        [self prepareImageData:bytes suggestedName:url.lastPathComponent.stringByDeletingPathExtension
                     readError:why ?: coordError.localizedDescription];
    });
}

- (void)nameAndRegisterImage:(NSData *)data gif:(BOOL)isGIF suggestion:(NSString *)suggestion metadata:(NSDictionary *)metadata {
    NSString *name = CORegularName(suggestion, [NSString stringWithFormat:@"キャラ%lu",
        (unsigned long)[_settings[COSettingsKeyCharacters] count] + 1]);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"キャラクターを登録" message:nil
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *f){ f.text = name; f.clearButtonMode = UITextFieldViewModeWhileEditing; }];
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *dialog = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"登録" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *finalName = CORegularName(dialog.textFields.firstObject.text, name);
        if (![self beginImageImport]) return;
        NSString *uuid = NSUUID.UUID.UUIDString;
        NSString *fileName = [uuid stringByAppendingPathExtension:isGIF ? @"gif" : @"png"];
        dispatch_async([self imageWorkQueue], ^{
            NSString *path = [COCharactersDirectoryPath() stringByAppendingPathComponent:fileName];
            NSError *error = nil;
            BOOL saved = [data writeToFile:path options:NSDataWritingAtomic error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self endImageImport];
                if (!saved) { [self showAlertWithTitle:@"保存できませんでした" message:error.localizedDescription]; return; }
                [self flushSliderChanges];
                NSMutableDictionary *settings = COLoadSettings();
                NSMutableArray *characters = [settings[COSettingsKeyCharacters] mutableCopy];
                CGFloat off = (characters.count % 5) * 0.06;
                NSMutableDictionary *entry = [@{@"id":uuid, @"name":finalName, @"file":fileName,
                    @"kind":isGIF ? @"gif" : @"png", @"visible":@YES,
                    @"centerXRatio":@(MIN(0.9, 0.5+off)), @"centerYRatio":@(MIN(0.9, 0.65+off*0.5)),
                    @"sizePoints":settings[COSettingsKeySizePoints] ?: @180, @"opacity":settings[COSettingsKeyOpacity] ?: @1.0,
                    @"gifFPS":@20, @"gifSpeed":@1.0, @"gifLoopWait":@0, @"gifLoopWaitFirstFrame":@NO} mutableCopy];
                if (metadata) {
                    // COArchiveDecode supplies normalized numeric settings. Never accept paths, an ID or visibility.
                    for (NSString *field in @[@"sizePoints",@"opacity",@"centerXRatio",@"centerYRatio",@"gifSpeed",@"gifLoopWait",@"gifLoopWaitFirstFrame",@"gifFPS"]) {
                        if ([metadata[field] isKindOfClass:NSNumber.class]) entry[field] = metadata[field];
                    }
                }
                [characters addObject:entry];
                settings[COSettingsKeyCharacters] = characters;
                settings[COSettingsKeySelectedCharacterID] = uuid;
                if (!COSaveSettings(settings, NOTIFY_RELOAD_HUD)) {
                    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL]; // only the freshly created UUID
                    [self showAlertWithTitle:@"登録しませんでした" message:@"設定を保存できませんでした。空き容量をご確認ください。"];
                    return;
                }
                self->_settings = settings;
                [self refreshStudioUI];
                [self->_tableView reloadData];
            });
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message
{
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:title
                                            message:message
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Controls

- (void)visibleSwitchChanged:(UISwitch *)sender
{
    [self flushSliderChanges];
    NSMutableDictionary *latest = COLoadSettings();
    latest[COSettingsKeyVisible] = @(sender.isOn);
    if (!COSaveSettings(latest, NOTIFY_RELOAD_HUD)) {
        sender.on = [_settings[COSettingsKeyVisible] boolValue];
        [self showAlertWithTitle:@"保存できませんでした" message:@"元の表示設定を維持しました。"];
        return;
    }
    _settings = latest; [self refreshStudioUI];
}

- (void)touchThroughSwitchChanged:(UISwitch *)sender
{
    _settings[COSettingsKeyTouchThrough] = @(sender.isOn);
    [self saveSettingsAndNotifyHUD];
    // _ignoresHitTest is only consulted when the HUD window is
    // registered with SpringBoard (upstream TrollSpeed likewise
    // requires a restart for passthrough changes), so restart the
    // HUD process to apply the new mode.
    if (IsHUDEnabled()) {
        SetHUDEnabled(NO);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            SetHUDEnabled(YES);
        });
    }
}

/// Mutable dictionary of the currently selected character, or nil.
- (NSMutableDictionary *)selectedCharacterEntry
{
    NSString *selectedID = _settings[COSettingsKeySelectedCharacterID];
    for (NSMutableDictionary *character in _settings[COSettingsKeyCharacters]) {
        if ([character[@"id"] isEqualToString:selectedID]) {
            return character;
        }
    }
    return [_settings[COSettingsKeyCharacters] firstObject];
}

- (void)characterVisibleSwitchChanged:(UISwitch *)sender
{
    NSString *uuid = sender.accessibilityIdentifier;
    if (!uuid.length) return;
    [self editCharacter:uuid fields:@{@"visible":@(sender.isOn)}];
}

- (void)sizeSliderChanged:(UISlider *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"sizePoints"] = @(sender.value);
    }
    _settings[COSettingsKeySizePoints] = @(sender.value);
    _sizeValueLabel.text = [NSString stringWithFormat:@"%.0f pt", sender.value];
    [self sliderChangedKey:@"sizePoints" value:@(sender.value)];
}

- (void)opacitySliderChanged:(UISlider *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"opacity"] = @(sender.value);
    }
    _settings[COSettingsKeyOpacity] = @(sender.value);
    _opacityValueLabel.text = [NSString stringWithFormat:@"%.0f%%", sender.value * 100];
    [self sliderChangedKey:@"opacity" value:@(sender.value)];
}

- (void)gifSpeedSliderChanged:(UISlider *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"gifSpeed"] = @(sender.value);
    }
    _gifSpeedValueLabel.text = [NSString stringWithFormat:@"%.2fx", sender.value];
    [self sliderChangedKey:@"gifSpeed" value:@(sender.value)];
}

- (void)gifLoopWaitSliderChanged:(UISlider *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"gifLoopWait"] = @(sender.value);
    }
    _gifLoopWaitValueLabel.text = [NSString stringWithFormat:@"%.1f秒", sender.value];
    [self sliderChangedKey:@"gifLoopWait" value:@(sender.value)];
}

- (void)gifLoopWaitFirstFrameSwitchChanged:(UISwitch *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"gifLoopWaitFirstFrame"] = @(sender.isOn);
    }
    [self saveSettingsAndNotifyHUD];
}

- (void)resetPosition
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"centerXRatio"] = @0.5;
        character[@"centerYRatio"] = @0.65;
    }
    _settings[COSettingsKeyCenterXRatio] = @0.5;
    _settings[COSettingsKeyCenterYRatio] = @0.65;
    [self saveSettingsAndNotifyHUD];
}

- (void)safeStop
{
    // Safe stop: hide first, then terminate the HUD process.
    _settings[COSettingsKeyVisible] = @NO;
    [self saveSettingsAndNotifyHUD];
    SetHUDEnabled(NO);
    [self reloadMainButtonState];
    [self refreshStudioUI];
    [_tableView reloadData];
}

#pragma mark - In-app character controls (public UIKit)

- (void)cacheThumbnailFor:(NSDictionary *)character cell:(UITableViewCell *)cell {
    if (!_smallThumbs) {
        _smallThumbs = [NSCache new]; _smallThumbs.totalCostLimit = 2 * 1024 * 1024; _smallThumbs.countLimit = 40;
        _thumbQueue = [NSOperationQueue new]; _thumbQueue.maxConcurrentOperationCount = 1;
        _thumbQueue.qualityOfService = NSQualityOfServiceUtility;
        _pendingThumbs = [NSMutableSet set];
    }
    NSString *path = COImagePathForCharacter(character);
    if (!path.length) return;
    UIImage *cached = [_smallThumbs objectForKey:path];
    cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
    cell.imageView.image = cached ?: [UIImage systemImageNamed:@"person.crop.square"];
    if (cached || [_pendingThumbs containsObject:path]) return;
    [_pendingThumbs addObject:path];
    __weak RootViewController *weakSelf = self;
    [_thumbQueue addOperationWithBlock:^{
        @autoreleasepool {
            UIImage *decoded = COLoadImageAtPath(path, 96);
            // Present a stable 32 pt icon, not 96 layout points.
            UIImage *thumb = decoded.CGImage ? [UIImage imageWithCGImage:decoded.CGImage scale:3 orientation:UIImageOrientationUp] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                RootViewController *vc = weakSelf;
                if (!vc) return;
                [vc->_pendingThumbs removeObject:path];
                if (!thumb) return;
                [vc->_smallThumbs setObject:thumb forKey:path cost:96*96*4];
                NSArray *rows = [vc studioCharacters];
                for (NSIndexPath *idx in vc->_tableView.indexPathsForVisibleRows) {
                    if (idx.section == COSectionCharacters && idx.row < (NSInteger)rows.count &&
                        [COImagePathForCharacter(rows[idx.row]) isEqualToString:path]) {
                        UITableViewCell *shown = [vc->_tableView cellForRowAtIndexPath:idx];
                        shown.imageView.image = thumb; [shown setNeedsLayout];
                    }
                }
            });
        }
    }];
}

// Coalesce slider writes, retaining the most recent value per avatar/field. Read the current
// file before committing so an intervening position change is not reset to our old snapshot.
- (void)sliderChangedKey:(NSString *)key value:(NSNumber *)value {
    if (!_pendingSliderFields) _pendingSliderFields = [NSMutableDictionary dictionary];
    NSMutableDictionary *selected = [self selectedCharacterEntry];
    NSString *uuid = selected[@"id"];
    if ([uuid isKindOfClass:NSString.class] && uuid.length) {
        if (!_pendingSliderFields[uuid]) _pendingSliderFields[uuid] = [NSMutableDictionary dictionary];
        _pendingSliderFields[uuid][key] = value;
    }
    if ([key isEqualToString:@"sizePoints"] || [key isEqualToString:@"opacity"]) {
        if (!_pendingSliderFields[@"__global"]) _pendingSliderFields[@"__global"] = [NSMutableDictionary dictionary];
        _pendingSliderFields[@"__global"][key] = value;
    }
    if (!_sliderFlushScheduled) {
        _sliderFlushScheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC/5), dispatch_get_main_queue(), ^{
            [self flushSliderChanges];
        });
    }
}

- (void)flushSliderChanges {
    _sliderFlushScheduled = NO;
    if (!_pendingSliderFields.count) return;
    NSMutableDictionary *latest = COLoadSettings();
    NSDictionary *global = _pendingSliderFields[@"__global"];
    if (global[@"sizePoints"]) latest[COSettingsKeySizePoints] = global[@"sizePoints"];
    if (global[@"opacity"]) latest[COSettingsKeyOpacity] = global[@"opacity"];
    for (NSMutableDictionary *c in latest[COSettingsKeyCharacters]) {
        if (![c[@"id"] isKindOfClass:NSString.class]) continue;
        NSDictionary *patch = _pendingSliderFields[c[@"id"]];
        if (patch) [c addEntriesFromDictionary:patch];
    }
    if (COSaveSettings(latest, NOTIFY_RELOAD_HUD)) {
        _settings = latest;
        [_pendingSliderFields removeAllObjects];
    } else {
        // Disk could be full. Keep pending values for the next change and don't spam alerts.
        self.navigationItem.prompt = @"変更を保存できませんでした。空き容量をご確認ください。";
    }
}

- (void)flushSliderWhenInactive:(NSNotification *)notification {
    (void)notification; [self flushSliderChanges];
}

- (void)viewWillDisappear:(BOOL)animated {
    [self flushSliderChanges];
    [super viewWillDisappear:animated];
}

- (void)locateMenu:(UIAlertController *)menu at:(NSIndexPath *)index {
    UIPopoverPresentationController *pop = menu.popoverPresentationController;
    if (pop) {
        pop.sourceView = _tableView;
        pop.sourceRect = [_tableView rectForRowAtIndexPath:index];
    }
    [self presentViewController:menu animated:YES completion:nil];
}

- (void)editCharacter:(NSString *)uuid fields:(NSDictionary *)fields {
    if (!uuid) return;
    [self flushSliderChanges];
    NSMutableDictionary *latest = COLoadSettings();
    for (NSMutableDictionary *character in latest[COSettingsKeyCharacters]) {
        if ([character[@"id"] isEqualToString:uuid]) {
            [character addEntriesFromDictionary:fields];
            if (!COSaveSettings(latest, NOTIFY_RELOAD_HUD)) {
                [self showAlertWithTitle:@"保存できませんでした" message:@"既存の登録は変更していません。"]; return;
            }
            _settings = latest; [self refreshStudioUI]; [_tableView reloadData]; return;
        }
    }
    _settings = latest; [self refreshStudioUI]; [_tableView reloadData];
}

- (void)previewCharacter:(NSDictionary *)character {
    NSString *path = COImagePathForCharacter(character);
    if (!path.length) { [self showAlertWithTitle:@"画像が見つかりません" message:@"ファイルが残っているか確認してください。"]; return; }
    UIViewController *screen = [UIViewController new]; screen.title = character[@"name"] ?: @"プレビュー";
    screen.view.backgroundColor = [UIColor secondarySystemBackgroundColor];
    UIImageView *pic = [UIImageView new]; pic.contentMode = UIViewContentModeScaleAspectFit;
    pic.isAccessibilityElement = YES; pic.accessibilityLabel = @"キャラクター画像（GIFは先頭コマ）";
    pic.translatesAutoresizingMaskIntoConstraints = NO; [screen.view addSubview:pic];
    UILayoutGuide *guide = screen.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[pic.topAnchor constraintEqualToAnchor:guide.topAnchor constant:16],
        [pic.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-16],
        [pic.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:16],
        [pic.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16]]];
    __weak typeof(self) weakSelf = self;
    screen.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        target:self action:@selector(closeImagePreview)];
    screen.navigationItem.prompt = @"画像を確認中…";
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:screen];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
    dispatch_async([self imageWorkQueue], ^{
        UIImage *image = COLoadImageAtPath(path, 1024);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!weakSelf || weakSelf.presentedViewController != nav) return;
            pic.image = image;
            screen.navigationItem.prompt = image ? ([COCharacterKind(character) isEqualToString:@"gif"] ? @"GIF・先頭フレーム" : nil) : @"画像を読み込めませんでした。";
        });
    });
}

- (void)closeImagePreview {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)selectedActionAtIndex:(NSIndexPath *)index {
    if (_importBusy || self.presentedViewController) return;
    NSDictionary *character = [self selectedCharacterEntry];
    NSString *uuid = character[@"id"];
    if (!uuid) return;
    if (index.row == 0) { [self previewCharacter:character]; return; }
    if (index.row == 4) { [self exportSelectedCharacterBackup]; return; }
    if (index.row == 1) {
        UIAlertController *menu = [UIAlertController alertControllerWithTitle:@"名前を変更" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [menu addTextFieldWithConfigurationHandler:^(UITextField *f){ f.text = character[@"name"]; f.clearButtonMode = UITextFieldViewModeWhileEditing; }];
        [menu addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
        __weak UIAlertController *dialog = menu;
        [menu addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            NSString *name = CORegularName(dialog.textFields.firstObject.text, nil);
            if (name.length) [self editCharacter:uuid fields:@{@"name":name}];
        }]];
        [self presentViewController:menu animated:YES completion:nil]; return;
    }
    BOOL placing = index.row == 2;
    if (!placing && ![COCharacterKind(character) isEqualToString:@"gif"]) return;
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:placing ? @"配置" : @"GIFの描画上限"
        message:placing ? nil : @"数字が小さいほど描画回数を抑えます。静止は先頭コマのみ表示します。"
        preferredStyle:UIAlertControllerStyleActionSheet];
    if (placing) {
        NSArray *names = @[@"左上", @"右上", @"中央", @"左下", @"右下"];
        NSArray *points = @[@[@0.2,@0.22],@[@0.8,@0.22],@[@0.5,@0.5],@[@0.2,@0.78],@[@0.8,@0.78]];
        for (NSUInteger i=0; i<names.count; i++) {
            NSArray *pt = points[i];
            [menu addAction:[UIAlertAction actionWithTitle:names[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                [self editCharacter:uuid fields:@{@"centerXRatio":pt[0], @"centerYRatio":pt[1]}];
            }]];
        }
    } else {
        NSInteger selected = [(character[@"gifFPS"] ?: @20) integerValue];
        for (NSNumber *value in @[@0,@15,@20,@30]) {
            NSString *name = value.integerValue ? [NSString stringWithFormat:@"%@ fps", value] : @"静止画";
            if (value.integerValue == selected) name = [@"✓  " stringByAppendingString:name];
            [menu addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
                [self editCharacter:uuid fields:@{@"gifFPS":value}];
            }]];
        }
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    [self locateMenu:menu at:index];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return COSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    if (![self studioShowsSection:section]) return nil;
    switch (section) {
        case COSectionTools: return @"クリエイト";
        case COSectionStatus: return @"状態";
        case COSectionCharacters: return @"キャラクター";
        case COSectionDisplay: return @"表示設定";
        case COSectionSelected: return [self selectedCharacterEntry] ? @"選択中のキャラ" : nil;
        case COSectionDanger: return @"安全停止";
        case COSectionAbout: return @"このアプリについて";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (![self studioShowsSection:section]) return nil;
    switch (section) {
        case COSectionTools: return @"連続モーションを透過GIFとして作成し、シーンでキャラ配置をまとめて切り替え。";
        case COSectionCharacters:
            return @"透過PNG/GIFを登録できます。タップで選択（サイズ・透明度の編集対象）、右のスイッチで表示/非表示（複数同時表示可）、左スワイプで削除。GIFはアニメーションしますがバッテリー消費が増えます。";
        case COSectionDisplay:
            return @"サイズ・透明度・GIF再生速度・ループ待機時間・位置リセットは選択中のキャラに適用されます。タッチ透過をONにするとキャラへのタッチも下のアプリへ通ります。ドラッグで移動したいときはOFFにしてください。";
        case COSectionDanger:
            return @"表示がおかしくなったときは、ここで常駐表示を止められます。";
        case COSectionAbout:
            return @"TrollSpeed（Lessica氏、MITライセンス）を土台に開発。ネットワーク通信は行いません。";
        default:
            return nil;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return [self studioShowsSection:section] && [self tableView:tableView titleForHeaderInSection:section] ? UITableViewAutomaticDimension : CGFLOAT_MIN;
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return [self studioShowsSection:section] && [self tableView:tableView titleForFooterInSection:section] ? UITableViewAutomaticDimension : CGFLOAT_MIN;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    if (![self studioShowsSection:section]) return 0;
    switch (section) {
        case COSectionStatus: return 3;
        case COSectionTools: return 2;
        case COSectionCharacters: return [self studioCharacters].count + 3;
        case COSectionDisplay: return 7;
        case COSectionSelected: return [self selectedCharacterEntry] ? 5 : 0;
        case COSectionDanger: return 1;
        case COSectionAbout: return 1;
        default: return 0;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    static NSString *reuseID = @"cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                      reuseIdentifier:reuseID];
    }
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.imageView.image = nil;
    cell.detailTextLabel.text = nil;
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.numberOfLines = 2;
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.tintColor = COStudioTint();
    NSArray *characters = [self studioCharacters];

    switch (indexPath.section) {
        case COSectionStatus: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"常駐表示";
                cell.detailTextLabel.text = !_hudStatusKnown ? @"確認中…"
                    : (_hudRunning ? @"動作中" : @"停止中");
            } else if (indexPath.row == 1) {
                cell.textLabel.text = _hudRunning ? @"常駐表示を停止" : @"常駐表示を開始";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else {
                cell.textLabel.text = @"キャラを表示";
                _visibleSwitch = [[UISwitch alloc] init];
                _visibleSwitch.on = [_settings[COSettingsKeyVisible] boolValue];
                [_visibleSwitch addTarget:self
                                   action:@selector(visibleSwitchChanged:)
                         forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = _visibleSwitch;
            }
            break;
        }
        case COSectionCharacters: {
            if (indexPath.row < (NSInteger)characters.count) {
                NSDictionary *character = characters[indexPath.row];
                cell.textLabel.text = character[@"name"];
                [self cacheThumbnailFor:character cell:cell];
                BOOL selected = [character[@"id"] isEqualToString:_settings[COSettingsKeySelectedCharacterID]];
                BOOL isGIF = [COCharacterKind(character) isEqualToString:@"gif"];
                if (selected && isGIF) {
                    cell.detailTextLabel.text = @"選択中・GIF";
                } else if (selected) {
                    cell.detailTextLabel.text = @"選択中";
                } else if (isGIF) {
                    cell.detailTextLabel.text = @"GIF";
                }
                UISwitch *visibleSwitch = [[UISwitch alloc] init];
                visibleSwitch.on = [character[@"visible"] boolValue];
                visibleSwitch.accessibilityIdentifier = character[@"id"];
                [visibleSwitch addTarget:self
                                  action:@selector(characterVisibleSwitchChanged:)
                        forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = visibleSwitch;
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else if (indexPath.row == (NSInteger)characters.count) {
                cell.textLabel.text = @"写真からPNG/GIFを登録";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else {
                cell.textLabel.text = indexPath.row == (NSInteger)characters.count + 1 ? @"ファイルからPNG/GIFを登録" : @"バックアップから復元";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            }
            break;
        }
        case COSectionDisplay: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"サイズ";
                _sizeSlider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 160, 31)];
                _sizeSlider.minimumValue = 60;
                _sizeSlider.maximumValue = 400;
                _sizeSlider.value = [[self selectedCharacterEntry][@"sizePoints"] floatValue] ?: [_settings[COSettingsKeySizePoints] floatValue];
                [_sizeSlider addTarget:self
                                action:@selector(sizeSliderChanged:)
                      forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = _sizeSlider;
                _sizeValueLabel = cell.detailTextLabel;
                _sizeValueLabel.text = [NSString stringWithFormat:@"%.0f pt", _sizeSlider.value];
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"透明度";
                _opacitySlider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 160, 31)];
                _opacitySlider.minimumValue = 0.1;
                _opacitySlider.maximumValue = 1.0;
                _opacitySlider.value = [[self selectedCharacterEntry][@"opacity"] floatValue] ?: [_settings[COSettingsKeyOpacity] floatValue];
                [_opacitySlider addTarget:self
                                   action:@selector(opacitySliderChanged:)
                         forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = _opacitySlider;
                _opacityValueLabel = cell.detailTextLabel;
                _opacityValueLabel.text = [NSString stringWithFormat:@"%.0f%%", _opacitySlider.value * 100];
            } else if (indexPath.row == 2 || indexPath.row == 3) {
                NSMutableDictionary *selected = [self selectedCharacterEntry];
                BOOL isGIF = selected != nil &&
                    [COCharacterKind(selected) isEqualToString:@"gif"];
                BOOL isSpeed = indexPath.row == 2;
                cell.textLabel.text = isSpeed ? @"GIF再生速度" : @"ループ待機時間";
                UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 160, 31)];
                slider.enabled = isGIF;
                if (isSpeed) {
                    slider.minimumValue = 0.25;
                    slider.maximumValue = 3.0;
                    slider.value = selected[@"gifSpeed"] != nil
                        ? [selected[@"gifSpeed"] floatValue] : 1.0f;
                    [slider addTarget:self
                               action:@selector(gifSpeedSliderChanged:)
                     forControlEvents:UIControlEventValueChanged];
                    _gifSpeedSlider = slider;
                    _gifSpeedValueLabel = cell.detailTextLabel;
                    _gifSpeedValueLabel.text = isGIF
                        ? [NSString stringWithFormat:@"%.2fx", slider.value] : @"GIFのみ";
                } else {
                    slider.minimumValue = 0;
                    slider.maximumValue = 10;
                    slider.value = [selected[@"gifLoopWait"] floatValue];
                    [slider addTarget:self
                               action:@selector(gifLoopWaitSliderChanged:)
                     forControlEvents:UIControlEventValueChanged];
                    _gifLoopWaitSlider = slider;
                    _gifLoopWaitValueLabel = cell.detailTextLabel;
                    _gifLoopWaitValueLabel.text = isGIF
                        ? [NSString stringWithFormat:@"%.1f秒", slider.value] : @"GIFのみ";
                }
                cell.accessoryView = slider;
            } else if (indexPath.row == 4) {
                NSMutableDictionary *selected = [self selectedCharacterEntry];
                BOOL isGIF = selected != nil &&
                    [COCharacterKind(selected) isEqualToString:@"gif"];
                cell.textLabel.text = @"待機中は最初のフレーム";
                _gifLoopWaitFirstFrameSwitch = [[UISwitch alloc] init];
                _gifLoopWaitFirstFrameSwitch.on = [selected[@"gifLoopWaitFirstFrame"] boolValue];
                _gifLoopWaitFirstFrameSwitch.enabled = isGIF;
                [_gifLoopWaitFirstFrameSwitch addTarget:self
                                                  action:@selector(gifLoopWaitFirstFrameSwitchChanged:)
                                        forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = _gifLoopWaitFirstFrameSwitch;
                if (!isGIF) {
                    cell.detailTextLabel.text = @"GIFのみ";
                }
            } else if (indexPath.row == 5) {
                cell.textLabel.text = @"タッチ透過";
                _touchThroughSwitch = [[UISwitch alloc] init];
                _touchThroughSwitch.on = [_settings[COSettingsKeyTouchThrough] boolValue];
                [_touchThroughSwitch addTarget:self
                                        action:@selector(touchThroughSwitchChanged:)
                              forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = _touchThroughSwitch;
            } else {
                cell.textLabel.text = @"表示位置をリセット";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            }
            break;
        }
        case COSectionSelected: {
            NSDictionary *c = [self selectedCharacterEntry];
            BOOL gif = [COCharacterKind(c) isEqualToString:@"gif"];
            NSArray *titles = @[@"プレビュー", @"名前を変更", @"配置", @"GIFの描画上限", @"バックアップを書き出す"];
            cell.textLabel.text = titles[indexPath.row];
            if (indexPath.row == 0) cell.detailTextLabel.text = gif ? @"先頭コマ" : @"静止画";
            if (indexPath.row == 1) cell.detailTextLabel.text = c[@"name"];
            if (indexPath.row == 3) {
                NSNumber *fps = c[@"gifFPS"] ?: @20;
                cell.detailTextLabel.text = !gif ? @"GIFのみ" : (fps.integerValue ? [NSString stringWithFormat:@"%@ fps",fps] : @"静止画");
            }
            if (indexPath.row != 3 || gif) {
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else cell.textLabel.textColor = UIColor.secondaryLabelColor;
            break;
        }
        case COSectionTools: {
            BOOL motion = indexPath.row == 0;
            cell.textLabel.text = motion ? @"モーションスタジオ" : @"シーン・配置編集";
            cell.imageView.image = [UIImage systemImageNamed:motion?@"film.stack":@"square.3.layers.3d"];
            cell.detailTextLabel.text = motion?@"連続再生・反転":@"プリセット";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            break;
        }
        case COSectionDanger: {
            cell.textLabel.text = @"常駐表示を安全に停止";
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            break;
        }
        case COSectionAbout: {
            cell.textLabel.text = @"バージョン";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ (%@)", [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?", [NSBundle mainBundle].infoDictionary[@"CFBundleVersion"] ?: @"?"];
            break;
        }
    }
    if ([cell.accessoryView isKindOfClass:UISlider.class]) {
        [(UISlider *)cell.accessoryView addTarget:self action:@selector(flushSliderChanges)
            forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside|UIControlEventTouchCancel];
    }
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath
{
    return indexPath.section == COSectionCharacters &&
           indexPath.row < (NSInteger)[self studioCharacters].count;
}

- (void)tableView:(UITableView *)tableView
    commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
     forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (editingStyle != UITableViewCellEditingStyleDelete) {
        return;
    }
    NSArray *rows = [self studioCharacters];
    if (indexPath.row >= (NSInteger)rows.count) return;
    NSDictionary *target = rows[indexPath.row]; NSString *uuid = target[@"id"];
    if (!uuid.length) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"キャラを削除しますか？"
        message:@"この登録画像のみ削除します。元の写真・ファイルは残ります。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"削除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [self flushSliderChanges]; NSMutableDictionary *latest = COLoadSettings();
        NSMutableArray *characters = [latest[COSettingsKeyCharacters] mutableCopy];
        NSUInteger i = [characters indexOfObjectPassingTest:^BOOL(NSDictionary *c,NSUInteger index,BOOL *stop){return [c[@"id"] isEqualToString:uuid];}];
        if (i == NSNotFound) return;
        NSDictionary *record = characters[i]; NSString *path = COImagePathForCharacter(record);
        // Cleanup only a regular image created for this UUID. Corrupt/stale records
        // may be removed, but their untrusted path must never delete another file.
        NSString *file = [record[@"file"] isKindOfClass:NSString.class] ? record[@"file"] : nil;
        NSString *ext = file.pathExtension.lowercaseString;
        BOOL validFile = [[NSUUID alloc] initWithUUIDString:uuid] != nil &&
            ([ext isEqualToString:@"gif"] || [ext isEqualToString:@"png"]) &&
            [file isEqualToString:[uuid stringByAppendingPathExtension:ext]] &&
            [path.stringByDeletingLastPathComponent isEqualToString:COCharactersDirectoryPath()];
        NSNumber *regular = nil, *symlink = nil;
        NSURL *url = validFile && path ? [NSURL fileURLWithPath:path] : nil;
        validFile = url && [url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL] &&
            regular.boolValue && [url getResourceValue:&symlink forKey:NSURLIsSymbolicLinkKey error:NULL] && !symlink.boolValue;
        [characters removeObjectAtIndex:i]; latest[COSettingsKeyCharacters] = characters;
        if ([latest[COSettingsKeySelectedCharacterID] isEqualToString:uuid])
            latest[COSettingsKeySelectedCharacterID] = [characters firstObject][@"id"] ?: @"";
        if (!COSaveSettings(latest, NOTIFY_RELOAD_HUD)) { [self showAlertWithTitle:@"削除しませんでした" message:@"設定を保存できませんでした。"]; return; }
        BOOL shared = NO; for (NSDictionary *c in characters) if ([COImagePathForCharacter(c) isEqualToString:path]) shared=YES;
        if (validFile && !shared) [NSFileManager.defaultManager removeItemAtURL:url error:NULL];
        self->_settings = latest; [self refreshStudioUI]; [self->_tableView reloadData];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_importBusy && indexPath.section != COSectionDanger && indexPath.section != COSectionStatus) return;
    NSArray *characters = [self studioCharacters];

    switch (indexPath.section) {
        case COSectionStatus:
            if (indexPath.row == 1) {
                [self toggleHUD];
            }
            break;
        case COSectionCharacters:
            if (indexPath.row < (NSInteger)characters.count) {
                [self flushSliderChanges];
                NSMutableDictionary *latest = COLoadSettings();
                NSString *candidate = characters[indexPath.row][@"id"];
                BOOL found = NO;
                for (NSDictionary *c in latest[COSettingsKeyCharacters]) if ([c[@"id"] isEqualToString:candidate]) {found=YES;break;}
                if (!found) { _settings = latest; [_tableView reloadData]; return; }
                latest[COSettingsKeySelectedCharacterID] = candidate;
                if (!COSaveSettings(latest, NOTIFY_RELOAD_HUD)) { [self showAlertWithTitle:@"保存できませんでした" message:@"選択を変更しませんでした。"]; return; }
                _settings = latest; [self refreshStudioUI];
                [_tableView reloadData];
            } else if (indexPath.row == (NSInteger)characters.count) {
                [self pickFromPhotos];
            } else if (indexPath.row == (NSInteger)characters.count + 1) {
                [self pickFromFiles];
            } else {
                [self pickCharacterBackup];
            }
            break;
        case COSectionDisplay:
            if (indexPath.row == 6) {
                [self resetPosition];
            }
            break;
        case COSectionTools:
            if (indexPath.row == 0) [self openMotionStudio]; else [self openSceneStudio];
            break;
        case COSectionSelected:
            [self selectedActionAtIndex:indexPath];
            break;
        case COSectionDanger:
            [self safeStop];
            break;
        default:
            break;
    }
}

@end
