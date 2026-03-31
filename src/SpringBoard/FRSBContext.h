// SpringBoard 侧运行上下文：配置读写与热重载、系统状态查询、遥测发布、调试日志。

#pragma once

#import <Foundation/Foundation.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    BOOL enabled;
    int enterAngle;
    int hysteresis;
    int debounceMs;
    int pollTimeoutMs;
    BOOL debugLog;
} FRConfig;

void FRSBContextInit(void);
void FRLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);

FRConfig FRCurrentConfig(void);
BOOL FRIsUsingLegacyPath(void);
void FRSetUsingLegacyPath(BOOL legacy);
void FRSetAttentionCapabilities(BOOL supported, BOOL attentionOn);

BOOL FRIsUserPortraitLocked(void);
BOOL FRIsScreenLockedOrOff(void);
BOOL FRIsForegroundBlacklisted(void);
BOOL FRIsForegroundSceneLandscapeOnly(void);
BOOL FRShouldBypassFaceRotate(void);

void FRUpdateSceneOrientationMask(NSString *bundleID, NSUInteger mask, long long preferredOri);

void FRPublishRuntimeState(BOOL force);
void FRPublishLastSample(uint8_t status, uint8_t outOri, uint8_t rawOri, double roll, int latencyMs);
NSString *FRCurrentBypassReason(void);
void FRDumpDiagSnapshot(long long overrideOri, long long lastRawNonFlat, BOOL pollInFlight, NSUInteger trackedArbiters);

typedef void (^FRPrefsReloadHandler)(BOOL oldEnabled, BOOL tuningChanged);
void FRReloadPrefsLiveAsync(BOOL isStartup, FRPrefsReloadHandler onApplied);

void FRRegisterTrustcacheAsync(void);

#ifdef __cplusplus
}
#endif
