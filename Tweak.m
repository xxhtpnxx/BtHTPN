// BtHTPN 1.1.0 — Bluetooth panel injected into SpringBoard
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <notify.h>
#import <dlfcn.h>

#define MSG0(t, o, s)        ((t (*)(id, SEL))objc_msgSend)((o), sel_registerName(s))
#define MSG1(t, o, s, a)     ((t (*)(id, SEL, __typeof__(a)))objc_msgSend)((o), sel_registerName(s), (a))
#define MSG2(t, o, s, a, b)  ((t (*)(id, SEL, __typeof__(a), __typeof__(b)))objc_msgSend)((o), sel_registerName(s), (a), (b))
#define RESP(o, s)           ((o) && [(id)(o) respondsToSelector:sel_registerName(s)])

static id BM(void) {
    Class c = objc_getClass("BluetoothManager");
    return c ? MSG0(id, c, "sharedInstance") : nil;
}
static NSString *DevAddr(id d) { return RESP(d, "address") ? MSG0(NSString *, d, "address") : @""; }
static NSString *DevName(id d) {
    NSString *n = RESP(d, "name") ? MSG0(NSString *, d, "name") : nil;
    return n.length ? n : (DevAddr(d).length ? DevAddr(d) : @"Thiết bị không tên");
}

#pragma mark - Panel

@interface BtHTPNPanel : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UIWindow *win;
@property (nonatomic, strong) UIView *dim, *card;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UIButton *scanBtn;
@property (nonatomic, strong) UILabel *subtitle;
@property (nonatomic, strong) UISwitch *pwr;
@property (nonatomic, strong) NSArray *paired;
@property (nonatomic, strong) NSMutableArray *nearby;
@property (nonatomic, strong) NSMutableDictionary *pending;   // addr -> NSDate
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) BOOL scanning;
+ (instancetype)shared;
- (void)toggle;
@end

@implementation BtHTPNPanel

+ (instancetype)shared { static BtHTPNPanel *p; static dispatch_once_t t; dispatch_once(&t, ^{ p = [BtHTPNPanel new]; }); return p; }

- (instancetype)init {
    if ((self = [super init])) {
        _nearby = [NSMutableArray new];
        _pending = [NSMutableDictionary new];
        NSArray *names = @[@"BluetoothDeviceConnectSuccessNotification", @"BluetoothDeviceConnectFailedNotification",
                           @"BluetoothDeviceDisconnectSuccessNotification", @"BluetoothDeviceDisconnectFailedNotification",
                           @"BluetoothConnectionStatusChangedNotification", @"BluetoothDeviceUpdatedNotification",
                           @"BluetoothDeviceRemovedNotification", @"BluetoothDeviceUnpairedNotification",
                           @"BluetoothPairedStatusChangedNotification", @"BluetoothPowerChangedNotification",
                           @"BluetoothAvailabilityChangedNotification", @"BluetoothStateChangedNotification",
                           @"BluetoothDeviceBatteryChangedNotification", @"BluetoothDiscoveryStateChangedNotification",
                           @"BluetoothDiscoveryStoppedNotification"];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        for (NSString *n in names) [nc addObserver:self selector:@selector(btChanged:) name:n object:nil];
        [nc addObserver:self selector:@selector(discovered:) name:@"BluetoothDeviceDiscoveredNotification" object:nil];
        [nc addObserver:self selector:@selector(sspConfirm:) name:@"BluetoothPairingUserConfirmationNotification" object:nil];
        [nc addObserver:self selector:@selector(sspConfirm:) name:@"BluetoothPairingUserNumericComparisionNotification" object:nil];
        [nc addObserver:self selector:@selector(sspConfirm:) name:@"BluetoothPairingPassKeyDisplayNotification" object:nil];
    }
    return self;
}

#pragma mark state

- (BOOL)powered { id bm = BM(); return RESP(bm, "powered") ? MSG0(BOOL, bm, "powered") : NO; }

- (NSSet *)connectedAddrs {
    NSMutableSet *s = [NSMutableSet new];
    id bm = BM();
    if (RESP(bm, "connectedDevices")) for (id d in MSG0(NSArray *, bm, "connectedDevices")) [s addObject:DevAddr(d)];
    return s;
}

- (BOOL)isConnected:(id)d {
    if ([[self connectedAddrs] containsObject:DevAddr(d)]) return YES;
    return RESP(d, "connected") ? MSG0(BOOL, d, "connected") : NO;
}

- (void)reload {
    if (!self.win || self.win.hidden) return;
    id bm = BM();
    BOOL on = [self powered];
    [self.pwr setOn:on animated:YES];
    NSArray *p = RESP(bm, "pairedDevices") ? MSG0(NSArray *, bm, "pairedDevices") : @[];
    NSSet *conn = [self connectedAddrs];
    // connected first, then by name
    self.paired = [p sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        BOOL ca = [conn containsObject:DevAddr(a)] || (RESP(a, "connected") && MSG0(BOOL, a, "connected"));
        BOOL cb = [conn containsObject:DevAddr(b)] || (RESP(b, "connected") && MSG0(BOOL, b, "connected"));
        if (ca != cb) return ca ? NSOrderedAscending : NSOrderedDescending;
        return [DevName(a) localizedCaseInsensitiveCompare:DevName(b)];
    }];
    // drop nearby devices that became paired
    NSMutableSet *pairedAddrs = [NSMutableSet new];
    for (id d in self.paired) [pairedAddrs addObject:DevAddr(d)];
    [self.nearby filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id d, id _) { return ![pairedAddrs containsObject:DevAddr(d)]; }]];
    // expire stale pending (15s)
    for (NSString *k in self.pending.allKeys)
        if ([[NSDate date] timeIntervalSinceDate:self.pending[k]] > 15) [self.pending removeObjectForKey:k];

    NSUInteger nc = 0; for (id d in self.paired) if ([self isConnected:d]) nc++;
    self.subtitle.text = !on ? @"Đang tắt" : (nc ? [NSString stringWithFormat:@"Đã kết nối %lu thiết bị", (unsigned long)nc] : @"Chưa kết nối thiết bị nào");
    self.scanBtn.enabled = on;
    [self updateScanButton];
    [self.table reloadData];
}

- (void)btChanged:(NSNotification *)n {
    NSString *name = n.name;
    if ([name containsString:@"ConnectSuccess"] || [name containsString:@"ConnectFailed"] ||
        [name containsString:@"DisconnectSuccess"] || [name containsString:@"DisconnectFailed"]) {
        if ([n.object respondsToSelector:sel_registerName("address")]) [self.pending removeObjectForKey:DevAddr(n.object)];
    }
    if ([name containsString:@"ConnectFailed"] && [n.object respondsToSelector:sel_registerName("name")])
        [self toast:[NSString stringWithFormat:@"Không kết nối được %@", DevName(n.object)]];
    if ([name containsString:@"DiscoveryStopped"] && self.scanning) { self.scanning = NO; }
    dispatch_async(dispatch_get_main_queue(), ^{ [self reload]; });
}

- (void)discovered:(NSNotification *)n {
    id d = n.object;
    if (!d || !DevAddr(d).length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (id e in self.nearby) if ([DevAddr(e) isEqualToString:DevAddr(d)]) { [self reload]; return; }
        [self.nearby addObject:d];
        [self reload];
    });
}

#pragma mark scanning

- (void)setScan:(BOOL)on {
    id bm = BM();
    self.scanning = on;
    if (on) {
        [self.nearby removeAllObjects];
        if (RESP(bm, "setDeviceScanningEnabled:")) MSG1(void, bm, "setDeviceScanningEnabled:", (BOOL)YES);
        if (RESP(bm, "scanForAllServices:")) MSG1(void, bm, "scanForAllServices:", (BOOL)YES);
        else if (RESP(bm, "scanForServices:")) MSG1(void, bm, "scanForServices:", (unsigned int)0xFFFFFFFF);
    } else {
        if (RESP(bm, "setDeviceScanningEnabled:")) MSG1(void, bm, "setDeviceScanningEnabled:", (BOOL)NO);
    }
    [self reload];
}

- (void)scanTapped { [self setScan:!self.scanning]; }

- (void)updateScanButton {
    UIButtonConfiguration *c = self.scanBtn.configuration;
    c.title = self.scanning ? @"Dừng quét" : @"Quét";
    c.image = [UIImage systemImageNamed:self.scanning ? @"stop.circle" : @"antenna.radiowaves.left.and.right"];
    self.scanBtn.configuration = c;
}

#pragma mark actions

- (void)powerChanged:(UISwitch *)s {
    id bm = BM();
    if (RESP(bm, "setEnabled:")) MSG1(void, bm, "setEnabled:", (BOOL)s.on);
    if (RESP(bm, "setPowered:")) MSG1(void, bm, "setPowered:", (BOOL)s.on);
    if (!s.on) { self.scanning = NO; [self.nearby removeAllObjects]; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self reload]; });
}

- (void)toggleDevice:(id)d {
    NSString *a = DevAddr(d);
    if (self.pending[a]) return;
    self.pending[a] = [NSDate date];
    if ([self isConnected:d]) { if (RESP(d, "disconnect")) MSG0(void, d, "disconnect"); }
    else {
        id bm = BM();
        if (RESP(bm, "connectDevice:")) MSG1(void, bm, "connectDevice:", d);
        else if (RESP(d, "connect")) MSG0(void, d, "connect");
    }
    [self reload];
}

- (void)pairDevice:(id)d {
    self.pending[DevAddr(d)] = [NSDate date];
    id bm = BM();
    if (self.scanning && RESP(bm, "setDeviceScanningEnabled:")) { MSG1(void, bm, "setDeviceScanningEnabled:", (BOOL)NO); self.scanning = NO; }
    if (RESP(bm, "setPincode:forDevice:")) MSG2(void, bm, "setPincode:forDevice:", @"0000", d);
    if (RESP(bm, "connectDevice:")) MSG1(void, bm, "connectDevice:", d);
    else if (RESP(d, "connect")) MSG0(void, d, "connect");
    [self reload];
}

- (void)sspConfirm:(NSNotification *)n {
    id d = n.object; id bm = BM();
    NSString *code = nil;
    if ([n.userInfo isKindOfClass:NSDictionary.class]) for (id v in n.userInfo.allValues) if ([v isKindOfClass:NSNumber.class]) code = [NSString stringWithFormat:@"%06u", [v unsignedIntValue]];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.win || self.win.hidden || !self.pending[DevAddr(d)]) return; // only for pairings started here
        NSString *msg = code ? [NSString stringWithFormat:@"Mã ghép đôi: %@\nKiểm tra mã trên thiết bị kia.", code] : @"Cho phép ghép đôi với thiết bị này?";
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Ghép đôi “%@”", DevName(d)] message:msg preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"Huỷ" style:UIAlertActionStyleCancel handler:^(id _) {
            if (RESP(bm, "acceptSSP:forDevice:")) MSG2(void, bm, "acceptSSP:forDevice:", (long long)1, d);
            if (RESP(bm, "cancelPairing")) MSG0(void, bm, "cancelPairing");
            [self.pending removeObjectForKey:DevAddr(d)]; [self reload];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"Ghép đôi" style:UIAlertActionStyleDefault handler:^(id _) {
            if (RESP(bm, "acceptSSP:forDevice:")) MSG2(void, bm, "acceptSSP:forDevice:", (long long)0, d);
        }]];
        [self presentViewController:ac animated:YES completion:nil];
    });
}

- (void)forget:(id)d {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Quên “%@”?", DevName(d)] message:@"Bạn sẽ phải ghép đôi lại để dùng thiết bị này." preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Huỷ" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Quên thiết bị" style:UIAlertActionStyleDestructive handler:^(id _) {
        id bm = BM();
        if (RESP(bm, "unpairDevice:")) MSG1(void, bm, "unpairDevice:", d);
        else if (RESP(d, "unpair")) MSG0(void, d, "unpair");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self reload]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)toast:(NSString *)t {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.card) return;
        UILabel *l = [UILabel new];
        l.text = [NSString stringWithFormat:@"  %@  ", t]; l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        l.textColor = UIColor.whiteColor; l.backgroundColor = [UIColor colorWithRed:0.85 green:0.25 blue:0.25 alpha:0.95];
        l.layer.cornerRadius = 12; l.clipsToBounds = YES; l.textAlignment = NSTextAlignmentCenter;
        [l sizeToFit]; CGRect f = l.frame; f.size.height = 28; f.size.width = MIN(f.size.width + 8, self.card.bounds.size.width - 32);
        f.origin = CGPointMake((self.card.bounds.size.width - f.size.width) / 2, self.card.bounds.size.height - 44); l.frame = f;
        [self.card addSubview:l];
        [UIView animateWithDuration:0.3 delay:2.2 options:0 animations:^{ l.alpha = 0; } completion:^(BOOL _) { [l removeFromSuperview]; }];
    });
}

#pragma mark show / hide

- (UIWindowScene *)scene {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class] && s.activationState == UISceneActivationStateForegroundActive) return (UIWindowScene *)s;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)s;
    return nil;
}

- (void)toggle { (self.win && !self.win.hidden) ? [self hide] : [self show]; }

- (void)show {
    if (!self.win) {
        UIWindowScene *sc = [self scene];
        self.win = sc ? [[UIWindow alloc] initWithWindowScene:sc] : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        self.win.windowLevel = UIWindowLevelAlert + 100;
        self.win.backgroundColor = UIColor.clearColor;
        self.win.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        self.win.rootViewController = self;
    }
    self.win.frame = UIScreen.mainScreen.bounds;
    self.win.hidden = NO;
    [self.win makeKeyAndVisible];
    [self layoutCard];
    [self reload];
    [self.timer invalidate];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(reload) userInfo:nil repeats:YES];

    self.dim.alpha = 0; self.card.alpha = 0; self.card.transform = CGAffineTransformMakeScale(0.92, 0.92);
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.5 options:0 animations:^{
        self.dim.alpha = 1; self.card.alpha = 1; self.card.transform = CGAffineTransformIdentity;
    } completion:nil];
    if ([self powered]) [self setScan:YES];   // tự quét khi mở
}

- (void)hide {
    [self.timer invalidate]; self.timer = nil;
    if (self.scanning) [self setScan:NO];
    [UIView animateWithDuration:0.2 animations:^{
        self.dim.alpha = 0; self.card.alpha = 0; self.card.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(BOOL _) { self.win.hidden = YES; }];
}

#pragma mark UI

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    self.dim = [UIView new];
    self.dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    [self.dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hide)]];
    [self.view addSubview:self.dim];

    self.card = [UIView new];
    self.card.layer.cornerRadius = 28; self.card.layer.cornerCurve = kCACornerCurveContinuous; self.card.clipsToBounds = YES;
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.card addSubview:blur];
    UIView *tint = [UIView new]; tint.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.55];
    tint.autoresizingMask = blur.autoresizingMask; [self.card addSubview:tint];
    [self.view addSubview:self.card];

    UIImageView *logo = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"dot.radiowaves.left.and.right" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightBold]]];
    logo.tintColor = UIColor.whiteColor; logo.contentMode = UIViewContentModeCenter;
    logo.backgroundColor = UIColor.systemBlueColor; logo.layer.cornerRadius = 10; logo.tag = 11;
    [self.card addSubview:logo];

    UILabel *title = [UILabel new]; title.text = @"Bluetooth"; title.tag = 12;
    title.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold]; title.textColor = UIColor.whiteColor;
    [self.card addSubview:title];
    self.subtitle = [UILabel new]; self.subtitle.tag = 13;
    self.subtitle.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium]; self.subtitle.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    [self.card addSubview:self.subtitle];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem]; close.tag = 14;
    [close setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightBold]] forState:UIControlStateNormal];
    close.tintColor = [UIColor colorWithWhite:1 alpha:0.8]; close.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; close.layer.cornerRadius = 15;
    [close addTarget:self action:@selector(hide) forControlEvents:UIControlEventTouchUpInside];
    [self.card addSubview:close];

    self.pwr = [UISwitch new]; self.pwr.onTintColor = UIColor.systemBlueColor;
    [self.pwr addTarget:self action:@selector(powerChanged:) forControlEvents:UIControlEventValueChanged];

    UIButtonConfiguration *cfg = [UIButtonConfiguration tintedButtonConfiguration];
    cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule; cfg.imagePadding = 6;
    cfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold];
    cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) { NSMutableDictionary *m = a.mutableCopy; m[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]; return m; };
    self.scanBtn = [UIButton buttonWithConfiguration:cfg primaryAction:nil]; self.scanBtn.tag = 15;
    [self.scanBtn addTarget:self action:@selector(scanTapped) forControlEvents:UIControlEventTouchUpInside];

    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.table.backgroundColor = UIColor.clearColor; self.table.dataSource = self; self.table.delegate = self;
    self.table.rowHeight = 60; self.table.sectionHeaderTopPadding = 6;
    self.table.separatorColor = [UIColor colorWithWhite:1 alpha:0.08];
    [self.card addSubview:self.table];
    [self updateScanButton];
}

- (void)layoutCard {
    CGRect b = self.view.bounds;
    self.dim.frame = b;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat w = MIN(b.size.width - 24, 440);
    CGFloat h = MIN(b.size.height - safe.top - safe.bottom - 40, 620);
    self.card.frame = CGRectMake((b.size.width - w) / 2, safe.top + (b.size.height - safe.top - safe.bottom - h) / 2, w, h);
    [self.card viewWithTag:11].frame = CGRectMake(18, 20, 40, 40);
    [self.card viewWithTag:12].frame = CGRectMake(68, 18, w - 68 - 60, 26);
    [self.card viewWithTag:13].frame = CGRectMake(68, 43, w - 68 - 60, 18);
    [self.card viewWithTag:14].frame = CGRectMake(w - 48, 22, 30, 30);
    self.table.frame = CGRectMake(0, 72, w, h - 72);
}

- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; if (self.card) [self layoutCard]; }

#pragma mark table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return [self powered] ? 3 : 1; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    if (s == 0) return 1;
    if (s == 1) return MAX(1, (NSInteger)self.paired.count);
    return MAX(1, (NSInteger)self.nearby.count);
}

- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s {
    if (s == 0) return nil;
    UIView *v = [UIView new];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(20, 8, 220, 20)];
    l.text = s == 1 ? @"THIẾT BỊ CỦA TÔI" : @"THIẾT BỊ XUNG QUANH";
    l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]; l.textColor = [UIColor colorWithWhite:1 alpha:0.5];
    [v addSubview:l];
    if (s == 2) {
        UIButton *btn = self.scanBtn;
        [btn sizeToFit];
        CGFloat bw = MAX(btn.bounds.size.width, 90);
        btn.frame = CGRectMake(tv.bounds.size.width - bw - 20, 2, bw, 30);
        [v addSubview:btn];
        if (self.scanning) {
            UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            sp.color = [UIColor colorWithWhite:1 alpha:0.6]; sp.transform = CGAffineTransformMakeScale(0.75, 0.75);
            [l sizeToFit]; sp.center = CGPointMake(CGRectGetMaxX(l.frame) + 16, 18); [sp startAnimating]; [v addSubview:sp];
        }
    }
    return v;
}

- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)s { return s == 0 ? 4 : 36; }

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (s == 2) return @"Đặt tai nghe/loa vào chế độ ghép đôi để thấy ở đây. Vuốt trái thiết bị của tôi để quên.";
    return nil;
}

- (NSString *)symbolFor:(id)d {
    NSString *n = DevName(d).lowercaseString;
    if ([n containsString:@"airpods max"]) return @"airpodsmax";
    if ([n containsString:@"airpods pro"]) return @"airpodspro";
    if ([n containsString:@"airpods"]) return @"airpods";
    if ([n containsString:@"watch"]) return @"applewatch";
    if ([n containsString:@"iphone"]) return @"iphone";
    if ([n containsString:@"ipad"]) return @"ipad";
    if ([n containsString:@"mac"]) return @"laptopcomputer";
    if ([n containsString:@"car"] || [n containsString:@"xe"]) return @"car.fill";
    if ([n containsString:@"speaker"] || [n containsString:@"loa"] || [n containsString:@"jbl"] || [n containsString:@"boom"]) return @"hifispeaker.fill";
    if ([n containsString:@"bud"] || [n containsString:@"ear"] || [n containsString:@"tai nghe"] || [n containsString:@"tws"]) return @"earbuds";
    if ([n containsString:@"headphone"] || [n containsString:@"wh-"] || [n containsString:@"sony"]) return @"headphones";
    unsigned int major = RESP(d, "majorClass") ? MSG0(unsigned int, d, "majorClass") : 0;
    if (major == 0x400) return @"headphones";
    if (major == 0x200) return @"iphone";
    if (major == 0x100) return @"laptopcomputer";
    return @"wave.3.right";
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    c.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
    c.textLabel.textColor = UIColor.whiteColor;
    c.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    c.detailTextLabel.font = [UIFont systemFontOfSize:13];
    c.detailTextLabel.textColor = [UIColor colorWithWhite:1 alpha:0.5];
    UIView *sel = [UIView new]; sel.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; c.selectedBackgroundView = sel;

    if (ip.section == 0) {
        c.textLabel.text = @"Bluetooth";
        c.detailTextLabel.text = [self powered] ? @"Đang bật" : @"Đang tắt";
        c.imageView.image = [UIImage systemImageNamed:@"power"];
        c.imageView.tintColor = [self powered] ? UIColor.systemBlueColor : UIColor.systemGrayColor;
        c.accessoryView = self.pwr; c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    }
    NSArray *list = ip.section == 1 ? self.paired : self.nearby;
    if (list.count == 0) {
        c.textLabel.text = ip.section == 1 ? @"Chưa có thiết bị nào" : (self.scanning ? @"Đang tìm thiết bị…" : @"Bấm Quét để tìm thiết bị");
        c.textLabel.font = [UIFont systemFontOfSize:15]; c.textLabel.textColor = [UIColor colorWithWhite:1 alpha:0.45];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    }
    id d = list[ip.row];
    NSString *addr = DevAddr(d);
    BOOL pending = self.pending[addr] != nil;
    BOOL conn = ip.section == 1 && [self isConnected:d];

    c.textLabel.text = DevName(d);
    UIImageSymbolConfiguration *ic = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium];
    c.imageView.image = [UIImage systemImageNamed:[self symbolFor:d] withConfiguration:ic] ?: [UIImage systemImageNamed:@"wave.3.right" withConfiguration:ic];
    c.imageView.tintColor = conn ? UIColor.systemBlueColor : [UIColor colorWithWhite:1 alpha:0.6];

    if (ip.section == 1) {
        if (pending) c.detailTextLabel.text = conn ? @"Đang ngắt kết nối…" : @"Đang kết nối…";
        else if (conn) {
            NSString *s = @"Đã kết nối";
            if (RESP(d, "supportsBatteryLevel") && MSG0(BOOL, d, "supportsBatteryLevel")) {
                int lvl = RESP(d, "batteryLevel") ? MSG0(int, d, "batteryLevel") : -1;
                if (lvl >= 0) s = [s stringByAppendingFormat:@"  ·  Pin %d%%", lvl];
            }
            c.detailTextLabel.text = s; c.detailTextLabel.textColor = UIColor.systemGreenColor;
        } else c.detailTextLabel.text = @"Chưa kết nối";
    } else {
        c.detailTextLabel.text = pending ? @"Đang ghép đôi…" : addr;
    }

    if (pending) {
        UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        sp.color = UIColor.whiteColor; [sp startAnimating]; c.accessoryView = sp;
    } else {
        UILabel *pill = [UILabel new];
        pill.text = ip.section == 2 ? @"Ghép đôi" : (conn ? @"Ngắt" : @"Kết nối");
        pill.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        pill.textAlignment = NSTextAlignmentCenter;
        pill.textColor = conn ? UIColor.systemRedColor : UIColor.systemBlueColor;
        pill.backgroundColor = [(conn ? UIColor.systemRedColor : UIColor.systemBlueColor) colorWithAlphaComponent:0.16];
        [pill sizeToFit]; pill.frame = CGRectMake(0, 0, pill.bounds.size.width + 24, 28);
        pill.layer.cornerRadius = 14; pill.clipsToBounds = YES;
        c.accessoryView = pill;
    }
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 1 && ip.row < (NSInteger)self.paired.count) [self toggleDevice:self.paired[ip.row]];
    else if (ip.section == 2 && ip.row < (NSInteger)self.nearby.count) [self pairDevice:self.nearby[ip.row]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tv trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section != 1 || ip.row >= (NSInteger)self.paired.count) return nil;
    id d = self.paired[ip.row];
    UIContextualAction *a = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Quên"
        handler:^(UIContextualAction *x, UIView *v, void (^done)(BOOL)) { done(YES); [self forget:d]; }];
    return [UISwipeActionsConfiguration configurationWithActions:@[a]];
}

@end

#pragma mark - entry

static void showCB(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{ [[BtHTPNPanel shared] toggle]; });
}

__attribute__((constructor)) static void init(void) {
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, showCB,
            CFSTR("com.htpn.bthtpn.show"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        // khởi tạo sớm để BluetoothManager kịp đồng bộ danh sách thiết bị
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ BM(); [BtHTPNPanel shared]; });
    }
}
