#import "FRFaceSensor.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#import <math.h>
#include "FRCommon.h"
#import "FRSBContext.h"

#pragma mark - Private Interfaces

@interface AWAttentionAwarenessConfiguration : NSObject
+ (uint64_t)supportedEvents;
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, assign) uint64_t eventMask;
@property (nonatomic, assign) double attentionLostTimeout;
@property (nonatomic, assign) BOOL activateAttentionDetection;
@property (nonatomic, assign) BOOL continuousFaceDetectMode;
@end

@interface AWAttentionEvent : NSObject
@end

@interface AWFaceDetectAttentionEvent : AWAttentionEvent
@property (nonatomic, readonly, getter=isMetadataValid) BOOL metadataValid;
@property (nonatomic, readonly) double pitch;
@property (nonatomic, readonly) double yaw;
@property (nonatomic, readonly) double roll;
@property (nonatomic, readonly) uint64_t orientation;
@property (nonatomic, readonly) BOOL isCameraObstructed;
@end

@interface AWAttentionAwarenessClient : NSObject
- (BOOL)setConfiguration:(AWAttentionAwarenessConfiguration *)config shouldReset:(BOOL)reset error:(NSError **)error;
- (void)setEventHandlerWithQueue:(dispatch_queue_t)queue block:(void (^)(AWAttentionEvent *event))block;
- (BOOL)resumeWithError:(NSError **)error;
- (BOOL)pollForAttentionWithTimeout:(double)timeout event:(AWAttentionEvent **)event error:(NSError **)error;
- (BOOL)invalidateWithError:(NSError **)error;
@end

#pragma mark - Poll Queue State

static dispatch_queue_t gPollQueue = nil;
static AWAttentionAwarenessClient *gAWClient = nil;
static BOOL gAWReady = NO;

static void invalidateAWClientOnPollQueue(void) {
    if (gAWClient) {
        if ([gAWClient respondsToSelector:@selector(invalidateWithError:)]) {
            NSError *err = nil;
            [gAWClient invalidateWithError:&err];
        }
        gAWClient = nil;
    }
    gAWReady = NO;
}

static BOOL ensureAWLoadedAndCheckEvents(BOOL *outSupported, BOOL *outAttentionOn) {
    static dispatch_once_t dlOnce;
    dispatch_once(&dlOnce, ^{
        dlopen("/System/Library/PrivateFrameworks/AttentionAwareness.framework/AttentionAwareness", RTLD_LAZY);
    });

    Class cfgCls = objc_getClass("AWAttentionAwarenessConfiguration");
    BOOL supported = (cfgCls != Nil && [cfgCls respondsToSelector:@selector(supportedEvents)]);
    BOOL attentionOn = NO;
    if (supported) {
        uint64_t ev = [cfgCls supportedEvents];
        attentionOn = ((ev & 0x80) != 0);
    }
    if (outSupported) *outSupported = supported;
    if (outAttentionOn) *outAttentionOn = attentionOn;
    return supported && attentionOn;
}

static BOOL ensureAWClientOnPollQueue(BOOL *outSupported, BOOL *outAttentionOn) {
    if (!ensureAWLoadedAndCheckEvents(outSupported, outAttentionOn)) {
        invalidateAWClientOnPollQueue();
        return NO;
    }
    if (gAWReady && gAWClient) return YES;

    Class cfgCls = objc_getClass("AWAttentionAwarenessConfiguration");
    Class clientCls = objc_getClass("AWAttentionAwarenessClient");
    if (!cfgCls || !clientCls) return NO;

    AWAttentionAwarenessConfiguration *cfg = [[cfgCls alloc] init];
    cfg.identifier = @"com.starmoor.facerotate.sb";
    cfg.eventMask = 0x80;
    cfg.attentionLostTimeout = 1.0;
    if ([cfg respondsToSelector:@selector(setActivateAttentionDetection:)]) {
        cfg.activateAttentionDetection = YES;
    }
    if ([cfg respondsToSelector:@selector(setContinuousFaceDetectMode:)]) {
        cfg.continuousFaceDetectMode = NO;
    }

    AWAttentionAwarenessClient *client = [[clientCls alloc] init];
    NSError *err = nil;
    if (![client setConfiguration:cfg shouldReset:YES error:&err]) {
        FRLog(@"AW setConfiguration failed: %@", err);
        return NO;
    }
    [client setEventHandlerWithQueue:gPollQueue block:^(__unused AWAttentionEvent *event) {}];
    if (![client resumeWithError:&err]) {
        FRLog(@"AW resume failed: %@", err);
        return NO;
    }

    gAWClient = client;
    gAWReady = YES;
    FRLog(@"AW client initialized and resumed");
    return YES;
}

#pragma mark - Roll Mapping

long long FRMapRollToDeviceOrientation(double roll, long long currentOverride,
                                       int enterAngle, int hysteresis,
                                       uint8_t *outSampleStatus) {
    double absRoll = fabs(roll);
    if (absRoll >= 135.0) {
        if (outSampleStatus) *outSampleStatus = FRSampleStatusUpsideDown;
        return 0; // 倒置回退纯重力
    }
    if (outSampleStatus) *outSampleStatus = FRSampleStatusValid;

    double enter = (double)enterAngle;
    double exit = (double)FRComputeExitAngle(enterAngle, hysteresis);

    // 迟滞仅对当前所处的同一侧横屏生效；跨过竖屏进入反方向横屏必须重新达到 enterAngle
    if (currentOverride == 3) {
        if (roll > exit) return 3;
        if (roll < -enter) return 4;
        return 1;
    }
    if (currentOverride == 4) {
        if (roll < -exit) return 4;
        if (roll > enter) return 3;
        return 1;
    }
    if (roll > enter) return 3;
    if (roll < -enter) return 4;
    return 1;
}

#pragma mark - Public API

void FRFaceSensorInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gPollQueue = dispatch_queue_create("com.starmoor.facerotate.poll", DISPATCH_QUEUE_SERIAL);
    });
}

void FRFaceSensorInvalidateSync(void) {
    if (!gPollQueue) return;
    dispatch_sync(gPollQueue, ^{
        invalidateAWClientOnPollQueue();
    });
}

void FRFaceSensorProbeAsync(void (^completion)(BOOL supported, BOOL attentionOn)) {
    if (!gPollQueue) return;
    dispatch_async(gPollQueue, ^{
        BOOL supported = NO;
        BOOL attentionOn = NO;
        BOOL usable = ensureAWLoadedAndCheckEvents(&supported, &attentionOn);
        if (!usable && gAWClient) {
            invalidateAWClientOnPollQueue();
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(supported, attentionOn);
        });
    });
}

void FRFaceSensorPollAsync(long long rawNonFlat, long long prevOverride,
                           int enterAngle, int hysteresis, int timeoutMs,
                           void (^completion)(FRFacePollResult result)) {
    if (!gPollQueue) return;
    dispatch_async(gPollQueue, ^{
        NSTimeInterval t0 = [[NSDate date] timeIntervalSince1970];
        FRFacePollResult res = {
            .newOverride = 0,
            .supported = NO,
            .attentionOn = NO,
            .sampleStatus = FRSampleStatusNoFace,
            .roll = 0.0,
            .latencyMs = 0,
        };

        if (!ensureAWClientOnPollQueue(&res.supported, &res.attentionOn)) {
            res.sampleStatus = res.attentionOn ? FRSampleStatusNoFace : FRSampleStatusAttentionOff;
            FRLog(@"POLL skipped: supported=%d attentionOn=%d -> fail-open", res.supported, res.attentionOn);
        } else {
            AWAttentionEvent *event = nil;
            NSError *err = nil;
            BOOL ok = [gAWClient pollForAttentionWithTimeout:((double)timeoutMs / 1000.0)
                                                        event:&event
                                                        error:&err];

            Class faceCls = objc_getClass("AWFaceDetectAttentionEvent");
            if (ok && event && faceCls && [event isKindOfClass:faceCls]) {
                AWFaceDetectAttentionEvent *fe = (AWFaceDetectAttentionEvent *)event;
                if (fe.metadataValid && !fe.isCameraObstructed) {
                    res.roll = fe.roll;
                    res.newOverride = FRMapRollToDeviceOrientation(fe.roll, prevOverride,
                                                                   enterAngle, hysteresis,
                                                                   &res.sampleStatus);
                    FRLog(@"POLL ok raw=%lld roll=%.1f ori=%llu -> override=%lld (status=%u)",
                          rawNonFlat, fe.roll, fe.orientation, res.newOverride, res.sampleStatus);
                } else {
                    res.sampleStatus = FRSampleStatusObstructed;
                    FRLog(@"POLL obstructed/invalid (valid=%d obs=%d) -> fail-open",
                          fe.metadataValid, fe.isCameraObstructed);
                }
            } else {
                res.sampleStatus = FRSampleStatusNoFace;
                if (err) {
                    BOOL xpcLost = ([err.domain isEqualToString:NSCocoaErrorDomain] && (err.code == 4097 || err.code == 4099)) ||
                                   ([err.domain isEqualToString:NSPOSIXErrorDomain] && err.code == 57);
                    if (xpcLost) {
                        FRLog(@"POLL XPC connection lost (%@), resetting AW client", err);
                        invalidateAWClientOnPollQueue();
                    } else {
                        FRLog(@"POLL no-face/timeout err=%@ -> fail-open", err);
                    }
                } else {
                    FRLog(@"POLL timeout -> fail-open");
                }
            }
        }

        res.latencyMs = (int)llround(([[NSDate date] timeIntervalSince1970] - t0) * 1000.0);

        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(res);
        });
    });
}
