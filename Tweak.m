// BtHTPN 1.8.2 — Bluetooth panel injected into SpringBoard
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <notify.h>
#import <dlfcn.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>
#import <Security/Security.h>
#import <spawn.h>
#import <sys/wait.h>
extern char **environ;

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

static NSUserDefaults *Prefs(void) {
    static NSUserDefaults *d; static dispatch_once_t t;
    dispatch_once(&t, ^{
        d = [[NSUserDefaults alloc] initWithSuiteName:@"com.htpn.bthtpn"];
        [d registerDefaults:@{@"notifyConnect": @YES, @"notifyLow": @YES, @"lowLevel": @20}];
    });
    return d;
}
static NSString *Nick(id d) { NSString *n = [Prefs() dictionaryForKey:@"nicknames"][DevAddr(d)]; return n.length ? n : nil; }
static NSString *DisplayName(id d) { return Nick(d) ?: DevName(d); }
static void SetNick(id d, NSString *n) {
    NSMutableDictionary *m = [[Prefs() dictionaryForKey:@"nicknames"] mutableCopy] ?: [NSMutableDictionary new];
    NSString *t = [n stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (t.length) m[DevAddr(d)] = t; else [m removeObjectForKey:DevAddr(d)];
    [Prefs() setObject:m forKey:@"nicknames"]; [Prefs() synchronize];
}
static int IntSel(id d, const char *sel) { return RESP(d, sel) ? MSG0(int, d, sel) : -1; }
// main level (-1 if unknown)
static int BatteryLevel(id d) {
    if (RESP(d, "supportsBatteryLevel") && !MSG0(BOOL, d, "supportsBatteryLevel")) return -1;
    int l = IntSel(d, "batteryLevel");
    return (l > 0 && l <= 100) ? l : -1;
}
// "Trái 80% · Phải 75% · Hộp 50%" for AirPods-like devices, else "Pin 80%"
static NSString *BatteryText(id d) {
    NSMutableArray *parts = [NSMutableArray new];
    int l = IntSel(d, "batteryLevelLeft"), r = IntSel(d, "batteryLevelRight"), c = IntSel(d, "batteryLevelCase");
    if (l > 0 && l <= 100) [parts addObject:[NSString stringWithFormat:@"Trái %d%%", l]];
    if (r > 0 && r <= 100) [parts addObject:[NSString stringWithFormat:@"Phải %d%%", r]];
    if (c > 0 && c <= 100) [parts addObject:[NSString stringWithFormat:@"Hộp %d%%", c]];
    if (parts.count) return [parts componentsJoinedByString:@" · "];
    int b = BatteryLevel(d);
    return b > 0 ? [NSString stringWithFormat:@"Pin %d%%", b] : nil;
}
static NSString *BatterySymbol(int lvl) {
    if (lvl <= 10) return @"battery.0";
    if (lvl <= 35) return @"battery.25";
    if (lvl <= 60) return @"battery.50";
    if (lvl <= 85) return @"battery.75";
    return @"battery.100";
}

#pragma mark - Banner (thông báo nhỏ dưới Dynamic Island)

@interface BtHTPNPassWindow : UIWindow
@end
@implementation BtHTPNPassWindow
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e { UIView *v = [super hitTest:p withEvent:e]; return (v == self || v == self.rootViewController.view) ? nil : v; }
@end

@interface BtHTPNBanner : NSObject
@property (nonatomic, strong) UIWindow *win;
@property (nonatomic, strong) UIView *pill;
@property (nonatomic) NSUInteger token;
+ (instancetype)shared;
- (void)showIcon:(NSString *)sym tint:(UIColor *)tint title:(NSString *)title subtitle:(NSString *)sub;
@end

@class BtHTPNPanel;
@interface BtHTPNPanel : UIViewController
+ (instancetype)shared;
- (void)toggle;
- (void)reload;
@end

@implementation BtHTPNBanner
+ (instancetype)shared { static BtHTPNBanner *b; static dispatch_once_t t; dispatch_once(&t, ^{ b = [BtHTPNBanner new]; }); return b; }

- (UIWindowScene *)scene {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class] && s.activationState == UISceneActivationStateForegroundActive) return (UIWindowScene *)s;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)s;
    return nil;
}

- (void)showIcon:(NSString *)sym tint:(UIColor *)tint title:(NSString *)title subtitle:(NSString *)sub {
    if (!self.win) {
        UIWindowScene *sc = [self scene];
        self.win = sc ? [[BtHTPNPassWindow alloc] initWithWindowScene:sc] : [[BtHTPNPassWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        self.win.windowLevel = UIWindowLevelStatusBar + 200;
        self.win.backgroundColor = UIColor.clearColor;
        UIViewController *vc = [UIViewController new]; vc.view.backgroundColor = UIColor.clearColor;
        self.win.rootViewController = vc;
    }
    [self.pill removeFromSuperview];
    self.win.frame = UIScreen.mainScreen.bounds;
    self.win.hidden = NO;

    CGFloat W = self.win.bounds.size.width, w = MIN(W - 24, 380), h = 64;
    CGFloat top = self.win.safeAreaInsets.top > 0 ? self.win.safeAreaInsets.top - 4 : 44;
    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake((W - w) / 2, top, w, h)];
    pill.backgroundColor = [UIColor colorWithWhite:0.04 alpha:0.97];
    pill.layer.cornerRadius = h / 2; pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.layer.shadowColor = UIColor.blackColor.CGColor; pill.layer.shadowOpacity = 0.35; pill.layer.shadowRadius = 14; pill.layer.shadowOffset = CGSizeMake(0, 6);

    UIView *circle = [[UIView alloc] initWithFrame:CGRectMake(10, 10, 44, 44)];
    circle.backgroundColor = [tint colorWithAlphaComponent:0.22]; circle.layer.cornerRadius = 22;
    UIImageView *ic = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:sym withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightSemibold]]];
    ic.tintColor = tint; ic.contentMode = UIViewContentModeCenter; ic.frame = circle.bounds;
    [circle addSubview:ic]; [pill addSubview:circle];

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(64, 12, w - 80, 21)];
    t.text = title; t.textColor = UIColor.whiteColor; t.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [pill addSubview:t];
    UILabel *st = [[UILabel alloc] initWithFrame:CGRectMake(64, 33, w - 80, 19)];
    st.text = sub; st.textColor = [UIColor colorWithWhite:1 alpha:0.6]; st.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [pill addSubview:st];

    [pill addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
    UISwipeGestureRecognizer *up = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)];
    up.direction = UISwipeGestureRecognizerDirectionUp; [pill addGestureRecognizer:up];

    [self.win.rootViewController.view addSubview:pill];
    self.pill = pill;
    pill.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.4, 0.4), CGAffineTransformMakeTranslation(0, -40));
    pill.alpha = 0;
    [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.6 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        pill.transform = CGAffineTransformIdentity; pill.alpha = 1;
    } completion:nil];
    NSUInteger tok = ++self.token;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (tok == self.token) [self dismiss]; });
}

- (void)tapped { [self dismiss]; [[BtHTPNPanel shared] toggle]; }

- (void)dismiss {
    UIView *pill = self.pill; if (!pill) return;
    self.pill = nil; self.token++;
    [UIView animateWithDuration:0.25 animations:^{
        pill.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.5, 0.5), CGAffineTransformMakeTranslation(0, -30)); pill.alpha = 0;
    } completion:^(BOOL _) { [pill removeFromSuperview]; if (!self.pill) self.win.hidden = YES; }];
}
@end

#pragma mark - Monitor (theo dõi kết nối & pin, chạy nền)

@interface BtHTPNMonitor : NSObject
@property (nonatomic, strong) NSMutableDictionary *known;     // addr -> device (đang kết nối)
@property (nonatomic, strong) NSMutableSet *warned;           // addr đã cảnh báo pin
@property (nonatomic) BOOL primed;
+ (instancetype)shared;
- (void)check;
@end

@implementation BtHTPNMonitor
+ (instancetype)shared { static BtHTPNMonitor *m; static dispatch_once_t t; dispatch_once(&t, ^{ m = [BtHTPNMonitor new]; }); return m; }

- (instancetype)init {
    if ((self = [super init])) {
        _known = [NSMutableDictionary new]; _warned = [NSMutableSet new];
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        for (NSString *n in @[@"BluetoothDeviceConnectSuccessNotification", @"BluetoothDeviceDisconnectSuccessNotification",
                              @"BluetoothConnectionStatusChangedNotification", @"BluetoothDeviceBatteryChangedNotification",
                              @"BluetoothPowerChangedNotification"])
            [nc addObserver:self selector:@selector(changed:) name:n object:nil];
        [NSTimer scheduledTimerWithTimeInterval:45 target:self selector:@selector(check) userInfo:nil repeats:YES];
        [self check];
        self.primed = YES;
    }
    return self;
}

- (void)changed:(NSNotification *)n {
    // đợi trạng thái ổn định (AirPods báo nhiều dịch vụ liên tiếp)
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(check) object:nil];
    dispatch_async(dispatch_get_main_queue(), ^{ [self performSelector:@selector(check) withObject:nil afterDelay:1.2]; });
}

- (void)check {
    id bm = BM();
    NSArray *conn = RESP(bm, "connectedDevices") ? MSG0(NSArray *, bm, "connectedDevices") : @[];
    NSMutableDictionary *now = [NSMutableDictionary new];
    for (id d in conn) if (DevAddr(d).length) now[DevAddr(d)] = d;
    BOOL notifyConn = [Prefs() boolForKey:@"notifyConnect"], notifyLow = [Prefs() boolForKey:@"notifyLow"];
    NSInteger low = [Prefs() integerForKey:@"lowLevel"] ?: 20;

    if (self.primed && notifyConn) {
        for (NSString *a in now) if (!self.known[a]) {
            id d = now[a]; NSString *bt = BatteryText(d);
            [[BtHTPNBanner shared] showIcon:@"headphones" tint:UIColor.systemBlueColor title:DisplayName(d)
                                   subtitle:bt ? [@"Đã kết nối · " stringByAppendingString:bt] : @"Đã kết nối"];
        }
        for (NSString *a in self.known) if (!now[a]) {
            [[BtHTPNBanner shared] showIcon:@"headphones" tint:UIColor.systemGrayColor title:DisplayName(self.known[a]) subtitle:@"Đã ngắt kết nối"];
        }
    }
    for (NSString *a in self.known) if (!now[a]) [self.warned removeObject:a];
    self.known = now;

    for (NSString *a in now) {
        id d = now[a]; int b = BatteryLevel(d);
        int l = IntSel(d, "batteryLevelLeft"), r = IntSel(d, "batteryLevelRight");
        int m = b; if (l > 0 && l <= 100) m = (m > 0 ? MIN(m, l) : l); if (r > 0 && r <= 100) m = (m > 0 ? MIN(m, r) : r);
        if (m <= 0) continue;
        if (m > low + 5) { [self.warned removeObject:a]; continue; }
        if (m <= low && ![self.warned containsObject:a] && notifyLow) {
            [self.warned addObject:a];
            [[BtHTPNBanner shared] showIcon:BatterySymbol(m) tint:UIColor.systemRedColor title:[NSString stringWithFormat:@"%@ sắp hết pin", DisplayName(d)]
                                   subtitle:BatteryText(d) ?: [NSString stringWithFormat:@"Còn %d%%", m]];
        }
    }
}
@end

#pragma mark - Wi-Fi (MobileWiFi)

typedef void *WFRef;
static void *WF(const char *n) {
    static void *h; static dispatch_once_t t;
    dispatch_once(&t, ^{ h = dlopen("/System/Library/PrivateFrameworks/MobileWiFi.framework/MobileWiFi", RTLD_LAZY); });
    return h ? dlsym(h, n) : NULL;
}
static WFRef WFManager(void) {
    static WFRef m;
    if (!m) {
        WFRef (*create)(CFAllocatorRef, int) = WF("WiFiManagerClientCreate");
        if (create) m = create(kCFAllocatorDefault, 0);
        void (*sched)(WFRef, CFRunLoopRef, CFStringRef) = WF("WiFiManagerClientScheduleWithRunLoop");
        if (m && sched) sched(m, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    }
    return m;
}
static WFRef WFDevice(void) {
    static WFRef d;
    if (!d) {
        WFRef m = WFManager(); CFArrayRef (*copy)(WFRef) = WF("WiFiManagerClientCopyDevices");
        if (m && copy) { CFArrayRef a = copy(m); if (a) { if (CFArrayGetCount(a)) d = (WFRef)CFRetain(CFArrayGetValueAtIndex(a, 0)); CFRelease(a); } }
    }
    return d;
}
static BOOL WFPowered(void) {
    WFRef m = WFManager();
    Boolean (*pw)(WFRef) = WF("WiFiManagerClientGetPower");
    return (m && pw) ? pw(m) : NO;
}
static void WFSetPower(BOOL on) {
    WFRef m = WFManager();
    void (*setp)(WFRef, CFStringRef, CFPropertyListRef) = WF("WiFiManagerClientSetProperty");
    if (m && setp) setp(m, CFSTR("AllowEnable"), on ? kCFBooleanTrue : kCFBooleanFalse);
    else { void (*pw)(WFRef, Boolean) = WF("WiFiManagerClientSetPower"); if (m && pw) pw(m, on); }
}
static NSString *WFSSID(id net) {
    CFStringRef (*f)(WFRef) = WF("WiFiNetworkGetSSID");
    return (net && f) ? (__bridge NSString *)f((__bridge WFRef)net) : nil;
}
static id WFProp(id net, NSString *k) {
    CFTypeRef (*f)(WFRef, CFStringRef) = WF("WiFiNetworkGetProperty");
    return (net && f) ? (__bridge id)f((__bridge WFRef)net, (__bridge CFStringRef)k) : nil;
}
static int WFRSSI(id net) { id v = WFProp(net, @"RSSI"); return [v isKindOfClass:NSNumber.class] ? [v intValue] : -100; }
static NSString *WFSecurity(id net) {
    Boolean (*wpa)(WFRef) = WF("WiFiNetworkIsWPA"), (*wep)(WFRef) = WF("WiFiNetworkIsWEP"), (*eap)(WFRef) = WF("WiFiNetworkIsEAP");
    WFRef n = (__bridge WFRef)net;
    if (eap && eap(n)) return @"Doanh nghiệp";
    if (wpa && wpa(n)) return @"WPA/WPA2";
    if (wep && wep(n)) return @"WEP";
    return nil;   // mạng mở
}
static id WFCurrent(void) {
    WFRef d = WFDevice(); WFRef (*f)(WFRef) = WF("WiFiDeviceClientCopyCurrentNetwork");
    return (d && f) ? CFBridgingRelease(f(d)) : nil;
}
static NSArray *WFKnown(void) {
    WFRef m = WFManager(); CFArrayRef (*f)(WFRef) = WF("WiFiManagerClientCopyNetworks");
    return (m && f) ? (CFBridgingRelease(f(m)) ?: @[]) : @[];
}
static id WFKnownNamed(NSString *ssid) { for (id n in WFKnown()) if ([WFSSID(n) isEqualToString:ssid]) return n; return nil; }
static NSString *WFIP(void) {
    struct ifaddrs *ifs = NULL; NSString *ip = nil;
    if (getifaddrs(&ifs) == 0) {
        for (struct ifaddrs *i = ifs; i; i = i->ifa_next)
            if (i->ifa_addr && i->ifa_addr->sa_family == AF_INET && !strcmp(i->ifa_name, "en0")) {
                char buf[INET_ADDRSTRLEN]; inet_ntop(AF_INET, &((struct sockaddr_in *)i->ifa_addr)->sin_addr, buf, sizeof buf);
                ip = @(buf); break;
            }
        freeifaddrs(ifs);
    }
    return ip;
}

// Cache mật khẩu Wi-Fi: SSID -> password, lấy từ chương trình phụ bthtpnpw (có quyền keychain).
static NSMutableDictionary *gPwCache;      // nil = chưa nạp
static NSString *HelperPath(void) {
    for (NSString *pre in @[@"/var/jb", @"/var/LIB", @""]) {
        NSString *pth = [pre stringByAppendingString:@"/usr/libexec/bthtpnpw"];
        if ([NSFileManager.defaultManager isExecutableFileAtPath:pth]) return pth;
    }
    return @"/var/jb/usr/libexec/bthtpnpw";
}
static void WFLoadPasswords(void (^done)(void)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary *m = [NSMutableDictionary new];
        {
            NSString *path = HelperPath();
            int fds[2]; NSMutableData *buf = [NSMutableData new];
            if (pipe(fds) == 0) {
                posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
                posix_spawn_file_actions_adddup2(&fa, fds[1], STDOUT_FILENO);
                posix_spawn_file_actions_addclose(&fa, fds[0]);
                posix_spawn_file_actions_addclose(&fa, fds[1]);
                const char *argv[] = { path.UTF8String, NULL };
                pid_t pid = 0;
                int rc = posix_spawn(&pid, path.UTF8String, &fa, NULL, (char *const *)argv, environ);
                posix_spawn_file_actions_destroy(&fa);
                close(fds[1]);
                if (rc == 0) {
                    char tmp[4096]; ssize_t n;
                    while ((n = read(fds[0], tmp, sizeof tmp)) > 0) [buf appendBytes:tmp length:n];
                    int st; waitpid(pid, &st, 0);
                }
                close(fds[0]);
            }
            for (NSString *line in [[[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"]) {
                NSArray *parts = [line componentsSeparatedByString:@"\t"];
                if (parts.count != 2) continue;
                NSData *sd = [[NSData alloc] initWithBase64EncodedString:parts[0] options:0];
                NSData *pd = [[NSData alloc] initWithBase64EncodedString:parts[1] options:0];
                NSString *ss = [[NSString alloc] initWithData:sd encoding:NSUTF8StringEncoding];
                NSString *pw = [[NSString alloc] initWithData:pd encoding:NSUTF8StringEncoding];
                if (ss.length && pw.length) m[ss] = pw;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ gPwCache = m; if (done) done(); });
    });
}
static NSString *WFPassword(NSString *ssid) {
    if (!ssid.length) return nil;
    if (gPwCache[ssid]) return gPwCache[ssid];
    // thử đọc trực tiếp (phòng khi process có quyền)
    NSDictionary *q = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccount: ssid,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef r = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &r) == errSecSuccess && r) {
        NSString *pw = [[NSString alloc] initWithData:(__bridge_transfer NSData *)r encoding:NSUTF8StringEncoding];
        if (pw.length) return pw;
    }
    return nil;
}

static NSString *WFQREscape(NSString *s) {
    NSMutableString *m = [s mutableCopy];
    for (NSString *ch in @[@"\\", @";", @",", @":", @"\""])
        [m replaceOccurrencesOfString:ch withString:[@"\\" stringByAppendingString:ch] options:0 range:NSMakeRange(0, m.length)];
    return m;
}
// Chuẩn QR Wi-Fi: WIFI:T:WPA;S:<ssid>;P:<pass>;;
static NSString *WFQRPayload(NSString *ssid, NSString *pw, NSString *sec) {
    NSString *t = sec ? ([sec isEqualToString:@"WEP"] ? @"WEP" : @"WPA") : @"nopass";
    return [NSString stringWithFormat:@"WIFI:T:%@;S:%@;P:%@;;", t, WFQREscape(ssid), WFQREscape(pw ?: @"")];
}
static UIImage *WFQRImage(NSString *payload, CGFloat side) {
    CIFilter *f = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [f setValue:[payload dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
    [f setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *ci = f.outputImage; if (!ci) return nil;
    CGFloat scale = side / ci.extent.size.width;
    ci = [ci imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
    static CIContext *ctx; if (!ctx) ctx = [CIContext contextWithOptions:nil];
    CGImageRef cg = [ctx createCGImage:ci fromRect:ci.extent];
    UIImage *img = [UIImage imageWithCGImage:cg]; CGImageRelease(cg);
    return img;
}

static void (^gScanDone)(NSArray *);
static void WFScanCB(WFRef dev, CFArrayRef res, int err, void *ctx) {
    NSArray *a = res ? [(__bridge NSArray *)res copy] : @[];
    dispatch_async(dispatch_get_main_queue(), ^{ if (gScanDone) { void (^b)(NSArray *) = gScanDone; gScanDone = nil; b(a); } });
}
static BOOL WFScan(void (^done)(NSArray *)) {
    WFRef d = WFDevice(); int (*f)(WFRef, CFDictionaryRef, void *, void *) = WF("WiFiDeviceClientScanAsync");
    if (!d || !f) return NO;
    gScanDone = [done copy];
    f(d, (__bridge CFDictionaryRef)@{}, (void *)WFScanCB, NULL);
    return YES;
}
static void (^gJoinDone)(BOOL);
static void WFJoinCB(WFRef dev, WFRef net, CFDictionaryRef info, int err, void *ctx) {
    dispatch_async(dispatch_get_main_queue(), ^{ if (gJoinDone) { void (^b)(BOOL) = gJoinDone; gJoinDone = nil; b(err == 0); } });
}
static BOOL WFJoin(id net, NSString *pw, void (^done)(BOOL)) {
    WFRef d = WFDevice(); int (*f)(WFRef, WFRef, void *, void *) = WF("WiFiDeviceClientAssociateAsync");
    if (!d || !f || !net) return NO;
    if (pw.length) { void (*setpw)(WFRef, CFStringRef) = WF("WiFiNetworkSetPassword"); if (!setpw) return NO; setpw((__bridge WFRef)net, (__bridge CFStringRef)pw); }
    gJoinDone = [done copy];
    f(d, (__bridge WFRef)net, (void *)WFJoinCB, NULL);
    return YES;
}
static void WFDisconnect(void) { WFRef d = WFDevice(); int (*f)(WFRef) = WF("WiFiDeviceClientDisassociate"); if (d && f) f(d); }
static void WFForget(id net) {
    WFRef m = WFManager(); void (*f)(WFRef, WFRef) = WF("WiFiManagerClientRemoveNetwork");
    id known = WFKnownNamed(WFSSID(net)) ?: net;
    if (m && f && known) f(m, (__bridge WFRef)known);
}
static CGFloat WFBarsValue(int rssi) { return rssi >= -60 ? 1.0 : (rssi >= -72 ? 0.66 : 0.33); }
static UIImage *WFSignalImage(int rssi, CGFloat pt) {
    UIImageSymbolConfiguration *c = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightSemibold];
    if (@available(iOS 16.0, *)) return [UIImage systemImageNamed:@"wifi" variableValue:WFBarsValue(rssi) withConfiguration:c];
    return [UIImage systemImageNamed:@"wifi" withConfiguration:c];
}

static void WFNetChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u);

#pragma mark - Panel

@interface BtHTPNPanel () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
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
@property (nonatomic) NSInteger mode;              // 0 = Bluetooth, 1 = Wi-Fi
@property (nonatomic, strong) UISegmentedControl *seg;
@property (nonatomic, strong) NSArray *wifiNets;
@property (nonatomic, strong) NSSet *wifiKnown;
@property (nonatomic, strong) id wifiCur;
@property (nonatomic, copy) NSString *wifiJoining;
@property (nonatomic) BOOL wifiScanning;
@property (nonatomic) NSUInteger ticks;
@property (nonatomic, strong) UIViewController *sheetVC;
@property (nonatomic, copy) NSString *sheetPassword;
@property (nonatomic) BOOL sheetRevealed;
@property (nonatomic, strong) NSArray *saved;       // @[@{@"ssid",@"pass",@"sec"}]
@property (nonatomic) BOOL savedReveal;
@property (nonatomic) BOOL pwLoading;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, copy) NSString *searchText;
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
        _mode = [Prefs() integerForKey:@"mode"] == 1 ? 1 : 0;
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, WFNetChanged,
            CFSTR("com.apple.system.config.network_change"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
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
    if (self.mode == 1) { [self wifiReload]; return; }
    if (self.mode == 2) { [self savedReload]; return; }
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
        [self toast:[NSString stringWithFormat:@"Không kết nối được %@", DisplayName(n.object)]];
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

- (void)scanTapped { if (self.mode == 2) { self.savedReveal = !self.savedReveal; [self reload]; } else if (self.mode == 1) [self wifiScan]; else [self setScan:!self.scanning]; }

- (void)updateScanButton {
    UIButtonConfiguration *c = self.scanBtn.configuration;
    if (self.mode == 2) {
        c.title = self.savedReveal ? @"Ẩn" : @"Hiện";
        c.image = [UIImage systemImageNamed:self.savedReveal ? @"eye.slash" : @"eye"];
        self.scanBtn.enabled = YES;
    } else if (self.mode == 1) {
        c.title = self.wifiScanning ? @"Đang quét" : @"Quét lại";
        c.image = [UIImage systemImageNamed:@"arrow.clockwise"];
        self.scanBtn.enabled = WFPowered() && !self.wifiScanning;
    } else {
        c.title = self.scanning ? @"Dừng quét" : @"Quét";
        c.image = [UIImage systemImageNamed:self.scanning ? @"stop.circle" : @"antenna.radiowaves.left.and.right"];
    }
    self.scanBtn.configuration = c;
}

#pragma mark actions

- (void)powerChanged:(UISwitch *)s {
    if (self.mode == 2) return;
    if (self.mode == 1) {
        WFSetPower(s.on);
        if (!s.on) { self.wifiNets = @[]; self.wifiCur = nil; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self reload]; if (s.on) [self wifiScan]; });
        return;
    }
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
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Quên “%@”?", DisplayName(d)] message:@"Bạn sẽ phải ghép đôi lại để dùng thiết bị này." preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Huỷ" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Quên thiết bị" style:UIAlertActionStyleDestructive handler:^(id _) {
        id bm = BM();
        SetNick(d, nil);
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

// Tự làm mới định kỳ cho BT/Wi-Fi, bỏ qua tab Đã lưu (tránh tắt bàn phím khi đang tìm kiếm).
- (void)tick { if (self.mode == 2) return; [self reload]; }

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
    self.timer = [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(tick) userInfo:nil repeats:YES];

    self.dim.alpha = 0; self.card.alpha = 0; self.card.transform = CGAffineTransformMakeScale(0.92, 0.92);
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.5 options:0 animations:^{
        self.dim.alpha = 1; self.card.alpha = 1; self.card.transform = CGAffineTransformIdentity;
    } completion:nil];
    [self applyMode];
    if (!gPwCache) WFLoadPasswords(nil);
    if (self.mode == 2) [self savedReload];
    else if (self.mode == 1) [self wifiScan];
    else if ([self powered]) [self setScan:YES];   // tự quét khi mở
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

    self.seg = [[UISegmentedControl alloc] initWithItems:@[@"Bluetooth", @"Wi‑Fi", @"Đã lưu"]];
    self.seg.selectedSegmentIndex = self.mode;
    self.seg.selectedSegmentTintColor = UIColor.systemBlueColor;
    [self.seg setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor, NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]} forState:UIControlStateNormal];
    [self.seg addTarget:self action:@selector(modeChanged:) forControlEvents:UIControlEventValueChanged];
    self.seg.tag = 16;
    [self.card addSubview:self.seg];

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

    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    self.searchBar.delegate = self;
    self.searchBar.placeholder = @"Tìm theo tên mạng";
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.barStyle = UIBarStyleBlack;
    self.searchBar.keyboardAppearance = UIKeyboardAppearanceDark;
    self.searchBar.tintColor = UIColor.systemBlueColor;
    self.searchBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;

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
    [self.card viewWithTag:16].frame = CGRectMake(18, 74, w - 36, 34);
    self.table.frame = CGRectMake(0, 114, w, h - 114);
}

- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; if (self.card) [self layoutCard]; }

#pragma mark Wi-Fi mode

- (void)applyMode {
    if (self.mode == 2) { if (self.table.tableHeaderView != self.searchBar) self.table.tableHeaderView = self.searchBar; }
    else { if (self.table.tableHeaderView) { [self.searchBar resignFirstResponder]; self.table.tableHeaderView = nil; } }
    UIImageView *logo = (UIImageView *)[self.card viewWithTag:11];
    UILabel *title = (UILabel *)[self.card viewWithTag:12];
    UIImageSymbolConfiguration *ic = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightBold];
    if (self.mode == 2) { logo.image = [UIImage systemImageNamed:@"key.horizontal.fill" withConfiguration:ic]; title.text = @"Mật khẩu Wi‑Fi"; }
    else if (self.mode == 1) { logo.image = [UIImage systemImageNamed:@"wifi" withConfiguration:ic]; title.text = @"Wi‑Fi"; }
    else { logo.image = [UIImage systemImageNamed:@"dot.radiowaves.left.and.right" withConfiguration:ic]; title.text = @"Bluetooth"; }
    self.seg.selectedSegmentIndex = self.mode;
    [self updateScanButton];
}

- (void)modeChanged:(UISegmentedControl *)sc {
    self.mode = sc.selectedSegmentIndex;
    [Prefs() setInteger:self.mode forKey:@"mode"];
    if (self.mode == 1 && self.scanning) [self setScan:NO];
    [self applyMode];
    [self.table setContentOffset:CGPointMake(0, -self.table.adjustedContentInset.top) animated:NO];
    [UIView transitionWithView:self.table duration:0.2 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{ [self reload]; } completion:nil];
    if (self.mode == 2) [self savedReload];
    else if (self.mode == 1) [self wifiScan];
    else if ([self powered]) [self setScan:YES];
}

- (void)wifiReload {
    BOOL on = WFPowered();
    [self.pwr setOn:on animated:YES];
    self.wifiCur = on ? WFCurrent() : nil;
    NSMutableSet *k = [NSMutableSet new]; for (id n in WFKnown()) if (WFSSID(n)) [k addObject:WFSSID(n)];
    self.wifiKnown = k;
    NSString *cur = WFSSID(self.wifiCur);
    self.subtitle.text = !on ? @"Đang tắt" : (cur ? [NSString stringWithFormat:@"Đang dùng “%@”", cur] : @"Chưa kết nối mạng nào");
    if (++self.ticks % 10 == 0 && on && !self.wifiScanning && !self.wifiJoining) [self wifiScan]; // quét lại mỗi ~20s
    [self updateScanButton];
    [self.table reloadData];
}

- (void)wifiScan {
    if (!WFPowered() || self.wifiScanning) { [self reload]; return; }
    self.wifiScanning = YES;
    BOOL ok = WFScan(^(NSArray *res) {
        NSMutableDictionary *best = [NSMutableDictionary new];
        for (id n in res) {
            NSString *ss = WFSSID(n); if (!ss.length) continue;      // bỏ mạng ẩn
            id old = best[ss]; if (!old || WFRSSI(n) > WFRSSI(old)) best[ss] = n;
        }
        self.wifiNets = [best.allValues sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
            BOOL ka = [self.wifiKnown containsObject:WFSSID(a)], kb = [self.wifiKnown containsObject:WFSSID(b)];
            if (ka != kb) return ka ? NSOrderedAscending : NSOrderedDescending;
            return WFRSSI(a) > WFRSSI(b) ? NSOrderedAscending : NSOrderedDescending;
        }];
        self.wifiScanning = NO;
        [self reload];
    });
    if (!ok) { self.wifiScanning = NO; [self toast:@"Không quét được Wi‑Fi trên máy này"]; }
    [self reload];
    // phòng khi callback không về
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (self.wifiScanning) { self.wifiScanning = NO; [self reload]; } });
}

- (NSArray *)wifiOthers {
    NSString *cur = WFSSID(self.wifiCur);
    NSMutableArray *a = [NSMutableArray new];
    for (id n in self.wifiNets) if (![WFSSID(n) isEqualToString:cur]) [a addObject:n];
    return a;
}

- (void)wifiJoin:(id)net password:(NSString *)pw {
    NSString *ss = WFSSID(net);
    self.wifiJoining = ss; [self reload];
    BOOL ok = WFJoin(net, pw, ^(BOOL success) {
        self.wifiJoining = nil;
        if (!success) [self toast:pw.length ? @"Sai mật khẩu hoặc không kết nối được" : [NSString stringWithFormat:@"Không kết nối được “%@”", ss]];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 800 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self reload]; });
    });
    if (!ok) { self.wifiJoining = nil; [self toast:@"Không hỗ trợ kết nối trên máy này"]; [self reload]; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if ([self.wifiJoining isEqualToString:ss]) { self.wifiJoining = nil; [self reload]; } });
}

- (void)wifiTapNetwork:(id)net {
    NSString *ss = WFSSID(net);
    if (self.wifiJoining) return;
    id known = WFKnownNamed(ss);
    if (known) { [self wifiJoin:known password:nil]; return; }
    if (!WFSecurity(net)) { [self wifiJoin:net password:nil]; return; }
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Nhập mật khẩu cho “%@”", ss] message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.secureTextEntry = YES; tf.placeholder = @"Mật khẩu"; tf.clearButtonMode = UITextFieldViewModeWhileEditing; }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Huỷ" style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *wac = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"Kết nối" style:UIAlertActionStyleDefault handler:^(id _) {
        NSString *pw = wac.textFields.firstObject.text;
        if (pw.length < 8 && [WFSecurity(net) isEqualToString:@"WPA/WPA2"]) { [self toast:@"Mật khẩu WPA cần ít nhất 8 ký tự"]; return; }
        [self wifiJoin:net password:pw];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)wifiShowDetail:(id)net {
    NSString *ss = WFSSID(net);
    NSString *sec = WFSecurity(net);
    NSString *pw = WFPassword(ss);
    [self showWifiCard:ss security:sec password:pw rssi:WFRSSI(net) connected:[ss isEqualToString:WFSSID(self.wifiCur)]];
}

- (void)wifiTapCurrent { if (self.wifiCur) [self wifiShowDetail:self.wifiCur]; }

// Thẻ chi tiết: SSID, mật khẩu (hiện/ẩn, sao chép), mã QR, ngắt/quên.
- (void)showWifiCard:(NSString *)ss security:(NSString *)sec password:(NSString *)pw rssi:(int)rssi connected:(BOOL)connected {
    UIViewController *vc = [UIViewController new];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
    UITapGestureRecognizer *bg = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissSheet:)];
    bg.cancelsTouchesInView = NO; [vc.view addGestureRecognizer:bg]; self.sheetVC = vc;

    CGFloat W = MIN(self.card.bounds.size.width - 40, 320), X = (self.view.bounds.size.width - W) / 2;
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(X, 0, W, 0)];
    box.backgroundColor = [UIColor colorWithWhite:0.1 alpha:1]; box.layer.cornerRadius = 24; box.layer.cornerCurve = kCACornerCurveContinuous; box.clipsToBounds = YES;
    CGFloat y = 22;
    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 26)];
    t.text = ss; t.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold]; t.textColor = UIColor.whiteColor; t.adjustsFontSizeToFitWidth = YES; t.minimumScaleFactor = 0.7;
    [box addSubview:t]; y += 30;
    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 18)];
    NSString *ip4 = connected ? WFIP() : nil;
    NSMutableArray *sb = [NSMutableArray arrayWithObject:(sec ?: @"Mạng mở")];
    if (rssi != 0) [sb addObject:[NSString stringWithFormat:@"%d dBm", rssi]];
    if (connected) [sb addObject:@"Đang kết nối"];
    if (ip4) [sb addObject:ip4];
    sub.text = [sb componentsJoinedByString:@" · "];
    sub.font = [UIFont systemFontOfSize:13]; sub.textColor = [UIColor colorWithWhite:1 alpha:0.5]; [box addSubview:sub]; y += 30;

    // QR
    NSString *payload = WFQRPayload(ss, pw, sec);
    UIImage *qr = WFQRImage(payload, 440);
    if (qr && (pw.length || !sec)) {
        CGFloat qs = 180;
        UIView *qrbg = [[UIView alloc] initWithFrame:CGRectMake((W - qs - 24) / 2, y, qs + 24, qs + 24)];
        qrbg.backgroundColor = UIColor.whiteColor; qrbg.layer.cornerRadius = 16;
        UIImageView *qi = [[UIImageView alloc] initWithFrame:CGRectMake(12, 12, qs, qs)];
        qi.image = qr; qi.layer.magnificationFilter = kCAFilterNearest; [qrbg addSubview:qi];
        [box addSubview:qrbg]; y += qs + 24 + 14;
        UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 16)];
        hint.text = @"Quét mã bằng Camera để vào mạng"; hint.textAlignment = NSTextAlignmentCenter;
        hint.font = [UIFont systemFontOfSize:12]; hint.textColor = [UIColor colorWithWhite:1 alpha:0.45]; [box addSubview:hint]; y += 24;
    }

    // Password row
    UIView *pr = [[UIView alloc] initWithFrame:CGRectMake(16, y, W - 32, 48)];
    pr.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08]; pr.layer.cornerRadius = 12;
    UILabel *pl = [[UILabel alloc] initWithFrame:CGRectMake(14, 0, W - 32 - 92, 48)];
    pl.font = [UIFont monospacedSystemFontOfSize:16 weight:UIFontWeightMedium]; pl.textColor = UIColor.whiteColor;
    if (pw.length) { pl.text = @"••••••••"; self.sheetPassword = pw; }
    else { pl.text = sec ? @"Chưa lấy được mật khẩu" : @"Mạng mở (không mật khẩu)"; pl.font = [UIFont systemFontOfSize:14]; pl.textColor = [UIColor colorWithWhite:1 alpha:0.45]; }
    pl.tag = 71; [pr addSubview:pl];
    if (pw.length) {
        self.sheetRevealed = NO;
        UIButton *eye = [UIButton buttonWithType:UIButtonTypeSystem]; eye.frame = CGRectMake(W - 32 - 84, 8, 32, 32); eye.tag = 72;
        [eye setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal]; eye.tintColor = UIColor.systemBlueColor;
        [eye addTarget:self action:@selector(toggleReveal:) forControlEvents:UIControlEventTouchUpInside]; [pr addSubview:eye];
        UIButton *copy = [UIButton buttonWithType:UIButtonTypeSystem]; copy.frame = CGRectMake(W - 32 - 44, 8, 32, 32);
        [copy setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal]; copy.tintColor = UIColor.systemBlueColor;
        [copy addTarget:self action:@selector(copyPassword) forControlEvents:UIControlEventTouchUpInside]; [pr addSubview:copy];
    }
    [box addSubview:pr]; y += 48 + 14;

    // actions
    if (connected) {
        UIButton *dis = [self sheetButton:@"Ngắt kết nối" color:UIColor.systemOrangeColor frame:CGRectMake(16, y, W - 32, 44)];
        [dis addTarget:self action:@selector(sheetDisconnect) forControlEvents:UIControlEventTouchUpInside]; [box addSubview:dis]; y += 52;
    }
    UIButton *forget = [self sheetButton:@"Quên mạng này" color:UIColor.systemRedColor frame:CGRectMake(16, y, W - 32, 44)];
    objc_setAssociatedObject(forget, "ss", ss, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [forget addTarget:self action:@selector(sheetForget:) forControlEvents:UIControlEventTouchUpInside]; [box addSubview:forget]; y += 52 + 8;

    box.frame = CGRectMake(X, (self.view.bounds.size.height - (y)) / 2, W, y);
    [vc.view addSubview:box];
    box.transform = CGAffineTransformMakeScale(0.9, 0.9); box.alpha = 0;
    [self presentViewController:vc animated:NO completion:^{
        [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.5 options:0 animations:^{ box.transform = CGAffineTransformIdentity; box.alpha = 1; } completion:nil];
    }];
}

- (UIButton *)sheetButton:(NSString *)title color:(UIColor *)color frame:(CGRect)f {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem]; b.frame = f;
    [b setTitle:title forState:UIControlStateNormal]; [b setTitleColor:color forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    b.backgroundColor = [color colorWithAlphaComponent:0.14]; b.layer.cornerRadius = 12;
    return b;
}
- (void)dismissSheet:(UITapGestureRecognizer *)g {
    if ([g.view hitTest:[g locationInView:g.view] withEvent:nil] != g.view) return;
    [self.sheetVC dismissViewControllerAnimated:YES completion:nil];
}
- (void)toggleReveal:(UIButton *)b {
    self.sheetRevealed = !self.sheetRevealed;
    UILabel *pl = (UILabel *)[b.superview viewWithTag:71];
    pl.text = self.sheetRevealed ? self.sheetPassword : @"••••••••";
    [b setImage:[UIImage systemImageNamed:self.sheetRevealed ? @"eye.slash" : @"eye"] forState:UIControlStateNormal];
}
- (void)copyPassword { if (self.sheetPassword) { UIPasteboard.generalPasteboard.string = self.sheetPassword; [self toast:@"Đã sao chép mật khẩu"]; } }
- (void)sheetDisconnect { WFDisconnect(); [self.sheetVC dismissViewControllerAnimated:YES completion:nil]; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self reload]; }); }
- (void)sheetForget:(UIButton *)b {
    NSString *ss = objc_getAssociatedObject(b, "ss");
    id net = WFKnownNamed(ss) ?: ([ss isEqualToString:WFSSID(self.wifiCur)] ? self.wifiCur : nil);
    if (net) { WFForget(net); if ([ss isEqualToString:WFSSID(self.wifiCur)]) WFDisconnect(); }
    [self.sheetVC dismissViewControllerAnimated:YES completion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self reload]; });
}

// --- bảng Wi-Fi: 0 = nguồn, 1 = mạng hiện tại, 2 = mạng xung quanh
- (NSInteger)wfSections { return WFPowered() ? 3 : 1; }
- (NSInteger)wfRows:(NSInteger)s { if (s == 0 || s == 1) return 1; return MAX(1, (NSInteger)[self wifiOthers].count); }

- (UIView *)wfHeader:(NSInteger)s tableView:(UITableView *)tv {
    if (s == 0) return nil;
    UIView *v = [UIView new];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(20, 8, 220, 20)];
    l.text = s == 1 ? @"MẠNG ĐANG DÙNG" : @"MẠNG XUNG QUANH";
    l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]; l.textColor = [UIColor colorWithWhite:1 alpha:0.5];
    [v addSubview:l];
    if (s == 2) {
        [self.scanBtn sizeToFit];
        CGFloat bw = MAX(self.scanBtn.bounds.size.width, 96);
        self.scanBtn.frame = CGRectMake(tv.bounds.size.width - bw - 20, 2, bw, 30);
        [v addSubview:self.scanBtn];
        if (self.wifiScanning) {
            UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            sp.color = [UIColor colorWithWhite:1 alpha:0.6]; sp.transform = CGAffineTransformMakeScale(0.75, 0.75);
            [l sizeToFit]; sp.center = CGPointMake(CGRectGetMaxX(l.frame) + 16, 18); [sp startAnimating]; [v addSubview:sp];
        }
    }
    return v;
}

- (UITableViewCell *)wfCell:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    c.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
    c.textLabel.textColor = UIColor.whiteColor; c.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    c.detailTextLabel.font = [UIFont systemFontOfSize:13]; c.detailTextLabel.textColor = [UIColor colorWithWhite:1 alpha:0.5];
    UIView *sel = [UIView new]; sel.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; c.selectedBackgroundView = sel;

    if (ip.section == 0) {
        BOOL on = WFPowered();
        c.textLabel.text = @"Wi‑Fi"; c.detailTextLabel.text = on ? @"Đang bật" : @"Đang tắt";
        c.imageView.image = [UIImage systemImageNamed:@"power"]; c.imageView.tintColor = on ? UIColor.systemBlueColor : UIColor.systemGrayColor;
        c.accessoryView = self.pwr; c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    }
    if (ip.section == 1) {
        id cur = self.wifiCur;
        if (!cur) {
            c.textLabel.text = self.wifiJoining ? [NSString stringWithFormat:@"Đang kết nối “%@”…", self.wifiJoining] : @"Chưa kết nối mạng nào";
            c.textLabel.font = [UIFont systemFontOfSize:15]; c.textLabel.textColor = [UIColor colorWithWhite:1 alpha:0.45];
            c.selectionStyle = UITableViewCellSelectionStyleNone;
            if (self.wifiJoining) { UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium]; sp.color = UIColor.whiteColor; [sp startAnimating]; c.accessoryView = sp; }
            return c;
        }
        int rssi = WFRSSI(cur);
        c.textLabel.text = WFSSID(cur);
        c.detailTextLabel.text = [NSString stringWithFormat:@"Đã kết nối · %d dBm", rssi];
        c.detailTextLabel.textColor = UIColor.systemGreenColor;
        c.imageView.image = WFSignalImage(rssi, 18); c.imageView.tintColor = UIColor.systemBlueColor;
        UIImageView *info = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"info.circle"]];
        info.tintColor = UIColor.systemBlueColor; c.accessoryView = info;
        return c;
    }
    NSArray *list = [self wifiOthers];
    if (!list.count) {
        c.textLabel.text = self.wifiScanning ? @"Đang tìm mạng…" : @"Không thấy mạng nào";
        c.textLabel.font = [UIFont systemFontOfSize:15]; c.textLabel.textColor = [UIColor colorWithWhite:1 alpha:0.45];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        return c;
    }
    id n = list[ip.row]; NSString *ss = WFSSID(n); int rssi = WFRSSI(n);
    BOOL known = [self.wifiKnown containsObject:ss];
    NSString *sec = WFSecurity(n);
    c.textLabel.text = ss;
    NSMutableArray *bits = [NSMutableArray new];
    if (known) [bits addObject:@"Đã lưu"];
    [bits addObject:sec ?: @"Mạng mở"];
    [bits addObject:[NSString stringWithFormat:@"%d dBm", rssi]];
    c.detailTextLabel.text = [bits componentsJoinedByString:@" · "];
    if (known) c.detailTextLabel.textColor = [UIColor colorWithRed:0.45 green:0.75 blue:1 alpha:0.9];
    c.imageView.image = WFSignalImage(rssi, 18); c.imageView.tintColor = [UIColor colorWithWhite:1 alpha:0.75];

    if ([self.wifiJoining isEqualToString:ss]) {
        UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        sp.color = UIColor.whiteColor; [sp startAnimating]; c.accessoryView = sp;
    } else if (sec && !known) {
        UIImageView *lock = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
        lock.tintColor = [UIColor colorWithWhite:1 alpha:0.45]; c.accessoryView = lock;
    }
    return c;
}

#pragma mark Saved passwords mode

- (NSArray *)savedShown {
    if (!self.searchText.length) return self.saved ?: @[];
    NSString *q = self.searchText;
    NSMutableArray *a = [NSMutableArray new];
    for (NSDictionary *r in self.saved)
        if ([r[@"ssid"] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) [a addObject:r];
    return a;
}

- (BOOL)searchBarShouldBeginEditing:(UISearchBar *)sb { [self.win makeKeyAndVisible]; return YES; }
- (void)searchBarTextDidBeginEditing:(UISearchBar *)sb {
    [self.win makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self floatBelowKeyboard]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self floatBelowKeyboard]; });
}
- (void)searchBarTextDidEndEditing:(UISearchBar *)sb { self.win.windowLevel = UIWindowLevelAlert + 100; }

// Hạ cửa sổ bảng xuống ngay dưới cửa sổ bàn phím để bàn phím không bị che.
- (void)floatBelowKeyboard {
    UIWindowLevel minK = CGFLOAT_MAX;
    NSMutableArray *wins = [NSMutableArray new];
    if (self.win.windowScene) [wins addObjectsFromArray:self.win.windowScene.windows];
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes)
        if ([sc isKindOfClass:UIWindowScene.class]) [wins addObjectsFromArray:((UIWindowScene *)sc).windows];
    for (UIWindow *w in wins) {
        if (w == self.win) continue;
        NSString *cn = NSStringFromClass(w.class);
        if ([cn containsString:@"Keyboard"] || [cn containsString:@"TextEffects"] || [cn containsString:@"InputSetHost"])
            minK = MIN(minK, w.windowLevel);
    }
    if (minK != CGFLOAT_MAX && self.win.windowLevel >= minK) self.win.windowLevel = minK - 1;
}
- (void)searchBar:(UISearchBar *)sb textDidChange:(NSString *)text { self.searchText = text; [self.table reloadData]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)sb { [sb resignFirstResponder]; }
- (void)searchBarCancelButtonClicked:(UISearchBar *)sb { sb.text = @""; self.searchText = @""; [sb resignFirstResponder]; [self.table reloadData]; }

- (void)savedReload {
    [self updateScanButton];
    if (!gPwCache && !self.pwLoading) {        // nạp mật khẩu lần đầu
        self.pwLoading = YES;
        self.subtitle.text = @"Đang đọc mật khẩu…";
        WFLoadPasswords(^{ self.pwLoading = NO; if (self.mode == 2) [self savedReload]; });
    }
    NSMutableArray *rows = [NSMutableArray new];
    NSMutableSet *seen = [NSMutableSet new];
    for (id n in WFKnown()) {
        NSString *ss = WFSSID(n);
        if (!ss.length || [seen containsObject:ss]) continue;
        [seen addObject:ss];
        [rows addObject:@{@"ssid": ss, @"pass": WFPassword(ss) ?: @"", @"sec": WFSecurity(n) ?: @""}];
    }
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"ssid"] localizedCaseInsensitiveCompare:b[@"ssid"]]; }];
    self.saved = rows;
    self.subtitle.text = rows.count ? [NSString stringWithFormat:@"%lu mạng đã lưu", (unsigned long)rows.count] : @"Chưa có mạng nào được lưu";
    [self.table reloadData];
}

- (UIView *)savedHeader:(UITableView *)tv {
    UIView *v = [UIView new];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(20, 8, 220, 20)];
    l.text = @"ĐÃ LƯU TRÊN MÁY NÀY"; l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]; l.textColor = [UIColor colorWithWhite:1 alpha:0.5];
    [v addSubview:l];
    [self.scanBtn sizeToFit];
    CGFloat bw = MAX(self.scanBtn.bounds.size.width, 84);
    self.scanBtn.frame = CGRectMake(tv.bounds.size.width - bw - 20, 2, bw, 30);
    [v addSubview:self.scanBtn];
    return v;
}

- (UITableViewCell *)savedCell:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    c.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
    c.textLabel.textColor = UIColor.whiteColor; c.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    c.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    c.detailTextLabel.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    UIView *sel = [UIView new]; sel.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; c.selectedBackgroundView = sel;
    NSArray *list = [self savedShown];
    if (!list.count) {
        c.textLabel.text = self.searchText.length ? @"Không tìm thấy mạng nào" : @"Chưa có mạng nào được lưu";
        c.textLabel.font = [UIFont systemFontOfSize:15]; c.textLabel.textColor = [UIColor colorWithWhite:1 alpha:0.45];
        c.selectionStyle = UITableViewCellSelectionStyleNone; return c;
    }
    NSDictionary *r = list[ip.row];
    NSString *pass = r[@"pass"];
    c.textLabel.text = r[@"ssid"];
    c.imageView.image = [UIImage systemImageNamed:@"wifi" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold]];
    c.imageView.tintColor = [UIColor colorWithWhite:1 alpha:0.6];
    if (!pass.length) { c.detailTextLabel.text = @"Chưa lấy được mật khẩu"; c.detailTextLabel.textColor = [UIColor colorWithWhite:1 alpha:0.35]; }
    else c.detailTextLabel.text = self.savedReveal ? pass : @"••••••••";
    UIImageView *qr = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"qrcode" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightSemibold]]];
    qr.tintColor = UIColor.systemBlueColor; c.accessoryView = qr;
    return c;
}

#pragma mark table

// 0 = nguồn, 1 = của tôi, 2 = xung quanh, 3 = tuỳ chọn
- (NSInteger)kind:(NSInteger)s { return [self powered] ? s : (s == 0 ? 0 : 3); }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { if (self.mode == 2) return 1; if (self.mode == 1) return [self wfSections]; return [self powered] ? 4 : 2; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)sec {
    if (self.mode == 2) return MAX(1, (NSInteger)[self savedShown].count);
    if (self.mode == 1) return [self wfRows:sec];
    NSInteger s = [self kind:sec];
    if (s == 0) return 1;
    if (s == 3) return 3;
    if (s == 1) return MAX(1, (NSInteger)self.paired.count);
    return MAX(1, (NSInteger)self.nearby.count);
}

- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)sec {
    if (self.mode == 2) return [self savedHeader:tv];
    if (self.mode == 1) return [self wfHeader:sec tableView:tv];
    NSInteger s = [self kind:sec];
    if (s == 0) return nil;
    UIView *v = [UIView new];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(20, 8, 220, 20)];
    l.text = s == 1 ? @"THIẾT BỊ CỦA TÔI" : (s == 2 ? @"THIẾT BỊ XUNG QUANH" : @"TUỲ CHỌN");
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

- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)sec { if (self.mode == 2) return 36; if (self.mode == 1) return sec == 0 ? 4 : 36; return [self kind:sec] == 0 ? 4 : 36; }

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)sec {
    if (self.mode == 2) return self.saved.count ? @"Mật khẩu của chính các mạng máy này đã lưu. Chạm để xem QR / sao chép, bấm “Hiện” để xem hết." : nil;
    if (self.mode == 1) return sec == 2 ? @"Chạm để kết nối. Vuốt trái mạng đã lưu để xem mật khẩu/QR hoặc quên. Chạm mạng đang dùng để xem chi tiết." : nil;
    NSInteger s = [self kind:sec];
    if (s == 1 && self.paired.count) return @"Vuốt trái một thiết bị để đổi tên hoặc quên.";
    if (s == 2) return @"Đặt tai nghe/loa vào chế độ ghép đôi để thấy ở đây.";
    if (s == 3) return @"Thông báo hiện dưới Dynamic Island, chạm vào để mở BtHTPN.";
    return nil;
}

- (void)prefSwitch:(UISwitch *)sw { [Prefs() setBool:sw.on forKey:sw.tag == 1 ? @"notifyConnect" : @"notifyLow"]; [Prefs() synchronize]; [self.table reloadData]; }
- (void)levelChanged:(UISegmentedControl *)sc { [Prefs() setInteger:(sc.selectedSegmentIndex + 1) * 10 forKey:@"lowLevel"]; [Prefs() synchronize]; [[BtHTPNMonitor shared] check]; }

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

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)rip {
    if (self.mode == 2) return [self savedCell:rip];
    if (self.mode == 1) return [self wfCell:rip];
    NSIndexPath *ip = [NSIndexPath indexPathForRow:rip.row inSection:[self kind:rip.section]];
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
    if (ip.section == 3) {
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        c.imageView.tintColor = UIColor.systemOrangeColor;
        if (ip.row < 2) {
            BOOL conn = ip.row == 0;
            c.textLabel.text = conn ? @"Báo khi kết nối/ngắt" : @"Cảnh báo pin yếu";
            c.detailTextLabel.text = conn ? @"Kèm % pin thiết bị" : @"Báo một lần mỗi khi tụt dưới ngưỡng";
            c.imageView.image = [UIImage systemImageNamed:conn ? @"bell.badge.fill" : @"battery.25"];
            c.imageView.tintColor = conn ? UIColor.systemOrangeColor : UIColor.systemRedColor;
            UISwitch *sw = [UISwitch new]; sw.tag = conn ? 1 : 2; sw.onTintColor = UIColor.systemBlueColor;
            sw.on = [Prefs() boolForKey:conn ? @"notifyConnect" : @"notifyLow"];
            [sw addTarget:self action:@selector(prefSwitch:) forControlEvents:UIControlEventValueChanged];
            c.accessoryView = sw;
        } else {
            c.textLabel.text = @"Ngưỡng pin yếu";
            c.imageView.image = [UIImage systemImageNamed:@"slider.horizontal.3"];
            UISegmentedControl *sc = [[UISegmentedControl alloc] initWithItems:@[@"10%", @"20%", @"30%"]];
            NSInteger lv = [Prefs() integerForKey:@"lowLevel"];
            sc.selectedSegmentIndex = MAX(0, MIN(2, lv / 10 - 1));
            sc.enabled = [Prefs() boolForKey:@"notifyLow"];
            [sc addTarget:self action:@selector(levelChanged:) forControlEvents:UIControlEventValueChanged];
            sc.frame = CGRectMake(0, 0, 150, 30);
            c.accessoryView = sc;
        }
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

    c.textLabel.text = DisplayName(d);
    UIImageSymbolConfiguration *ic = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium];
    c.imageView.image = [UIImage systemImageNamed:[self symbolFor:d] withConfiguration:ic] ?: [UIImage systemImageNamed:@"wave.3.right" withConfiguration:ic];
    c.imageView.tintColor = conn ? UIColor.systemBlueColor : [UIColor colorWithWhite:1 alpha:0.6];

    if (ip.section == 1) {
        if (pending) c.detailTextLabel.text = conn ? @"Đang ngắt kết nối…" : @"Đang kết nối…";
        else if (conn) {
            NSMutableAttributedString *s = [[NSMutableAttributedString alloc] initWithString:@"Đã kết nối"
                attributes:@{NSForegroundColorAttributeName: UIColor.systemGreenColor}];
            NSString *bt = BatteryText(d); int lvl = BatteryLevel(d);
            if (bt) {
                UIColor *bc = (lvl > 0 && lvl <= [Prefs() integerForKey:@"lowLevel"]) ? UIColor.systemRedColor : [UIColor colorWithWhite:1 alpha:0.75];
                NSTextAttachment *att = [NSTextAttachment new];
                att.image = [[UIImage systemImageNamed:BatterySymbol(lvl > 0 ? lvl : 100)] imageWithTintColor:bc renderingMode:UIImageRenderingModeAlwaysOriginal];
                att.bounds = CGRectMake(0, -2, 20, 10);
                [s appendAttributedString:[[NSAttributedString alloc] initWithString:@"   "]];
                [s appendAttributedString:[NSAttributedString attributedStringWithAttachment:att]];
                [s appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:bt] attributes:@{NSForegroundColorAttributeName: bc}]];
            }
            c.detailTextLabel.attributedText = s;
        } else c.detailTextLabel.text = @"Chưa kết nối";
        if (Nick(d)) {
            c.detailTextLabel.numberOfLines = 2;
            NSMutableAttributedString *ds = [c.detailTextLabel.attributedText mutableCopy] ?: [[NSMutableAttributedString alloc] initWithString:c.detailTextLabel.text ?: @""];
            [ds appendAttributedString:[[NSAttributedString alloc] initWithString:[@"\n" stringByAppendingString:DevName(d)]
                attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:11], NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.35]}]];
            c.detailTextLabel.attributedText = ds;
        }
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

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)rip {
    if (self.mode == 2) return 60;
    if (self.mode == 1) return 60;
    NSInteger s = [self kind:rip.section];
    if (s == 1 && rip.row < (NSInteger)self.paired.count && Nick(self.paired[rip.row])) return 72;
    return 60;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)rip {
    [tv deselectRowAtIndexPath:rip animated:YES];
    if (self.mode == 2) {
        [self.searchBar resignFirstResponder];
        NSArray *list = [self savedShown];
        if (rip.row < (NSInteger)list.count) {
            NSDictionary *r = list[rip.row];
            NSString *cur = WFSSID(self.wifiCur);
            [self showWifiCard:r[@"ssid"] security:([r[@"sec"] length] ? r[@"sec"] : nil) password:([r[@"pass"] length] ? r[@"pass"] : nil) rssi:0 connected:[r[@"ssid"] isEqualToString:cur]];
        }
        return;
    }
    if (self.mode == 1) {
        if (rip.section == 1) [self wifiTapCurrent];
        else if (rip.section == 2 && rip.row < (NSInteger)[self wifiOthers].count) [self wifiTapNetwork:[self wifiOthers][rip.row]];
        return;
    }
    NSIndexPath *ip = [NSIndexPath indexPathForRow:rip.row inSection:[self kind:rip.section]];
    if (ip.section == 1 && ip.row < (NSInteger)self.paired.count) [self toggleDevice:self.paired[ip.row]];
    else if (ip.section == 2 && ip.row < (NSInteger)self.nearby.count) [self pairDevice:self.nearby[ip.row]];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tv trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    if (self.mode == 2) {
        NSArray *list = [self savedShown];
        if (ip.row >= (NSInteger)list.count) return nil;
        NSString *ss = list[ip.row][@"ssid"];
        UIContextualAction *f = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Quên"
            handler:^(UIContextualAction *x, UIView *v, void (^done)(BOOL)) { done(YES); id net = WFKnownNamed(ss); if (net) WFForget(net); [self reload]; }];
        f.image = [UIImage systemImageNamed:@"trash"];
        return [UISwipeActionsConfiguration configurationWithActions:@[f]];
    }
    if (self.mode == 1) {
        if (ip.section != 2 || ip.row >= (NSInteger)[self wifiOthers].count) return nil;
        id n = [self wifiOthers][ip.row];
        if (![self.wifiKnown containsObject:WFSSID(n)]) return nil;
        UIContextualAction *f = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Quên"
            handler:^(UIContextualAction *x, UIView *v, void (^done)(BOOL)) { done(YES); WFForget(n); [self reload]; }];
        f.image = [UIImage systemImageNamed:@"trash"];
        UIContextualAction *info = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"Chi tiết"
            handler:^(UIContextualAction *x, UIView *v, void (^done)(BOOL)) { done(YES); [self wifiShowDetail:n]; }];
        info.image = [UIImage systemImageNamed:@"qrcode"]; info.backgroundColor = UIColor.systemBlueColor;
        UISwipeActionsConfiguration *cfg = [UISwipeActionsConfiguration configurationWithActions:@[f, info]];
        cfg.performsFirstActionWithFullSwipe = NO;
        return cfg;
    }
    if ([self kind:ip.section] != 1 || ip.row >= (NSInteger)self.paired.count) return nil;
    id d = self.paired[ip.row];
    UIContextualAction *a = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:@"Quên"
        handler:^(UIContextualAction *x, UIView *v, void (^done)(BOOL)) { done(YES); [self forget:d]; }];
    a.image = [UIImage systemImageNamed:@"trash"];
    UIContextualAction *r = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"Đổi tên"
        handler:^(UIContextualAction *x, UIView *v, void (^done)(BOOL)) { done(YES); [self renameDevice:d]; }];
    r.image = [UIImage systemImageNamed:@"pencil"]; r.backgroundColor = UIColor.systemBlueColor;
    UISwipeActionsConfiguration *cfg = [UISwipeActionsConfiguration configurationWithActions:@[a, r]];
    cfg.performsFirstActionWithFullSwipe = NO;
    return cfg;
}

- (void)renameDevice:(id)d {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Đổi tên hiển thị"
        message:[NSString stringWithFormat:@"Tên gốc: %@\nĐể trống để dùng lại tên gốc.", DevName(d)] preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = Nick(d); tf.placeholder = DevName(d);
        tf.clearButtonMode = UITextFieldViewModeWhileEditing; tf.autocapitalizationType = UITextAutocapitalizationTypeSentences;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Huỷ" style:UIAlertActionStyleCancel handler:nil]];
    if (Nick(d)) [ac addAction:[UIAlertAction actionWithTitle:@"Dùng tên gốc" style:UIAlertActionStyleDestructive handler:^(id _) { SetNick(d, nil); [self reload]; }]];
    __weak UIAlertController *wac = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(id _) { SetNick(d, wac.textFields.firstObject.text); [self reload]; }]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end

#pragma mark - entry

static void WFNetChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{ [[BtHTPNPanel shared] reload]; });
}

static void showCB(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
    dispatch_async(dispatch_get_main_queue(), ^{ [[BtHTPNPanel shared] toggle]; });
}

__attribute__((constructor)) static void init(void) {
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, showCB,
            CFSTR("com.htpn.bthtpn.show"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        // khởi tạo sớm để BluetoothManager kịp đồng bộ danh sách thiết bị
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ BM(); [BtHTPNPanel shared]; [BtHTPNMonitor shared]; });
    }
}
