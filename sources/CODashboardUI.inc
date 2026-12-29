// New settings-only UI. Existing display transport and renderer are untouched.
static UIColor *COStudioTint(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.56 green:0.86 blue:0.92 alpha:1]
            : [UIColor colorWithRed:0.12 green:0.38 blue:0.48 alpha:1];
    }];
}

static UIColor *COStudioSurface(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
        return t.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:0.10 green:0.14 blue:0.19 alpha:1]
            : [UIColor colorWithRed:0.88 green:0.93 blue:0.95 alpha:1];
    }];
}
