// bthtpnpw — đọc mật khẩu Wi-Fi ĐÃ LƯU của chính máy này từ keychain (nhóm "apple").
// In mỗi mạng một dòng:  <SSID base64>\t<password base64>
#import <Foundation/Foundation.h>
#import <Security/Security.h>

static NSString *b64(NSString *s) { return [[s dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]; }

int main(void) {
    @autoreleasepool {
        NSArray *groups = @[@"apple", @"com.apple.wifi.shared"];
        NSMutableDictionary *out = [NSMutableDictionary new];
        for (NSString *g in groups) {
            NSDictionary *q = @{
                (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                (__bridge id)kSecAttrAccessGroup: g,
                (__bridge id)kSecAttrSynchronizable: (__bridge id)kSecAttrSynchronizableAny,
                (__bridge id)kSecReturnAttributes: @YES,
                (__bridge id)kSecReturnData: @YES,
                (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
            };
            CFTypeRef r = NULL;
            if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &r) != errSecSuccess || !r) continue;
            for (NSDictionary *it in (__bridge_transfer NSArray *)r) {
                NSString *acct = it[(__bridge id)kSecAttrAccount];
                NSData *data = it[(__bridge id)kSecValueData];
                if (!acct.length || !data.length) continue;
                NSString *pw = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                if (pw.length && !out[acct]) out[acct] = pw;
            }
        }
        for (NSString *ssid in out) printf("%s\t%s\n", b64(ssid).UTF8String, b64(out[ssid]).UTF8String);
        return 0;
    }
}
