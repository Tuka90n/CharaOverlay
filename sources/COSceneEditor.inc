// CharaOverlay — local scenes. App-side only. No file names/images are stored in a preset.
// The host merges the callback into freshly read characters by ID; missing IDs are ignored.
#pragma once
#import <UIKit/UIKit.h>
#import <math.h>

static NSString * const COStudioScenePrefs = @"noa.sceneStudio.presets.v1";
static const NSUInteger COStudioSceneMaxPresets = 32;
static const NSUInteger COStudioSceneMaxIDs = 512;
static const NSUInteger COStudioScenePreviewLimit = 16;

static double COStudioSceneClamp(double v,double def,double lo,double hi) {
    if (!isfinite(v)) v=def;
    return fmax(lo,fmin(hi,v));
}
// These functions are used verbatim by the preview and may be tested without UIKit.
typedef struct { double x, y, w, h; } COStudioRect;
static COStudioRect COStudioFit(double width, double height, double sw, double sh) {
    if (!(width>20 && height>10 && sw>0 && sh>0) || !isfinite(width+height+sw+sh)) return (COStudioRect){0,0,0,0};
    double factor=fmin((width-20)/sw,(height-10)/sh);
    double w=sw*factor,h=sh*factor;
    return (COStudioRect){(width-w)*.5,(height-h)*.5,w,h};
}
static COStudioRect COStudioPlaced(COStudioRect s,double sw,double cx,double cy,double pointWidth,double aspect) {
    double w=pointWidth*s.w/fmax(1,sw); double h=w*(aspect>0?aspect:1);
    return (COStudioRect){s.x+cx*s.w-w/2,s.y+cy*s.h-h/2,w,h};
}
static double COStudioSceneRead(NSDictionary *d, NSString *k, double def, double lo,double hi) {
    id n=d[k];
    return COStudioSceneClamp([n isKindOfClass:NSNumber.class]?[n doubleValue]:def,def,lo,hi);
}
static BOOL COStudioSceneID(id key) {
    return [key isKindOfClass:NSString.class] && [(NSString *)key length]>0 && [(NSString *)key length]<=128;
}
static NSDictionary *COStudioSceneFields(NSDictionary *d) {
    if (![d isKindOfClass:NSDictionary.class]) d=@{};
    double fps=COStudioSceneRead(d,@"gifFPS",20,-1,31);
    return @{@"centerXRatio":@(COStudioSceneRead(d,@"centerXRatio",.5,0,1)),
             @"centerYRatio":@(COStudioSceneRead(d,@"centerYRatio",.65,0,1)),
             @"sizePoints":@(COStudioSceneRead(d,@"sizePoints",180,60,400)),
             @"opacity":@(COStudioSceneRead(d,@"opacity",1,.1,1)),
             @"gifFPS":@((fps==0||fps==15||fps==30)?(NSInteger)fps:20),
             @"gifSpeed":@(COStudioSceneRead(d,@"gifSpeed",1,.25,3)),
             @"gifLoopWait":@(COStudioSceneRead(d,@"gifLoopWait",0,0,10)),
             @"gifLoopWaitFirstFrame":@(COStudioSceneRead(d,@"gifLoopWaitFirstFrame",0,0,1)!=0),
             @"visible":@(COStudioSceneRead(d,@"visible",1,0,1)!=0)};
}
static NSDictionary *COStudioSceneValidate(id obj) {
    if (![obj isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *raw=obj;
    id rows=raw[@"characters"];
    if (![rows isKindOfClass:NSDictionary.class] || [rows count]>COStudioSceneMaxIDs ||
        ![raw[@"visible"] isKindOfClass:NSNumber.class]) return nil;
    NSMutableDictionary *fields=[NSMutableDictionary dictionary];
    for (id uid in rows) {
        if (!COStudioSceneID(uid) || ![rows[uid] isKindOfClass:NSDictionary.class]) return nil;
        fields[uid]=COStudioSceneFields(rows[uid]);
    }
    return @{@"visible":@([raw[@"visible"] boolValue]),@"characters":[fields copy]};
}
static NSString *COStudioSceneName(id raw) {
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSString *s=[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!s.length) return nil;
    if (s.length>60) s=[s substringWithRange:[s rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,60)]];
    return s;
}

@interface COSceneStage : UIView
@property(nonatomic) CGSize screenPoints;
@property(nonatomic,copy) NSArray<NSString *> *order;
@property(nonatomic,copy) NSDictionary *fields;
@property(nonatomic,copy) NSDictionary *images;
@property(nonatomic,copy) NSString *chosen;
@property(nonatomic) BOOL master;
@property(nonatomic,copy) void (^choose)(NSString *);
@property(nonatomic,copy) void (^move)(NSString *,CGFloat,CGFloat);
@end

@implementation COSceneStage {
    NSString *_dragging;
    CGPoint _origin;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.opaque=NO; self.backgroundColor=UIColor.clearColor;
        self.contentMode=UIViewContentModeRedraw;
        self.accessibilityLabel=@"配置プレビュー。下のスライダーでも上下左右を調整できます。";
        self.isAccessibilityElement=YES;
        self.accessibilityTraits=UIAccessibilityTraitImage;
        UIPanGestureRecognizer *p=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
        p.maximumNumberOfTouches=1;
        UITapGestureRecognizer *t=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)];
        [t requireGestureRecognizerToFail:p]; [self addGestureRecognizer:p]; [self addGestureRecognizer:t];
        _screenPoints=CGSizeMake(390,844);
    } return self;
}
- (CGRect)stage {
    COStudioRect s=COStudioFit(self.bounds.size.width,self.bounds.size.height,_screenPoints.width,_screenPoints.height);
    return CGRectMake(s.x,s.y,s.w,s.h);
}
- (CGRect)rectFor:(NSString *)uid stage:(CGRect)s {
    NSDictionary *f=_fields[uid]; UIImage *im=_images[uid];
    COStudioRect r=COStudioPlaced((COStudioRect){s.origin.x,s.origin.y,s.size.width,s.size.height},_screenPoints.width,
        [f[@"centerXRatio"] doubleValue],[f[@"centerYRatio"] doubleValue],[f[@"sizePoints"] doubleValue],
        im&&im.size.width>0? im.size.height/im.size.width:1.);
    return CGRectMake(r.x,r.y,r.w,r.h);
}
- (NSString *)hitItem:(CGPoint)p {
    CGRect stage=[self stage]; if (!CGRectContainsPoint(stage,p)) return nil;
    for (NSString *uid in _order.reverseObjectEnumerator) {
        if (![_fields[uid][@"visible"] boolValue] && ![uid isEqualToString:_chosen]) continue;
        CGRect r=[self rectFor:uid stage:stage];
        r=CGRectInset(r,-MAX(0,(28-r.size.width)/2),-MAX(0,(28-r.size.height)/2));
        if (CGRectContainsPoint(r,p)) return uid;
    }
    return nil;
}
- (void)tapped:(UITapGestureRecognizer *)g {
    NSString *uid=[self hitItem:[g locationInView:self]]; if (uid && self.choose) self.choose(uid);
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)r {
    if ([r isKindOfClass:UIPanGestureRecognizer.class]) return [self hitItem:[r locationInView:self]]!=nil;
    return [super gestureRecognizerShouldBegin:r];
}
- (void)panned:(UIPanGestureRecognizer *)g {
    CGRect s=[self stage]; if (s.size.width<=0||s.size.height<=0) return;
    CGPoint delta=[g translationInView:self];
    if (g.state==UIGestureRecognizerStateBegan) {
        CGPoint here=[g locationInView:self]; _dragging=[self hitItem:CGPointMake(here.x-delta.x,here.y-delta.y)];
        if (!_dragging) _dragging=[self hitItem:here];
        NSDictionary *f=_dragging?_fields[_dragging]:nil;
        _origin=CGPointMake([f[@"centerXRatio"] doubleValue],[f[@"centerYRatio"] doubleValue]);
        if (_dragging && self.choose) self.choose(_dragging);
    }
    if (_dragging && self.move && (g.state==UIGestureRecognizerStateChanged||g.state==UIGestureRecognizerStateEnded))
        self.move(_dragging,COStudioSceneClamp(_origin.x+delta.x/s.size.width,.5,0,1),COStudioSceneClamp(_origin.y+delta.y/s.size.height,.65,0,1));
    if (g.state==UIGestureRecognizerStateEnded || g.state==UIGestureRecognizerStateCancelled || g.state==UIGestureRecognizerStateFailed) _dragging=nil;
}
- (void)drawRect:(CGRect)rect {
    CGRect s=[self stage]; if (CGRectIsEmpty(s)) return;
    UIBezierPath *box=[UIBezierPath bezierPathWithRoundedRect:s cornerRadius:10];
    UIColor *top=[UIColor colorWithRed:.19 green:.21 blue:.34 alpha:1];
    UIColor *bottom=[UIColor colorWithRed:.32 green:.40 blue:.50 alpha:1];
    CGContextRef c=UIGraphicsGetCurrentContext(); CGContextSaveGState(c); [box addClip];
    CGColorSpaceRef rgb=CGColorSpaceCreateDeviceRGB();
    CGGradientRef bg=CGGradientCreateWithColors(rgb,(__bridge CFArrayRef)@[(__bridge id)top.CGColor,(__bridge id)bottom.CGColor],NULL);
    if (bg) {CGContextDrawLinearGradient(c,bg,s.origin,CGPointMake(CGRectGetMaxX(s),CGRectGetMaxY(s)),0);CGGradientRelease(bg);}
    CGColorSpaceRelease(rgb);
    CGContextSetLineWidth(c,.6); CGContextSetStrokeColorWithColor(c,[UIColor.whiteColor colorWithAlphaComponent:.16].CGColor);
    for (int i=1;i<=2;i++) {
        CGFloat x=s.origin.x+s.size.width*i/3, y=s.origin.y+s.size.height*i/3;
        CGContextMoveToPoint(c,x,s.origin.y);CGContextAddLineToPoint(c,x,CGRectGetMaxY(s));
        CGContextMoveToPoint(c,s.origin.x,y);CGContextAddLineToPoint(c,CGRectGetMaxX(s),y);
    } CGContextStrokePath(c);
    for (NSString *uid in _order) {
        NSDictionary *f=_fields[uid]; BOOL chosen=[uid isEqualToString:_chosen]; BOOL shown=[f[@"visible"] boolValue] && self.master;
        if (!shown && !chosen) continue;
        CGRect r=[self rectFor:uid stage:s];
        CGFloat alpha=shown?[f[@"opacity"] doubleValue]:.24;
        UIImage *image=_images[uid];
        if (image) [image drawInRect:r blendMode:kCGBlendModeNormal alpha:alpha];
        else {[[UIColor.whiteColor colorWithAlphaComponent:alpha*.35] setFill]; [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:5] fill];}
        if (chosen) {
            UIBezierPath *sel=[UIBezierPath bezierPathWithRect:CGRectInset(r,-1,-1)];
            sel.lineWidth=1.6; [[UIColor colorWithRed:.61 green:.96 blue:.91 alpha:1] setStroke]; [sel stroke];
        }
    }
    CGContextRestoreGState(c);
}
@end

// Filterable lists don't construct every cell/thumbnail in advance.
@interface COSceneChoice : UITableViewController <UISearchResultsUpdating>
@property(nonatomic,copy) NSArray<NSDictionary *> *choices;
@property(nonatomic,copy) void (^picked)(NSDictionary *);
@end
@implementation COSceneChoice {
    NSArray<NSDictionary *> *_filtered;
    UISearchController *_search;
}
- (void)viewDidLoad {
    [super viewDidLoad]; self.tableView.rowHeight=UITableViewAutomaticDimension; self.tableView.estimatedRowHeight=50;
    _search=[[UISearchController alloc] initWithSearchResultsController:nil]; _search.searchResultsUpdater=self;
    _search.obscuresBackgroundDuringPresentation=NO; _search.searchBar.placeholder=@"名前で検索";
    self.navigationItem.searchController=_search; self.navigationItem.hidesSearchBarWhenScrolling=NO; self.definesPresentationContext=YES;
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    _filtered=self.choices;
}
- (void)cancel { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *q=searchController.searchBar.text ?: @"";
    if (!q.length) _filtered=self.choices;
    else {NSMutableArray *m=[NSMutableArray array]; for (NSDictionary *row in self.choices) if ([row[@"name"] localizedCaseInsensitiveContainsString:q]) [m addObject:row]; _filtered=m;}
    [self.tableView reloadData];
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return _filtered.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *cell=[t dequeueReusableCellWithIdentifier:@"sc.choice"];
    if (!cell) cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sc.choice"];
    NSDictionary *row=_filtered[p.row]; UIListContentConfiguration *cfg=[cell defaultContentConfiguration];
    cfg.text=row[@"name"]; cfg.secondaryText=row[@"detail"]; cell.contentConfiguration=cfg;
    cell.accessoryType=[row[@"selected"] boolValue]?UITableViewCellAccessoryCheckmark:UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p {
    if (p.row<0 || p.row>=(NSInteger)_filtered.count) return;
    NSDictionary *row=_filtered[p.row]; void (^done)(NSDictionary *)=self.picked;
    [self.navigationController dismissViewControllerAnimated:YES completion:^{if (done) done(row);}];
}
@end

@interface COSceneEditor : UIViewController
- (instancetype)initWithSettings:(NSDictionary *)settings completion:(void (^)(NSDictionary *scene))completion;
@end
@implementation COSceneEditor {
    NSArray<NSString *> *_ids;
    NSDictionary<NSString *,NSDictionary *> *_registered, *_baseline;
    NSMutableDictionary<NSString *,NSDictionary *> *_draft;
    BOOL _master, _landscape, _changed, _wide;
    NSString *_focus, *_activePreset;
    NSMutableArray<NSDictionary *> *_presets;
    void (^_apply)(NSDictionary *);
    COSceneStage *_stage;
    UIStackView *_body,*_stageCard,*_tools;
    NSLayoutConstraint *_columnWidth;
    UILabel *_count,*_current,*_values;
    UIButton *_character;
    UISlider *_x,*_y,*_size,*_opacity;
    UISwitch *_masterToggle,*_charToggle;
    NSCache<NSString *,UIImage *> *_cache;
    NSOperationQueue *_decode;
    NSArray *_previewIDs;
    NSUInteger _generation;
}
- (instancetype)initWithSettings:(NSDictionary *)settings completion:(void (^)(NSDictionary *))completion {
    if ((self=[super initWithNibName:nil bundle:nil])) {
        _apply=[completion copy]; _presets=[NSMutableArray array];
        NSMutableArray *ids=[NSMutableArray array]; NSMutableDictionary *entries=[NSMutableDictionary dictionary], *fields=[NSMutableDictionary dictionary];
        NSArray *registered=settings[COSettingsKeyCharacters];
        if (![registered isKindOfClass:NSArray.class]) registered=@[];
        for (id record in registered) {
            if (![record isKindOfClass:NSDictionary.class]) continue;
            NSString *uid=record[@"id"]; if (!COStudioSceneID(uid) || entries[uid]) continue;
            [ids addObject:uid]; entries[uid]=[record copy]; fields[uid]=COStudioSceneFields(record);
        }
        _ids=[ids copy]; _registered=[entries copy];
        _master=COStudioSceneRead(settings,@"visible",1,0,1)!=0;
        _baseline=@{@"characters":[fields copy],@"visible":@(_master)};
        _draft=[fields mutableCopy];
        NSString *selected=settings[COSettingsKeySelectedCharacterID];
        _focus=COStudioSceneID(selected)&&entries[selected]?selected:_ids.firstObject;
        id saved=[NSUserDefaults.standardUserDefaults objectForKey:COStudioScenePrefs];
        NSMutableSet *unique=[NSMutableSet set];
        if ([saved isKindOfClass:NSArray.class] && [saved count]<=COStudioSceneMaxPresets) for (id obj in saved) {
            if (![obj isKindOfClass:NSDictionary.class]) continue;
            NSString *uid=obj[@"id"], *name=COStudioSceneName(obj[@"name"]); NSDictionary *scene=COStudioSceneValidate(obj[@"scene"]);
            if (COStudioSceneID(uid)&&name&&scene&&![unique containsObject:uid]) { [_presets addObject:@{@"id":uid,@"name":name,@"scene":scene}]; [unique addObject:uid]; }
        }
        _cache=[NSCache new]; _cache.totalCostLimit=3*1024*1024; _cache.countLimit=32;
        _decode=[NSOperationQueue new]; _decode.maxConcurrentOperationCount=1; _decode.qualityOfService=NSQualityOfServiceUserInitiated;
    } return self;
}
- (void)dealloc { [_decode cancelAllOperations]; }
- (UILabel *)label:(NSString *)text style:(UIFontTextStyle)style secondary:(BOOL)secondary {
    UILabel *l=[UILabel new];l.text=text;l.font=[UIFont preferredFontForTextStyle:style];l.adjustsFontForContentSizeCategory=YES;
    l.textColor=secondary?UIColor.secondaryLabelColor:UIColor.labelColor; l.numberOfLines=0; return l;
}
- (UIButton *)button:(NSString *)title icon:(NSString *)symbol action:(SEL)act primary:(BOOL)primary {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem]; UIButtonConfiguration *cfg=primary?[UIButtonConfiguration filledButtonConfiguration]:[UIButtonConfiguration tintedButtonConfiguration];
    cfg.title=title; cfg.image=[UIImage systemImageNamed:symbol];cfg.imagePadding=8;cfg.cornerStyle=UIButtonConfigurationCornerStyleMedium;
    cfg.titleLineBreakMode=NSLineBreakByWordWrapping;
    b.configuration=cfg;[b addTarget:self action:act forControlEvents:UIControlEventTouchUpInside]; [b.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES; return b;
}
- (UIStackView *)card {
    UIStackView *s=[UIStackView new];s.axis=UILayoutConstraintAxisVertical;s.spacing=12;
    s.layoutMarginsRelativeArrangement=YES;s.directionalLayoutMargins=NSDirectionalEdgeInsetsMake(16,15,16,15);
    s.backgroundColor=UIColor.secondarySystemGroupedBackgroundColor;s.layer.cornerRadius=19;s.layer.cornerCurve=kCACornerCurveContinuous; return s;
}
- (UIStackView *)row:(NSString *)label control:(UIControl *)control {
    UIStackView *s=[[UIStackView alloc] initWithArrangedSubviews:@[[self label:label style:UIFontTextStyleBody secondary:NO],control]];
    s.alignment=UIStackViewAlignmentCenter;s.spacing=8;s.distribution=UIStackViewDistributionEqualSpacing;
    control.accessibilityLabel=label; [s.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES; return s;
}
- (UISlider *)slider:(NSString *)title low:(float)lo high:(float)hi parent:(UIStackView *)s {
    [s addArrangedSubview:[self label:title style:UIFontTextStyleSubheadline secondary:YES]];
    UISlider *v=[UISlider new];v.accessibilityLabel=title;v.minimumValue=lo;v.maximumValue=hi;
    [v addTarget:self action:@selector(slide:) forControlEvents:UIControlEventValueChanged];
    [v.heightAnchor constraintGreaterThanOrEqualToConstant:44].active=YES;[s addArrangedSubview:v];return v;
}
- (void)viewDidLoad {
    [super viewDidLoad]; self.title=@"シーンスタジオ"; self.view.backgroundColor=UIColor.systemGroupedBackgroundColor;
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"閉じる" style:UIBarButtonItemStylePlain target:self action:@selector(closeEditor)];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"反映" style:UIBarButtonItemStyleDone target:self action:@selector(applyScene)];
    UIScrollView *sc=[UIScrollView new];sc.translatesAutoresizingMaskIntoConstraints=NO;sc.alwaysBounceVertical=YES; [self.view addSubview:sc];
    _body=[UIStackView new]; _body.axis=UILayoutConstraintAxisVertical;_body.alignment=UIStackViewAlignmentFill;_body.spacing=14;_body.translatesAutoresizingMaskIntoConstraints=NO;
    [sc addSubview:_body]; UILayoutGuide *safe=self.view.safeAreaLayoutGuide,*content=sc.contentLayoutGuide,*frame=sc.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[sc.topAnchor constraintEqualToAnchor:safe.topAnchor],[sc.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
       [sc.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],[sc.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
       [_body.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],[_body.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-24],
       [_body.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],[_body.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
       [_body.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-28]]];
    _stageCard=[self card]; [_body addArrangedSubview:_stageCard];
    [_stageCard addArrangedSubview:[self label:@"ステージ" style:UIFontTextStyleTitle2 secondary:NO]];
    _count=[self label:@"" style:UIFontTextStyleFootnote secondary:YES];[_stageCard addArrangedSubview:_count];
    _stage=[[COSceneStage alloc] initWithFrame:CGRectZero]; [_stage.heightAnchor constraintEqualToConstant:264].active=YES; [_stageCard addArrangedSubview:_stage];
    for (UIGestureRecognizer *r in _stage.gestureRecognizers) if ([r isKindOfClass:UIPanGestureRecognizer.class]) [sc.panGestureRecognizer requireGestureRecognizerToFail:r];
    UISegmentedControl *orientation=[[UISegmentedControl alloc] initWithItems:@[@"縦のプレビュー",@"横のプレビュー"]];
    orientation.selectedSegmentIndex=0;[orientation addTarget:self action:@selector(orient:) forControlEvents:UIControlEventValueChanged];[_stageCard addArrangedSubview:orientation];
    [_stageCard addArrangedSubview:[self label:@"キャラをドラッグして配置。枠は選択中のキャラです。GIFは先頭のコマを表示します。" style:UIFontTextStyleFootnote secondary:YES]];
    _masterToggle=[UISwitch new];[_masterToggle addTarget:self action:@selector(setMasterFromSwitch:) forControlEvents:UIControlEventValueChanged];
    [_stageCard addArrangedSubview:[self row:@"シーン全体を表示" control:_masterToggle]];
    _tools=[UIStackView new];_tools.axis=UILayoutConstraintAxisVertical;_tools.spacing=14; [_body addArrangedSubview:_tools];
    UIStackView *p=[self card];[_tools addArrangedSubview:p]; [p addArrangedSubview:[self label:@"キャラクター" style:UIFontTextStyleTitle3 secondary:NO]];
    _character=[self button:@"編集対象を選ぶ" icon:@"person.crop.square" action:@selector(chooseCharacter) primary:NO];[p addArrangedSubview:_character];
    _charToggle=[UISwitch new];[_charToggle addTarget:self action:@selector(charSwitch:) forControlEvents:UIControlEventValueChanged];[p addArrangedSubview:[self row:@"このキャラを表示" control:_charToggle]];
    _values=[self label:@"" style:UIFontTextStyleFootnote secondary:YES];[p addArrangedSubview:_values];
    _x=[self slider:@"横の位置" low:0 high:1 parent:p]; _y=[self slider:@"縦の位置" low:0 high:1 parent:p];
    _size=[self slider:@"キャラの幅" low:60 high:400 parent:p];_opacity=[self slider:@"不透明度" low:.1 high:1 parent:p];
    UIStackView *bank=[self card];[_tools addArrangedSubview:bank];[bank addArrangedSubview:[self label:@"マイシーン" style:UIFontTextStyleTitle3 secondary:NO]];
    _current=[self label:@"" style:UIFontTextStyleFootnote secondary:YES];[bank addArrangedSubview:_current];
    [bank addArrangedSubview:[self button:@"シーンを選ぶ" icon:@"rectangle.stack" action:@selector(pickScene) primary:YES]];
    [bank addArrangedSubview:[self button:@"新規保存" icon:@"plus" action:@selector(newPreset) primary:NO]];
    [bank addArrangedSubview:[self button:@"保存済みシーンを管理" icon:@"slider.horizontal.3" action:@selector(managePreset) primary:NO]];
    [bank addArrangedSubview:[self label:@"プリセットはこの端末だけに保存されます。「反映」を押すまでは実際の表示は変わりません。" style:UIFontTextStyleFootnote secondary:YES]];
    _columnWidth=[_stageCard.widthAnchor constraintEqualToAnchor:_body.widthAnchor multiplier:.52];
    __weak COSceneEditor *w=self;
    _stage.choose=^(NSString *uid){ COSceneEditor *s=w; if(s){s->_focus=uid;[s refresh];} };
    _stage.move=^(NSString *uid,CGFloat x,CGFloat y){COSceneEditor *s=w;if(s){[s patch:uid delta:@{@"centerXRatio":@(x),@"centerYRatio":@(y)}];[s refreshDuringMovement];}};
    [self refresh];
}
- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    BOOL wide=self.view.safeAreaLayoutGuide.layoutFrame.size.width>=700 && !UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    if (wide!=_wide) {
        _columnWidth.active=NO;_wide=wide;_body.axis=wide?UILayoutConstraintAxisHorizontal:UILayoutConstraintAxisVertical;
        _body.alignment=wide?UIStackViewAlignmentTop:UIStackViewAlignmentFill; _columnWidth.active=wide;
    }
    [self syncScreenSize];
}
- (void)syncScreenSize {
    CGSize real=(self.view.window.windowScene.screen ?: UIScreen.mainScreen).bounds.size;
    CGFloat small=MIN(real.width,real.height),large=MAX(real.width,real.height);
    if (small<=0||large<=0){small=390;large=844;}
    _stage.screenPoints=_landscape?CGSizeMake(large,small):CGSizeMake(small,large);[_stage setNeedsDisplay];
}
- (void)orient:(UISegmentedControl *)s {_landscape=s.selectedSegmentIndex==1;[self syncScreenSize];}
- (NSDictionary *)valuesFor:(NSString *)uid { return uid?(_draft[uid]?:_baseline[@"characters"][uid]):nil; }
- (NSString *)displayName:(NSString *)uid {return COStudioSceneName(_registered[uid][@"name"])?:@"キャラクター";}
- (void)patch:(NSString *)uid delta:(NSDictionary *)delta {
    if (!uid||!_registered[uid]) return;
    NSMutableDictionary *f=[[self valuesFor:uid] mutableCopy];[f addEntriesFromDictionary:delta];
    _draft[uid]=COStudioSceneFields(f); _changed=YES;
}
- (void)charSwitch:(UISwitch *)s {if(_focus){[self patch:_focus delta:@{@"visible":@(s.on)}];[self refresh];}}
- (void)setMasterFromSwitch:(UISwitch *)s {_master=s.on;_changed=YES;[self refresh];}
- (void)slide:(UISlider *)s {
    if (!_focus) return;
    NSString *key=s==_x?@"centerXRatio":s==_y?@"centerYRatio":s==_size?@"sizePoints":@"opacity";
    [self patch:_focus delta:@{key:@(s.value)}]; [self refreshDuringMovement];
}
- (void)refreshDuringMovement {
    NSDictionary *v=[self valuesFor:_focus];
    if (_focus && v) {
        _x.value=[v[@"centerXRatio"] floatValue];_y.value=[v[@"centerYRatio"] floatValue];_size.value=[v[@"sizePoints"] floatValue];_opacity.value=[v[@"opacity"] floatValue];
        _values.text=[NSString stringWithFormat:@"横 %.0f%%  ・  縦 %.0f%%  ・  幅 %.0f pt  ・  不透明度 %.0f%%",100*_x.value,100*_y.value,_size.value,100*_opacity.value];
        _x.accessibilityValue=[NSString stringWithFormat:@"%.0f%%",100*_x.value];_y.accessibilityValue=[NSString stringWithFormat:@"%.0f%%",100*_y.value];
        _size.accessibilityValue=[NSString stringWithFormat:@"%.0fポイント",_size.value];_opacity.accessibilityValue=[NSString stringWithFormat:@"%.0f%%",100*_opacity.value];
    } else _values.text=@"ライブラリでキャラを登録すると配置できます。";
    NSMutableDictionary *fields=[NSMutableDictionary dictionary];for(NSString *uid in _previewIDs) fields[uid]=[self valuesFor:uid];
    _stage.fields=fields;[_stage setNeedsDisplay];[self updateBankLabel];
}
- (void)refresh {
    if (!self.isViewLoaded || !_stage) return;
    NSMutableArray *preview=[NSMutableArray array]; NSInteger visible=0;
    for (NSString *uid in _ids) if ([[self valuesFor:uid][@"visible"] boolValue]) {visible++; if(preview.count<COStudioScenePreviewLimit) [preview addObject:uid];}
    if (_focus && ![preview containsObject:_focus]) {if(preview.count>=COStudioScenePreviewLimit)[preview removeLastObject];[preview addObject:_focus];}
    _stage.order=preview;_stage.chosen=_focus;_stage.master=_master;_masterToggle.on=_master;
    _count.text=[NSString stringWithFormat:@"%@  ・  表示対象 %ld / %lu%@", _master?@"表示オン":@"非表示", (long)visible,(unsigned long)_ids.count, visible>(NSInteger)COStudioScenePreviewLimit?@"  ・  プレビュー最大16人":@""];
    UIButtonConfiguration *cfg=_character.configuration;cfg.title=_focus?[self displayName:_focus]:@"登録されていません";_character.configuration=cfg;
    BOOL has=(_focus!=nil); _character.enabled=has; _charToggle.enabled=has;_charToggle.on=has&&[[self valuesFor:_focus][@"visible"] boolValue];
    _x.enabled=_y.enabled=_size.enabled=_opacity.enabled=has;
    if (![_previewIDs isEqualToArray:preview]) { _previewIDs=[preview copy];[self loadPreviewImages]; }
    [self refreshDuringMovement];
}
- (void)loadPreviewImages {
    [_decode cancelAllOperations]; NSUInteger generation=++_generation;
    NSMutableDictionary *ready=[NSMutableDictionary dictionary];NSMutableArray *missing=[NSMutableArray array];
    for (NSString *uid in _previewIDs) {UIImage *im=[_cache objectForKey:uid];if(im)ready[uid]=im;else [missing addObject:uid];}
    _stage.images=ready;
    __weak COSceneEditor *w=self;
    for (NSString *uid in missing) {
        NSDictionary *record=_registered[uid];
        NSString *file=record[@"file"]; // never obtained from a preset
        if (![file isKindOfClass:NSString.class] || !file.length || ![file isEqual:file.lastPathComponent] || [file isEqual:@"."] || [file isEqual:@".."]) continue;
        [_decode addOperationWithBlock:^{ @autoreleasepool {
            UIImage *im=COLoadImageAtPath(COImagePathForCharacter(record),160); if(!im)return;
            dispatch_async(dispatch_get_main_queue(), ^{
                COSceneEditor *s=w; if (!s||s->_generation!=generation)return;
                [s->_cache setObject:im forKey:uid cost:160*160*4];
                NSMutableDictionary *m=[s->_stage.images mutableCopy]?:[NSMutableDictionary dictionary];m[uid]=im;s->_stage.images=m;[s->_stage setNeedsDisplay];
            });
        }}];
    }
}
- (void)pick:(NSString *)title rows:(NSArray *)rows action:(void (^)(NSDictionary *))act {
    if (self.presentedViewController) return;
    COSceneChoice *vc=[[COSceneChoice alloc] initWithStyle:UITableViewStyleInsetGrouped];vc.title=title;vc.choices=rows;vc.picked=act;
    UINavigationController *n=[[UINavigationController alloc] initWithRootViewController:vc];n.modalPresentationStyle=UIModalPresentationFormSheet;[self presentViewController:n animated:YES completion:nil];
}
- (void)chooseCharacter {
    NSMutableArray *rows=[NSMutableArray array];for(NSString *uid in _ids) [rows addObject:@{@"id":uid,@"name":[self displayName:uid],@"detail":[[self valuesFor:uid][@"visible"] boolValue]?@"表示対象":@"非表示",@"selected":@([uid isEqualToString:_focus])}];
    __weak COSceneEditor *w=self; [self pick:@"編集するキャラ" rows:rows action:^(NSDictionary *r){COSceneEditor *s=w;if(s){s->_focus=r[@"id"];[s refresh];}}];
}
- (NSDictionary *)scene {return @{@"visible":@(_master),@"characters":[_draft copy]};}
- (NSInteger)activeIndex {
    if(!_activePreset) return NSNotFound;
    NSUInteger i=[_presets indexOfObjectPassingTest:^BOOL(NSDictionary *d,NSUInteger index,BOOL *stop){return [d[@"id"] isEqualToString:self->_activePreset];}];
    return (NSInteger)i;
}
- (void)updateBankLabel {
    NSInteger i=[self activeIndex];NSString *n=(i==NSNotFound)?@"現在の配置":_presets[i][@"name"];
    if (self.navigationController.viewControllers.firstObject==self) self.navigationController.modalInPresentation=_changed;
    _current.text=[NSString stringWithFormat:@"%@%@  ・  保存済み %lu / %lu",n,_changed?@"（編集中）":@"",(unsigned long)_presets.count,(unsigned long)COStudioSceneMaxPresets];
}
- (void)notice:(NSString *)title message:(NSString *)m {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:m preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
- (void)confirm:(NSString *)title text:(NSString *)text button:(NSString *)go destructive:(BOOL)danger run:(void(^)(void))run {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:text preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:go style:danger?UIAlertActionStyleDestructive:UIAlertActionStyleDefault handler:^(UIAlertAction *act){ if(run)run(); }]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)loadScene:(NSDictionary *)scene preset:(NSString *)uid {
    _draft=[scene[@"characters"] mutableCopy];_master=[scene[@"visible"] boolValue];_activePreset=[uid copy];_changed=NO;[self refresh];
}
- (void)pickScene {
    NSMutableArray *rows=[NSMutableArray arrayWithObject:@{@"id":@"",@"name":@"編集開始時の配置",@"detail":@"保存済みのシーンは削除しません",@"selected":@(!_activePreset)}];
    for (NSDictionary *p in _presets) {
        NSDictionary *map=p[@"scene"][@"characters"]; NSUInteger misses=0; for (NSString *uid in map) if(!_registered[uid]) misses++;
        NSString *details=misses?[NSString stringWithFormat:@"%lu人の設定・未登録%lu人は反映しません",(unsigned long)map.count,(unsigned long)misses]:[NSString stringWithFormat:@"%lu人の設定",(unsigned long)map.count];
        [rows addObject:@{@"id":p[@"id"],@"name":p[@"name"],@"detail":details,@"selected":@([p[@"id"] isEqualToString:_activePreset])}];
    }
    __weak COSceneEditor *w=self;
    [self pick:@"シーンを開く" rows:rows action:^(NSDictionary *r){
        COSceneEditor *s=w;if(!s)return; NSString *uid=r[@"id"];
        NSDictionary *sc=s->_baseline; if(uid.length) {sc=nil; for(NSDictionary *p in s->_presets)if([p[@"id"] isEqual:uid]){sc=p[@"scene"];break;}if(!sc)return;}
        void(^load)(void)=^{[s loadScene:sc preset:uid.length?uid:nil];};
        if (s->_changed) [s confirm:@"編集内容を置き換えますか？" text:@"まだ保存していない配置だけが置き換わります。" button:@"開く" destructive:NO run:load]; else load();
    }];
}
- (void)askName:(NSString *)title initial:(NSString *)initial done:(void(^)(NSString *))done {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:@"1〜60文字で入力してください。" preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf){tf.text=initial?:@"";tf.placeholder=@"例：作業中";tf.clearButtonMode=UITextFieldViewModeWhileEditing;}];
    [a addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];__weak UIAlertController *weak=a;
    [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *act){
        NSString *name=COStudioSceneName(weak.textFields.firstObject.text); if(name&&done)done(name);
    }]];[self presentViewController:a animated:YES completion:nil];
}
- (void)persist { [NSUserDefaults.standardUserDefaults setObject:[_presets copy] forKey:COStudioScenePrefs]; [self updateBankLabel]; }
- (void)newPreset {
    if (_presets.count>=COStudioSceneMaxPresets) {[self notice:@"保存数が上限です" message:@"必要のないシーンを削除してから追加してください（最大32件）。"];return;}
    if (_draft.count>COStudioSceneMaxIDs) {[self notice:@"シーンが大きすぎます" message:@"保存できるシーンは512キャラまでです。既存データは変更していません。"];return;}
    [self askName:@"新しいシーン" initial:@"" done:^(NSString *name){
        NSString *uid=NSUUID.UUID.UUIDString;[self->_presets addObject:@{@"id":uid,@"name":name,@"scene":[self scene]}];
        self->_activePreset=uid;self->_changed=NO;[self persist];
    }];
}
- (void)managePreset {
    NSInteger i=[self activeIndex]; if(i==NSNotFound) {[self notice:@"シーンを選んでください" message:@"「シーンを選ぶ」から保存済みシーンを開くと、上書き・名前変更・削除ができます。"];return;}
    NSDictionary *p=_presets[i]; NSString *uid=p[@"id"],*name=p[@"name"];
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:name message:@"ライブラリの画像は変更しません。" preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:@"現在の編集内容で上書き" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        if(self->_draft.count>COStudioSceneMaxIDs){[self notice:@"シーンが大きすぎます" message:@"最大512キャラまで保存できます。"];return;}
        [self confirm:@"このシーンを上書きしますか？" text:name button:@"上書き" destructive:NO run:^{
            NSInteger j=[self activeIndex];if(j==NSNotFound||![self->_activePreset isEqual:uid])return;
            self->_presets[j]=@{@"id":uid,@"name":name,@"scene":[self scene]};self->_changed=NO;[self persist];
        }];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"名前を変更" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [self askName:@"シーンの名前を変更" initial:name done:^(NSString *newName){
            NSInteger j=[self activeIndex];if(j==NSNotFound||![self->_activePreset isEqual:uid])return;
            self->_presets[j]=@{@"id":uid,@"name":newName,@"scene":p[@"scene"]};[self persist];
        }];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"シーンを削除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [self confirm:@"保存済みシーンを削除しますか？" text:@"登録キャラ、元の画像、現在の常駐表示には影響しません。" button:@"削除" destructive:YES run:^{
            NSInteger j=[self activeIndex];if(j==NSNotFound||![self->_activePreset isEqual:uid])return;
            [self->_presets removeObjectAtIndex:j];self->_activePreset=nil;self->_changed=YES;[self persist];
        }];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"キャンセル" style:UIAlertActionStyleCancel handler:nil]];
    menu.popoverPresentationController.sourceView=self.view;menu.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);
    [self presentViewController:menu animated:YES completion:nil];
}
- (void)closeEditor {
    if (self.presentedViewController) return;
    __weak COSceneEditor *weakSelf=self;
    void (^leave)(void)=^{
        COSceneEditor *s=weakSelf; if(!s)return;
        UINavigationController *nav=s.navigationController;
        if(nav&&nav.viewControllers.firstObject!=s){[nav popViewControllerAnimated:YES];return;}
        [s dismissViewControllerAnimated:YES completion:nil];
    };
    if (_changed) [self confirm:@"シーンを保存せず閉じますか？" text:@"編集中の配置を残すには「キャンセル」して新規保存または上書きしてください。すでに反映した配置や保存済みシーンは消えません。" button:@"保存せず閉じる" destructive:YES run:leave];
    else leave();
}
- (void)applyScene {
    if(!_apply)return;
    NSDictionary *snapshot=[self scene];_apply(snapshot);
}
@end
