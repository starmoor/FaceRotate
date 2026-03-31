// TrueDepth 红外人脸感知层：AttentionAwareness 客户端生命周期、按需单次轮询与 roll 方向映射。

#pragma once

#import <Foundation/Foundation.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    long long newOverride;
    BOOL supported;
    BOOL attentionOn;
    uint8_t sampleStatus;
    double roll;
    int latencyMs;
} FRFacePollResult;

void FRFaceSensorInit(void);
void FRFaceSensorInvalidateSync(void);

long long FRMapRollToDeviceOrientation(double roll, long long currentOverride,
                                       int enterAngle, int hysteresis,
                                       uint8_t *outSampleStatus);

void FRFaceSensorProbeAsync(void (^completion)(BOOL supported, BOOL attentionOn));
void FRFaceSensorPollAsync(long long rawNonFlat, long long prevOverride,
                           int enterAngle, int hysteresis, int timeoutMs,
                           void (^completion)(FRFacePollResult result));

#ifdef __cplusplus
}
#endif
