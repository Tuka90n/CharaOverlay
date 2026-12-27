// Public UI only: explicit selection and share. No system-wide services.
- (void)pickCharacterBackup
{
    if (_importBusy || self.presentedViewController) return;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeData] asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    _backupPicker = picker;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)importSelectedCharacterBackup:(NSURL *)url
{
    if (!url || ![self beginImageImport]) return;
    self.navigationItem.prompt = @"バックアップを確認しています…";
    dispatch_async([self imageWorkQueue], ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        __block NSData *bytes = nil;
        NSError *coordError = nil;
        [coordinator coordinateReadingItemAtURL:url options:0 error:&coordError
          byAccessor:^(NSURL *readURL) { bytes = COArchiveReadURL(readURL, COArchiveMaxFileBytes); }];
        if (scoped) [url stopAccessingSecurityScopedResource];
        NSDictionary *decoded = COArchiveDecode(bytes);
        NSDictionary *settings = decoded[@"settings"];
        NSString *why = decoded ? nil : @"対応するキャラバックアップではないか、25 MiBを超えています。";
        [self prepareImageData:decoded[@"artwork"] suggestedName:settings[@"name"]
            readError:why metadata:settings];
    });
}

- (void)exportSelectedCharacterBackup
{
    if (_importBusy || self.presentedViewController) return;
    NSDictionary *character = [[self selectedCharacterEntry] copy];
    NSString *path = COImagePathForCharacter(character);
    if (!path || ![self beginImageImport]) return;
    self.navigationItem.prompt = @"バックアップを準備しています…";
    dispatch_async([self imageWorkQueue], ^{
        NSData *image = COArchiveReadURL([NSURL fileURLWithPath:path], COArchiveMaxImageBytes);
        NSData *archive = COArchiveEncode(character, image, NULL);
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *base = [fm.temporaryDirectory URLByAppendingPathComponent:@"CharacterBackupShare" isDirectory:YES];
        // A previous interrupted share may leave its own staging directory.
        // This fixed, dedicated share-only parent contains no saved artwork.
        if (base) [fm removeItemAtURL:base error:NULL];
        NSURL *folder = [base URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSURL *output = [folder URLByAppendingPathComponent:@"Character.charabackup"];
        BOOL ok = archive && folder && [fm createDirectoryAtURL:folder
            withIntermediateDirectories:YES attributes:nil error:NULL] &&
            [archive writeToURL:output options:NSDataWritingAtomic error:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self endImageImport];
            if (!ok || !self.view.window || self.presentedViewController) {
                if (folder) [fm removeItemAtURL:folder error:NULL];
                if (self.view.window) [self showAlertWithTitle:@"書き出せませんでした"
                    message:ok ? @"開いている画面を閉じて、もう一度お試しください。" : @"画像が24 MiB以下で保存先に空きがあることをご確認ください。"];
                return;
            }
            UIActivityViewController *share = [[UIActivityViewController alloc]
                initWithActivityItems:@[output] applicationActivities:nil];
            share.popoverPresentationController.sourceView = self.view;
            share.popoverPresentationController.sourceRect =
                CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
            share.completionWithItemsHandler = ^(UIActivityType activityType, BOOL completed,
                NSArray *items, NSError *error) {
                // The user-selected copy (e.g. Files app) is not touched.
                [fm removeItemAtURL:folder error:NULL];
                if (error && self.view.window) [self showAlertWithTitle:@"共有できませんでした" message:error.localizedDescription];
            };
            [self presentViewController:share animated:YES completion:nil];
        });
    });
}
