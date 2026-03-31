#import "FRPrefsSupport.h"
#import <objc/message.h>
#include <notify.h>
#include "FRCommon.h"
#import "FRLoc.h"

#pragma mark - PSSpecifier / Runtime Helpers

NSString *FRSpecIdent(id sp) {
    if (!sp) return nil;
    if ([sp respondsToSelector:@selector(identifier)]) {
        return ((id (*)(id, SEL))objc_msgSend)(sp, @selector(identifier));
    }
    if ([sp respondsToSelector:@selector(propertyForKey:)]) {
        return ((id (*)(id, SEL, id))objc_msgSend)(sp, @selector(propertyForKey:), @"id");
    }
    return nil;
}

void FRSpecSetProp(id sp, id val, NSString *key) {
    if (sp && [sp respondsToSelector:@selector(setProperty:forKey:)]) {
        ((void (*)(id, SEL, id, id))objc_msgSend)(sp, @selector(setProperty:forKey:), val, key);
    }
}

IMP FRSuperIMP(Class cls, SEL sel) {
    for (Class s = class_getSuperclass(cls); s; s = class_getSuperclass(s)) {
        Method m = class_getInstanceMethod(s, sel);
        if (m) return method_getImplementation(m);
    }
    return NULL;
}

id FRMakeSpec(NSString *name, id target, SEL setSel, SEL getSel, long cellType, NSString *ident) {
    Class specCls = objc_getClass("PSSpecifier");
    if (!specCls) return nil;
    id sp = ((id (*)(Class, SEL, id, id, SEL, SEL, Class, long, BOOL))objc_msgSend)(
        specCls,
        @selector(preferenceSpecifierNamed:target:set:get:detail:cell:edit:),
        name, target, setSel, getSel, Nil, cellType, NO);
    if (sp && ident) {
        FRSpecSetProp(sp, ident, @"id");
    }
    return sp;
}

id FRMakeGroupSpec(NSString *ident, NSString *name, NSString *footer) {
    Class specCls = objc_getClass("PSSpecifier");
    if (!specCls) return nil;
    id grp = ((id (*)(Class, SEL, id, id))objc_msgSend)(
        specCls, @selector(groupSpecifierWithID:name:), ident, name);
    if (grp && footer) {
        FRSpecSetProp(grp, footer, @"footerText");
    }
    return grp;
}

void FRSetButtonAction(id spec, SEL action) {
    if (!spec || !action) return;
    if ([spec respondsToSelector:@selector(setButtonAction:)]) {
        ((void (*)(id, SEL, SEL))objc_msgSend)(spec, @selector(setButtonAction:), action);
    } else {
        FRSpecSetProp(spec, NSStringFromSelector(action), @"action");
    }
}

#pragma mark - Preferences I/O

int FRReadPrefInt(CFStringRef key, int defVal, int lo, int hi) {
    CFPropertyListRef v = CFPreferencesCopyAppValue(key, CFSTR(FR_PREFS_DOMAIN));
    if (!v) return defVal;
    id obj = CFBridgingRelease(v);
    if ([obj respondsToSelector:@selector(intValue)]) {
        return FRClampInt([obj intValue], lo, hi);
    }
    return defVal;
}

BOOL FRReadPrefBool(CFStringRef key, BOOL defVal) {
    CFPropertyListRef v = CFPreferencesCopyAppValue(key, CFSTR(FR_PREFS_DOMAIN));
    if (!v) return defVal;
    id obj = CFBridgingRelease(v);
    if ([obj respondsToSelector:@selector(boolValue)]) {
        return [obj boolValue];
    }
    return defVal;
}

NSArray<NSString *> *FRReadBlacklistPref(void) {
    CFPreferencesAppSynchronize(CFSTR(FR_PREFS_DOMAIN));
    CFPropertyListRef val = CFPreferencesCopyAppValue(CFSTR(FRKEY_BLACKLIST), CFSTR(FR_PREFS_DOMAIN));
    if (!val) return FRDefaultBlacklist();
    id obj = CFBridgingRelease(val);
    if (![obj isKindOfClass:[NSArray class]]) return FRDefaultBlacklist();

    NSMutableArray<NSString *> *clean = [NSMutableArray array];
    for (id item in (NSArray *)obj) {
        if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
            [clean addObject:(NSString *)item];
        }
    }
    return clean;
}

NSUInteger FRReadBlacklistCount(void) {
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR(FRKEY_BLACKLIST), CFSTR(FR_PREFS_DOMAIN));
    if (!v) return FRDefaultBlacklist().count;
    id obj = CFBridgingRelease(v);
    return [obj isKindOfClass:[NSArray class]] ? [(NSArray *)obj count] : FRDefaultBlacklist().count;
}

void FRWritePrefValue(CFStringRef key, CFPropertyListRef value) {
    CFPreferencesSetValue(key, value, CFSTR(FR_PREFS_DOMAIN),
                          kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize(CFSTR(FR_PREFS_DOMAIN));
    notify_post(FR_NOTE_PREFS_CHANGED);
}

void FRWriteBlacklistPref(NSSet<NSString *> *set) {
    NSArray<NSString *> *sorted = [[set allObjects] sortedArrayUsingSelector:@selector(compare:)];
    FRWritePrefValue(CFSTR(FRKEY_BLACKLIST), (__bridge CFPropertyListRef)sorted);
}

void FRResetTuningDefaults(void) {
    CFStringRef domain = CFSTR(FR_PREFS_DOMAIN);
    CFPreferencesSetValue(CFSTR(FRKEY_ENTER_ANGLE), (__bridge CFNumberRef)@(FRDEF_ENTER_ANGLE),
                          domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSetValue(CFSTR(FRKEY_HYSTERESIS), (__bridge CFNumberRef)@(FRDEF_HYSTERESIS),
                          domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSetValue(CFSTR(FRKEY_DEBOUNCE_MS), (__bridge CFNumberRef)@(FRDEF_DEBOUNCE_MS),
                          domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSetValue(CFSTR(FRKEY_POLL_TIMEOUT_MS), (__bridge CFNumberRef)@(FRDEF_POLL_TIMEOUT_MS),
                          domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize(domain);
    notify_post(FR_NOTE_PREFS_CHANGED);
}

#pragma mark - Telemetry Formatting

NSString *FRFormatRuntimeStatus(uint64_t st) {
    if (!(st & FRSTATE_SB_ALIVE)) {
        return FRLoc(@"未注入 SpringBoard", @"Not Injected", @"Не в SpringBoard");
    }
    if (!(st & FRSTATE_ENABLED)) {
        return FRLoc(@"已关闭", @"Disabled", @"Выключено");
    }
    if (!(st & FRSTATE_AW_SUPPORTED)) {
        return FRLoc(@"不支持 TrueDepth 红外", @"IR Sensor Unsupported", @"Нет TrueDepth ИК");
    }
    if (!(st & FRSTATE_ATTENTION_ON)) {
        return FRLoc(@"需开启「注视感知功能」", @"Attention Aware Off", @"Внимание выкл.");
    }
    if (st & FRSTATE_PORTRAIT_LOCK) {
        return FRLoc(@"已就绪（竖排锁定）", @"Ready (Portrait Locked)", @"Пауза (блок. ориент.)");
    }
    if (st & FRSTATE_SCREEN_LOCKED) {
        return FRLoc(@"已就绪（锁屏暂停）", @"Ready (Screen Locked)", @"Пауза (экран заблок.)");
    }
    if (st & FRSTATE_BLACKLISTED_FG) {
        return FRLoc(@"已就绪（黑名单应用）", @"Ready (Blacklisted App)", @"Пауза (в чёрном списке)");
    }
    if (st & FRSTATE_IOS15_LEGACY) {
        return FRLoc(@"运行中（iOS 15 模式）", @"Active (iOS 15)", @"Активно (iOS 15)");
    }
    return FRLoc(@"运行中", @"Active", @"Активно");
}

UIColor *FRStatusDetailColor(uint64_t st) {
    if (!(st & FRSTATE_SB_ALIVE)) {
        return [UIColor systemRedColor];
    }
    if ((st & FRSTATE_ENABLED) && (st & FRSTATE_AW_SUPPORTED) && !(st & FRSTATE_ATTENTION_ON)) {
        return [UIColor systemOrangeColor];
    }
    if ((st & FRSTATE_ENABLED) && (st & FRSTATE_ATTENTION_ON) &&
        !(st & (FRSTATE_PORTRAIT_LOCK | FRSTATE_SCREEN_LOCKED | FRSTATE_BLACKLISTED_FG))) {
        return [UIColor systemGreenColor];
    }
    return [UIColor secondaryLabelColor];
}

NSString *FRFormatLastSample(uint64_t samplePacked) {
    FRSampleInfo info;
    if (!FRUnpackSample(samplePacked, &info)) {
        return FRLoc(@"暂无采样", @"No sample yet", @"Нет данных");
    }
    switch (info.status) {
        case FRSampleStatusValid: {
            NSString *oriStr;
            if (info.outOri == 1) oriStr = FRLoc(@"竖屏", @"Portrait", @"Портрет");
            else if (info.outOri == 3) oriStr = FRLoc(@"横屏左", @"Landscape L", @"Альбом Л");
            else if (info.outOri == 4) oriStr = FRLoc(@"横屏右", @"Landscape R", @"Альбом П");
            else oriStr = FRLoc(@"原生重力", @"Gravity", @"Датчик");
            return [NSString stringWithFormat:@"%@ · %+.1f° · %ums", oriStr, info.roll, info.latencyMs];
        }
        case FRSampleStatusNoFace:
            return [NSString stringWithFormat:FRLoc(@"无脸/超时 → 重力 (%ums)", @"No face → Gravity (%ums)", @"Нет лица → Датчик (%ums)"), info.latencyMs];
        case FRSampleStatusObstructed:
            return [NSString stringWithFormat:FRLoc(@"遮挡/无效 → 重力 (%ums)", @"Obstructed → Gravity (%ums)", @"Закрыто → Датчик (%ums)"), info.latencyMs];
        case FRSampleStatusUpsideDown:
            return [NSString stringWithFormat:FRLoc(@"倒置 → 重力 (%.0f°)", @"Upside-down → Gravity (%.0f°)", @"Вверх ногами → Датчик (%.0f°)"), info.roll];
        case FRSampleStatusAttentionOff:
            return FRLoc(@"注视感知关闭 → 重力", @"Attention Off → Gravity", @"Внимание выкл. → Датчик");
        default:
            return FRLoc(@"暂无采样", @"No sample yet", @"Нет данных");
    }
}

#pragma mark - System Settings

void FROpenAttentionSettings(void) {
    NSArray<NSString *> *urls = @[
        @"prefs:root=ACCESSIBILITY&path=FACEID_ATTENTION",
        @"prefs:root=PASSCODE",
    ];
    Class wsCls = objc_getClass("LSApplicationWorkspace");
    id ws = (wsCls && [wsCls respondsToSelector:@selector(defaultWorkspace)])
        ? ((id (*)(Class, SEL))objc_msgSend)(wsCls, @selector(defaultWorkspace))
        : nil;
    if (ws && [ws respondsToSelector:@selector(openSensitiveURL:withOptions:)]) {
        for (NSString *raw in urls) {
            NSURL *url = [NSURL URLWithString:raw];
            if (url && ((BOOL (*)(id, SEL, id, id))objc_msgSend)(ws, @selector(openSensitiveURL:withOptions:), url, nil)) {
                return;
            }
        }
    }
    NSURL *appSettings = [NSURL URLWithString:UIApplicationOpenSettingsURLString];
    if (appSettings) {
        [[UIApplication sharedApplication] openURL:appSettings options:@{} completionHandler:nil];
    }
}
