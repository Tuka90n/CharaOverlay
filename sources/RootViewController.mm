//
//  RootViewController.mm
//  CharaOverlay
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

static BOOL COShouldToggleHUDAfterLaunch = NO;

typedef NS_ENUM(NSInteger, COSection) {
    COSectionStatus = 0,
    COSectionCharacters,
    COSectionDisplay,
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
    UISlider *_gifSpeedSlider;
    UISlider *_gifLoopWaitSlider;
    UISwitch *_gifLoopWaitFirstFrameSwitch;
    UILabel *_sizeValueLabel;
    UILabel *_opacityValueLabel;
    UILabel *_gifSpeedValueLabel;
    UILabel *_gifLoopWaitValueLabel;
}

+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag
{
    COShouldToggleHUDAfterLaunch = flag;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"キャラ常駐";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    _settings = COLoadSettings();

    _tableView = [[UITableView alloc] initWithFrame:self.view.bounds
                                              style:UITableViewStyleInsetGrouped];
    _tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    [self.view addSubview:_tableView];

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

- (void)addCharacterWithImageData:(NSData *)data suggestedName:(NSString *)suggestedName
{
    UIImage *image = [UIImage imageWithData:data];
    if (image == nil) {
        [self showAlertWithTitle:@"読み込めませんでした"
                         message:@"画像として読み込めませんでした。別のファイルで試してください。"];
        return;
    }
    // GIFs are stored as-is so animation survives; the HUD downscales
    // frames when decoding. Everything else becomes a PNG capped at
    // 1024px on the long edge, alpha preserved.
    BOOL isGIF = CODataIsGIF(data);
    NSData *fileData = nil;
    if (isGIF) {
        fileData = data;
    } else {
        UIImage *stored = CODownscaledImage(image, 1024);
        fileData = UIImagePNGRepresentation(stored);
        if (fileData == nil) {
            [self showAlertWithTitle:@"保存できませんでした" message:@"PNGへの変換に失敗しました。"];
            return;
        }
    }

    NSString *characterID = [[NSUUID UUID] UUIDString];
    NSString *fileName = [characterID stringByAppendingPathExtension:isGIF ? @"gif" : @"png"];
    NSString *path = [COCharactersDirectoryPath() stringByAppendingPathComponent:fileName];
    if (![fileData writeToFile:path atomically:YES]) {
        [self showAlertWithTitle:@"保存できませんでした" message:@"画像ファイルの書き込みに失敗しました。"];
        return;
    }

    NSString *name = suggestedName.length > 0 ? suggestedName
        : [NSString stringWithFormat:@"キャラ%lu",
           (unsigned long)[_settings[COSettingsKeyCharacters] count] + 1];

    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"キャラクター名"
                                            message:@"表示名を入力してください。"
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.text = name;
    }];
    __weak RootViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"登録"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        RootViewController *strongSelf = weakSelf;
        NSString *finalName = alert.textFields.firstObject.text;
        if (finalName.length == 0) {
            finalName = name;
        }
        NSMutableArray *characters = [strongSelf->_settings[COSettingsKeyCharacters] mutableCopy];
        // New characters start visible, slightly offset from the last
        // spot so simultaneous characters do not stack exactly.
        CGFloat offset = (characters.count % 5) * 0.06;
        NSMutableDictionary *entry = [@{
            @"id": characterID,
            @"name": finalName,
            @"file": fileName,
            @"kind": isGIF ? @"gif" : @"png",
            @"visible": @YES,
            @"centerXRatio": @(MIN(0.9, 0.5 + offset)),
            @"centerYRatio": @(MIN(0.9, 0.65 + offset * 0.5)),
            @"sizePoints": strongSelf->_settings[COSettingsKeySizePoints] ?: @180,
            @"opacity": strongSelf->_settings[COSettingsKeyOpacity] ?: @1.0,
            @"gifSpeed": @1.0,
            @"gifLoopWait": @0,
            @"gifLoopWaitFirstFrame": @NO,
        } mutableCopy];
        [characters addObject:entry];
        strongSelf->_settings[COSettingsKeyCharacters] = characters;
        strongSelf->_settings[COSettingsKeySelectedCharacterID] = characterID;
        [strongSelf saveSettingsAndNotifyHUD];
        [strongSelf->_tableView reloadData];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル"
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *action) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)pickFromPhotos
{
    PHPickerConfiguration *configuration =
        [[PHPickerConfiguration alloc] initWithPhotoLibrary:[PHPhotoLibrary sharedPhotoLibrary]];
    configuration.selectionLimit = 1;
    configuration.filter = [PHPickerFilter imagesFilter];
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results
{
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *result = results.firstObject;
    if (result == nil) {
        return;
    }
    NSItemProvider *provider = result.itemProvider;
    __weak RootViewController *weakSelf = self;
    // Preferred route: fetch the asset directly. loadDataRepresentation
    // on the item provider fails in this TrollStore/no-sandbox context
    // ("cannot load representation of type public.png") even though the
    // type is registered, so go through PhotoKit when possible.
    if (result.assetIdentifier != nil) {
        PHFetchResult<PHAsset *> *fetch =
            [PHAsset fetchAssetsWithLocalIdentifiers:@[result.assetIdentifier] options:nil];
        PHAsset *asset = fetch.firstObject;
        if (asset != nil) {
            PHImageRequestOptions *options = [[PHImageRequestOptions alloc] init];
            options.networkAccessAllowed = YES;
            options.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
            [[PHImageManager defaultManager]
                requestImageDataAndOrientationForAsset:asset
                                               options:options
                                         resultHandler:^(NSData *imageData, NSString *dataUTI,
                                                         CGImagePropertyOrientation orientation,
                                                         NSDictionary *info) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (imageData != nil) {
                        [weakSelf addCharacterWithImageData:imageData suggestedName:nil];
                    } else {
                        NSError *error = info[PHImageErrorKey];
                        [weakSelf showAlertWithTitle:@"読み込めませんでした"
                                             message:error.localizedDescription ?: @"写真データを取得できませんでした。設定で写真へのアクセスを許可してください。"];
                    }
                });
            }];
            return;
        }
    }
    // Pick a type the provider actually registered. hasItemConformingTo
    // is not enough: a JPEG asset can report conformance paths that make
    // loadDataRepresentationForTypeIdentifier:public.png fail with
    // "cannot load representation of type public.png".
    NSArray<NSString *> *registered = provider.registeredTypeIdentifiers;
    NSString *typeIdentifier = nil;
    if ([registered containsObject:UTTypeGIF.identifier]) {
        typeIdentifier = UTTypeGIF.identifier; // keep animation
    } else if ([registered containsObject:UTTypePNG.identifier]) {
        typeIdentifier = UTTypePNG.identifier; // keep transparency
    } else {
        for (NSString *candidate in registered) {
            UTType *type = [UTType typeWithIdentifier:candidate];
            if (type != nil && [type conformsToType:UTTypeImage]) {
                typeIdentifier = candidate;
                break;
            }
        }
    }
    if (typeIdentifier != nil) {
        [provider loadDataRepresentationForTypeIdentifier:typeIdentifier
                                        completionHandler:^(NSData *data, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (data != nil) {
                    [weakSelf addCharacterWithImageData:data suggestedName:nil];
                } else if ([provider canLoadObjectOfClass:[UIImage class]]) {
                    [provider loadObjectOfClass:[UIImage class]
                              completionHandler:^(__kindof id<NSItemProviderReading> object, NSError *loadError) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UIImage *image = (UIImage *)object;
                            NSData *png = image != nil ? UIImagePNGRepresentation(image) : nil;
                            if (png != nil) {
                                [weakSelf addCharacterWithImageData:png suggestedName:nil];
                            } else {
                                [weakSelf showAlertWithTitle:@"読み込めませんでした"
                                                     message:[NSString stringWithFormat:@"%@\n形式: %@", loadError.localizedDescription ?: error.localizedDescription ?: @"画像データを取得できませんでした。", [registered componentsJoinedByString:@", "]]];
                            }
                        });
                    }];
                } else {
                    [weakSelf showAlertWithTitle:@"読み込めませんでした"
                                         message:error.localizedDescription ?: @"画像データを取得できませんでした。"];
                }
            });
        }];
        return;
    }
    // Fallback: let the system vend a UIImage.
    if ([provider canLoadObjectOfClass:[UIImage class]]) {
        [provider loadObjectOfClass:[UIImage class]
                  completionHandler:^(__kindof id<NSItemProviderReading> object, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                UIImage *image = (UIImage *)object;
                NSData *data = image != nil ? UIImagePNGRepresentation(image) : nil;
                if (data != nil) {
                    [weakSelf addCharacterWithImageData:data suggestedName:nil];
                } else if ([provider canLoadObjectOfClass:[UIImage class]]) {
                    [provider loadObjectOfClass:[UIImage class]
                              completionHandler:^(__kindof id<NSItemProviderReading> object, NSError *loadError) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UIImage *image = (UIImage *)object;
                            NSData *png = image != nil ? UIImagePNGRepresentation(image) : nil;
                            if (png != nil) {
                                [weakSelf addCharacterWithImageData:png suggestedName:nil];
                            } else {
                                [weakSelf showAlertWithTitle:@"読み込めませんでした"
                                                     message:[NSString stringWithFormat:@"%@\n形式: %@", loadError.localizedDescription ?: error.localizedDescription ?: @"画像データを取得できませんでした。", [registered componentsJoinedByString:@", "]]];
                            }
                        });
                    }];
                } else {
                    [weakSelf showAlertWithTitle:@"読み込めませんでした"
                                         message:error.localizedDescription ?: @"画像データを取得できませんでした。"];
                }
            });
        }];
        return;
    }
    [self showAlertWithTitle:@"読み込めませんでした"
                     message:@"対応していない画像形式です。PNG/GIF画像を選んでください。"];
}

- (void)pickFromFiles
{
    // Allow any file and validate as an image on load: some PNGs saved
    // by other apps carry unexpected type identifiers and would be
    // greyed out by a UTTypePNG/UTTypeImage-only picker.
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData]
                                                                    asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (url == nil) {
        return;
    }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (scoped) {
        [url stopAccessingSecurityScopedResource];
    }
    NSString *name = [[url lastPathComponent] stringByDeletingPathExtension];
    if (data != nil) {
        [self addCharacterWithImageData:data suggestedName:name];
    } else {
        [self showAlertWithTitle:@"読み込めませんでした" message:@"ファイルを読めませんでした。"];
    }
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
    [self saveSettingsAndNotifyHUD];
}

- (void)opacitySliderChanged:(UISlider *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"opacity"] = @(sender.value);
    }
    _settings[COSettingsKeyOpacity] = @(sender.value);
    _opacityValueLabel.text = [NSString stringWithFormat:@"%.0f%%", sender.value * 100];
    [self saveSettingsAndNotifyHUD];
}

- (void)gifSpeedSliderChanged:(UISlider *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"gifSpeed"] = @(sender.value);
    }
    _gifSpeedValueLabel.text = [NSString stringWithFormat:@"%.2fx", sender.value];
    [self saveSettingsAndNotifyHUD];
}

- (void)gifLoopWaitSliderChanged:(UISlider *)sender
{
    NSMutableDictionary *character = [self selectedCharacterEntry];
    if (character != nil) {
        character[@"gifLoopWait"] = @(sender.value);
    }
    _gifLoopWaitValueLabel.text = [NSString stringWithFormat:@"%.1f秒", sender.value];
    [self saveSettingsAndNotifyHUD];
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
    [_tableView reloadData];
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
        case COSectionCharacters: return @"キャラクター";
        case COSectionDisplay: return @"表示設定";
        case COSectionDanger: return @"安全停止";
        case COSectionAbout: return @"このアプリについて";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    switch (section) {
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

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch (section) {
        case COSectionStatus: return 3;
        case COSectionCharacters: return [_settings[COSettingsKeyCharacters] count] + 2;
        case COSectionDisplay: return 7;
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
                NSString *path = COImagePathForCharacter(character);
                // First frame for GIFs (thumbnail at index 0).
                cell.imageView.image = COLoadImageAtPath(path, 128);
                cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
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
                visibleSwitch.tag = indexPath.row;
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
                cell.textLabel.text = @"ファイルからPNG/GIFを登録";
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
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath
{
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
        case COSectionDanger:
            [self safeStop];
            break;
        default:
            break;
    }
}

@end
