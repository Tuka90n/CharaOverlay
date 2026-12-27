//
//  RootViewController.mm
//  MangaRef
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
#import "HUDHelper.h"
#import "MainApplication.h"
#import "RootViewController.h"
#import "COImagePreparation.inc"

static BOOL COShouldToggleHUDAfterLaunch = NO;

// Import diagnostic log: each stage is appended and fsynced synchronously,
// so if the app dies mid-import the last completed stage survives and can
// be shown (in plain Japanese) on the next launch for a screenshot.
static NSString *COImportLogPath(void) {
    return [COSharedDirectoryPath() stringByAppendingPathComponent:@"import-diagnostic.log"];
}
static void COImportLogReset(NSString *firstStage) {
    NSString *line = [firstStage stringByAppendingString:@"\n"];
    [line writeToFile:COImportLogPath() atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:COImportLogPath()];
    [h synchronizeFile]; [h closeFile];
}
static void COImportLogStage(NSString *stage) {
    NSString *path = COImportLogPath();
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!h) { COImportLogReset(stage); return; }
    [h seekToEndOfFile];
    [h writeData:[[stage stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
    [h synchronizeFile];
    [h closeFile];
}

typedef NS_ENUM(NSInteger, COSection) {
    COSectionStatus = 0,
    COSectionCharacters,
    COSectionDisplay,
    COSectionSelected,
    COSectionGrid,
    COSectionPalette,
    COSectionDanger,
    COSectionAbout,
    COSectionCount,
};

@interface RootViewController () <UITableViewDataSource, UITableViewDelegate,
                                  PHPickerViewControllerDelegate,
                                  UIDocumentPickerDelegate>
@end

@implementation RootViewController {
    UITableView *_tableView;
    NSMutableDictionary *_settings;
    BOOL _hudRunning;
    BOOL _hudStatusKnown;
    UISwitch *_visibleSwitch;
    UISwitch *_touchThroughSwitch;
    UISlider *_sizeSlider;
    UISlider *_opacitySlider;
    UILabel *_rotationValueLabel;
    UILabel *_gridOpacityValueLabel;
    NSCache<NSString *,UIImage *> *_smallThumbs;
    NSOperationQueue *_thumbQueue;
    NSMutableSet<NSString *> *_pendingThumbs;
    NSMutableDictionary *_pendingSliderFields;
    BOOL _importBusy;
    BOOL _sliderFlushScheduled;
    UILabel *_sizeValueLabel;
    UILabel *_opacityValueLabel;
}

+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag
{
    COShouldToggleHUDAfterLaunch = flag;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"資料常駐";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    _settings = COLoadSettings();

    _tableView = [[UITableView alloc] initWithFrame:self.view.bounds
                                              style:UITableViewStyleInsetGrouped];
    _tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    [self.view addSubview:_tableView];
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
    static BOOL diagnosticShown = NO;
    if (!diagnosticShown) {
        diagnosticShown = YES;
        NSString *log = [NSString stringWithContentsOfFile:COImportLogPath()
                                                  encoding:NSUTF8StringEncoding error:NULL];
        NSArray<NSString *> *lines = [log componentsSeparatedByString:@"\n"];
        NSString *last = nil;
        for (NSString *line in lines) if (line.length) last = line;
        BOOL finished = !last || [last hasPrefix:@"完了"] || [last hasPrefix:@"失敗"] ||
                        [last hasPrefix:@"キャンセル"];
        if (!finished) {
            // Clear first so the same report is not shown again; the text
            // stays visible in this alert for a screenshot.
            [@"" writeToFile:COImportLogPath() atomically:NO
                    encoding:NSUTF8StringEncoding error:NULL];
            [self showAlertWithTitle:@"前回の登録が途中で終わりました"
                             message:[NSString stringWithFormat:
                @"最後に進んでいたところ:\n「%@」\n\nこの画面をスクリーンショットで送ってください。", last]];
        }
    }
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
    // v1.0.3: read the chosen photo through PhotoKit, not NSItemProvider.
    // Device diagnostic (v1.0.2) proved the app dies after
    // loadFileRepresentationForTypeIdentifier: starts and before its
    // completion handler runs, so that API (and loadObjectOfClass:, which
    // uses the same item-provider machinery) is avoided entirely. The
    // PhotoKit route below is the one the old CharaOverlay used on device.
    // It needs photo-library authorization, so request it explicitly
    // first; v1.0.0 never requested it before fetching the asset.
    COImportLogReset(@"写真登録を始めた（写真の許可を確認）");
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite
                                               handler:^(PHAuthorizationStatus status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            COImportLogStage([NSString stringWithFormat:@"写真の許可を確認した（状態%ld）",
                              (long)status]);
            if (status != PHAuthorizationStatusAuthorized &&
                status != PHAuthorizationStatusLimited) {
                COImportLogStage(@"失敗：写真の許可がなかった");
                [self showAlertWithTitle:@"写真へのアクセスが許可されていません"
                                 message:@"資料画像を登録するには写真へのアクセス許可が必要です。\n"
                                          "「設定」→「プライバシーとセキュリティ」→「写真」→「資料常駐」で許可するか、"
                                          "『ファイルから資料画像を登録』をお使いください。"];
                return;
            }
            @try {
                PHPickerConfiguration *configuration =
                    [[PHPickerConfiguration alloc] initWithPhotoLibrary:[PHPhotoLibrary sharedPhotoLibrary]];
                configuration.selectionLimit = 1;
                configuration.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;
                configuration.filter = [PHPickerFilter imagesFilter];
                PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
                picker.delegate = self;
                COImportLogStage(@"写真の画面を出す直前");
                [self presentViewController:picker animated:YES completion:^{
                    COImportLogStage(@"写真の画面を出した");
                }];
            } @catch (NSException *exception) {
                COImportLogStage(@"失敗：写真の画面を出せなかった");
                [self showAlertWithTitle:@"写真を開けませんでした"
                                 message:[NSString stringWithFormat:@"%@\n『ファイルから登録』もお試しください。",
                                          exception.reason ?: @"不明なエラーです。"]];
            }
        });
    }];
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
            NSData *stored = nil;
            if (!why) {
                COImportLogStage([NSString stringWithFormat:@"画像の変換を始めた（%luバイト）",
                                  (unsigned long)input.length]);
                @try {
                    stored = COPrepareSelectedImage(input, &gif, &why);
                } @catch (NSException *exception) {
                    why = exception.reason ?: @"画像の変換でエラーになりました。";
                }
                COImportLogStage(stored ? @"画像の変換が終わった" : @"失敗：画像の変換");
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self endImageImport];
                if (!stored) {
                    COImportLogStage([NSString stringWithFormat:@"失敗：%@", why ?: @"画像を読み込めませんでした。"]);
                    [self showAlertWithTitle:@"登録しませんでした" message:why ?: @"画像を読み込めませんでした。"];
                    return;
                }
                [self nameAndRegisterImage:stored gif:gif suggestion:suggestion metadata:metadata];
            });
        }
    });
}

// Read only the system-selected PhotoKit asset's original resource data.
// Adapted from the old CharaOverlay route that worked on device.
- (void)loadSelectedAsset:(NSString *)identifier suggestion:(NSString *)suggestion {
    NSString *failure = @"写真を読み出せませんでした。『ファイル』に保存した画像からも登録できます。";
    if (!identifier.length) {
        COImportLogStage(@"失敗：選んだ写真の識別子がなかった");
        [self prepareImageData:nil suggestedName:nil readError:failure];
        return;
    }
    dispatch_async([self imageWorkQueue], ^{
        @autoreleasepool {
            COImportLogStage(@"写真の情報を取得する直前（PHAsset fetch）");
            PHAsset *asset = nil;
            @try {
                asset = [PHAsset fetchAssetsWithLocalIdentifiers:@[identifier] options:nil].firstObject;
            } @catch (NSException *exception) {
                COImportLogStage(@"失敗：写真の情報を取得できなかった（PHAsset fetch）");
                [self prepareImageData:nil suggestedName:nil readError:failure];
                return;
            }
            PHAssetResource *resource = nil;
            for (PHAssetResource *r in (asset ? [PHAssetResource assetResourcesForAsset:asset] : @[])) {
                if (r.type == PHAssetResourceTypePhoto || r.type == PHAssetResourceTypeFullSizePhoto) { resource = r; break; }
            }
            if (!resource) {
                COImportLogStage(@"失敗：写真の画像データが見つからなかった");
                [self prepareImageData:nil suggestedName:nil readError:failure];
                return;
            }
            COImportLogStage([NSString stringWithFormat:
                @"画像データの読み出しを始めた（PhotoKit requestData、種類%@）",
                resource.uniformTypeIdentifier ?: @"不明"]);
            PHAssetResourceManager *manager = [PHAssetResourceManager defaultManager];
            PHAssetResourceRequestOptions *options = [PHAssetResourceRequestOptions new];
            options.networkAccessAllowed = NO;
            NSMutableData *bytes = [NSMutableData data];
            __block BOOL exceeded = NO;
            __block BOOL loggedFirstChunk = NO;
            __block PHAssetResourceDataRequestID request = PHInvalidAssetResourceDataRequestID;
            PHAssetResourceDataRequestID assigned = [manager requestDataForAssetResource:resource options:options
                dataReceivedHandler:^(NSData *chunk) {
                    PHAssetResourceDataRequestID cancel = PHInvalidAssetResourceDataRequestID;
                    BOOL first = NO;
                    @synchronized (bytes) {
                        if (exceeded) return;
                        if (chunk.length > CO_IMPORT_MAX_BYTES - bytes.length) { exceeded = YES; cancel = request; }
                        else { [bytes appendData:chunk]; if (!loggedFirstChunk) { loggedFirstChunk = YES; first = YES; } }
                    }
                    if (first) COImportLogStage(@"画像データを受け取り始めた（PhotoKit）");
                    if (cancel != PHInvalidAssetResourceDataRequestID) [manager cancelDataRequest:cancel];
                } completionHandler:^(NSError *error) {
                    BOOL tooLarge;
                    NSUInteger total;
                    @synchronized (bytes) { tooLarge = exceeded; total = bytes.length; }
                    COImportLogStage([NSString stringWithFormat:
                        @"画像データの読み出しが終わった（PhotoKit、%luバイト%@）",
                        (unsigned long)total, error ? @"、エラーあり" : @""]);
                    NSString *why = tooLarge ? @"画像は24 MiB以下にしてください。" :
                        (error ? failure : nil);
                    [self prepareImageData:why ? nil : bytes suggestedName:suggestion readError:why];
                }];
            BOOL cancel;
            @synchronized (bytes) { request = assigned; cancel = exceeded; }
            if (cancel) [manager cancelDataRequest:assigned];
        }
    });
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results
{
    PHPickerResult *result = results.firstObject;
    COImportLogStage(result ? @"写真を選んだ" : @"キャンセル：写真を選ばなかった");
    NSString *identifier = result.assetIdentifier;
    NSString *name = result.itemProvider.suggestedName.stringByDeletingPathExtension;
    [picker dismissViewControllerAnimated:YES completion:^{
        COImportLogStage(@"写真の画面を閉じた");
        if (!result || ![self beginImageImport]) return;
        COImportLogStage(identifier.length ? @"選んだ写真の識別子を受け取った"
                                           : @"選んだ写真の識別子がなかった");
        [self loadSelectedAsset:identifier suggestion:name];
    }];
}


- (void)pickFromFiles
{
    if (_importBusy || self.presentedViewController) return;
    // Don't depend on file extension; after selection validate the image's actual content.
    @try {
        UIDocumentPickerViewController *picker =
            [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:NO];
        picker.delegate = self;
        picker.allowsMultipleSelection = NO;
        [self presentViewController:picker animated:YES completion:nil];
    } @catch (NSException *exception) {
        [self showAlertWithTitle:@"ファイルを開けませんでした"
                         message:exception.reason ?: @"不明なエラーです。"];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    COImportLogReset(url ? @"ファイルを選んだ" : @"キャンセル：ファイルを選ばなかった");
    if (!url || ![self beginImageImport]) return;
    COImportLogStage(@"画像データの読み出しを始めた（ファイル）");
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
        COImportLogStage([NSString stringWithFormat:@"画像データを読み出した（ファイル、%luバイト）",
                          (unsigned long)bytes.length]);
        [self prepareImageData:bytes suggestedName:url.lastPathComponent.stringByDeletingPathExtension
                     readError:why ?: coordError.localizedDescription];
    });
}

- (void)nameAndRegisterImage:(NSData *)data gif:(BOOL)isGIF suggestion:(NSString *)suggestion metadata:(NSDictionary *)metadata {
    COImportLogStage(@"名前入力の画面を出す直前");
    NSString *name = CORegularName(suggestion, [NSString stringWithFormat:@"資料%lu",
        (unsigned long)[_settings[COSettingsKeyCharacters] count] + 1]);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"資料を登録" message:nil
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *f){ f.text = name; f.clearButtonMode = UITextFieldViewModeWhileEditing; }];
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a){
        COImportLogStage(@"キャンセル：名前入力でやめた");
    }]];
    __weak UIAlertController *dialog = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"登録" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        COImportLogStage(@"登録ボタンを押した");
        NSString *finalName = CORegularName(dialog.textFields.firstObject.text, name);
        if (![self beginImageImport]) return;
        NSString *uuid = NSUUID.UUID.UUIDString;
        NSString *fileName = [uuid stringByAppendingPathExtension:@"png"];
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
                    @"kind":@"png", @"visible":@YES,
                    @"centerXRatio":@(MIN(0.9, 0.5+off)), @"centerYRatio":@(MIN(0.9, 0.65+off*0.5)),
                    @"sizePoints":settings[COSettingsKeySizePoints] ?: @180, @"opacity":settings[COSettingsKeyOpacity] ?: @1.0,
                    @"flipH":@NO, @"rotation":@0, @"locked":@NO} mutableCopy];
                if (metadata) {
                    // COArchiveDecode supplies normalized numeric settings. Never accept paths, an ID or visibility.
                    for (NSString *field in @[@"sizePoints",@"opacity",@"centerXRatio",@"centerYRatio"]) {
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
                COImportLogStage(@"設定を保存した");
                [self->_tableView reloadData];
                COImportLogStage(@"完了：資料を登録した");
            });
        });
    }]];
    [self presentViewController:alert animated:YES completion:^{
        COImportLogStage(@"名前入力の画面を出した");
    }];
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
    _settings[COSettingsKeyVisible] = @(sender.isOn);
    [self saveSettingsAndNotifyHUD];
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
    NSArray *characters = _settings[COSettingsKeyCharacters];
    if (sender.tag < 0 || sender.tag >= (NSInteger)characters.count) {
        return;
    }
    NSMutableDictionary *character = characters[sender.tag];
    character[@"visible"] = @(sender.isOn);
    [self saveSettingsAndNotifyHUD];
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

- (void)rotationSliderChanged:(UISlider *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) character[@"rotation"] = @(sender.value);
    _rotationValueLabel.text = [NSString stringWithFormat:@"%.0f°", sender.value];
    [self sliderChangedKey:@"rotation" value:@(sender.value)];
}

- (void)flipSwitchChanged:(UISwitch *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) character[@"flipH"] = @(sender.isOn);
    [self saveSettingsAndNotifyHUD];
}

- (void)lockSwitchChanged:(UISwitch *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) character[@"locked"] = @(sender.isOn);
    [self saveSettingsAndNotifyHUD];
}

- (void)gridSwitchChanged:(UISwitch *)sender
{
    _settings[COSettingsKeyGridEnabled] = @(sender.isOn);
    [self saveSettingsAndNotifyHUD];
}

- (void)gridTypeChanged:(UISegmentedControl *)sender
{
    _settings[COSettingsKeyGridType] = @(sender.selectedSegmentIndex);
    [self saveSettingsAndNotifyHUD];
}

- (void)gridOpacitySliderChanged:(UISlider *)sender
{
    _settings[COSettingsKeyGridOpacity] = @(sender.value);
    _gridOpacityValueLabel.text = [NSString stringWithFormat:@"%.0f%%", sender.value * 100];
    [self saveSettingsAndNotifyHUD];
}

- (void)paletteSwitchChanged:(UISwitch *)sender
{
    _settings[COSettingsKeyPaletteVisible] = @(sender.isOn);
    [self saveSettingsAndNotifyHUD];
}

- (void)addPaletteColor
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"色を追加"
        message:@"色コードを #RRGGBB 形式で入力してください（例: #FF6B9D）"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *f) {
        f.placeholder = @"#FF6B9D";
        f.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *dialog = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"追加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *hex = [dialog.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].uppercaseString;
        if (![hex hasPrefix:@"#"]) hex = [@"#" stringByAppendingString:hex ?: @""];
        unsigned int v = 0;
        BOOL ok = hex.length == 7 && [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&v];
        if (!ok) {
            [self showAlertWithTitle:@"追加しませんでした" message:@"#RRGGBB 形式で入力してください。"];
            return;
        }
        NSMutableArray *colors = [self->_settings[COSettingsKeyPaletteColors] mutableCopy] ?: [NSMutableArray array];
        if (colors.count >= 12) {
            [self showAlertWithTitle:@"追加しませんでした" message:@"パレットは12色までです。左スワイプで削除してください。"];
            return;
        }
        [colors addObject:hex];
        self->_settings[COSettingsKeyPaletteColors] = colors;
        [self saveSettingsAndNotifyHUD];
        [self->_tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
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
                NSArray *rows = vc->_settings[COSettingsKeyCharacters];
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
            _settings = latest; [_tableView reloadData]; return;
        }
    }
}

- (void)previewCharacter:(NSDictionary *)character {
    NSString *path = COImagePathForCharacter(character);
    if (!path.length) { [self showAlertWithTitle:@"画像が見つかりません" message:@"ファイルが残っているか確認してください。"]; return; }
    UIViewController *screen = [UIViewController new]; screen.title = character[@"name"] ?: @"プレビュー";
    screen.view.backgroundColor = [UIColor secondarySystemBackgroundColor];
    UIImageView *pic = [UIImageView new]; pic.contentMode = UIViewContentModeScaleAspectFit;
    pic.isAccessibilityElement = YES; pic.accessibilityLabel = @"資料画像";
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
            screen.navigationItem.prompt = image ? nil : @"画像を読み込めませんでした。";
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
    if (index.row != 2) return;
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:@"配置"
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *names = @[@"左上", @"右上", @"中央", @"左下", @"右下"];
    NSArray *points = @[@[@0.2,@0.22],@[@0.8,@0.22],@[@0.5,@0.5],@[@0.2,@0.78],@[@0.8,@0.78]];
    for (NSUInteger i=0; i<names.count; i++) {
        NSArray *pt = points[i];
        [menu addAction:[UIAlertAction actionWithTitle:names[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
            [self editCharacter:uuid fields:@{@"centerXRatio":pt[0], @"centerYRatio":pt[1]}];
        }]];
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
    switch (section) {
        case COSectionStatus: return @"状態";
        case COSectionCharacters: return @"資料画像";
        case COSectionDisplay: return @"表示設定";
        case COSectionSelected: return [self selectedCharacterEntry] ? @"選択中の資料" : nil;
        case COSectionGrid: return @"構図グリッド";
        case COSectionPalette: return @"カラーパレット";
        case COSectionDanger: return @"安全停止";
        case COSectionAbout: return @"このアプリについて";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    switch (section) {
        case COSectionCharacters:
            return @"静止画を登録できます（GIFは先頭コマだけ静止画として取り込みます）。タップで選択（編集対象）、右のスイッチで表示/非表示（複数同時表示可）、左スワイプで削除。";
        case COSectionDisplay:
            return @"サイズ・透明度・回転・左右反転・位置ロックは選択中の資料に適用されます。タッチ透過をONにすると資料へのタッチも下のアプリへ通るので、ペン描画の邪魔をしません。切替は常駐表示の再起動で適用されます。ドラッグで移動したいときはOFFにしてください。";
        case COSectionGrid:
            return @"アイビスペイントの上に構図の線を重ねます。タッチは下のアプリへ通ります。";
        case COSectionPalette:
            return @"色を隅に常駐表示します。色をタップすると色コードをコピーします。上の⠿をドラッグで移動、ここでは左スワイプで削除できます。";
        case COSectionDanger:
            return @"表示がおかしくなったときは、ここで常駐表示を止められます。";
        case COSectionAbout:
            return @"TrollSpeed（Lessica氏、MITライセンス）を土台に開発。ネットワーク通信は行いません。";
        default:
            return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch (section) {
        case COSectionStatus: return 3;
        case COSectionCharacters: return [_settings[COSettingsKeyCharacters] count] + 2;
        case COSectionDisplay: return 7;
        case COSectionSelected: return [self selectedCharacterEntry] ? 3 : 0;
        case COSectionGrid: return 3;
        case COSectionPalette: return [_settings[COSettingsKeyPaletteColors] count] + 2;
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

    NSArray *characters = _settings[COSettingsKeyCharacters];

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
                cell.textLabel.text = @"資料・グリッド・パレットを表示";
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
                if (selected) cell.detailTextLabel.text = @"選択中";
                UISwitch *visibleSwitch = [[UISwitch alloc] init];
                visibleSwitch.on = [character[@"visible"] boolValue];
                visibleSwitch.tag = indexPath.row;
                [visibleSwitch addTarget:self
                                  action:@selector(characterVisibleSwitchChanged:)
                        forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = visibleSwitch;
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else if (indexPath.row == (NSInteger)characters.count) {
                cell.textLabel.text = @"写真から資料画像を登録";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else {
                cell.textLabel.text = @"ファイルから資料画像を登録";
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
                _sizeSlider.maximumValue = 1000;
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
                _opacitySlider.minimumValue = 0.05;
                _opacitySlider.maximumValue = 1.0;
                _opacitySlider.value = [[self selectedCharacterEntry][@"opacity"] floatValue] ?: [_settings[COSettingsKeyOpacity] floatValue];
                [_opacitySlider addTarget:self
                                   action:@selector(opacitySliderChanged:)
                         forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = _opacitySlider;
                _opacityValueLabel = cell.detailTextLabel;
                _opacityValueLabel.text = [NSString stringWithFormat:@"%.0f%%", _opacitySlider.value * 100];
            } else if (indexPath.row == 2) {
                NSMutableDictionary *selected = [self selectedCharacterEntry];
                cell.textLabel.text = @"回転";
                UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 160, 31)];
                slider.minimumValue = -180;
                slider.maximumValue = 180;
                slider.value = [selected[@"rotation"] floatValue];
                [slider addTarget:self action:@selector(rotationSliderChanged:)
                 forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = slider;
                _rotationValueLabel = cell.detailTextLabel;
                _rotationValueLabel.text = [NSString stringWithFormat:@"%.0f°", slider.value];
            } else if (indexPath.row == 3) {
                NSMutableDictionary *selected = [self selectedCharacterEntry];
                cell.textLabel.text = @"左右反転";
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [selected[@"flipH"] boolValue];
                [sw addTarget:self action:@selector(flipSwitchChanged:)
             forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
            } else if (indexPath.row == 4) {
                NSMutableDictionary *selected = [self selectedCharacterEntry];
                cell.textLabel.text = @"位置ロック（ドラッグ禁止）";
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [selected[@"locked"] boolValue];
                [sw addTarget:self action:@selector(lockSwitchChanged:)
             forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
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
            NSArray *titles = @[@"プレビュー", @"名前を変更", @"配置"];
            cell.textLabel.text = indexPath.row < (NSInteger)titles.count ? titles[indexPath.row] : @"";
            if (indexPath.row == 0) cell.detailTextLabel.text = @"静止画";
            if (indexPath.row == 1) cell.detailTextLabel.text = c[@"name"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            break;
        }
        case COSectionGrid: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"グリッドを表示";
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [_settings[COSettingsKeyGridEnabled] boolValue];
                [sw addTarget:self action:@selector(gridSwitchChanged:)
             forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"種類";
                UISegmentedControl *seg = [[UISegmentedControl alloc]
                    initWithItems:@[@"三分割", @"対角線", @"中心線"]];
                seg.selectedSegmentIndex = [_settings[COSettingsKeyGridType] integerValue];
                [seg addTarget:self action:@selector(gridTypeChanged:)
              forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = seg;
            } else {
                cell.textLabel.text = @"線の濃さ";
                UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 160, 31)];
                slider.minimumValue = 0.05;
                slider.maximumValue = 1.0;
                slider.value = [_settings[COSettingsKeyGridOpacity] floatValue];
                [slider addTarget:self action:@selector(gridOpacitySliderChanged:)
                 forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = slider;
                _gridOpacityValueLabel = cell.detailTextLabel;
                _gridOpacityValueLabel.text = [NSString stringWithFormat:@"%.0f%%", slider.value * 100];
            }
            break;
        }
        case COSectionPalette: {
            NSArray *colors = _settings[COSettingsKeyPaletteColors];
            if (indexPath.row == 0) {
                cell.textLabel.text = @"パレットを表示";
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [_settings[COSettingsKeyPaletteVisible] boolValue];
                [sw addTarget:self action:@selector(paletteSwitchChanged:)
             forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
            } else if (indexPath.row <= (NSInteger)colors.count) {
                id rawHex = colors[indexPath.row - 1];
                NSString *hex = [rawHex isKindOfClass:NSString.class] ? rawHex : @"#000000";
                cell.textLabel.text = hex;
                UIView *swatch = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 28, 28)];
                unsigned int v = 0;
                [[NSScanner scannerWithString:[hex stringByReplacingOccurrencesOfString:@"#" withString:@""]] scanHexInt:&v];
                swatch.backgroundColor = [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                    green:((v >> 8) & 0xFF) / 255.0 blue:(v & 0xFF) / 255.0 alpha:1.0];
                swatch.layer.cornerRadius = 6;
                swatch.layer.borderWidth = 1;
                swatch.layer.borderColor = [UIColor separatorColor].CGColor;
                cell.accessoryView = swatch;
            } else {
                cell.textLabel.text = @"色を追加";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            }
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
    if (indexPath.section == COSectionPalette) {
        return indexPath.row >= 1 &&
               indexPath.row <= (NSInteger)[_settings[COSettingsKeyPaletteColors] count];
    }
    return indexPath.section == COSectionCharacters &&
           indexPath.row < (NSInteger)[_settings[COSettingsKeyCharacters] count];
}

- (void)tableView:(UITableView *)tableView
    commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
     forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (editingStyle != UITableViewCellEditingStyleDelete) {
        return;
    }
    if (indexPath.section == COSectionPalette) {
        NSMutableArray *colors = [_settings[COSettingsKeyPaletteColors] mutableCopy];
        if (indexPath.row >= 1 && indexPath.row <= (NSInteger)colors.count) {
            [colors removeObjectAtIndex:indexPath.row - 1];
            _settings[COSettingsKeyPaletteColors] = colors;
            [self saveSettingsAndNotifyHUD];
            [_tableView reloadData];
        }
        return;
    }
    NSMutableArray *characters = [_settings[COSettingsKeyCharacters] mutableCopy];
    NSDictionary *character = characters[indexPath.row];
    NSString *path = COImagePathForCharacter(character);
    if (path != nil) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    }
    [characters removeObjectAtIndex:indexPath.row];
    _settings[COSettingsKeyCharacters] = characters;
    if ([character[@"id"] isEqualToString:_settings[COSettingsKeySelectedCharacterID]]) {
        _settings[COSettingsKeySelectedCharacterID] = [characters firstObject][@"id"] ?: @"";
    }
    [self saveSettingsAndNotifyHUD];
    [_tableView reloadData];
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_importBusy && indexPath.section != COSectionDanger && indexPath.section != COSectionStatus) return;
    NSArray *characters = _settings[COSettingsKeyCharacters];

    switch (indexPath.section) {
        case COSectionStatus:
            if (indexPath.row == 1) {
                [self toggleHUD];
            }
            break;
        case COSectionCharacters:
            if (indexPath.row < (NSInteger)characters.count) {
                _settings[COSettingsKeySelectedCharacterID] = characters[indexPath.row][@"id"];
                [self saveSettingsAndNotifyHUD];
                [_tableView reloadData];
            } else if (indexPath.row == (NSInteger)characters.count) {
                [self pickFromPhotos];
            } else {
                [self pickFromFiles];
            }
            break;
        case COSectionDisplay:
            if (indexPath.row == 6) {
                [self resetPosition];
            }
            break;
        case COSectionSelected:
            [self selectedActionAtIndex:indexPath];
            break;
        case COSectionPalette:
            if (indexPath.row == (NSInteger)[_settings[COSettingsKeyPaletteColors] count] + 1) {
                [self addPaletteColor];
            }
            break;
        case COSectionDanger:
            [self safeStop];
            break;
        default:
            break;
    }
}

@end
