//
//  RootViewController.mm
//  LiveWallpaperLoop
//
//  Japanese settings UI (new code). Minimal A-method: replace a
//  Live Photo wallpaper's settling video with the first 5 seconds
//  of a user video at normal speed, and let the root daemon loop it
//  by restarting PhotosPosterProvider every 5.3 seconds.
//

#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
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

- (void)toggleDaemon
{
    SetHUDEnabled(!IsHUDEnabled());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self reloadMainButtonState];
    });
}

- (void)loopSwitchChanged:(UISwitch *)sender
{
    _settings[COSettingsKeyLoopEnabled] = @(sender.isOn);
    COSaveSettings(_settings, NOTIFY_RELOAD_HUD);
    if (sender.isOn && !IsHUDEnabled()) {
        SetHUDEnabled(YES);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self reloadMainButtonState];
    });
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
    PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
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
            COSaveSettings(self_->_settings, NULL);
        }
        [self_ rescan];
        if (!success) {
            [self_ showAlertWithTitle:@"適用失敗" message:message];
            return;
        }
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"適用しました"
            message:[message stringByAppendingString:
                @"\n\n反映のためリスプリングします。よろしいですか？"]
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"後で"
            style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"リスプリング"
            style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            if (!IsHUDEnabled()) SetHUDEnabled(YES);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [LWPoster killPosterBoardAndRespring];
            });
        }]];
        [self_ presentViewController:alert animated:YES completion:nil];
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
    NSItemProvider *provider = results.firstObject.itemProvider;
    if (provider == nil) return;
    NSString *typeID = UTTypeMovie.identifier;
    if (![provider hasItemConformingToTypeIdentifier:typeID]) {
        typeID = provider.registeredTypeIdentifiers.firstObject;
    }
    __weak typeof(self) weakSelf = self;
    [provider loadFileRepresentationForTypeIdentifier:typeID
        completionHandler:^(NSURL *url, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self_ = weakSelf;
            if (self_ == nil) return;
            if (url == nil) {
                [self_ showAlertWithTitle:@"取り込み失敗"
                    message:error.localizedDescription ?: @"不明なエラー"];
                return;
            }
            // The temporary file is deleted after this handler returns.
            [self_ adoptVideoAtURL:url name:url.lastPathComponent];
        });
    }];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return 5;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch (section) {
        case 0: return 3; // 状態
        case 1: return 1 + (NSInteger)_configurations.count; // 診断 + 壁紙一覧
        case 2: return 3; // 動画
        case 3: return 2; // 適用/復元
        default: return 1; // バージョン
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    return @[@"状態", @"Live Photo壁紙", @"動画", @"適用", @"情報"][section];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    if (section == 3) {
        return @"制限: 動画は先頭5秒のみ・通常速度で再生されます。ループの継ぎ目でフレームが跳んだり一瞬暗くなったりする場合があります。適用後は時計・ウィジェットの編集ができなくなる場合があります。壁紙を新規作成するときはループをOFFにしてください。ホーム画面は静止画のみで、音声は出ません。";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell"];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                      reuseIdentifier:@"cell"];
    }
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
                cell.textLabel.text = @"常駐デーモン";
                cell.detailTextLabel.text = IsHUDEnabled() ? @"動作中" : @"停止中";
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
            } else if (indexPath.row == 1) {
                cell.textLabel.text = IsHUDEnabled() ? @"常駐を停止" : @"常駐を開始";
                cell.textLabel.textColor = self.view.tintColor;
            } else {
                cell.textLabel.text = @"ループ再生（5.3秒間隔）";
                UISwitch *sw = [[UISwitch alloc] init];
                sw.on = [_settings[COSettingsKeyLoopEnabled] boolValue];
                [sw addTarget:self action:@selector(loopSwitchChanged:)
             forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = sw;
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
            } else {
                LWConfiguration *config = _configurations[indexPath.row - 1];
                NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
                fmt.dateFormat = @"MM/dd HH:mm";
                cell.textLabel.text = [NSString stringWithFormat:@"壁紙 %@",
                    [config.configurationID substringToIndex:
                        MIN((NSUInteger)8, config.configurationID.length)]];
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@%@",
                    config.modificationDate ? [fmt stringFromDate:config.modificationDate] : @"日時不明",
                    config.hasSettlingVideo ? @"" : @"（動画なし）"];
                if (indexPath.row - 1 == _selectedConfig) {
                    cell.accessoryType = UITableViewCellAccessoryCheckmark;
                }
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
            } else {
                cell.textLabel.text = @"バックアップから元に戻す";
                cell.textLabel.textColor = self.view.tintColor;
            }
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
        _selectedConfig = indexPath.row - 1;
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
    }
}

@end
