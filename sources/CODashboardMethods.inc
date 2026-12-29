- (UILabel *)studioLabel:(NSString *)text style:(UIFontTextStyle)style color:(UIColor *)color {
    UILabel *label = [UILabel new]; label.text = text;
    label.font = [UIFont preferredFontForTextStyle:style]; label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color; label.numberOfLines = 0; return label;
}
- (UIButton *)studioButton:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    UIButtonConfiguration *config = [UIButtonConfiguration tintedButtonConfiguration];
    config.title = title; config.image = [UIImage systemImageNamed:symbol]; config.imagePadding = 6;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.baseForegroundColor = COStudioTint();
    config.contentInsets = NSDirectionalEdgeInsetsMake(9, 12, 9, 12);
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    return button;
}
- (void)installStudioLayout {
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.tintColor = COStudioTint();
    UIStackView *top = [UIStackView new]; top.axis = UILayoutConstraintAxisVertical;
    top.spacing = 8; top.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *headline = [UIStackView new]; headline.alignment = UIStackViewAlignmentCenter;
    headline.spacing = 8;
    UIStackView *titles = [UIStackView new]; titles.axis = UILayoutConstraintAxisVertical;
    titles.spacing = 3;
    UILabel *title = [self studioLabel:@"Chara Studio" style:UIFontTextStyleTitle1 color:UIColor.labelColor];
    title.font = [UIFont systemFontOfSize:27 weight:UIFontWeightBold];
    UILabel *sub = [self studioLabel:@"キャラ常駐2  •  キャラと過ごす毎日" style:UIFontTextStyleCaption1 color:UIColor.secondaryLabelColor];
    [titles addArrangedSubview:title]; [titles addArrangedSubview:sub];
    _quickVisibility = [self studioButton:@"一時非表示" symbol:@"eye.slash" action:@selector(studioToggleVisibility)];
    [titles setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [_quickVisibility setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [headline addArrangedSubview:titles]; [headline addArrangedSubview:_quickVisibility];
    [top addArrangedSubview:headline];
    _studioTabs = [[UISegmentedControl alloc] initWithItems:@[@"ホーム",@"ライブラリ",@"設定"]];
    _studioTabs.selectedSegmentIndex = 0;
    _studioTabs.selectedSegmentTintColor = COStudioTint();
    [_studioTabs setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.systemBackgroundColor} forState:UIControlStateSelected];
    [_studioTabs addTarget:self action:@selector(studioTabChanged:) forControlEvents:UIControlEventValueChanged];
    [_studioTabs.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    [top addArrangedSubview:_studioTabs];
    UIStackView *findRow = [UIStackView new]; findRow.alignment = UIStackViewAlignmentCenter; findRow.spacing = 6;
    _studioSearch = [UISearchBar new]; _studioSearch.searchBarStyle = UISearchBarStyleMinimal;
    _studioSearch.placeholder = @"キャラ名・画像形式を検索"; _studioSearch.delegate = self;
    _studioSearch.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _studioSearch.searchTextField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _studioSortButton = [self studioButton:@"並び順" symbol:@"arrow.up.arrow.down" action:@selector(studioSort:)];
    [findRow addArrangedSubview:_studioSearch]; [findRow addArrangedSubview:_studioSortButton]; _studioSearchRow = findRow;
    [top addArrangedSubview:findRow]; findRow.hidden = YES;
    [self.view addSubview:top];
    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO; _tableView.dataSource = self; _tableView.delegate = self;
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _tableView.rowHeight = UITableViewAutomaticDimension; _tableView.estimatedRowHeight = 54;
    _tableView.sectionHeaderTopPadding = 8; _tableView.cellLayoutMarginsFollowReadableWidth = YES;
    _studioBody = [UIStackView new]; _studioBody.axis = UILayoutConstraintAxisHorizontal;
    _studioBody.spacing = 12; _studioBody.translatesAutoresizingMaskIntoConstraints = NO;
    _studioSide = [UIView new]; _studioSide.hidden = YES;
    [_studioBody addArrangedSubview:_studioSide]; [_studioBody addArrangedSubview:_tableView];
    NSLayoutConstraint *sideWidth = [_studioSide.widthAnchor constraintEqualToAnchor:_studioBody.widthAnchor multiplier:.38];
    sideWidth.priority = UILayoutPriorityDefaultHigh; sideWidth.active = YES;
    [self.view addSubview:_studioBody];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    UILayoutGuide *readable = self.view.readableContentGuide;
    [NSLayoutConstraint activateConstraints:@[
        [top.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [top.leadingAnchor constraintEqualToAnchor:readable.leadingAnchor],
        [top.trailingAnchor constraintEqualToAnchor:readable.trailingAnchor],
        [_studioBody.topAnchor constraintEqualToAnchor:top.bottomAnchor constant:8],
        [_studioBody.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_studioBody.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_studioBody.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor]
    ]];
    _studioSortMode = MAX(0, MIN(2, [[NSUserDefaults standardUserDefaults] integerForKey:@"COStudio.sort"]));
    [self refreshStudioUI];
}
- (NSArray *)studioCharacters {
    NSArray *all = _settings[COSettingsKeyCharacters] ?: @[];
    NSString *query = [_studioSearch.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if (_studioCachedRows && _studioCachedSettings == _settings && _studioCachedSort == _studioSortMode && [_studioCachedQuery isEqualToString:query]) return _studioCachedRows;
    if (query.length) {
        NSMutableArray *matching = [NSMutableArray array];
        for (NSDictionary *c in all) {
            NSString *name = [c[@"name"] isKindOfClass:NSString.class] ? c[@"name"] : @"";
            NSString *hay = [NSString stringWithFormat:@"%@ %@",name,COCharacterKind(c)];
            if ([hay rangeOfString:query options:NSCaseInsensitiveSearch|NSWidthInsensitiveSearch|NSDiacriticInsensitiveSearch].location != NSNotFound)
                [matching addObject:c];
        }
        all = matching;
    }
    if (_studioSortMode == 1) {
        all = [all sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSString *an = [a[@"name"] isKindOfClass:NSString.class] ? a[@"name"] : @"";
            NSString *bn = [b[@"name"] isKindOfClass:NSString.class] ? b[@"name"] : @"";
            return [an localizedStandardCompare:bn];
        }];
    }
    if (_studioSortMode == 2) all = [[all reverseObjectEnumerator] allObjects];
    _studioCachedSettings = _settings; _studioCachedSort = _studioSortMode; _studioCachedQuery = [query copy];
    _studioCachedRows = [all copy];
    return _studioCachedRows;
}
- (void)studioSort:(UIButton *)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"並び順" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *choices = @[@"登録順",@"名前順",@"新規登録を先頭に"];
    for (NSInteger i=0;i<3;i++) {
        NSString *name = _studioSortMode == i ? [@"✓  " stringByAppendingString:choices[i]] : choices[i];
        [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            self->_studioSortMode = i; [NSUserDefaults.standardUserDefaults setInteger:i forKey:@"COStudio.sort"];
            [self->_tableView reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = sender; sheet.popoverPresentationController.sourceRect = sender.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}
- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText { [_tableView reloadData]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; }
- (BOOL)studioShowsSection:(NSInteger)section {
    NSInteger tab = _studioTabs.selectedSegmentIndex;
    if (tab == 0) return section == COSectionStatus || section == COSectionTools || section == COSectionDanger;
    if (tab == 1) return section == COSectionCharacters || section == COSectionSelected;
    return section == COSectionDisplay || section == COSectionSelected || section == COSectionDanger || section == COSectionAbout;
}
- (void)studioTabChanged:(UISegmentedControl *)sender {
    [self flushSliderChanges];
    [self.view endEditing:YES];
    _studioSearchRow.hidden = sender.selectedSegmentIndex != 1;
    [self refreshStudioUI]; [_tableView reloadData];
    [_tableView setContentOffset:CGPointMake(0,-_tableView.adjustedContentInset.top) animated:NO];
}
- (void)studioToggleVisibility {
    [self flushSliderChanges];
    NSMutableDictionary *latest = COLoadSettings();
    latest[COSettingsKeyVisible] = @(![latest[COSettingsKeyVisible] boolValue]);
    if (!COSaveSettings(latest, NOTIFY_RELOAD_HUD)) {
        [self showAlertWithTitle:@"保存できませんでした" message:@"元の表示設定を維持しました。"]; return;
    }
    _settings = latest; [self refreshStudioUI]; [_tableView reloadData];
}
- (void)refreshStudioUI {
    if (!_studioTabs) return;
    BOOL visible = [_settings[COSettingsKeyVisible] boolValue];
    UIButtonConfiguration *button = _quickVisibility.configuration;
    button.title = visible ? @"一時非表示" : @"再表示";
    button.image = [UIImage systemImageNamed:visible ? @"eye.slash" : @"eye"];
    _quickVisibility.configuration = button;
    if (_studioTabs.selectedSegmentIndex != 0 && !_studioWide) { _tableView.tableHeaderView = nil; return; }
    NSDictionary *selected = [self selectedCharacterEntry];
    NSString *path = selected ? COImagePathForCharacter(selected) : nil;
    NSString *title = selected[@"name"] ?: @"キャラクターを迎えよう";
    NSUInteger visibleCount = 0;
    for (NSDictionary *c in _settings[COSettingsKeyCharacters]) if ([c[@"visible"] boolValue]) visibleCount++;
    if (!_studioHero) {
        _studioHero = [UIView new];
        UIView *card = [UIView new]; card.translatesAutoresizingMaskIntoConstraints = NO;
        card.backgroundColor = COStudioSurface(); card.layer.cornerRadius = 24; card.clipsToBounds = YES;
        [_studioHero addSubview:card];
        _studioHeroImage = [UIImageView new]; _studioHeroImage.contentMode = UIViewContentModeScaleAspectFit;
        _studioHeroImage.isAccessibilityElement = NO;
        _studioHeroImage.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:_studioHeroImage];
        UIStackView *texts = [UIStackView new]; texts.axis = UILayoutConstraintAxisVertical; texts.spacing = 9;
        texts.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *eyebrow = [self studioLabel:@"MY CHARACTER  /  01" style:UIFontTextStyleCaption1 color:COStudioTint()];
        _studioHeroTitle = [self studioLabel:@"" style:UIFontTextStyleTitle2 color:UIColor.labelColor];
        _studioHeroStatus = [self studioLabel:@"" style:UIFontTextStyleSubheadline color:UIColor.secondaryLabelColor];
        _studioHeroTitle.lineBreakMode = NSLineBreakByTruncatingTail; _studioHeroTitle.numberOfLines = 3;
        UIButton *open = [self studioButton:@"キャラ一覧" symbol:@"square.grid.2x2" action:@selector(studioOpenLibrary)];
        [texts addArrangedSubview:eyebrow]; [texts addArrangedSubview:_studioHeroTitle];
        [texts addArrangedSubview:_studioHeroStatus]; [texts addArrangedSubview:open];
        [card addSubview:texts];
        [NSLayoutConstraint activateConstraints:@[
            [card.topAnchor constraintEqualToAnchor:_studioHero.topAnchor constant:8],
            [card.bottomAnchor constraintEqualToAnchor:_studioHero.bottomAnchor constant:-8],
            [card.leadingAnchor constraintEqualToAnchor:_studioHero.leadingAnchor constant:16],
            [card.trailingAnchor constraintEqualToAnchor:_studioHero.trailingAnchor constant:-16],
            [_studioHeroImage.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-9],
            [_studioHeroImage.widthAnchor constraintEqualToAnchor:card.widthAnchor multiplier:0.40],
            [_studioHeroImage.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
            [_studioHeroImage.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
            [texts.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:17],
            [texts.trailingAnchor constraintEqualToAnchor:_studioHeroImage.leadingAnchor constant:-6],
            [texts.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [texts.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:8],
            [texts.bottomAnchor constraintLessThanOrEqualToAnchor:card.bottomAnchor constant:-8]
        ]];
    }
    _studioHeroTitle.text = title;
    _studioHeroStatus.text = [NSString stringWithFormat:@"%@  /  %lu体設定済み\n%@",!_hudStatusKnown?@"状態確認中":(_hudRunning?@"常駐中":@"停止中"),(unsigned long)visibleCount, visible?@"表示オン":@"一時非表示中"];
    if (![(path ?: @"") isEqualToString:(_studioHeroPath ?: @"")] || !_studioHeroImage.image) {
        _studioHeroPath = [path copy];
        _studioHeroImage.image = [UIImage systemImageNamed:@"person.crop.rectangle.fill"];
        _studioHeroImage.tintColor = COStudioTint();
        if (path.length) {
            __weak typeof(self) weak = self;
            dispatch_async([self imageWorkQueue], ^{
                UIImage *image = COLoadImageAtPath(path, 384);
                dispatch_async(dispatch_get_main_queue(), ^{
                    RootViewController *strong = weak;
                    if (strong && [strong->_studioHeroPath isEqualToString:path] && image) strong->_studioHeroImage.image = image;
                });
            });
        }
    }
    if (_studioWide) {
        if (_tableView.tableHeaderView == _studioHero) _tableView.tableHeaderView = nil;
        if (_studioHero.superview != _studioSide) {
            [_studioHero removeFromSuperview]; [_studioSide addSubview:_studioHero];
            _studioHero.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleBottomMargin;
        }
        _studioHero.frame = CGRectMake(0,8,MAX(1,_studioSide.bounds.size.width),300);
    } else {
        if (_studioHero.superview == _studioSide) [_studioHero removeFromSuperview];
        CGFloat w = MAX(1, _tableView.bounds.size.width ?: self.view.bounds.size.width);
        CGFloat h = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory) ? 300 : 216;
        _studioHero.frame = CGRectMake(0,0,w,h);
        if (_tableView.tableHeaderView != _studioHero) _tableView.tableHeaderView = _studioHero;
    }
}
- (void)studioOpenLibrary {
    _studioTabs.selectedSegmentIndex = 1; [self studioTabChanged:_studioTabs];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    BOOL wide = self.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad && self.view.safeAreaLayoutGuide.layoutFrame.size.width >= 700;
    if (wide != _studioWide) {
        _studioWide = wide; _studioSide.hidden = !wide;
        if (!wide && _studioHero.superview == _studioSide) [_studioHero removeFromSuperview];
        [self refreshStudioUI];
    }
    if (wide && _studioHero.superview == _studioSide) {
        CGRect frame = CGRectMake(0,8,_studioSide.bounds.size.width,300);
        if (!CGRectEqualToRect(_studioHero.frame,frame)) _studioHero.frame=frame;
    }
    if (_tableView.tableHeaderView == _studioHero && _studioHero && fabs(_studioHero.frame.size.width - _tableView.bounds.size.width)>1) {
        CGRect f = _studioHero.frame; f.size.width = _tableView.bounds.size.width; _studioHero.frame = f;
        _tableView.tableHeaderView = _studioHero;
    }
}
- (void)openMotionStudio {
    if (_importBusy || self.presentedViewController) return;
    [self flushSliderChanges]; _settings = COLoadSettings();
    __weak typeof(self) weak = self;
    COMotionEditor *editor = [[COMotionEditor alloc] initWithCharacters:_settings[COSettingsKeyCharacters] completion:^(NSData *gif, NSString *name) {
        RootViewController *strong = weak;
        if (!strong || !gif.length || ![strong beginImageImport]) return;
        [strong prepareImageData:gif suggestedName:name ?: @"新しいモーション" readError:nil];
    }];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:editor];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)openSceneStudio {
    if (_importBusy || self.presentedViewController) return;
    [self flushSliderChanges]; _settings = COLoadSettings();
    __weak typeof(self) weak = self;
    COSceneEditor *editor = [[COSceneEditor alloc] initWithSettings:_settings completion:^(NSDictionary *scene) {
        RootViewController *strong = weak; if (strong) [strong studioApplyScene:scene];
    }];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:editor];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)studioApplyScene:(NSDictionary *)scene {
    if (![scene isKindOfClass:NSDictionary.class] || ![scene[@"characters"] isKindOfClass:NSDictionary.class]) return;
    [self flushSliderChanges]; NSMutableDictionary *latest = COLoadSettings();
    // Restrict the scene to current character IDs and ordinary display parameters.
    NSDictionary *fields = scene[@"characters"];
    NSDictionary *bounds = @{@"centerXRatio":@[@0,@1],@"centerYRatio":@[@0,@1],@"sizePoints":@[@60,@400],
        @"opacity":@[@0.1,@1],@"gifSpeed":@[@0.25,@3],@"gifLoopWait":@[@0,@10]};
    for (NSMutableDictionary *c in latest[COSettingsKeyCharacters]) {
        NSString *uuid = c[@"id"]; if (![uuid isKindOfClass:NSString.class]) continue;
        id patch = fields[uuid]; if (![patch isKindOfClass:NSDictionary.class]) continue;
        for (NSString *key in bounds) {
            id value = patch[key]; if (![value isKindOfClass:NSNumber.class] || !isfinite([value doubleValue])) continue;
            NSArray *range = bounds[key]; c[key] = @(MAX([range[0] doubleValue],MIN([range[1] doubleValue],[value doubleValue])));
        }
        for (NSString *key in @[@"visible",@"gifLoopWaitFirstFrame"])
            if ([patch[key] isKindOfClass:NSNumber.class]) c[key] = @([patch[key] boolValue]);
        if ([patch[@"gifFPS"] isKindOfClass:NSNumber.class] && [@[@0,@15,@20,@30] containsObject:patch[@"gifFPS"]])
            c[@"gifFPS"] = patch[@"gifFPS"];
    }
    if ([scene[@"visible"] isKindOfClass:NSNumber.class]) latest[COSettingsKeyVisible] = @([scene[@"visible"] boolValue]);
    BOOL saved = COSaveSettings(latest, NOTIFY_RELOAD_HUD);
    if (saved) { _settings = latest; [self refreshStudioUI]; [_tableView reloadData]; }
    UIViewController *presenter = self.presentedViewController ?: self;
    if ([presenter isKindOfClass:UINavigationController.class]) presenter = [(UINavigationController *)presenter topViewController];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:saved?@"シーンを反映しました":@"保存できませんでした" message:saved?@"キャラの配置と表示設定を更新しました。":@"元の設定を維持しました。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    if (presenter.view.window && !presenter.presentedViewController) [presenter presentViewController:a animated:YES completion:nil];
}
