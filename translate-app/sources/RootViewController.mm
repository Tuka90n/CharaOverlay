//
//  RootViewController.mm
//  ScreenTranslate
//
//  Japanese settings UI (new code). Talks to the HUD process through
//  the shared settings plist + Darwin notifications (COStore), and
//  starts/stops it via TrollSpeed's HUDHelper (SetHUDEnabled).
//

#import <notify.h>

#import "COStore.h"
#import "HUDHelper.h"
#import "MainApplication.h"
#import "RootViewController.h"

static BOOL COShouldToggleHUDAfterLaunch = NO;

typedef NS_ENUM(NSInteger, COSection) {
    COSectionStatus = 0,
    COSectionTranslate,
    COSectionDanger,
    COSectionAbout,
    COSectionCount,
};

@interface RootViewController () <UITableViewDataSource, UITableViewDelegate>
@end

@implementation RootViewController {
    UITableView *_tableView;
    NSMutableDictionary *_settings;
    BOOL _hudRunning;
    BOOL _hudStatusKnown;
    UISwitch *_translateSwitch;
    UISlider *_buttonSizeSlider;
    UILabel *_buttonSizeValueLabel;
}

+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag
{
    COShouldToggleHUDAfterLaunch = flag;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = @"画面翻訳";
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
}

#pragma mark - Actions

- (void)translateSwitchChanged:(UISwitch *)sender
{
    _settings[COSettingsKeyTranslateEnabled] = @(sender.isOn);
    [self saveSettingsAndNotifyHUD];
    if (sender.isOn && !IsHUDEnabled()) {
        SetHUDEnabled(YES);
        [self reloadMainButtonState];
    }
}

- (NSArray<NSString *> *)sourceLanguageCodes
{
    return @[@"en", @"ja", @"zh", @"ko"];
}

- (NSString *)sourceLanguageName:(NSString *)code
{
    if ([code isEqualToString:@"ja"]) return @"日本語";
    if ([code isEqualToString:@"zh"]) return @"中国語";
    if ([code isEqualToString:@"ko"]) return @"韓国語";
    return @"英語";
}

- (void)cycleSourceLanguage
{
    NSArray<NSString *> *codes = [self sourceLanguageCodes];
    NSString *current = _settings[COSettingsKeyTranslateSourceLang] ?: @"en";
    NSUInteger index = [codes indexOfObject:current];
    NSString *next = codes[(index == NSNotFound ? 0 : index + 1) % codes.count];
    _settings[COSettingsKeyTranslateSourceLang] = next;
    [self saveSettingsAndNotifyHUD];
    [_tableView reloadSections:[NSIndexSet indexSetWithIndex:COSectionTranslate]
              withRowAnimation:UITableViewRowAnimationNone];
}

- (void)buttonSizeSliderChanged:(UISlider *)sender
{
    _settings[COSettingsKeyTranslateButtonSize] = @(sender.value);
    _buttonSizeValueLabel.text = [NSString stringWithFormat:@"%.0f pt", sender.value];
    [self saveSettingsAndNotifyHUD];
}

- (void)resetButtonPosition
{
    _settings[COSettingsKeyTranslateButtonXRatio] = @0.88;
    _settings[COSettingsKeyTranslateButtonYRatio] = @0.82;
    [self saveSettingsAndNotifyHUD];
}

- (void)safeStop
{
    SetHUDEnabled(NO);
    [self reloadMainButtonState];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return COSectionCount;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
    switch (section) {
        case COSectionStatus: return @"状態";
        case COSectionTranslate: return @"画面翻訳";
        case COSectionDanger: return @"安全停止";
        case COSectionAbout: return @"このアプリについて";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section
{
    switch (section) {
        case COSectionTranslate:
            return @"「訳」ボタンをタップすると画面をキャプチャして文字を読み取り、"
                   @"日本語訳を原文の位置に重ねて表示します。もう一度タップで消えます。"
                   @"ボタンはドラッグで移動、ピンチで大きさ変更もできます。"
                   @"翻訳には無料API（MyMemory）へ読み取ったテキストを送信します。"
                   @"ゲームでの使用はBANの恐れがあるため避けてください。";
        case COSectionDanger:
            return @"表示がおかしくなったときは、ここで常駐表示を止められます。";
        case COSectionAbout:
            return @"TrollSpeed（Lessica氏、MITライセンス）を土台に開発。"
                   @"翻訳時のみMyMemoryへテキストを送信します。";
        default:
            return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    switch (section) {
        case COSectionStatus: return 2;
        case COSectionTranslate: return 4;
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
    cell.detailTextLabel.text = nil;

    switch (indexPath.section) {
        case COSectionStatus: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"常駐表示";
                cell.detailTextLabel.text = !_hudStatusKnown ? @"確認中…"
                    : (_hudRunning ? @"動作中" : @"停止中");
            } else {
                cell.textLabel.text = _hudRunning ? @"常駐表示を停止" : @"常駐表示を開始";
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            }
            break;
        }
        case COSectionTranslate: {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"翻訳ボタンを表示";
                if (_translateSwitch == nil) {
                    _translateSwitch = [[UISwitch alloc] init];
                    [_translateSwitch addTarget:self
                                         action:@selector(translateSwitchChanged:)
                               forControlEvents:UIControlEventValueChanged];
                }
                _translateSwitch.on = [_settings[COSettingsKeyTranslateEnabled] boolValue];
                cell.accessoryView = _translateSwitch;
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"翻訳元言語";
                cell.detailTextLabel.text =
                    [self sourceLanguageName:_settings[COSettingsKeyTranslateSourceLang] ?: @"en"];
                cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"ボタンサイズ";
                if (_buttonSizeSlider == nil) {
                    _buttonSizeSlider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 150, 31)];
                    _buttonSizeSlider.minimumValue = 36;
                    _buttonSizeSlider.maximumValue = 96;
                    [_buttonSizeSlider addTarget:self
                                          action:@selector(buttonSizeSliderChanged:)
                                forControlEvents:UIControlEventValueChanged];
                    _buttonSizeValueLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 52, 31)];
                    _buttonSizeValueLabel.textAlignment = NSTextAlignmentRight;
                    _buttonSizeValueLabel.font = [UIFont systemFontOfSize:14];
                    _buttonSizeValueLabel.textColor = [UIColor secondaryLabelColor];
                }
                CGFloat size = [_settings[COSettingsKeyTranslateButtonSize] doubleValue];
                _buttonSizeSlider.value = MAX(36, MIN(96, size > 0 ? size : 56));
                _buttonSizeValueLabel.text =
                    [NSString stringWithFormat:@"%.0f pt", _buttonSizeSlider.value];
                UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 210, 31)];
                [container addSubview:_buttonSizeValueLabel];
                _buttonSizeSlider.frame = CGRectMake(56, 0, 150, 31);
                [container addSubview:_buttonSizeSlider];
                cell.accessoryView = container;
            } else {
                cell.textLabel.text = @"ボタン位置をリセット";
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
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ (%@)",
                [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?",
                [NSBundle mainBundle].infoDictionary[@"CFBundleVersion"] ?: @"?"];
            break;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == COSectionStatus && indexPath.row == 1) {
        [self toggleHUD];
    } else if (indexPath.section == COSectionTranslate && indexPath.row == 1) {
        [self cycleSourceLanguage];
    } else if (indexPath.section == COSectionTranslate && indexPath.row == 3) {
        [self resetButtonPosition];
    } else if (indexPath.section == COSectionDanger) {
        [self safeStop];
    }
}

@end
