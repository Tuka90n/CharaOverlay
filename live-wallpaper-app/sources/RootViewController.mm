//
//  RootViewController.mm
//  LiveWallpaperLoop
//
//  Japanese settings UI (new code). Minimal A-method: replace a
//  Live Photo wallpaper's settling video with the first 5 seconds
//  of a user video at normal speed, and let the root daemon loop it
//  by restarting PhotosPosterProvider at a tunable interval
//  (default 5.3s). v1.0.6: wallpaper-data reset (archive + delete
//  configurations) and apply reverted to the v1.0.0 simple
//  replace; loop toggle/status kept, no respring popup.
//

#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <ImageIO/ImageIO.h>
#import <Photos/Photos.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <notify.h>

#import "RootViewController.h"
#import "COStore.h"
#import "LWPoster.h"

static BOOL gShouldToggleHUDAfterLaunch = NO;

@interface RootViewController () <UITableViewDataSource, UITableViewDelegate,
                                  UIDocumentPickerDelegate, PHPickerViewControllerDelegate>
@end

@implementation RootViewController {
    UITableView *_tableView;
    NSMutableDictionary *_settings;
    NSArray<LWConfiguration *> *_configurations;
    NSString *_diagnostics;
    NSInteger _selectedConfig;
    NSURL *_videoURL;
    NSString *_videoName;
    BOOL _busy;
    UILabel *_intervalValueLabel; // text label of the slider row
    BOOL _showOlderConfigs;
    NSMutableDictionary<NSString *, UIImage *> *_thumbnailCache;
}

+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag
{
    gShouldToggleHUDAfterLaunch = flag;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"動画壁紙ループ";
    _settings = COLoadSettings();
    _selectedConfig = 0;
    _configurations = @[];
    _diagnostics = @"未スキャン";
    _thumbnailCache = [NSMutableDictionary dictionary];

    _tableView = [[UITableView alloc] initWithFrame:self.view.bounds
                                              style:UITableViewStyleInsetGrouped];
    _tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    [self.view addSubview:_tableView];

    [self rescan];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (gShouldToggleHUDAfterLaunch) {
        gShouldToggleHUDAfterLaunch = NO;
        SetHUDEnabled(!IsHUDEnabled());
        [self reloadMainButtonState];
    }
}

- (void)reloadMainButtonState
{
    _settings = COLoadSettings();
    [_tableView reloadData];
}

- (void)rescan
{
    NSString *diag = nil;
    _configurations = [LWPoster scanConfigurationsWithDiagnostics:&diag];
    _diagnostics = diag ?: @"";
    if (_selectedConfig >= (NSInteger)_configurations.count) _selectedConfig = 0;
    if (_selectedConfig > 0) _showOlderConfigs = YES;
    [_thumbnailCache removeAllObjects]; // stills change on patch
    [_tableView reloadData];
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
        style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Actions

- (void)restartDaemonExplicitly
{
    // SetHUDEnabled(YES) posts the dismissal notification first;
    // spawning immediately can make the NEW daemon receive it and
    // terminate itself. Stop, wait for fade-out, then start, and
    // verify via heartbeat; retry once if it did not come up.
    SetHUDEnabled(NO);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        SetHUDEnabled(YES);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            NSDictionary *s = COLoadSettings();
            NSTimeInterval hb = [s[COSettingsKeyDaemonHeartbeatAt] doubleValue];
            BOOL fresh = hb > 0 && ([[NSDate date] timeIntervalSince1970] - hb) < 3.0;
            if (!fresh) {
                SetHUDEnabled(YES);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self reloadMainButtonState];
            });
        });
    });
}

- (void)toggleDaemon
{
    if (IsHUDEnabled()) {
        SetHUDEnabled(NO);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self reloadMainButtonState];
        });
    } else {
        [self restartDaemonExplicitly];
    }
}

- (void)loopSwitchChanged:(UISwitch *)sender
{
    _settings[COSettingsKeyLoopEnabled] = @(sender.isOn);
    COSaveSettings(_settings, NOTIFY_RELOAD_HUD);
    if (sender.isOn) {
        // Always restart explicitly: IsHUDEnabled() can lie when
        // the pid file is stale / pid was reused after a respring,
        // which previously made ON do nothing.
        [self restartDaemonExplicitly];
    } else {
        // OFF stops the resident process itself, not just the timer.
        SetHUDEnabled(NO);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self reloadMainButtonState];
        });
    }
}

- (void)loopIntervalChanged:(UISlider *)sender
{
    // Snap to 0.1s steps; save live but only notify the daemon
    // when the drag ends, so its timer is not reset repeatedly.
    float snapped = roundf(sender.value * 10.0f) / 10.0f;
    sender.value = snapped;
    _settings[COSettingsKeyLoopInterval] = @(snapped);
    COSaveSettings(_settings, NULL);
    _intervalValueLabel.text = [NSString stringWithFormat:@"ループ間隔 %.1f秒", snapped];
}

- (void)loopIntervalChangeEnded:(UISlider *)sender
{
    [self loopIntervalChanged:sender];
    COSaveSettings(_settings, NOTIFY_RELOAD_HUD);
}

- (void)importFromFiles
{
    NSArray<UTType *> *types = @[UTTypeMovie, UTTypeVideo, UTTypeData];
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)importFromPhotos
{
    // PhotoKit-backed picker (same route that works in
    // CharaOverlay): results carry assetIdentifier, and the video
    // is fetched via PHImageManager instead of the item provider,
    // which failed on device under TrollStore entitlements.
    PHPickerConfiguration *config =
        [[PHPickerConfiguration alloc] initWithPhotoLibrary:[PHPhotoLibrary sharedPhotoLibrary]];
    config.filter = [PHPickerFilter videosFilter];
    config.selectionLimit = 1;
    PHPickerViewController *picker =
        [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)adoptVideoAtURL:(NSURL *)url name:(NSString *)name
{
    NSString *dest = [COSharedDirectoryPath()
        stringByAppendingPathComponent:@"imported-video.mov"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:dest error:nil];
    NSError *error = nil;
    if (![fm copyItemAtPath:url.path toPath:dest error:&error]) {
        [self showAlertWithTitle:@"取り込み失敗" message:error.localizedDescription];
        return;
    }
    _videoURL = [NSURL fileURLWithPath:dest];
    _videoName = name;
    [_tableView reloadData];
}

- (void)previewVideo
{
    if (_videoURL == nil) return;
    AVPlayerViewController *vc = [[AVPlayerViewController alloc] init];
    vc.player = [AVPlayer playerWithURL:_videoURL];
    [self presentViewController:vc animated:YES completion:^{
        [vc.player play];
    }];
}

- (void)confirmPatch
{
    if (_busy) return;
    if (_configurations.count == 0) {
        [self showAlertWithTitle:@"壁紙が見つかりません"
            message:@"先に設定アプリでLive Photoの壁紙を作成してから、再スキャンしてください。"];
        return;
    }
    if (_videoURL == nil) {
        [self showAlertWithTitle:@"動画が未選択" message:@"MP4/MOVを取り込んでください。"];
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"壁紙に適用しますか？"
        message:@"選択中のLive Photo壁紙の動画を、取り込んだ動画の先頭5秒（通常速度）に差し替えます。\n元の壁紙はバックアップされます。\n適用後にリスプリング（画面が一度暗転）が発生します。\n壁紙を新規作成するときはループをOFFにしてください。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル"
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"適用する"
        style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [weakSelf performPatch];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)performPatch
{
    _busy = YES;
    [_tableView reloadData];
    LWConfiguration *config = _configurations[_selectedConfig];
    __weak typeof(self) weakSelf = self;
    [LWPoster patchConfiguration:config videoURL:_videoURL
                      completion:^(BOOL success, NSString *message, NSString *backupPath) {
        __strong typeof(weakSelf) self_ = weakSelf;
        if (self_ == nil) return;
        self_->_busy = NO;
        if (backupPath != nil) {
            self_->_settings[COSettingsKeyLastBackupPath] = backupPath;
        }
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"MM/dd HH:mm";
        self_->_settings[COSettingsKeyLastPatchReport] =
            [NSString stringWithFormat:@"[%@ %@]\n%@",
             [fmt stringFromDate:[NSDate date]],
             success ? @"適用成功" : @"適用失敗", message ?: @""];
        COSaveSettings(self_->_settings, NULL);
        [self_ rescan];
        if (!success) {
            [self_ showAlertWithTitle:@"適用失敗" message:message];
            return;
        }
        // Auto-respring: previously the kill result was discarded
        // and "後で" left the old wallpaper on screen, looking
        // like the patch did nothing. Log PosterBoard kill first.
        if (!IsHUDEnabled()) SetHUDEnabled(YES);
        NSString *killDiag = [LWPoster killPosterBoard];
        self_->_settings[COSettingsKeyLastPatchReport] =
            [self_->_settings[COSettingsKeyLastPatchReport]
             stringByAppendingFormat:@"\nPosterBoard再起動: %@\nリスプリング実行", killDiag];
        COSaveSettings(self_->_settings, NULL);
        // No respring popup (user request): respring silently.
        // The delay lets the resident helper start first.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [LWPoster respringSpringBoard];
        });
    }];
}

- (void)confirmRestore
{
    NSString *backupPath = _settings[COSettingsKeyLastBackupPath];
    if (![backupPath isKindOfClass:[NSString class]] || backupPath.length == 0) {
        [self showAlertWithTitle:@"バックアップなし"
            message:@"まだバックアップがありません。"];
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"元に戻しますか？"
        message:[NSString stringWithFormat:@"%@\nから復元し、リスプリングします。",
                 backupPath.lastPathComponent]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル"
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"復元する"
        style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [LWPoster restoreBackupAtPath:backupPath
                           completion:^(BOOL success, NSString *message) {
            __strong typeof(weakSelf) self_ = weakSelf;
            if (self_ == nil) return;
            [self_ rescan];
            if (success) {
                if (!IsHUDEnabled()) SetHUDEnabled(YES);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [LWPoster killPosterBoardAndRespring];
                });
            } else {
                [self_ showAlertWithTitle:@"復元失敗" message:message];
            }
        }];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}


- (void)confirmReset
{
    if (_busy) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"壁紙データをリセットしますか？"
        message:@"設定アプリでLive Photo壁紙の一覧が読み込めない場合のリセットです。\n・ループ再生をOFFにします\n・既存のLive Photo壁紙データをアプリ内に退避してから削除します\n・PosterBoard再起動＋リスプリング（画面が一度暗転）します\n\n既存のLive Photo壁紙は消えます。リスプリング後、設定アプリでLive Photo壁紙を新しく作成してください（作成時はループOFFのまま）。退避データはアプリ内に残りますが、自動では戻りません。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"キャンセル"
        style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"リセットする"
        style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        [weakSelf performReset];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)performReset
{
    _busy = YES;
    // Loop daemon must not kill PhotosPosterProvider while
    // PosterBoard regenerates its data.
    _settings[COSettingsKeyLoopEnabled] = @NO;
    COSaveSettings(_settings, NOTIFY_RELOAD_HUD);
    SetHUDEnabled(NO);
    [_tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [LWPoster resetWallpaperDataWithCompletion:^(BOOL success, NSString *message) {
        __strong typeof(weakSelf) self_ = weakSelf;
        if (self_ == nil) return;
        self_->_busy = NO;
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"MM/dd HH:mm";
        self_->_settings[COSettingsKeyLastPatchReport] =
            [NSString stringWithFormat:@"[%@ %@]\n%@",
             [fmt stringFromDate:[NSDate date]],
             success ? @"壁紙データリセット" : @"壁紙データリセット失敗",
             message ?: @""];
        if (!success) {
            // Nothing was deleted (archive-first); do not respring.
            COSaveSettings(self_->_settings, NULL);
            [self_ rescan];
            [self_ showAlertWithTitle:@"リセット失敗" message:message];
            return;
        }
        // Start the resident only as the privileged respring
        // helper; loop stays OFF so it will not kill the provider.
        if (!IsHUDEnabled()) SetHUDEnabled(YES);
        NSString *killDiag = [LWPoster killPosterBoard];
        self_->_settings[COSettingsKeyLastPatchReport] =
            [self_->_settings[COSettingsKeyLastPatchReport]
             stringByAppendingFormat:@"PosterBoard再起動: %@\nリスプリング実行", killDiag];
        COSaveSettings(self_->_settings, NULL);
        [self_ rescan];
        // No respring popup (user request): respring silently.
        // The delay lets the resident helper start first.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [LWPoster respringSpringBoard];
        });
    }];
}

#pragma mark - Pickers

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    NSURL *url = urls.firstObject;
    if (url == nil) return;
    [self adoptVideoAtURL:url name:url.lastPathComponent];
}

- (void)picker:(PHPickerViewController *)picker
    didFinishPicking:(NSArray<PHPickerResult *> *)results
{
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *result = results.firstObject;
    if (result == nil) return;
    if (result.assetIdentifier == nil) {
        [self showAlertWithTitle:@"取り込み失敗"
            message:[NSString stringWithFormat:
                @"assetIdentifierが取得できませんでした。登録タイプ: %@\nファイルからの取り込みを試してください。",
                [result.itemProvider.registeredTypeIdentifiers componentsJoinedByString:@", "]]];
        return;
    }
    PHFetchResult<PHAsset *> *fetch =
        [PHAsset fetchAssetsWithLocalIdentifiers:@[result.assetIdentifier] options:nil];
    PHAsset *asset = fetch.firstObject;
    if (asset == nil) {
        [self showAlertWithTitle:@"取り込み失敗"
            message:[NSString stringWithFormat:
                @"PHAssetが見つかりませんでした（%@）。写真へのアクセス許可を確認してください。",
                result.assetIdentifier]];
        return;
    }
    NSString *name = nil;
    PHAssetResource *resource = [PHAssetResource assetResourcesForAsset:asset].firstObject;
    if (resource.originalFilename.length > 0) name = resource.originalFilename;

    PHVideoRequestOptions *options = [[PHVideoRequestOptions alloc] init];
    options.version = PHVideoRequestOptionsVersionCurrent;
    options.deliveryMode = PHVideoRequestOptionsDeliveryModeHighQualityFormat;
    options.networkAccessAllowed = YES; // allow iCloud download
    __weak typeof(self) weakSelf = self;
    [[PHImageManager defaultManager] requestAVAssetForVideo:asset
                                                    options:options
                                              resultHandler:^(AVAsset *avAsset, AVAudioMix *audioMix, NSDictionary *info) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self_ = weakSelf;
            if (self_ == nil) return;
            NSError *error = info[PHImageErrorKey];
            if (avAsset == nil) {
                [self_ showAlertWithTitle:@"取り込み失敗"
                    message:[NSString stringWithFormat:@"動画の取得に失敗しました: %@",
                             error.localizedDescription ?: @"不明なエラー（iCloud上の動画の場合はダウンロード完了後に再試行してください）"]];
                return;
            }
            if ([avAsset isKindOfClass:[AVURLAsset class]]) {
                [self_ adoptVideoAtURL:((AVURLAsset *)avAsset).URL
                                  name:name ?: ((AVURLAsset *)avAsset).URL.lastPathComponent];
            } else {
                [self_ exportVideoAsset:asset name:name];
            }
        });
    }];
}

/// Fallback when requestAVAssetForVideo does not yield a file URL
/// (e.g. edited/slow-motion assets): export via PHImageManager.
- (void)exportVideoAsset:(PHAsset *)asset name:(NSString *)name
{
    PHVideoRequestOptions *options = [[PHVideoRequestOptions alloc] init];
    options.version = PHVideoRequestOptionsVersionCurrent;
    options.deliveryMode = PHVideoRequestOptionsDeliveryModeHighQualityFormat;
    options.networkAccessAllowed = YES;
    __weak typeof(self) weakSelf = self;
    [[PHImageManager defaultManager]
        requestExportSessionForVideo:asset
                             options:options
                        exportPreset:AVAssetExportPresetHighestQuality
                       resultHandler:^(AVAssetExportSession *exportSession, NSDictionary *info) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self_ = weakSelf;
            if (self_ == nil) return;
            NSError *error = info[PHImageErrorKey];
            if (exportSession == nil) {
                [self_ showAlertWithTitle:@"取り込み失敗"
                    message:[NSString stringWithFormat:@"書き出しセッションの取得に失敗しました: %@",
                             error.localizedDescription ?: @"不明なエラー"]];
                return;
            }
            NSString *dest = [COSharedDirectoryPath()
                stringByAppendingPathComponent:@"imported-video.mov"];
            [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
            exportSession.outputURL = [NSURL fileURLWithPath:dest];
            exportSession.outputFileType = AVFileTypeQuickTimeMovie;
            [exportSession exportAsynchronouslyWithCompletionHandler:^{
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) self2 = weakSelf;
                    if (self2 == nil) return;
                    if (exportSession.status != AVAssetExportSessionStatusCompleted) {
                        [self2 showAlertWithTitle:@"取り込み失敗"
                            message:[NSString stringWithFormat:@"動画の書き出しに失敗しました: %@",
                                     exportSession.error.localizedDescription ?: @"不明なエラー"]];
                        return;
                    }
                    self2->_videoURL = [NSURL fileURLWithPath:dest];
                    self2->_videoName = name ?: @"imported-video.mov";
                    [self2->_tableView reloadData];
                });
            }];
        });
    }];
}


#pragma mark - Wallpaper list helpers

/// Section 1 layout: row 0 = scan diagnostics, row 1 = latest
/// configuration (most recently modified, likely the current
/// wallpaper), row 2 = expand/collapse toggle for older ones,
/// then the older configurations when expanded. Returns the
/// configuration index for a row, or -1 for non-config rows.
- (NSInteger)configurationIndexForRow:(NSInteger)row
{
    if (_configurations.count == 0 || row == 0) return -1;
    if (row == 1) return 0;
    if (_configurations.count == 1 || row == 2) return -1; // toggle
    NSInteger index = row - 2;
    return index < (NSInteger)_configurations.count ? index : -1;
}

- (UIImage *)thumbnailForConfiguration:(LWConfiguration *)config
{
    UIImage *cached = _thumbnailCache[config.stillImagePath];
    if (cached != nil) return cached;
    UIImage *image = nil;
    CGImageSourceRef src = CGImageSourceCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:config.stillImagePath], NULL);
    if (src != NULL) {
        NSDictionary *options = @{
            (NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (NSString *)kCGImageSourceThumbnailMaxPixelSize: @128,
        };
        CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(
            src, 0, (__bridge CFDictionaryRef)options);
        if (thumb != NULL) {
            image = [UIImage imageWithCGImage:thumb];
            CGImageRelease(thumb);
        }
        CFRelease(src);
    }
    if (image == nil) {
        image = [UIImage systemImageNamed:@"photo"];
    }
    _thumbnailCache[config.stillImagePath] = image;
    return image;
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 6;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch (section) {
        case 0: return 5; // 状態 + ループ + 詳細ステータス
        case 1: {
            // スキャン診断 + 最新 + (古い壁紙の折りたたみ)
            NSInteger rows = 1 + (_configurations.count > 0 ? 1 : 0);
            if (_configurations.count > 1) {
                rows += 1 + (_showOlderConfigs ?
                             (NSInteger)_configurations.count - 1 : 0);
            }
            return rows;
        }
        case 2: return 3; // 動画
        case 3: return 3; // 適用/復元/リセット
        case 4: return 1; // 前回適用レポート
        default: return 1; // バージョン
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return @[@"状態", @"Live Photo壁紙", @"動画", @"適用", @"診断", @"情報"][section];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == 0) {
        return @"「常駐」は、ロック画面で動画をループさせるために裏で動き続ける小さなプログラムです。ループ再生をONにすると自動で開始し、OFFにすると停止します。通常は手動で開始/停止する必要はありません。\nループ間隔は初期値5.3秒（5秒再生＋再起動0.3秒）。約3秒で元の壁紙が一瞬映る場合は再生開始位置のずれが考えられるため、0.1秒ずつ変えて継ぎ目が目立たない値を探してください。約5秒で暗くなる場合は自動ロック前の減光の可能性があります。バッテリー節約のため画面を起こし続ける対策は入れていません。";
    }
    if (section == 1) {
        return @"一番上が最新（更新日時が最も新しい）で、現在の壁紙の可能性が高いものです。古いものは過去の壁紙の残りです。サムネイルは静止画（適用後は動画の1フレーム目）です。チェックマークが選択中です。";
    }
    if (section == 3) {
        return @"制限: 動画は先頭5秒のみ・通常速度で再生されます。ループの継ぎ目でフレームが跳んだり一瞬元の壁紙が映ったりする場合があります（A方式の仕組み上の限界で、完全には消せない可能性があります）。適用後は時計・ウィジェットの編集ができなくなる場合があります。壁紙を新規作成するときはループをOFFにしてください。ホーム画面は静止画のみで、音声は出ません。\n設定アプリでLive Photo壁紙の一覧が読み込めない場合は「壁紙データをリセット」を実行してください（既存のLive Photo壁紙データを退避して削除し、設定アプリで作り直します）。適用は動画の差し替えと、フレームが取れた場合のみ静止画の差し替えを行い、付属ファイルには触れません。";
    }
    if (section == 4) {
        return @"前回適用・リセット時のレポートです。動画/静止画の置換サイズと内容hash、リセット時の退避先が残ります。問題が起きた場合は、この内容をそのまま教えてください。";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    BOOL isConfigRow = indexPath.section == 1 &&
        [self configurationIndexForRow:indexPath.row] >= 0;
    NSString *reuseID = isConfigRow ? @"configCell" : @"cell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (cell == nil) {
        cell = [[UITableViewCell alloc]
            initWithStyle:isConfigRow ? UITableViewCellStyleSubtitle
                                      : UITableViewCellStyleValue1
          reuseIdentifier:reuseID];
    }
    cell.imageView.image = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.textLabel.numberOfLines = 1;
    cell.detailTextLabel.text = nil;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.font = [UIFont systemFontOfSize:17];

    switch (indexPath.section) {
        case 0: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"常駐（ループ再生用）";
                cell.detailTextLabel.text = IsHUDEnabled() ? @"動作中" : @"停止中";
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            } else if (indexPath.row == 1) {
                cell.textLabel.text = IsHUDEnabled() ? @"常駐を停止（ループも止まります）" : @"常駐を開始（ループ再生に必要）";
                cell.textLabel.textColor = self.view.tintColor;
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"ループ再生";
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [_settings[COSettingsKeyLoopEnabled] boolValue];
                [sw addTarget:self action:@selector(loopSwitchChanged:)
             forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            } else if (indexPath.row == 3) {
                NSTimeInterval interval = COEffectiveLoopInterval(_settings);
                cell.textLabel.text =
                    [NSString stringWithFormat:@"ループ間隔 %.1f秒", interval];
                _intervalValueLabel = cell.textLabel;
                UISlider *slider = [[UISlider alloc]
                    initWithFrame:CGRectMake(0, 0, 150, 31)];
                slider.minimumValue = COLoopIntervalMin;
                slider.maximumValue = COLoopIntervalMax;
                slider.value = interval;
                [slider addTarget:self action:@selector(loopIntervalChanged:)
                 forControlEvents:UIControlEventValueChanged];
                [slider addTarget:self action:@selector(loopIntervalChangeEnded:)
                 forControlEvents:UIControlEventTouchUpInside |
                                  UIControlEventTouchUpOutside |
                                  UIControlEventTouchCancel];
                cell.accessoryView = slider;
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            } else {
                NSTimeInterval hb = [_settings[COSettingsKeyDaemonHeartbeatAt] doubleValue];
                NSTimeInterval lk = [_settings[COSettingsKeyLastKillAt] doubleValue];
                NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
                fmt.dateFormat = @"HH:mm:ss";
                NSString *hbText = hb > 0 ? [fmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:hb]] : @"なし";
                NSString *lkText = lk > 0 ? [fmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:lk]] : @"なし";
                BOOL fresh = hb > 0 && ([[NSDate date] timeIntervalSince1970] - hb) < 12.0;
                cell.textLabel.text = [NSString stringWithFormat:
                    @"常駐:%@ pid:%@ ループ:%@\n最終生存確認:%@ 最終再起動(kill):%@",
                    fresh ? @"動作中" : @"未確認",
                    _settings[COSettingsKeyDaemonPid] ?: @"-",
                    [_settings[COSettingsKeyLoopEnabled] boolValue] ? @"ON" : @"OFF",
                    hbText, lkText];
                cell.textLabel.numberOfLines = 0;
                cell.textLabel.font = [UIFont systemFontOfSize:12];
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            }
            break;
        }
        case 1: {
            if (indexPath.row == 0) {
                cell.textLabel.text = _diagnostics;
                cell.textLabel.numberOfLines = 0;
                cell.textLabel.font = [UIFont systemFontOfSize:12];
                cell.detailTextLabel.text = @"再スキャン";
                break;
            }
            NSInteger configIndex = [self configurationIndexForRow:indexPath.row];
            if (configIndex < 0) {
                // Expand/collapse toggle for older configurations.
                cell.textLabel.text = [NSString stringWithFormat:
                    _showOlderConfigs ? @"古い壁紙を隠す（%lu件）" : @"古い壁紙を表示（%lu件）",
                    (unsigned long)_configurations.count - 1];
                cell.textLabel.textColor = self.view.tintColor;
                cell.detailTextLabel.text = _showOlderConfigs ? @"⌃" : @"⌄";
                break;
            }
            LWConfiguration *config = _configurations[configIndex];
            NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
            fmt.dateFormat = @"yyyy/MM/dd HH:mm";
            NSString *shortID = [config.configurationID substringToIndex:
                MIN((NSUInteger)8, config.configurationID.length)];
            BOOL selected = configIndex == _selectedConfig;
            cell.textLabel.text = configIndex == 0 ?
                @"最新（現在の可能性）" :
                [NSString stringWithFormat:@"壁紙 %@", shortID];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ ・ ID %@%@%@",
                config.modificationDate ?
                    [fmt stringFromDate:config.modificationDate] : @"日時不明",
                shortID,
                config.hasSettlingVideo ? @"" : @" ・ 動画なし",
                selected ? @" ・ 選択中" : @""];
            cell.imageView.image = [self thumbnailForConfiguration:config];
            cell.imageView.contentMode = UIViewContentModeScaleAspectFill;
            cell.imageView.clipsToBounds = YES;
            cell.imageView.layer.cornerRadius = 6;
            if (selected) {
                cell.accessoryType = UITableViewCellAccessoryCheckmark;
            }
            break;
        }
        case 2: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"ファイルからMP4/MOVを取り込む";
                cell.textLabel.textColor = self.view.tintColor;
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"写真から動画を取り込む";
                cell.textLabel.textColor = self.view.tintColor;
            } else {
                cell.textLabel.text = _videoName ?: @"動画未選択";
                cell.detailTextLabel.text = _videoURL ? @"プレビュー" : nil;
                cell.selectionStyle = _videoURL ?
                    UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
            }
            break;
        }
        case 3: {
            if (indexPath.row == 0) {
                cell.textLabel.text = _busy ? @"適用中…" : @"選択中の壁紙に適用";
                cell.textLabel.textColor = [UIColor systemRedColor];
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"バックアップから元に戻す";
                cell.textLabel.textColor = self.view.tintColor;
            } else {
                cell.textLabel.text = _busy ? @"リセット中…" : @"壁紙データをリセット";
                cell.textLabel.textColor = [UIColor systemOrangeColor];
            }
            break;
        }
        case 4: {
            NSString *report = _settings[COSettingsKeyLastPatchReport];
            cell.textLabel.text = [report isKindOfClass:[NSString class]] &&
                report.length > 0 ? report : @"まだ適用レポートはありません";
            cell.textLabel.numberOfLines = 0;
            cell.textLabel.font = [UIFont systemFontOfSize:12];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        }
        default: {
            NSDictionary *info = [NSBundle mainBundle].infoDictionary;
            cell.textLabel.text = @"バージョン";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ (%@)",
                info[@"CFBundleShortVersionString"] ?: @"?",
                info[@"CFBundleVersion"] ?: @"?"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && indexPath.row == 1) {
        [self toggleDaemon];
    } else if (indexPath.section == 1 && indexPath.row == 0) {
        [self rescan];
    } else if (indexPath.section == 1) {
        NSInteger configIndex = [self configurationIndexForRow:indexPath.row];
        if (configIndex >= 0) {
            _selectedConfig = configIndex;
        } else {
            _showOlderConfigs = !_showOlderConfigs;
        }
        [_tableView reloadData];
    } else if (indexPath.section == 2 && indexPath.row == 0) {
        [self importFromFiles];
    } else if (indexPath.section == 2 && indexPath.row == 1) {
        [self importFromPhotos];
    } else if (indexPath.section == 2 && indexPath.row == 2) {
        [self previewVideo];
    } else if (indexPath.section == 3 && indexPath.row == 0) {
        [self confirmPatch];
    } else if (indexPath.section == 3 && indexPath.row == 1) {
        [self confirmRestore];
    } else if (indexPath.section == 3 && indexPath.row == 2) {
        [self confirmReset];
    }
}

@end
