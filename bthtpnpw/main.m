// bthtpnpw — đọc mật khẩu Wi-Fi ĐÃ LƯU của chính máy này từ keychain.
// Dòng dữ liệu:  <SSID base64>\t<password base64>
// Dòng chẩn đoán bắt đầu bằng '#'  (tweak bỏ qua các dòng này).
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <unistd.h>

static NSString *b64(NSString *s) { return [[s dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]; }

// Chạy một truy vấn keychain, gộp kết quả vào out, in dòng chẩn đoán.
static void tryQuery(NSString *label, NSDictionary *q, NSMutableDictionary *out) {
    CFTypeRef r = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &r);
    NSInteger added = 0, total = 0;
    if (st == errSecSuccess && r) {
        NSArray *items = (__bridge_transfer NSArray *)r;
        total = items.count;
        for (NSDictionary *it in items) {
            if (![it isKindOfClass:NSDictionary.class]) continue;
            NSString *acct = it[(__bridge id)kSecAttrAccount];
            NSData *data = it[(__bridge id)kSecValueData];
            if (!acct.length || !data.length) continue;
            NSString *pw = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (pw.length && !out[acct]) { out[acct] = pw; added++; }
        }
    }
    fprintf(stderr, "# %-28s status=%-6d items=%-4ld moi=%ld\n", label.UTF8String, (int)st, (long)total, (long)added);
}

int main(void) {
    @autoreleasepool {
        fprintf(stderr, "# bthtpnpw: uid=%d euid=%d\n", getuid(), geteuid());
        NSMutableDictionary *out = [NSMutableDictionary new];

        NSArray *groups = @[@"apple", @"com.apple.wifi.shared", @"com.apple.wifi"];
        for (NSString *g in groups) {
            tryQuery([@"genp agrp=" stringByAppendingString:g], @{
                (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                (__bridge id)kSecAttrAccessGroup: g,
                (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
                (__bridge id)kSecReturnAttributes: @YES,
                (__bridge id)kSecReturnData: @YES,
                (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
            }, out);
        }
        // service AirPort, không giới hạn nhóm
        tryQuery(@"genp svce=AirPort", @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService: @"AirPort",
            (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
            (__bridge id)kSecReturnAttributes: @YES,
            (__bridge id)kSecReturnData: @YES,
            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
        }, out);
        // không giới hạn nhóm/dịch vụ (những gì tiến trình này thấy được)
        tryQuery(@"genp (mac dinh)", @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
            (__bridge id)kSecReturnAttributes: @YES,
            (__bridge id)kSecReturnData: @YES,
            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
        }, out);

        fprintf(stderr, "# TONG: %lu mat khau\n", (unsigned long)out.count);
        for (NSString *ssid in out) printf("%s\t%s\n", b64(ssid).UTF8String, b64(out[ssid]).UTF8String);
        return 0;
    }
}
