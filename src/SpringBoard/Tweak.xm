#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>

#include "FRCommon.h"
#include "FRSBContext.h"
#include "FRFaceSensor.h"
#include "FRUpdateCheck.h"

#pragma mark - Private Interfaces

@interface SBTraitsSceneParticipantDelegate : NSObject
@end

@interface TRAArbiterUpdateContext : NSObject
- (void)setForceOrientationResolution:(BOOL)force;
- (NSString *)reason;
- (NSArray<NSString *> *)requestingParticipantsUniqueIdentifiers;
@end

@interface TRAArbiter : NSObject
- (TRAArbiterUpdateContext *)_defaultUpdateContextWithReason:(NSString *)reason animatable:(BOOL)animatable;
- (void)setNeedsUpdateArbitrationWithContext:(TRAArbiterUpdateContext *)context;
- (void)_setNeedsUpdateArbitrationWithReason:(NSString *)reason animated:(BOOL)animated;
- (void)updateArbitrationIfNeeded;
@end

@interface TRAArbitrationDeviceOrientationInputs : NSObject
@property (nonatomic, readonly) long long currentDeviceOrientation;
@property (nonatomic, readonly) long long nonFlatDeviceOrientation;
- (instancetype)initWithCurrentDeviceOrientation:(long long)cur nonFlatDeviceOrientation:(long long)nonFlat;
@end

@interface TRAArbitrationInputs : NSObject
@property (nonatomic, readonly) id interfaceIdiomInputs;
@property (nonatomic, readonly) id userInterfaceStyleInputs;
@property (nonatomic, readonly) TRAArbitrationDeviceOrientationInputs *deviceOrientationInputs;
@property (nonatomic, readonly) id keyboardInputs;
@property (nonatomic, readonly) id ambientPresentationInputs;
- (instancetype)initWithInterfaceIdiomInputs:(id)idiom
                    userInterfaceStyleInputs:(id)style
                     deviceOrientationInputs:(id)devOri
                              keyboardInputs:(id)kbd
                   ambientPresentationInputs:(id)ambient;
- (instancetype)initWithInterfaceIdiomInputs:(id)idiom
                     deviceOrientationInputs:(id)devOri
                              keyboardInputs:(id)kbd
                   ambientPresentationInputs:(id)ambient;
@end

@interface SBDeviceOrientationUpdateManager : NSObject
- (void)_enqueueOrientationUpdateToDeviceOrientation:(long long)orientation;
- (long long)lastUpdatedDeviceOrientation;
@end

#pragma mark - Arbitration State (Main Thread)

static NSHashTable<TRAArbiter *> *gArbiters = nil;
static NSHashTable<SBDeviceOrientationUpdateManager *> *gLegacyManagers = nil;
static BOOL gReplayingLegacyUpdate = NO;

static long long gOverrideOri = 0;       // 0 = fail-open (纯重力), 1/3/4 = 随脸对齐方向
static long long gLastRawNonFlat = 0;
static uint64_t gDebounceGen = 0;
static uint64_t gActuationGen = 0;
static NSTimeInterval gLastParticipantArbTime = 0.0;
static const NSTimeInterval kParticipantTransitionCooldown = 0.55;
static BOOL gPollInFlight = NO;
static BOOL gPendingRepoll = NO;

#pragma mark - Orientation Actuation

static void notifyOrientationUpdateOnMainThread(void) {
    if (FRIsUsingLegacyPath()) {
        NSArray<SBDeviceOrientationUpdateManager *> *mgrs = [gLegacyManagers allObjects];
        long long targetOri = (gOverrideOri != 0) ? gOverrideOri : gLastRawNonFlat;
        if (targetOri >= 1 && targetOri <= 4) {
            gReplayingLegacyUpdate = YES;
            for (SBDeviceOrientationUpdateManager *mgr in mgrs) {
                if ([mgr respondsToSelector:@selector(_enqueueOrientationUpdateToDeviceOrientation:)]) {
                    [mgr _enqueueOrientationUpdateToDeviceOrientation:targetOri];
                }
            }
            gReplayingLegacyUpdate = NO;
        }
        FRLog(@"Notified %lu legacy manager(s) -> targetOri=%lld (override=%lld)",
              (unsigned long)mgrs.count, targetOri, gOverrideOri);
        return;
    }

    NSArray<TRAArbiter *> *arbiters = [gArbiters allObjects];
    for (TRAArbiter *arb in arbiters) {
        if ([arb respondsToSelector:@selector(_defaultUpdateContextWithReason:animatable:)] &&
            [arb respondsToSelector:@selector(setNeedsUpdateArbitrationWithContext:)]) {
            TRAArbiterUpdateContext *ctx = [arb _defaultUpdateContextWithReason:@"FaceRotateUpdate" animatable:YES];
            [arb setNeedsUpdateArbitrationWithContext:ctx];
        } else if ([arb respondsToSelector:@selector(_setNeedsUpdateArbitrationWithReason:animated:)]) {
            [arb _setNeedsUpdateArbitrationWithReason:@"FaceRotateUpdate" animated:YES];
        }
        if ([arb respondsToSelector:@selector(updateArbitrationIfNeeded)]) {
            [arb updateArbitrationIfNeeded];
        }
    }
    FRLog(@"Notified %lu TRAArbiter(s) -> override=%lld", (unsigned long)arbiters.count, gOverrideOri);
}

static void scheduleOrientationActuationOnMainThread(void) {
    uint64_t actGen = ++gActuationGen;
    if (!FRIsUsingLegacyPath() && gLastParticipantArbTime > 0.0) {
        NSTimeInterval elapsed = [[NSProcessInfo processInfo] systemUptime] - gLastParticipantArbTime;
        if (elapsed >= 0.0 && elapsed < kParticipantTransitionCooldown) {
            int64_t waitMs = (int64_t)ceil((kParticipantTransitionCooldown - elapsed) * 1000.0);
            FRLog(@"Deferring orientation actuation by %lldms (participant transition active)", waitMs);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, waitMs * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                if (actGen != gActuationGen) return;
                if (FRShouldBypassFaceRotate()) return;
                notifyOrientationUpdateOnMainThread();
            });
            return;
        }
    }
    notifyOrientationUpdateOnMainThread();
}

static void resetOverrideAndCancelPending(BOOL triggerActuation) {
    BOOL hadOverride = (gOverrideOri != 0);
    gOverrideOri = 0;
    gLastRawNonFlat = 0;
    gDebounceGen++;
    gActuationGen++;
    gPendingRepoll = NO;
    FRPublishRuntimeState(NO);
    if (triggerActuation && hadOverride) {
        notifyOrientationUpdateOnMainThread();
    }
}

#pragma mark - Debounced Face Poll Orchestration

static void startAsyncFacePoll(long long rawNonFlat);

static void scheduleDebouncedFacePoll(long long rawNonFlat) {
    uint64_t gen = ++gDebounceGen;
    int delayMs = FRCurrentConfig().debounceMs;

    void (^fire)(void) = ^{
        if (gen != gDebounceGen) return;
        if (FRShouldBypassFaceRotate()) return;
        if (gPollInFlight) {
            gPendingRepoll = YES;
            return;
        }
        startAsyncFacePoll(rawNonFlat);
    };

    if (delayMs <= 0) {
        dispatch_async(dispatch_get_main_queue(), fire);
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)delayMs * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), fire);
    }
}

static void startAsyncFacePoll(long long rawNonFlat) {
    if (FRShouldBypassFaceRotate()) return;

    gPollInFlight = YES;
    gPendingRepoll = NO;

    FRConfig cfg = FRCurrentConfig();
    FRFaceSensorPollAsync(rawNonFlat, gOverrideOri, cfg.enterAngle, cfg.hysteresis, cfg.pollTimeoutMs,
                          ^(FRFacePollResult res) {
        gPollInFlight = NO;
        FRSetAttentionCapabilities(res.supported, res.attentionOn);

        FRPublishLastSample(res.sampleStatus,
                            (uint8_t)(res.newOverride >= 0 ? res.newOverride : 0),
                            (uint8_t)(rawNonFlat >= 0 && rawNonFlat <= 6 ? rawNonFlat : 0),
                            res.roll,
                            res.latencyMs);

        if (FRShouldBypassFaceRotate()) {
            gOverrideOri = 0;
            gActuationGen++;
            gPendingRepoll = NO;
            FRPublishRuntimeState(NO);
            return;
        }

        long long prevEffective = (gOverrideOri != 0) ? gOverrideOri : gLastRawNonFlat;
        long long newEffective = (res.newOverride != 0) ? res.newOverride : gLastRawNonFlat;
        gOverrideOri = res.newOverride;
        FRPublishRuntimeState(NO);

        if (newEffective != prevEffective) {
            scheduleOrientationActuationOnMainThread();
        }

        if (gPendingRepoll && gLastRawNonFlat >= 1 && gLastRawNonFlat <= 4) {
            gPendingRepoll = NO;
            startAsyncFacePoll(gLastRawNonFlat);
        }
    });
}

#pragma mark - Darwin Notification Handlers

static void handlePrefsReload(BOOL isStartup) {
    FRReloadPrefsLiveAsync(isStartup, ^(BOOL oldEnabled, BOOL tuningChanged) {
        FRConfig cfg = FRCurrentConfig();
        if (!cfg.enabled) {
            resetOverrideAndCancelPending(!isStartup && oldEnabled);
        } else if (FRIsForegroundBlacklisted()) {
            resetOverrideAndCancelPending(!isStartup);
        } else {
            FRPublishRuntimeState(YES);
            if (!isStartup && (!oldEnabled || tuningChanged) &&
                !FRIsUserPortraitLocked() && !FRIsScreenLockedOrOff()) {
                if (gLastRawNonFlat >= 1 && gLastRawNonFlat <= 4 && !gPollInFlight) {
                    startAsyncFacePoll(gLastRawNonFlat);
                }
            }
        }
    });
}

static void PrefsChangedNote(CFNotificationCenterRef c, void *o, CFStringRef n,
                             const void *obj, CFDictionaryRef ui) {
    handlePrefsReload(NO);
}

static void StatusRequestNote(CFNotificationCenterRef c, void *o, CFStringRef n,
                              const void *obj, CFDictionaryRef ui) {
    FRFaceSensorProbeAsync(^(BOOL supported, BOOL attentionOn) {
        FRSetAttentionCapabilities(supported, attentionOn);
        FRPublishRuntimeState(YES);
    });
}

static void DisplayStatusNote(CFNotificationCenterRef c, void *o, CFStringRef n,
                              const void *obj, CFDictionaryRef ui) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (FRIsScreenLockedOrOff()) {
            FRLog(@"DisplayStatus -> screen off/locked, resetting override");
            resetOverrideAndCancelPending(NO);
        } else {
            FRPublishRuntimeState(NO);
        }
    });
}

#pragma mark - Hook Group: iOS 16–17 TraitsArbiter

%group TraitsArbiterPath

%hook TRAArbiter

- (void)setNeedsUpdateArbitrationWithContext:(id)context {
    if (gArbiters && ![gArbiters containsObject:self]) {
        [gArbiters addObject:self];
    }
    if (context) {
        NSString *reason = [context respondsToSelector:@selector(reason)]
            ? ((NSString *(*)(id, SEL))objc_msgSend)(context, @selector(reason))
            : nil;
        if (![reason isEqualToString:@"FaceRotateUpdate"] &&
            [context respondsToSelector:@selector(requestingParticipantsUniqueIdentifiers)]) {
            NSArray *reqIds = ((NSArray *(*)(id, SEL))objc_msgSend)(context, @selector(requestingParticipantsUniqueIdentifiers));
            if (reqIds.count > 0) {
                gLastParticipantArbTime = [[NSProcessInfo processInfo] systemUptime];
                FRLog(@"Participant arbitration detected (reason=%@, count=%lu)",
                      reason ?: @"(nil)", (unsigned long)reqIds.count);
            }
        }
    }
    %orig(context);
}

- (void)_setNeedsUpdateArbitrationWithReason:(id)reason animated:(BOOL)animated {
    if (gArbiters && ![gArbiters containsObject:self]) {
        [gArbiters addObject:self];
    }
    %orig(reason, animated);
}

%end

%hook SBTraitsSceneParticipantDelegate

- (void)updatePreferencesForParticipant:(id)participant updater:(id)updater {
    %orig(participant, updater);

    NSString *bid = nil;
    if ([self respondsToSelector:@selector(sceneHandle)]) {
        id sh = ((id (*)(id, SEL))objc_msgSend)(self, @selector(sceneHandle));
        if (sh && [sh respondsToSelector:@selector(application)]) {
            id app = ((id (*)(id, SEL))objc_msgSend)(sh, @selector(application));
            if (app && [app respondsToSelector:@selector(bundleIdentifier)]) {
                bid = ((id (*)(id, SEL))objc_msgSend)(app, @selector(bundleIdentifier));
            }
        }
    }
    if (![bid isKindOfClass:[NSString class]] && [self respondsToSelector:@selector(scene)]) {
        id sc = ((id (*)(id, SEL))objc_msgSend)(self, @selector(scene));
        if (sc && [sc respondsToSelector:@selector(clientProcess)]) {
            id proc = ((id (*)(id, SEL))objc_msgSend)(sc, @selector(clientProcess));
            if (proc && [proc respondsToSelector:@selector(bundleIdentifier)]) {
                bid = ((id (*)(id, SEL))objc_msgSend)(proc, @selector(bundleIdentifier));
            }
        }
    }
    if (![bid isKindOfClass:[NSString class]] || bid.length == 0) return;

    NSUInteger mask = 0;
    if ([self respondsToSelector:@selector(_supportedOrientations)]) {
        mask = ((NSUInteger (*)(id, SEL))objc_msgSend)(self, @selector(_supportedOrientations));
    }
    long long prefOri = 0;
    if ([self respondsToSelector:@selector(_preferredOrientation)]) {
        prefOri = ((long long (*)(id, SEL))objc_msgSend)(self, @selector(_preferredOrientation));
    }
    if (mask == 0 && [participant respondsToSelector:@selector(orientationPreferences)]) {
        id prefs = ((id (*)(id, SEL))objc_msgSend)(participant, @selector(orientationPreferences));
        if (prefs && [prefs respondsToSelector:@selector(supportedOrientations)]) {
            mask = ((NSUInteger (*)(id, SEL))objc_msgSend)(prefs, @selector(supportedOrientations));
        }
    }
    FRUpdateSceneOrientationMask(bid, mask, prefOri);
}

%end

%hook SBTraitsInputsOrientationLockValidator

- (TRAArbitrationInputs *)validateInputs:(TRAArbitrationInputs *)inputs withContext:(id)context {
    TRAArbitrationInputs *res = %orig(inputs, context);
    if (!res) return res;

    if (FRShouldBypassFaceRotate()) {
        resetOverrideAndCancelPending(NO);
        return res;
    }

    long long rawNonFlat = res.deviceOrientationInputs.nonFlatDeviceOrientation;
    if (rawNonFlat >= 1 && rawNonFlat <= 4 && rawNonFlat != gLastRawNonFlat) {
        gLastRawNonFlat = rawNonFlat;
        scheduleDebouncedFacePoll(rawNonFlat);
    }

    FRPublishRuntimeState(NO);

    if (gOverrideOri == 0) {
        return res; // fail-open：纯重力
    }

    Class devOriCls = objc_getClass("TRAArbitrationDeviceOrientationInputs");
    Class inputsCls = objc_getClass("TRAArbitrationInputs");
    if (!devOriCls || !inputsCls) return res;

    TRAArbitrationDeviceOrientationInputs *newDevOri =
        [[devOriCls alloc] initWithCurrentDeviceOrientation:gOverrideOri nonFlatDeviceOrientation:gOverrideOri];

    TRAArbitrationInputs *newInputs = nil;
    if ([inputsCls instancesRespondToSelector:@selector(initWithInterfaceIdiomInputs:userInterfaceStyleInputs:deviceOrientationInputs:keyboardInputs:ambientPresentationInputs:)]) {
        newInputs = [[inputsCls alloc] initWithInterfaceIdiomInputs:res.interfaceIdiomInputs
                                           userInterfaceStyleInputs:res.userInterfaceStyleInputs
                                            deviceOrientationInputs:newDevOri
                                                     keyboardInputs:res.keyboardInputs
                                          ambientPresentationInputs:res.ambientPresentationInputs];
    } else if ([inputsCls instancesRespondToSelector:@selector(initWithInterfaceIdiomInputs:deviceOrientationInputs:keyboardInputs:ambientPresentationInputs:)]) {
        newInputs = [[inputsCls alloc] initWithInterfaceIdiomInputs:res.interfaceIdiomInputs
                                            deviceOrientationInputs:newDevOri
                                                     keyboardInputs:res.keyboardInputs
                                          ambientPresentationInputs:res.ambientPresentationInputs];
    }

    return newInputs ?: res;
}

%end

%end // TraitsArbiterPath

#pragma mark - Hook Group: iOS 15 Fallback

%group LegacyOrientationPath

%hook SBDeviceOrientationUpdateManager

- (void)_enqueueOrientationUpdateToDeviceOrientation:(long long)orientation {
    if (gLegacyManagers && ![gLegacyManagers containsObject:self]) {
        [gLegacyManagers addObject:self];
    }

    if (gReplayingLegacyUpdate) {
        %orig(orientation);
        return;
    }

    if (FRShouldBypassFaceRotate()) {
        resetOverrideAndCancelPending(NO);
        %orig(orientation);
        return;
    }

    if (orientation >= 1 && orientation <= 4) {
        if (orientation != gLastRawNonFlat) {
            gLastRawNonFlat = orientation;
            scheduleDebouncedFacePoll(orientation);
        }
        FRPublishRuntimeState(NO);
        long long finalOri = (gOverrideOri != 0) ? gOverrideOri : orientation;
        %orig(finalOri);
        return;
    }

    // 平放 (5/6) 或未知 (0)：维持原样透传
    FRPublishRuntimeState(NO);
    %orig(orientation);
}

%end

%end // LegacyOrientationPath

#pragma mark - Constructor & Cleanup

%ctor {
    gArbiters = [NSHashTable weakObjectsHashTable];
    gLegacyManagers = [NSHashTable weakObjectsHashTable];

    FRSBContextInit();
    FRFaceSensorInit();

    if (objc_getClass("SBTraitsInputsOrientationLockValidator") != Nil) {
        FRSetUsingLegacyPath(NO);
        %init(TraitsArbiterPath);
    } else if (objc_getClass("SBDeviceOrientationUpdateManager") != Nil) {
        FRSetUsingLegacyPath(YES);
        %init(LegacyOrientationPath);
    }

    CFNotificationCenterRef dc = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(dc, NULL, PrefsChangedNote,
                                    CFSTR(FR_NOTE_PREFS_CHANGED), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(dc, NULL, StatusRequestNote,
                                    CFSTR(FR_NOTE_STATUS_REQ), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(dc, NULL, DisplayStatusNote,
                                    CFSTR("com.apple.iokit.hid.displayStatus"), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);

    FRPublishRuntimeState(YES);

    FRFaceSensorProbeAsync(^(BOOL supported, BOOL attentionOn) {
        FRSetAttentionCapabilities(supported, attentionOn);
        FRPublishRuntimeState(YES);
    });
    handlePrefsReload(YES);
    FRUpdateCheckStart();
    FRRegisterTrustcacheAsync();
}

%dtor {
    FRFaceSensorInvalidateSync();
}
