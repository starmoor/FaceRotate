#import "FROrientationArbiter.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#include "FRCommon.h"
#include "FRSBContext.h"
#include "FRFaceSensor.h"

@interface TRAArbiterUpdateContext : NSObject
- (NSString *)reason;
- (NSArray<NSString *> *)requestingParticipantsUniqueIdentifiers;
@end

@interface TRAArbiter : NSObject
- (TRAArbiterUpdateContext *)_defaultUpdateContextWithReason:(NSString *)reason animatable:(BOOL)animatable;
- (void)setNeedsUpdateArbitrationWithContext:(TRAArbiterUpdateContext *)context;
- (void)_setNeedsUpdateArbitrationWithReason:(NSString *)reason animated:(BOOL)animated;
- (void)updateArbitrationIfNeeded;
@end

@interface SBDeviceOrientationUpdateManager : NSObject
- (void)_enqueueOrientationUpdateToDeviceOrientation:(long long)orientation;
@end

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

#pragma mark - Public API

void FRArbiterInit(void) {
    gArbiters = [NSHashTable weakObjectsHashTable];
    gLegacyManagers = [NSHashTable weakObjectsHashTable];
}

void FRArbiterRegisterTRAArbiter(id arbiter) {
    if (arbiter && gArbiters && ![gArbiters containsObject:arbiter]) {
        [gArbiters addObject:arbiter];
    }
}

void FRArbiterNoteParticipantArbitration(id context) {
    if (!context) return;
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

long long FRArbiterHandleTraitsValidation(long long rawNonFlat) {
    if (FRShouldBypassFaceRotate()) {
        resetOverrideAndCancelPending(NO);
        return 0;
    }

    if (rawNonFlat >= 1 && rawNonFlat <= 4 && rawNonFlat != gLastRawNonFlat) {
        gLastRawNonFlat = rawNonFlat;
        scheduleDebouncedFacePoll(rawNonFlat);
    }

    FRPublishRuntimeState(NO);
    return gOverrideOri;
}

void FRArbiterRegisterLegacyManager(id manager) {
    if (manager && gLegacyManagers && ![gLegacyManagers containsObject:manager]) {
        [gLegacyManagers addObject:manager];
    }
}

BOOL FRArbiterIsReplayingLegacyUpdate(void) {
    return gReplayingLegacyUpdate;
}

long long FRArbiterHandleLegacyOrientation(long long orientation) {
    if (FRShouldBypassFaceRotate()) {
        resetOverrideAndCancelPending(NO);
        return orientation;
    }

    if (orientation >= 1 && orientation <= 4) {
        if (orientation != gLastRawNonFlat) {
            gLastRawNonFlat = orientation;
            scheduleDebouncedFacePoll(orientation);
        }
        FRPublishRuntimeState(NO);
        return (gOverrideOri != 0) ? gOverrideOri : orientation;
    }

    FRPublishRuntimeState(NO);
    return orientation;
}

void FRArbiterHandlePrefsReload(BOOL isStartup) {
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

void FRArbiterHandleStatusRequest(void) {
    FRFaceSensorProbeAsync(^(BOOL supported, BOOL attentionOn) {
        FRSetAttentionCapabilities(supported, attentionOn);
        FRPublishRuntimeState(YES);
    });
}

void FRArbiterHandleDisplayStatusChanged(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (FRIsScreenLockedOrOff()) {
            FRLog(@"DisplayStatus -> screen off/locked, resetting override");
            resetOverrideAndCancelPending(NO);
        } else {
            FRPublishRuntimeState(NO);
        }
    });
}

long long FRArbiterCurrentOverrideOri(void) {
    return gOverrideOri;
}

long long FRArbiterLastRawNonFlat(void) {
    return gLastRawNonFlat;
}

BOOL FRArbiterIsPollInFlight(void) {
    return gPollInFlight;
}

NSUInteger FRArbiterTrackedCount(void) {
    return FRIsUsingLegacyPath() ? gLegacyManagers.count : gArbiters.count;
}
