#import "FRSBContext.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/log.h>
#import <dlfcn.h>
#import <notify.h>
#import <unistd.h>
#import <roothide.h>
#include "FRCommon.h"

#pragma mark - Private Interfaces

@interface SBOrientationLockManager : NSObject
+ (instancetype)sharedInstance;
- (BOOL)isUserLocked;
@end

@interface SBBacklightController : NSObject
+ (instancetype)sharedInstanceIfExists;
- (BOOL)screenIsOn;
@end

@interface SBLockScreenManager : NSObject
+ (instancetype)sharedInstanceIfExists;
- (BOOL)isUILocked;
@end

@interface UIApplication (FRSBPrivate)
- (id)_accessibilityFrontMostApplication;
@end

#pragma mark - State

static FRConfig gConfig = {
    .enabled = (FRDEF_ENABLED != 0),
    .enterAngle = FRDEF_ENTER_ANGLE,
    .hysteresis = FRDEF_HYSTERESIS,
    .debounceMs = FRDEF_DEBOUNCE_MS,
    .pollTimeoutMs = FRDEF_POLL_TIMEOUT_MS,
    .debugLog = (FRDEF_DEBUG_LOG != 0),
};
static volatile BOOL gDebugLog = (FRDEF_DEBUG_LOG != 0);

static NSSet<NSString *> *gBlacklistSet = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gSceneMaskByBundleID = nil;

static BOOL gUsingLegacyPath = NO;
static BOOL gAWSupported = NO;
static BOOL gAttentionOn = NO;

static uint64_t gLastPublishedState = UINT64_MAX;
static uint64_t gLastPublishedSample = 0ULL;
static uint32_t gSampleSeq = 0;

#pragma mark - Logging (Default Off / Zero Disk I/O)

static os_log_t FRLogHandle(void) {
    static os_log_t sLog = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sLog = os_log_create("com.starmoor.facerotate", "FaceRotate");
    });
    return sLog;
}

void FRLog(NSString *fmt, ...) {
    if (!gDebugLog) return;
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    if (!msg) return;

    os_log(FRLogHandle(), "[FaceRotate] %{public}@", msg);

    NSString *line = [NSString stringWithFormat:@"[%.3f] [FaceRotate] %@\n",
                      [[NSDate date] timeIntervalSince1970], msg];
    const char *path = jbroot("/tmp/facerotate.log");
    FILE *f = fopen(path, "a");
    if (f) {
        fputs(line.UTF8String, f);
        fclose(f);
    }
}

#pragma mark - Config & Flags

FRConfig FRCurrentConfig(void) {
    return gConfig;
}

BOOL FRIsUsingLegacyPath(void) {
    return gUsingLegacyPath;
}

void FRSetUsingLegacyPath(BOOL legacy) {
    gUsingLegacyPath = legacy;
}

void FRSetAttentionCapabilities(BOOL supported, BOOL attentionOn) {
    gAWSupported = supported;
    gAttentionOn = attentionOn;
}

#pragma mark - SpringBoard Runtime Queries

BOOL FRIsUserPortraitLocked(void) {
    Class lockCls = objc_getClass("SBOrientationLockManager");
    if (lockCls && [lockCls respondsToSelector:@selector(sharedInstance)]) {
        id mgr = ((id (*)(Class, SEL))objc_msgSend)(lockCls, @selector(sharedInstance));
        if (mgr && [mgr respondsToSelector:@selector(isUserLocked)]) {
            return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, @selector(isUserLocked));
        }
    }
    return NO;
}

BOOL FRIsScreenLockedOrOff(void) {
    Class blCls = objc_getClass("SBBacklightController");
    if (blCls && [blCls respondsToSelector:@selector(sharedInstanceIfExists)]) {
        id bl = ((id (*)(Class, SEL))objc_msgSend)(blCls, @selector(sharedInstanceIfExists));
        if (bl && [bl respondsToSelector:@selector(screenIsOn)]) {
            if (!((BOOL (*)(id, SEL))objc_msgSend)(bl, @selector(screenIsOn))) {
                return YES;
            }
        }
    }
    Class lsCls = objc_getClass("SBLockScreenManager");
    if (lsCls && [lsCls respondsToSelector:@selector(sharedInstanceIfExists)]) {
        id ls = ((id (*)(Class, SEL))objc_msgSend)(lsCls, @selector(sharedInstanceIfExists));
        if (ls && [ls respondsToSelector:@selector(isUILocked)]) {
            if (((BOOL (*)(id, SEL))objc_msgSend)(ls, @selector(isUILocked))) {
                return YES;
            }
        }
    }
    return NO;
}

static NSString *FRCurrentForegroundBundleID(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if (app && [app respondsToSelector:@selector(_accessibilityFrontMostApplication)]) {
        id sbApp = ((id (*)(id, SEL))objc_msgSend)(app, @selector(_accessibilityFrontMostApplication));
        if (sbApp && [sbApp respondsToSelector:@selector(bundleIdentifier)]) {
            id bid = ((id (*)(id, SEL))objc_msgSend)(sbApp, @selector(bundleIdentifier));
            if ([bid isKindOfClass:[NSString class]]) {
                return (NSString *)bid;
            }
        }
    }
    return nil;
}

BOOL FRIsForegroundBlacklisted(void) {
    if (!gBlacklistSet.count) return NO;
    NSString *fg = FRCurrentForegroundBundleID();
    return (fg.length > 0 && [gBlacklistSet containsObject:fg]);
}

void FRUpdateSceneOrientationMask(NSString *bundleID, NSUInteger mask, long long preferredOri) {
    if (bundleID.length == 0 || mask == 0) return;
    NSNumber *prev = gSceneMaskByBundleID[bundleID];
    if (!prev || [prev unsignedIntegerValue] != mask) {
        gSceneMaskByBundleID[bundleID] = @(mask);
        BOOL supportsPortrait  = ((mask & (1UL << 1)) != 0);
        BOOL supportsLandscape = ((mask & ((1UL << 3) | (1UL << 4))) != 0);
        FRLog(@"ScenePrefs bid=%@ mask=0x%lx pref=%lld landscapeOnly=%d",
              bundleID, (unsigned long)mask, preferredOri, (supportsLandscape && !supportsPortrait));
    }
}

// 当前前台 App 场景声明为「仅支持横屏」（如全屏视频、横屏游戏）时主动让位
BOOL FRIsForegroundSceneLandscapeOnly(void) {
    if (gUsingLegacyPath || !gSceneMaskByBundleID.count) return NO;
    NSString *fgBid = FRCurrentForegroundBundleID();
    if (fgBid.length == 0) return NO;
    NSNumber *maskNum = gSceneMaskByBundleID[fgBid];
    if (!maskNum) return NO;
    NSUInteger mask = [maskNum unsignedIntegerValue];
    BOOL supportsPortrait  = ((mask & (1UL << 1)) != 0);
    BOOL supportsLandscape = ((mask & ((1UL << 3) | (1UL << 4))) != 0);
    return (supportsLandscape && !supportsPortrait);
}

NSString *FRCurrentBypassReason(void) {
    if (!gConfig.enabled) return @"disabled";
    if (FRIsUserPortraitLocked()) return @"portrait_lock";
    if (FRIsScreenLockedOrOff()) return @"screen_locked";
    if (FRIsForegroundBlacklisted()) return @"blacklisted_fg";
    if (FRIsForegroundSceneLandscapeOnly()) return @"landscape_only_scene";
    return @"none";
}

BOOL FRShouldBypassFaceRotate(void) {
    return ![FRCurrentBypassReason() isEqualToString:@"none"];
}

#pragma mark - Darwin Telemetry

static uint64_t FRComputeRuntimeStateBits(void) {
    uint64_t bits = FRSTATE_SB_ALIVE;
    if (gConfig.enabled) bits |= FRSTATE_ENABLED;
    if (gAWSupported) bits |= FRSTATE_AW_SUPPORTED;
    if (gAttentionOn) bits |= FRSTATE_ATTENTION_ON;
    if (FRIsScreenLockedOrOff()) bits |= FRSTATE_SCREEN_LOCKED;
    if (FRIsUserPortraitLocked()) bits |= FRSTATE_PORTRAIT_LOCK;
    if (gUsingLegacyPath) bits |= FRSTATE_IOS15_LEGACY;
    if (FRIsForegroundBlacklisted()) bits |= FRSTATE_BLACKLISTED_FG;
    return bits;
}

void FRPublishRuntimeState(BOOL force) {
    static int tok = -1;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        notify_register_check(FR_NOTE_RUNTIME_STATE, &tok);
    });
    if (tok < 0) return;

    uint64_t bits = FRComputeRuntimeStateBits();
    if (!force && bits == gLastPublishedState) return;
    gLastPublishedState = bits;
    notify_set_state(tok, bits);
}

void FRPublishLastSample(uint8_t status, uint8_t outOri, uint8_t rawOri, double roll, int latencyMs) {
    static int tok = -1;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        notify_register_check(FR_NOTE_LAST_SAMPLE, &tok);
    });
    if (tok < 0) return;

    gSampleSeq++;
    uint64_t packed = FRPackSample(status, outOri, rawOri, roll, latencyMs, gSampleSeq);
    gLastPublishedSample = packed;
    notify_set_state(tok, packed);
}

static NSString *FRSampleStatusName(uint8_t st) {
    switch (st) {
        case FRSampleStatusValid:        return @"valid";
        case FRSampleStatusNoFace:       return @"no_face";
        case FRSampleStatusObstructed:   return @"obstructed";
        case FRSampleStatusUpsideDown:   return @"upside_down";
        case FRSampleStatusAttentionOff: return @"attention_off";
        default:                         return @"none";
    }
}

void FRDumpDiagSnapshot(long long overrideOri, long long lastRawNonFlat, BOOL pollInFlight, NSUInteger trackedArbiters) {
    @autoreleasepool {
        NSString *fgBid = FRCurrentForegroundBundleID() ?: @"";
        NSNumber *fgMask = fgBid.length > 0 ? gSceneMaskByBundleID[fgBid] : nil;
        FRSampleInfo sample = {0};
        BOOL hasSample = FRUnpackSample(gLastPublishedSample, &sample);
        NSDictionary *sampleDict = hasSample ? @{
            @"status": FRSampleStatusName(sample.status),
            @"outOri": @(sample.outOri),
            @"rawOri": @(sample.rawOri),
            @"rollDeg": @(sample.roll),
            @"latencyMs": @(sample.latencyMs),
            @"seq": @(sample.seq),
        } : @{ @"status": @"none" };

        NSArray<NSString *> *blk = [[gBlacklistSet allObjects] sortedArrayUsingSelector:@selector(compare:)] ?: @[];
        NSDictionary *payload = @{
            @"version": @FR_VERSION,
            @"pid": @(getpid()),
            @"timestamp": @((long long)[[NSDate date] timeIntervalSince1970]),
            @"path": gUsingLegacyPath ? @"LegacyOrientationPath" : @"TraitsArbiterPath",
            @"trackedArbiters": @(trackedArbiters),
            @"bypassReason": FRCurrentBypassReason(),
            @"state": @{
                @"sbAlive": @YES,
                @"enabled": @(gConfig.enabled),
                @"awSupported": @(gAWSupported),
                @"attentionOn": @(gAttentionOn),
                @"screenLocked": @(FRIsScreenLockedOrOff()),
                @"portraitLock": @(FRIsUserPortraitLocked()),
                @"blacklistedFg": @(FRIsForegroundBlacklisted()),
                @"landscapeOnlyScene": @(FRIsForegroundSceneLandscapeOnly()),
            },
            @"foreground": @{
                @"bundleId": fgBid,
                @"sceneMaskHex": fgMask ? [NSString stringWithFormat:@"0x%lx", (unsigned long)fgMask.unsignedIntegerValue] : @"unknown",
            },
            @"arbiter": @{
                @"overrideOri": @(overrideOri),
                @"lastRawNonFlat": @(lastRawNonFlat),
                @"pollInFlight": @(pollInFlight),
            },
            @"config": @{
                @"enterAngle": @(gConfig.enterAngle),
                @"hysteresis": @(gConfig.hysteresis),
                @"exitAngle": @(FRComputeExitAngle(gConfig.enterAngle, gConfig.hysteresis)),
                @"debounceMs": @(gConfig.debounceMs),
                @"pollTimeoutMs": @(gConfig.pollTimeoutMs),
                @"debugLog": @(gConfig.debugLog),
                @"blacklist": blk,
            },
            @"lastSample": sampleDict,
        };

        NSError *err = nil;
        NSData *json = [NSJSONSerialization dataWithJSONObject:payload
                                                       options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                         error:&err];
        if (!json || err) return;

        const char *jbPath = jbroot(FR_DIAG_SNAPSHOT_PATH);
        NSString *target = jbPath ? [NSString stringWithUTF8String:jbPath] : @FR_DIAG_SNAPSHOT_PATH;
        if (![json writeToFile:target atomically:YES]) {
            [json writeToFile:@FR_DIAG_SNAPSHOT_PATH atomically:YES];
        }
    }
}

#pragma mark - Preferences Loading & Hot Reload

static void FRApplyPrefsDict(NSDictionary *p) {
    gConfig.enabled = p[@FRKEY_ENABLED] ? [p[@FRKEY_ENABLED] boolValue] : (FRDEF_ENABLED != 0);
    gConfig.enterAngle = FRClampInt([p[@FRKEY_ENTER_ANGLE] ?: @(FRDEF_ENTER_ANGLE) intValue], FRMIN_ENTER_ANGLE, FRMAX_ENTER_ANGLE);
    gConfig.hysteresis = FRClampInt([p[@FRKEY_HYSTERESIS] ?: @(FRDEF_HYSTERESIS) intValue], FRMIN_HYSTERESIS, FRMAX_HYSTERESIS);
    gConfig.debounceMs = FRClampInt([p[@FRKEY_DEBOUNCE_MS] ?: @(FRDEF_DEBOUNCE_MS) intValue], FRMIN_DEBOUNCE_MS, FRMAX_DEBOUNCE_MS);
    gConfig.pollTimeoutMs = FRClampInt([p[@FRKEY_POLL_TIMEOUT_MS] ?: @(FRDEF_POLL_TIMEOUT_MS) intValue], FRMIN_POLL_TIMEOUT_MS, FRMAX_POLL_TIMEOUT_MS);
    gConfig.debugLog = p[@FRKEY_DEBUG_LOG] ? [p[@FRKEY_DEBUG_LOG] boolValue] : (FRDEF_DEBUG_LOG != 0);
    gDebugLog = gConfig.debugLog;

    id rawList = p[@FRKEY_BLACKLIST];
    if ([rawList isKindOfClass:[NSArray class]]) {
        NSMutableSet<NSString *> *set = [NSMutableSet set];
        for (id item in (NSArray *)rawList) {
            if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
                [set addObject:(NSString *)item];
            }
        }
        gBlacklistSet = [set copy];
    } else {
        gBlacklistSet = [NSSet setWithArray:FRDefaultBlacklist()];
    }
}

static NSDictionary *FRCopyLivePrefsDict(void) {
    CFStringRef domain = CFSTR(FR_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(domain);
    CFDictionaryRef cfDict = CFPreferencesCopyMultiple(NULL, domain,
                                                       kCFPreferencesCurrentUser,
                                                       kCFPreferencesAnyHost);
    if (cfDict) {
        NSDictionary *d = CFBridgingRelease(cfDict);
        if (d.count > 0) return d;
    }
    return [NSDictionary dictionaryWithContentsOfFile:@FR_PREFS_PATH] ?: @{};
}

void FRSBContextInit(void) {
    gSceneMaskByBundleID = [NSMutableDictionary dictionary];
    gBlacklistSet = [NSSet setWithArray:FRDefaultBlacklist()];
    @autoreleasepool {
        NSDictionary *p = [NSDictionary dictionaryWithContentsOfFile:@FR_PREFS_PATH] ?: @{};
        FRApplyPrefsDict(p);
    }
}

void FRReloadPrefsLiveAsync(BOOL isStartup, FRPrefsReloadHandler onApplied) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSDictionary *live = FRCopyLivePrefsDict();
            dispatch_async(dispatch_get_main_queue(), ^{
                @autoreleasepool {
                    BOOL oldEnabled = gConfig.enabled;
                    int oldEnter = gConfig.enterAngle;
                    int oldHyst = gConfig.hysteresis;
                    NSSet<NSString *> *oldBlacklist = gBlacklistSet;

                    FRApplyPrefsDict(live);

                    BOOL tuningChanged = (oldEnter != gConfig.enterAngle ||
                                          oldHyst != gConfig.hysteresis ||
                                          (oldBlacklist && ![oldBlacklist isEqualToSet:gBlacklistSet]));
                    if (onApplied) {
                        onApplied(oldEnabled, tuningChanged);
                    }

                    FRLog(@"Prefs %@: en=%d enter=%d hyst=%d deb=%d to=%d blk=%lu dbg=%d",
                          isStartup ? @"boot" : @"reload",
                          gConfig.enabled, gConfig.enterAngle, gConfig.hysteresis,
                          gConfig.debounceMs, gConfig.pollTimeoutMs,
                          (unsigned long)gBlacklistSet.count, gConfig.debugLog);
                }
            });
        }
    });
}

#pragma mark - Trustcache Registration

void FRRegisterTrustcacheAsync(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
        const char *libjb = "/basebin/libjailbreak.dylib";
        if (access(libjb, F_OK) != 0) {
            libjb = jbroot("/basebin/libjailbreak.dylib");
        }
        void *h = dlopen(libjb, RTLD_NOW);
        if (!h) return;
        int (*add_dir)(const char *) = (int (*)(const char *))dlsym(h, "jb_trustcache_add_directory");
        if (add_dir) {
            const char *dirs[] = {
                jbroot("/Library/MobileSubstrate/DynamicLibraries"),
                jbroot("/usr/lib/TweakInject"),
                jbroot("/Library/PreferenceBundles"),
            };
            for (size_t i = 0; i < sizeof(dirs) / sizeof(dirs[0]); i++) {
                if (dirs[i] && access(dirs[i], F_OK) == 0) {
                    add_dir(dirs[i]);
                }
            }
        }
        dlclose(h);
    });
}
